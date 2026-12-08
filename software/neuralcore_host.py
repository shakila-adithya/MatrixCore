"""NeuralCore host: reference model and UART client for the neural network on the FPGA.

The board runs the whole network (layer 1, ReLU, layer 2) and answers one
request with the hidden values, the two scores and the decision.

Request  (7 bytes):   A5 6B | x0 x1 x2 x3 | xor        (inputs are signed int8)
Response (28 bytes):  6B A5 | 4 x int32 hidden | 2 x int32 scores | decision | xor
"""
import argparse
import json
import struct
import time
from functools import reduce
from operator import xor
from pathlib import Path

WEIGHTS_FILE = Path(__file__).with_name('nn_weights.json')
REQUEST_HEADER = b'\xA5\x6B'
RESPONSE_HEADER = b'\x6B\xA5'
RESPONSE_LENGTH = 28
INPUT_COUNT = 4


def load_weights(path=WEIGHTS_FILE):
    """Read the weights and names shared with the Verilog (via generate_nn_weights.py)."""
    with open(path, encoding='utf-8') as f:
        return json.load(f)


def validate(x):
    if not isinstance(x, list) or len(x) != INPUT_COUNT:
        raise ValueError(f'Expected {INPUT_COUNT} inputs')
    if any(type(v) is not int or not -128 <= v <= 127 for v in x):
        raise ValueError('Inputs must be signed integers from -128 to 127')
    return x


def relu_clamp(value):
    """ReLU, then clamp to 0..127 so the value fits the next layer's int8 input."""
    return max(0, min(127, value))


def reference(x, weights=None):
    """CPU model of exactly what the hardware computes."""
    validate(x)
    w = weights or load_weights()
    hidden = [sum(wv * xv for wv, xv in zip(row, x)) for row in w['layer1']]
    activated = [relu_clamp(v) for v in hidden]
    scores = [sum(wv * av for wv, av in zip(row, activated)) for row in w['layer2']]
    decision = 1 if scores[1] > scores[0] else 0
    return {'hidden': hidden, 'activated': activated, 'scores': scores, 'decision': decision}


def checksum(payload):
    return reduce(xor, payload, 0)


def request(x):
    payload = struct.pack('<4b', *validate(x))
    return REQUEST_HEADER + payload + bytes([checksum(payload)])


def decode(packet):
    if len(packet) != RESPONSE_LENGTH or packet[:2] != RESPONSE_HEADER:
        raise ValueError('Invalid response length or header')
    payload = packet[2:-1]
    if checksum(payload) != packet[-1]:
        raise ValueError('Invalid response checksum')
    values = struct.unpack('<4i2iB', payload)
    return {'hidden': list(values[0:4]), 'scores': list(values[4:6]), 'decision': values[6]}


def transact(port, x, baud=115200):
    """Send one request to the board and return (result, seconds)."""
    import serial  # pyserial is only needed for the physical board
    with serial.Serial(port, baudrate=baud, timeout=0.1, write_timeout=2) as conn:
        conn.reset_input_buffer()
        start = time.perf_counter()
        conn.write(request(x))
        conn.flush()
        deadline = time.monotonic() + 3
        buf = bytearray()
        while len(buf) < RESPONSE_LENGTH and time.monotonic() < deadline:
            buf.extend(conn.read(RESPONSE_LENGTH - len(buf)))
        elapsed = time.perf_counter() - start
    if len(buf) != RESPONSE_LENGTH:
        raise TimeoutError(f'Received {len(buf)}/{RESPONSE_LENGTH} bytes. '
                           'Check port, bitstream, baud and reset.')
    return decode(bytes(buf)), elapsed


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('inputs', nargs=INPUT_COUNT, type=int, help='4 signed integers, e.g. 3 2 -1 1')
    p.add_argument('--port', help='FPGA COM port, e.g. COM5. Omit for the CPU model only.')
    args = p.parse_args()
    x = args.inputs
    expected = reference(x)
    print('Inputs:', x)
    print('CPU model:', {k: expected[k] for k in ('hidden', 'scores', 'decision')})
    if args.port:
        result, elapsed = transact(args.port, x)
        print('FPGA result:', result)
        print(f'UART round-trip: {elapsed * 1000:.3f} ms (not core compute latency)')
        if any(result[k] != expected[k] for k in ('hidden', 'scores', 'decision')):
            raise SystemExit('FAIL: FPGA result differs from CPU model')
        print('PASS: FPGA result matches CPU model')


if __name__ == '__main__':
    main()
