"""Integer-only model of the trainer that runs inside the FPGA (Mode B).

Every operation here is one the hardware does, in the same order, with the same shifts and
rounding, so the Verilog can be checked against it bit for bit. Pure Python standard library.

    python training/fpga_trainer_model/fixed_point_trainer.py

Network: 4 inputs -> 4 hidden (ReLU) -> 3 outputs, trained by per-flower gradient descent on
the squared error against a one-hot target.

Number formats (real value = integer / scale):
    x      int8      scale 32     the four measurements, as in Mode A (quantize_features)
    W      int16     scale 256    weights, 8 fraction bits
    b      int32     scale 8192   biases, in the scale of a sum of W*x (256 * 32)
    h, y   int       scale 32     hidden values and outputs (a sum >> 8)
    target 32 for the right species, 0 for the others (1.0 and 0.0)
"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'software' / 'inference'))
sys.path.insert(0, str(ROOT / 'training' / 'pc_trainer'))
import run_inference as nc  # noqa: E402  quantize_features and the Mode A model
import train as pc          # noqa: E402  the data loader and the split of the PC trainer

# Settings. Chosen by the TRAINING accuracy over 16 random seeds (every seed reached at least
# 97% with these values); the test flowers were not used to pick them. A smaller shift (bigger
# step) was unstable, and training much longer lets the hidden values grow and gets worse.
DEFAULT_SEED = 0xACE1        # LFSR start value, must not be 0
DEFAULT_EPOCHS = 100
LR_SHIFT = 7                 # learning rate = 2**-7
TARGET = 32                  # 1.0 in the output scale
SHUFFLE_SEED = 11            # fixed order of the training flowers
W_MIN, W_MAX = -32768, 32767

IN, HID, OUT = 4, 4, 3


# ------------------------------------------------------------------ random numbers
def lfsr_step(state):
    """One step of a 16-bit LFSR (taps 16, 14, 13, 11). State must not be 0."""
    bit = ((state >> 15) ^ (state >> 13) ^ (state >> 12) ^ (state >> 10)) & 1
    return ((state << 1) | bit) & 0xFFFF


def lfsr_draw(state):
    """16 steps, so the new state shares no bits with the old one."""
    for _ in range(16):
        state = lfsr_step(state)
    return state


# ------------------------------------------------------------------ arithmetic helpers
def round_shift(value, shift):
    """Arithmetic right shift with rounding to nearest (ties up)."""
    return fits(fits(value) + (1 << (shift - 1))) >> shift


def fits(value):
    """The hardware does its sums in 32 bits. This stops the model if a value would not fit,
    because then the Verilog (which wraps around) and this model would disagree."""
    assert -2**31 <= value < 2**31, f'value {value} does not fit 32 bits'
    return value


def saturate(value, lo=W_MIN, hi=W_MAX):
    return max(lo, min(hi, value))


# ------------------------------------------------------------------ the network
def initial_weights(seed):
    """From scratch: each weight is the low byte of a fresh random number, minus 128
    (about -0.5 .. +0.5). Order: W1 row by row, then W2 row by row. Biases start at 0."""
    state = seed
    w1, w2 = [], []
    for rows, count in ((w1, HID), (w2, OUT)):
        for _ in range(count):
            row = []
            for _ in range(IN):
                state = lfsr_draw(state)
                row.append((state & 0xFF) - 128)
            rows.append(row)
    return {'w1': w1, 'b1': [0] * HID, 'w2': w2, 'b2': [0] * OUT}


def forward(net, x):
    acc1 = [fits(sum(w * v for w, v in zip(row, x)) + b) for row, b in zip(net['w1'], net['b1'])]
    h = [max(0, a >> 8) for a in acc1]
    acc2 = [fits(sum(fits(w * v) for w, v in zip(row, h)) + b) for row, b in zip(net['w2'], net['b2'])]
    y = [a >> 8 for a in acc2]
    return {'acc1': acc1, 'h': h, 'acc2': acc2, 'y': y,
            'decision': acc2.index(max(acc2))}  # ties go to the lowest index


def train_step(net, x, label):
    """One flower: forward, error, backward, update (in place)."""
    f = forward(net, x)
    h, y = f['h'], f['y']
    e = [y[k] - (TARGET if k == label else 0) for k in range(OUT)]
    # error of each hidden neuron, with the OLD layer 2 weights; zero where ReLU was off
    dh = [(fits(sum(fits(net['w2'][k][j] * e[k]) for k in range(OUT))) >> 8) if h[j] > 0 else 0
          for j in range(HID)]
    s = LR_SHIFT + 2
    for k in range(OUT):
        for j in range(HID):
            net['w2'][k][j] = saturate(net['w2'][k][j] - round_shift(fits(e[k] * h[j]), s))
        net['b2'][k] = fits(net['b2'][k] - round_shift(e[k] << 8, LR_SHIFT))
    for j in range(HID):
        for i in range(IN):
            net['w1'][j][i] = saturate(net['w1'][j][i] - round_shift(fits(dh[j] * x[i]), s))
        net['b1'][j] = fits(net['b1'][j] - round_shift(dh[j] << 8, LR_SHIFT))
    return f


def accuracy(net, flowers):
    hits = sum(forward(net, x)['decision'] == label for x, label in flowers)
    return hits, len(flowers)


# ------------------------------------------------------------------ data
def load_split(model=None):
    """(train, test): lists of (int8 inputs, class). Same split as the PC trainer (fold 0 is
    the test set). The training flowers are put in a fixed shuffled order, because gradient
    descent on flowers sorted by species would forget the first species."""
    import random
    m = model or nc.load_model()
    x, y, classes = pc.load_data()
    assert classes == m['classes']
    folds = pc.stratified_folds(y, classes, 5, pc.SEED)
    test_idx = sorted(folds[0])
    train_idx = sorted(i for f in folds[1:] for i in f)
    random.Random(SHUFFLE_SEED).shuffle(train_idx)
    make = lambda idx: [(nc.quantize_features(x[i], m), y[i]) for i in idx]
    return make(train_idx), make(sorted(test_idx))


def train(seed=DEFAULT_SEED, epochs=DEFAULT_EPOCHS, split=None, on_epoch=None):
    """Train from scratch. Returns the final network. on_epoch(epoch, net) is called after
    every epoch (epoch counts from 1)."""
    train_set, _ = split or load_split()
    net = initial_weights(seed)
    for epoch in range(1, epochs + 1):
        for x, label in train_set:
            train_step(net, x, label)
        if on_epoch:
            on_epoch(epoch, net)
    return net


def main():
    split = load_split()
    train_set, test_set = split
    print(f'Training from scratch on {len(train_set)} flowers, testing on {len(test_set)}.')
    accs = []
    for seed in (DEFAULT_SEED, 0x1234, 0xBEEF, 0x0F0F, 0x3C3C, 0x7777, 0x1D2B, 0x5A5A):
        net = train(seed, split=split)
        tr = accuracy(net, train_set)
        te = accuracy(net, test_set)
        print(f'seed {seed:#06x}: train {tr[0]}/{tr[1]} = {tr[0] / tr[1]:.1%}   '
              f'test {te[0]}/{te[1]} = {te[0] / te[1]:.1%}')
        accs.append(te[0] / te[1])
    print(f'test accuracy over {len(accs)} random starts: min {min(accs):.1%}, mean {sum(accs) / len(accs):.1%}')


if __name__ == '__main__':
    main()
