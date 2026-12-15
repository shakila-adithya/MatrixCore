"""NeuralCore: the integer reference model of the iris network.

The model file (nn_model.json) holds the weights, biases, shift and input scaling. This module
is the single reference for the hardware: the Verilog testbenches check against vectors
produced by it, the on-chip trainer's integer model builds on it, and the web server uses it.
Run the unit tests with:  python test_run_inference.py
"""
import json
import math
import struct
from pathlib import Path

MODEL_FILE = Path(__file__).with_name('nn_model.json')
PANEL_PAYLOAD = 16
ENGINES = ['sequential', 'parallel', 'systolic']
# Clock cycles the hardware counts for one flower, per engine: (whole run, layer 1, layer 2).
# One 4x4 product takes 96 / 6 / 12 clocks; the counters add 2 per layer (start and done) and
# 2 more clocks of glue in the total. tb_nn_inference_core checks the Verilog against these.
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
