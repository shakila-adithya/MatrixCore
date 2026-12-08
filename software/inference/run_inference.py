"""NeuralCore host: integer reference model and UART client for the iris network on the FPGA.

The board runs the whole network (layer 1, ReLU, layer 2, argmax) and answers one
request with the hidden values, the three scores and the winning class.

Request  (7 bytes):   A5 6B | x0 x1 x2 x3 | xor
                      four signed int8 inputs, the measurements scaled by quantize_features()
Response (32 bytes):  6B A5 | 4 x int32 hidden | 3 x int32 scores | class | xor

The default bitstream holds all three matrix engines. The second request type picks one and
returns the clock cycles the hardware counted:

Request  (8 bytes):   A5 6C | engine | x0 x1 x2 x3 | xor        engine 0 sequential, 1 parallel, 2 systolic
Response (39 bytes):  6C A5 | 29 bytes as above | engine | u16 total cycles | u16 layer 1 | u16 layer 2 | xor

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
REQUEST_HEADER_2 = b'\xA5\x6C'
REQUEST_HEADER_3 = b'\xA5\x6D'
RESPONSE_HEADER_2 = b'\x6C\xA5'
RESPONSE_HEADER_3 = b'\x6D\xA5'
PANEL_PAYLOAD = 16
RESPONSE_LENGTH_2 = 39
ENGINES = ['sequential', 'parallel', 'systolic']
# Clock cycles the hardware counts for one flower, per engine: (whole run, layer 1, layer 2).
# One 4x4 product takes 96 / 6 / 12 clocks; the counters add 2 per layer (start and done) and
# 2 more clocks of glue in the total. tb_inference_uart_engines checks the Verilog against these.
ENGINE_CYCLES = {0: (198, 98, 98), 1: (18, 8, 8), 2: (30, 14, 14)}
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


def request_with_engine(engine, x):
    if engine not in (0, 1, 2):
        raise ValueError('engine must be 0 (sequential), 1 (parallel) or 2 (systolic)')
    payload = struct.pack('<B4b', engine, *validate(x))
    return REQUEST_HEADER_2 + payload + bytes([checksum(payload)])


def decode_with_cycles(packet):
    if len(packet) != RESPONSE_LENGTH_2 or packet[:2] != RESPONSE_HEADER_2:
        raise ValueError('Invalid response length or header')
    payload = packet[2:-1]
    if checksum(payload) != packet[-1]:
        raise ValueError('Invalid response checksum')
    values = struct.unpack('<4i3iBBHHH', payload)
    return {'hidden': list(values[0:4]), 'scores': list(values[4:7]), 'decision': values[7],
            'engine': values[8], 'cycles': values[9], 'cycles_l1': values[10], 'cycles_l2': values[11]}


def panel_request():
    """Ask the board what its buttons did (see rtl/shared/panel/board_panel.v)."""
    return REQUEST_HEADER_3 + bytes(4) + b'\x00'


def decode_panel_payload(payload):
    """The board panel's state: the flower the buttons set (tenths of a cm), the selected
    measurement, the engine, how many answers it has given, the last answer, and the last
    training started on the board (seed, epochs, how many times it was started)."""
    if len(payload) != PANEL_PAYLOAD:
        raise ValueError('Invalid panel payload length')
    *tenths, selected, engine, run_seq, flags, cycles, engine_used, seed, epochs, train_seq =         struct.unpack('<4bBBBBHBHHB', payload)
    return {'tenths': tenths, 'selected': selected, 'engine': engine, 'run_seq': run_seq,
            'decision': flags & 3, 'has_result': bool(flags & 4), 'train_switch': bool(flags & 16),
            'has_cycles': bool(flags & 64), 'trained': bool(flags & 128),
            'cycles': cycles, 'engine_used': engine_used,
            'seed': seed, 'epochs': epochs, 'train_seq': train_seq}


def decode_panel(packet):
    if len(packet) != PANEL_PAYLOAD + 3 or packet[:2] != RESPONSE_HEADER_3:
        raise ValueError('Invalid panel response length or header')
    payload = packet[2:-1]
    if checksum(payload) != packet[-1]:
        raise ValueError('Invalid panel response checksum')
    return decode_panel_payload(payload)


def transact_panel(port, baud=115200):
    """Read the board panel's state over the serial port."""
    import serial  # pyserial is only needed for the physical board
    with serial.Serial(port, baudrate=baud, timeout=0.1, write_timeout=2) as conn:
        conn.reset_input_buffer()
        conn.write(panel_request())
        conn.flush()
        deadline = time.monotonic() + 1
        buf = bytearray()
        while len(buf) < PANEL_PAYLOAD + 3 and time.monotonic() < deadline:
            buf.extend(conn.read(PANEL_PAYLOAD + 3 - len(buf)))
    if len(buf) != PANEL_PAYLOAD + 3:
        raise TimeoutError('The board did not answer the panel request (needs the newest bitstream).')
    return decode_panel(bytes(buf))


def decode(packet):
    if len(packet) != RESPONSE_LENGTH or packet[:2] != RESPONSE_HEADER:
        raise ValueError('Invalid response length or header')
    payload = packet[2:-1]
    if checksum(payload) != packet[-1]:
        raise ValueError('Invalid response checksum')
    values = struct.unpack('<4i3iB', payload)
    return {'hidden': list(values[0:4]), 'scores': list(values[4:7]), 'decision': values[7]}


def transact(port, x, baud=115200, engine=None):
    """Send one request to the board and return (result, seconds).

    With engine (0, 1 or 2) the extended request is used: the board runs that engine and the
    result also holds the clock cycles it counted. The board must hold the all-engines bitstream."""
    import serial  # pyserial is only needed for the physical board
    with serial.Serial(port, baudrate=baud, timeout=0.1, write_timeout=2) as conn:
        conn.reset_input_buffer()
        start = time.perf_counter()
        length = RESPONSE_LENGTH if engine is None else RESPONSE_LENGTH_2
        conn.write(request(x) if engine is None else request_with_engine(engine, x))
        conn.flush()
        deadline = time.monotonic() + 3
        buf = bytearray()
        while len(buf) < length and time.monotonic() < deadline:
            buf.extend(conn.read(length - len(buf)))
        elapsed = time.perf_counter() - start
    if len(buf) != length:
        raise TimeoutError(f'Received {len(buf)}/{length} bytes. '
                           'Check port, bitstream (the engine choice needs the all-engines one), baud and reset.')
    return (decode(bytes(buf)) if engine is None else decode_with_cycles(bytes(buf))), elapsed


# A flower made up for the demo: it is not a row of the iris data set, so the network has
# never seen it. (is_in_dataset() checks this against training/pc_trainer/iris.csv.)
NEW_SAMPLE = [6.1, 2.8, 4.6, 1.4]
IRIS_CSV = Path(__file__).resolve().parents[2] / 'training' / 'pc_trainer' / 'iris.csv'


def is_in_dataset(measurements, csv_path=IRIS_CSV):
    """True if these four measurements are a row of the iris data set."""
    import csv
    with open(csv_path, encoding='utf-8') as f:
        rows = list(csv.reader(f))[1:]
    return any([float(v) for v in row[:4]] == [float(v) for v in measurements] for row in rows)


def list_ports():
    try:
        from serial.tools import list_ports as lp
    except ImportError:
        raise SystemExit('pyserial is not installed: python -m pip install -r software/requirements.txt')
    found = list(lp.comports())
    if not found:
        print('No serial ports found. Is the board plugged in and powered?')
    for p in found:
        print(f'{p.device}  {p.description}')


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('measurements', nargs='*', type=float, metavar='CM',
                   help='sepal length, sepal width, petal length, petal width in cm, e.g. 5.1 3.5 1.4 0.2')
    p.add_argument('--new-sample', action='store_true',
                   help='use a made-up flower that is not in the data set: ' + ' '.join(map(str, NEW_SAMPLE)))
    p.add_argument('--port', help='FPGA COM port, e.g. COM5. Omit for the CPU model only.')
    p.add_argument('--engine', choices=ENGINES + ['all'],
                   help='run on this matrix engine and print the clock cycles the board counted '
                        '(all = each in turn). Needs the all-engines bitstream.')
    p.add_argument('--list-ports', action='store_true', help='show the serial ports and exit')
    args = p.parse_args()
    if args.list_ports:
        return list_ports()
    if args.new_sample:
        measurements = NEW_SAMPLE
    elif len(args.measurements) == INPUT_COUNT:
        measurements = args.measurements
    else:
        p.error(f'give {INPUT_COUNT} measurements in cm, or use --new-sample')
    model = load_model()
    x = quantize_features(measurements, model)
    expected = reference(x, model)
    known = 'yes' if is_in_dataset(measurements) else 'no, the network has never seen this flower'
    print('Measurements (cm):', measurements, f'(in the data set: {known})')
    print('Network inputs (int8):', x)
    print('CPU model:', {k: expected[k] for k in ('hidden', 'scores', 'decision')},
          '->', model['classes'][expected['decision']])
    if args.port and args.engine:
        chosen = [0, 1, 2] if args.engine == 'all' else [ENGINES.index(args.engine)]
        for e in chosen:
            result, _ = transact(args.port, x, engine=e)
            if result['engine'] != e or any(result[k] != expected[k] for k in ('hidden', 'scores', 'decision')):
                raise SystemExit(f'FAIL: engine {ENGINES[e]} differs from CPU model')
            print(f"{ENGINES[e]:>10}: {result['cycles']} clock cycles in all "
                  f"(layer 1: {result['cycles_l1']}, layer 2: {result['cycles_l2']})"
                  f" = {result['cycles'] * 10} ns at 100 MHz -> {model['classes'][result['decision']]}")
        print('PASS: every engine matches the CPU model')
    elif args.port:
        result, elapsed = transact(args.port, x)
        print('FPGA result:', result, '->', model['classes'][result['decision']])
        print(f'UART round-trip: {elapsed * 1000:.3f} ms (not core compute latency)')
        if any(result[k] != expected[k] for k in ('hidden', 'scores', 'decision')):
            raise SystemExit('FAIL: FPGA result differs from CPU model')
        print('PASS: FPGA result matches CPU model')


if __name__ == '__main__':
    main()
