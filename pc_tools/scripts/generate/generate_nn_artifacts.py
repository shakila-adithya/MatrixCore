#!/usr/bin/env python3
"""Builds every file that is made from the saved network: web/model.js, the Verilog lookup tables and the test vectors.

    python pc_tools/scripts/generate/generate_nn_artifacts.py          write the files
    python pc_tools/scripts/generate/generate_nn_artifacts.py --check  fail if any file is out of date"""
import csv
import json
import math
import random
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]          # the project folder
TOOLS = ROOT / 'pc_tools'                           # the PC-side programs
sys.path.insert(0, str(TOOLS / 'software' / 'inference'))
import run_inference as nc  # noqa: E402  the integer reference model
sys.path.insert(0, str(TOOLS / 'training' / 'fpga_trainer_model'))
import fixed_point_trainer as fp

MODEL_FILE = TOOLS / 'software' / 'inference' / 'nn_model.json'
IRIS_FILE = TOOLS / 'training' / 'pc_trainer' / 'iris.csv'
WEB_FILE = TOOLS / 'web' / 'model.js'
VECTORS_FILE = ROOT / 'simulation' / 'shared' / 'nn_vectors_pkg.sv'
PANEL_ROM_FILE = ROOT / 'rtl' / 'shared' / 'panel' / 'panel_features_rom.v'
TRAIN_ROM_FILE = ROOT / 'rtl' / 'training' / 'train_data_rom.v'
TRAIN_VECTORS_FILE = ROOT / 'simulation' / 'training' / 'trainer_vectors_pkg.sv'
N = 4
CLASSES = 3
RANDOM_VECTORS = 300
RANDOM_SEED = 1234


# ---------------------------------------------------------------- checks and packing
def check_model(model):
    for name, rows in (('layer1', 4), ('layer2', CLASSES)):
        layer = model[name]
        if len(layer['weights']) != rows or any(len(r) != N for r in layer['weights']):
            raise SystemExit(f'{name}: expected {rows} rows of {N} weights')
        if len(layer['bias']) != rows:
            raise SystemExit(f'{name}: expected {rows} biases')
        if any(not -128 <= v <= 127 for r in layer['weights'] for v in r):
            raise SystemExit(f'{name}: weights must fit in signed 8 bits')
        if any(not -2**31 <= v < 2**31 for v in layer['bias']):
            raise SystemExit(f'{name}: biases must fit in signed 32 bits')
    if not 0 <= model['layer1']['shift'] < 32:
        raise SystemExit('layer1 shift must be 0..31')


def padded(rows):
    return rows + [[0] * N for _ in range(N - len(rows))]


def parameter_words(model):
    """Pack the network into the 15 numbers that get written into the core (the order matches nn_inference_core.v)."""
    l1, l2 = model['layer1'], model['layer2']
    row = lambda r: sum((v & 0xFF) << (8 * c) for c, v in enumerate(r))
    word = lambda v: v & 0xFFFFFFFF
    return ([row(r) for r in l1['weights']] + [word(v) for v in l1['bias']] + [l1['shift']] +
            [row(r) for r in l2['weights']] + [word(v) for v in l2['bias']])


NL = chr(10)


def panel_ranges(model):
    """The smallest and largest value of each measurement in tenths of a cm (the same range as the page's sliders)."""
    return [(math.floor(f['min'] * 10), math.ceil(f['max'] * 10)) for f in model['features']]


def render_panel_rom(model):
    """Make the lookup table for the board panel. The panel keeps each measurement in tenths of a cm."""
    ranges = panel_ranges(model)
    default = [round(v * 10) for v in model['examples'][1]['features']]   # a typical versicolor
    for (lo, hi), d, f in zip(ranges, default, model['features']):
        if not lo <= d <= hi:
            raise SystemExit(f"default of {f['name']} is outside its range")
    blocks = []
    for k, ((lo, hi), f) in enumerate(zip(ranges, model['features'])):
        lines = []
        for t in range(lo, hi + 1):
            raw = [m['mean'] for m in model['features']]
            raw[k] = t / 10
            q = nc.quantize_features(raw, model)[k]
            lines.append(f"                9'h{t & 0x1FF:03X}: q = 8'h{q & 0xFF:02X};")
        blocks.append(NL.join([f"            2'd{k}: begin  // {f['name']}",
                                  "                case (tenths)", *lines,
                                  "                    default: q = 8'h00;",
                                  "                endcase", "            end"]))
    body = NL.join(blocks)
    mins = ', '.join(f"9'sh{lo & 0x1FF:03X}" for lo, _ in reversed(ranges))
    maxs = ', '.join(f"9'sh{hi & 0x1FF:03X}" for _, hi in reversed(ranges))
    defs = ', '.join(f"9'sh{d & 0x1FF:03X}" for d in reversed(default))
    return f"""// Table for the board panel: each measurement's range, its starting value and its 8-bit number. Made by generate_nn_artifacts.py.
`timescale 1ns/1ps

module panel_features_rom (
    input  wire [1:0]         feature,
    input  wire signed [8:0]  tenths,
    output reg  signed [7:0]  q,
    output wire [35:0]        range_min,
    output wire [35:0]        range_max,
    output wire [35:0]        defaults
);

    assign range_min = {{{mins}}};
    assign range_max = {{{maxs}}};
    assign defaults  = {{{defs}}};

    always @* begin
        case (feature)
{body}
        endcase
    end

endmodule
"""


def render_web(model):
    return ('// The network numbers for the web page, made from nn_model.json by generate_nn_artifacts.py.\n'
            'const NN_MODEL = ' + json.dumps(model, indent=2) + ';\n')


def find_ties(model):
    """Inputs where the two best scores are equal, one for each pair of classes."""
    rng = random.Random(99)
    found = {}
    for _ in range(3_000_000):
        x = [rng.randint(-128, 127) for _ in range(4)]
        scores = nc.reference(x, model)['scores']
        best = max(scores)
        tied = [k for k, v in enumerate(scores) if v == best]
        if len(tied) == 2:
            found.setdefault(tuple(tied), x)
        if len(found) == 3:
            break
    return list(found.values())


def build_vectors(model):
    """Inputs for the testbenches: every flower, extremes, and random int8 inputs."""
    inputs = []
    with open(IRIS_FILE, encoding='utf-8') as f:
        for row in csv.DictReader(f):
            raw = [float(v) for v in list(row.values())[:4]]
            inputs.append(nc.quantize_features(raw, model))
    new_sample_index = len(inputs)
    inputs.append(nc.quantize_features(nc.NEW_SAMPLE, model))   # the made-up demo flower
    inputs += [[-128] * 4, [127] * 4, [0] * 4, [127, -128, 127, -128], [-128, 127, -128, 127]]
    inputs += find_ties(model)
    rng = random.Random(RANDOM_SEED)
    inputs += [[rng.randint(-128, 127) for _ in range(4)] for _ in range(RANDOM_VECTORS)]
    return [(x, nc.reference(x, model)) for x in inputs], new_sample_index


def pack(values, bits):
    mask = (1 << bits) - 1
    return ''.join(f'{v & mask:0{bits // 4}X}' for v in reversed(values))


def table(name, width, entries):
    lines = [f'    function automatic logic [{width - 1}:0] {name}(input int index);',
             '        case (index)']
    for i, literal in enumerate(entries):
        lines.append(f"            {i}: {name} = {width}'h{literal};")
    lines += [f"            default: {name} = {width}'hx;", '        endcase', '    endfunction']
    return '\n'.join(lines)


def render_vectors(model):
    vectors, new_sample_index = build_vectors(model)
    return f"""// Test inputs and the exact answers the hardware must give, from the Python model. Made by generate_nn_artifacts.py.
`timescale 1ns/1ps

package nn_vectors_pkg;

    localparam int VECTOR_COUNT = {len(vectors)};
    // the made-up demo flower
    localparam int NEW_SAMPLE_INDEX = {new_sample_index};

    // the model's 15 weight words, as the core takes them (and as LOADW sends them)
    localparam int PARAMETER_COUNT = 15;
{table('model_word', 32, [f'{w:08X}' for w in parameter_words(model)])}

{table('vector_input', 32, [pack(x, 8) for x, _ in vectors])}

{table('expected_hidden', 128, [pack(r['hidden'], 32) for _, r in vectors])}

{table('expected_scores', 96, [pack(r['scores'], 32) for _, r in vectors])}

{table('expected_class', 8, [f"{r['decision']:02X}" for _, r in vectors])}

endpackage
"""


# ---------------------------------------------------------------- on-chip training
SEED_A = fp.DEFAULT_SEED
SEED_B = 0x1234
CHECKPOINT_EPOCHS = [1, 2, 5, fp.DEFAULT_EPOCHS]   # weights are checked after these epochs (seed A)


def flat_network(net):
    """Pack the weights into one long number, in the same order the trainer core sends them."""
    w1 = [w for row in net['w1'] for w in row]
    w2 = [w for row in net['w2'] for w in row]
    # {b2, w2, b1, w1}: 96 + 192 + 128 + 256 = 672 bits
    return pack(net['b2'], 32) + pack(w2, 16) + pack(net['b1'], 32) + pack(w1, 16)


def find_trained_ties(net):
    """Find inputs where the trained network's two best sums are equal (to test that a tie goes to the lower number)."""
    rng = random.Random(3)
    found = {}
    for _ in range(3_000_000):
        x = [rng.randint(-128, 127) for _ in range(4)]
        sums = fp.forward(net, x)['acc2']
        best = max(sums)
        tied = tuple(k for k, v in enumerate(sums) if v == best)
        if len(tied) > 1:
            found.setdefault(tied, x)
        if len(found) >= 3:
            break
    return list(found.values())


def render_train_rom(split):
    train_set, test_set = split
    flowers = train_set + test_set
    lines = chr(10).join(f"            8'd{i}: begin x = 32'h{pack(x, 8)}; label = 2'd{c}; end"
                      for i, (x, c) in enumerate(flowers))
    return f"""// The 150 flowers the chip learns from: the first {len(train_set)} are for training, the last {len(flowers) - len(train_set)} are for testing. Made by generate_nn_artifacts.py.
`timescale 1ns/1ps

module train_data_rom (
    input  wire [7:0]  addr,
    output reg  [31:0] x,
    output reg  [1:0]  label
);

    always @* begin
        case (addr)
{lines}
            default: begin x = 32'd0; label = 2'd0; end
        endcase
    end

endmodule
"""


def render_trainer_vectors(split, model):
    train_set, test_set = split
    ckpt_weights, finals = [], []

    def run(seed, collect):
        def on_epoch(epoch, net):
            if collect and epoch in CHECKPOINT_EPOCHS:
                ckpt_weights.append(flat_network(net))
        return fp.train(seed, fp.DEFAULT_EPOCHS, split, on_epoch)

    net_a = run(SEED_A, True)
    net_b = run(SEED_B, False)
    for net in (net_a, net_b):
        finals.append((flat_network(net), fp.accuracy(net, train_set)[0], fp.accuracy(net, test_set)[0]))

    # flowers to classify with network A: five test flowers and the made-up demo flower
    to_classify = [x for x, _ in test_set[::6][:5]] + find_trained_ties(net_a)
    to_classify.append(nc.quantize_features(nc.NEW_SAMPLE, model))   # the demo flower stays last
    results = [fp.forward(net_a, x) for x in to_classify]

    return f"""// The weights the on-chip trainer must end up with (seeds {SEED_A:04X} and {SEED_B:04X}, {fp.DEFAULT_EPOCHS} rounds), from the Python model. Made by generate_nn_artifacts.py.
`timescale 1ns/1ps

package trainer_vectors_pkg;

    localparam logic [15:0] SEED_A = 16'h{SEED_A:04X};
    localparam logic [15:0] SEED_B = 16'h{SEED_B:04X};
    localparam int EPOCHS = {fp.DEFAULT_EPOCHS};

    // seed A: the network after these epochs
    localparam int CHECKPOINT_COUNT = {len(CHECKPOINT_EPOCHS)};
{table('checkpoint_epoch', 16, [f'{e:04X}' for e in CHECKPOINT_EPOCHS])}
{table('checkpoint_network', 672, ckpt_weights)}

    // final network and hits (0 = seed A, 1 = seed B)
{table('final_network', 672, [f[0] for f in finals])}
{table('final_train_hits', 8, [f'{f[1]:02X}' for f in finals])}
{table('final_test_hits', 8, [f'{f[2]:02X}' for f in finals])}

    // classify these flowers with seed A's final network
    localparam int CLASSIFY_COUNT = {len(to_classify)};
    localparam int NEW_SAMPLE_CLASSIFY_INDEX = {len(to_classify) - 1};
{table('classify_input', 32, [pack(x, 8) for x in to_classify])}
{table('classify_scores', 96, [pack(r['acc2'], 32) for r in results])}
{table('classify_class', 8, [f"{r['decision']:02X}" for r in results])}

endpackage
"""


def main():
    model = nc.load_model(MODEL_FILE)
    check_model(model)
    split = fp.load_split(model)
    outputs = {WEB_FILE: render_web(model),
               PANEL_ROM_FILE: render_panel_rom(model),
               VECTORS_FILE: render_vectors(model),
               TRAIN_ROM_FILE: render_train_rom(split),
               TRAIN_VECTORS_FILE: render_trainer_vectors(split, model)}
    if '--check' in sys.argv:
        stale = [p.relative_to(ROOT) for p, text in outputs.items()
                 if not p.exists() or p.read_text(encoding='utf-8').replace('\r\n', '\n') != text]
        if stale:
            raise SystemExit('FAIL: out of date: ' + ', '.join(map(str, stale)) +
                             '\nRun: python pc_tools/scripts/generate/generate_nn_artifacts.py')
        print('PASS: generated files match pc_tools/software/inference/nn_model.json')
        return
    for path, text in outputs.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding='utf-8', newline='\n')
        print(f'Wrote {path.relative_to(ROOT)}')


if __name__ == '__main__':
    main()
