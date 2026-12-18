"""A Python copy of the flower network that gives exactly the same answers as the hardware.
nn_model.json holds the numbers (weights); this file runs them the same way the chip does."""
import json
import math
import struct
from pathlib import Path

MODEL_FILE = Path(__file__).with_name('nn_model.json')   # the saved network numbers
PANEL_PAYLOAD = 16                                        # size of the button panel's reply
ENGINES = ['sequential', 'parallel', 'systolic']
ENGINE_CYCLES = {0: (198, 98, 98), 1: (18, 8, 8), 2: (30, 14, 14)}   # clock cycles per engine: (total, layer 1, layer 2)
INPUT_COUNT = 4    # measurements per flower
HIDDEN_COUNT = 4   # neurons in the middle layer
CLASS_COUNT = 3    # number of species


def load_model(path=MODEL_FILE):
    """Read the saved network (the Verilog and the web page are generated from this file)."""
    with open(path, encoding='utf-8') as f:
        return json.load(f)


def validate(x):
    """Check the flower is 4 whole numbers between -128 and 127."""
    if not isinstance(x, list) or len(x) != INPUT_COUNT:
        raise ValueError(f'Expected {INPUT_COUNT} inputs')
    if any(type(v) is not int or not -128 <= v <= 127 for v in x):
        raise ValueError('Inputs must be signed integers from -128 to 127')
    return x


def quantize_features(raw, model=None):
    """Turn the measurements in cm into the 8-bit numbers the network takes."""
    m = model or load_model()
    out = []
    for value, feature in zip(raw, m['features']):
        # first centre and scale the value, then multiply and round to a whole number
        z = (value - feature['mean']) / feature['std']
        q = math.floor(z * m['input_scale'] + 0.5)
        out.append(max(-128, min(127, q)))
    return out


def relu_clamp(value):
    """Negative becomes 0 and anything above 127 becomes 127."""
    return max(0, min(127, value))


def reference(x, model=None):
    """Run the network in Python, with exactly the same maths as the hardware. x is 4 whole numbers."""
    validate(x)
    m = model or load_model()
    layer1, layer2 = m['layer1'], m['layer2']
    # layer 1: multiply, add the bias, shift right (Python's >> on negative numbers works like >>> in Verilog)
    hidden = [(sum(w * v for w, v in zip(row, x)) + bias) >> layer1['shift']
              for row, bias in zip(layer1['weights'], layer1['bias'])]
    # ReLU, then layer 2 gives one score per species
    activated = [relu_clamp(v) for v in hidden]
    scores = [sum(w * v for w, v in zip(row, activated)) + bias
              for row, bias in zip(layer2['weights'], layer2['bias'])]
    decision = scores.index(max(scores))  # the biggest score wins (a tie goes to the lower number, like the hardware)
    return {'hidden': hidden, 'activated': activated, 'scores': scores, 'decision': decision}


def classify(raw, model=None):
    """Measurements in cm in, the species name (and the full result) out."""
    m = model or load_model()
    result = reference(quantize_features(raw, m), m)
    return m['classes'][result['decision']], result


def decode_panel_payload(payload):
    """Unpack what the board's buttons are doing: the flower they set, the chosen engine, the last answer, and so on."""
    if len(payload) != PANEL_PAYLOAD:
        raise ValueError('Invalid panel payload length')
    *tenths, selected, engine, run_seq, flags, cycles, engine_used, seed, epochs, train_seq =         struct.unpack('<4bBBBBHBHHB', payload)
    return {'tenths': tenths, 'selected': selected, 'engine': engine, 'run_seq': run_seq,
            'decision': flags & 3, 'has_result': bool(flags & 4), 'train_switch': bool(flags & 16),
            'has_cycles': bool(flags & 64), 'trained': bool(flags & 128),
            'cycles': cycles, 'engine_used': engine_used,
            'seed': seed, 'epochs': epochs, 'train_seq': train_seq}


# A made-up flower for the demo. It is not in the data set, so the network has never seen it.
NEW_SAMPLE = [6.1, 2.8, 4.6, 1.4]
IRIS_CSV = Path(__file__).resolve().parents[2] / 'training' / 'pc_trainer' / 'iris.csv'


def is_in_dataset(measurements, csv_path=IRIS_CSV):
    """True if these 4 measurements are one of the real flowers in the data set."""
    import csv
    with open(csv_path, encoding='utf-8') as f:
        rows = list(csv.reader(f))[1:]
    return any([float(v) for v in row[:4]] == [float(v) for v in measurements] for row in rows)
