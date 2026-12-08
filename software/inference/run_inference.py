"""NeuralCore host: integer reference model and UART client for the iris network on the FPGA.

The board runs the whole network (layer 1, ReLU, layer 2, argmax) and answers one
request with the hidden values, the three scores and the winning class.

Request  (7 bytes):   A5 6B | x0 x1 x2 x3 | xor
                      four signed int8 inputs, the measurements scaled by quantize_features()
Response (32 bytes):  6B A5 | 4 x int32 hidden | 3 x int32 scores | class | xor

The integer model below is the single reference for the hardware: the Verilog testbenches
check against vectors produced by it, and the trainer uses it to measure int8 accuracy.
"""
import argparse
import json
import math
import struct
import time
from functools import reduce
from operator import xor
from pathlib import Path

MODEL_FILE = Path(__file__).with_name('nn_model.json')
REQUEST_HEADER = b'\xA5\x6B'
RESPONSE_HEADER = b'\x6B\xA5'
RESPONSE_LENGTH = 32
INPUT_COUNT = 4
HIDDEN_COUNT = 4
CLASS_COUNT = 3


def load_model(path=MODEL_FILE):
    """Read the trained model that the Verilog and the web page are generated from."""
    with open(path, encoding='utf-8') as f:
        return json.load(f)


def validate(x):
    if not isinstance(x, list) or len(x) != INPUT_COUNT:
        raise ValueError(f'Expected {INPUT_COUNT} inputs')
    if any(type(v) is not int or not -128 <= v <= 127 for v in x):
        raise ValueError('Inputs must be signed integers from -128 to 127')
    return x


def quantize_features(raw, model=None):
    """Turn measurements (cm) into the int8 inputs of the network.

    z = (value - mean) / std, then scaled and rounded half up. The same arithmetic runs in
    web/app.js, so both give identical integers.
    """
    m = model or load_model()
    out = []
    for value, feature in zip(raw, m['features']):
        z = (value - feature['mean']) / feature['std']
        q = math.floor(z * m['input_scale'] + 0.5)
        out.append(max(-128, min(127, q)))
    return out


def relu_clamp(value):
    """ReLU, then clamp to 0..127 so the value fits the next layer's int8 input."""
    return max(0, min(127, value))


def reference(x, model=None):
    """Bit-exact CPU model of the hardware. x is four int8 values."""
    validate(x)
    m = model or load_model()
    layer1, layer2 = m['layer1'], m['layer2']
    # Python's >> on negative ints is an arithmetic shift, like >>> in the Verilog.
    hidden = [(sum(w * v for w, v in zip(row, x)) + bias) >> layer1['shift']
              for row, bias in zip(layer1['weights'], layer1['bias'])]
    activated = [relu_clamp(v) for v in hidden]
    scores = [sum(w * v for w, v in zip(row, activated)) + bias
              for row, bias in zip(layer2['weights'], layer2['bias'])]
    decision = scores.index(max(scores))  # ties go to the lowest index, like the hardware
    return {'hidden': hidden, 'activated': activated, 'scores': scores, 'decision': decision}


def classify(raw, model=None):
    """Measurements in cm -> (species name, reference result)."""
    m = model or load_model()
    result = reference(quantize_features(raw, m), m)
    return m['classes'][result['decision']], result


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
    values = struct.unpack('<4i3iB', payload)
    return {'hidden': list(values[0:4]), 'scores': list(values[4:7]), 'decision': values[7]}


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
    p.add_argument('measurements', nargs=INPUT_COUNT, type=float, metavar='CM',
                   help='sepal length, sepal width, petal length, petal width in cm, e.g. 5.1 3.5 1.4 0.2')
    p.add_argument('--port', help='FPGA COM port, e.g. COM5. Omit for the CPU model only.')
    args = p.parse_args()
    model = load_model()
    x = quantize_features(args.measurements, model)
    expected = reference(x, model)
    print('Measurements (cm):', args.measurements)
    print('Network inputs (int8):', x)
    print('CPU model:', {k: expected[k] for k in ('hidden', 'scores', 'decision')},
          '->', model['classes'][expected['decision']])
    if args.port:
        result, elapsed = transact(args.port, x)
        print('FPGA result:', result, '->', model['classes'][result['decision']])
        print(f'UART round-trip: {elapsed * 1000:.3f} ms (not core compute latency)')
        if any(result[k] != expected[k] for k in ('hidden', 'scores', 'decision')):
            raise SystemExit('FAIL: FPGA result differs from CPU model')
        print('PASS: FPGA result matches CPU model')


if __name__ == '__main__':
    main()
