"""A Python copy of the trainer inside the FPGA. It uses only whole numbers and does the same steps
in the same order, so the chip's results can be checked against it exactly."""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'software' / 'inference'))
sys.path.insert(0, str(ROOT / 'training' / 'pc_trainer'))
import run_inference as nc
import train as pc

DEFAULT_SEED = 0xACE1        # starting number for the random generator (never 0)
DEFAULT_EPOCHS = 100         # rounds of training
LR_SHIFT = 7                 # how big each learning step is (smaller steps = slower, safer learning)
TARGET = 32                  # the score the right species should get
SHUFFLE_SEED = 11            # keeps the order of the training flowers the same every time
W_MIN, W_MAX = -32768, 32767 # the range a weight must stay inside (16 bits)

IN, HID, OUT = 4, 4, 3       # sizes: inputs, middle neurons, species


# ------------------------------------------------------------------ random numbers
def lfsr_step(state):
    """One step of the random number maker (same as lfsr16.v). The number must not be 0."""
    bit = ((state >> 15) ^ (state >> 13) ^ (state >> 12) ^ (state >> 10)) & 1
    return ((state << 1) | bit) & 0xFFFF


def lfsr_draw(state):
    """Take 16 steps so the new number looks completely different from the old one."""
    for _ in range(16):
        state = lfsr_step(state)
    return state


# ------------------------------------------------------------------ arithmetic helpers
def round_shift(value, shift):
    """Shift right (divide by 2^shift), rounding to the nearest number."""
    return fits(fits(value) + (1 << (shift - 1))) >> shift


def fits(value):
    """The chip works in 32 bits. This stops with an error if a number would be too big for that."""
    assert -2**31 <= value < 2**31, f'value {value} does not fit 32 bits'
    return value


def saturate(value, lo=W_MIN, hi=W_MAX):
    """Keep a number inside the allowed range (too big becomes the maximum, too small the minimum)."""
    return max(lo, min(hi, value))


# ------------------------------------------------------------------ the network
def initial_weights(seed):
    """Random starting weights: each is a fresh random byte minus 128, so it lies between -128 and 127."""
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
    """Run one flower through the network and return all the numbers along the way (and the winner)."""
    # layer 1: multiply and add, then ReLU and scale down
    acc1 = [fits(sum(w * v for w, v in zip(row, x)) + b) for row, b in zip(net['w1'], net['b1'])]
    h = [max(0, a >> 8) for a in acc1]
    # layer 2: gives one score per species
    acc2 = [fits(sum(fits(w * v) for w, v in zip(row, h)) + b) for row, b in zip(net['w2'], net['b2'])]
    y = [a >> 8 for a in acc2]
    return {'acc1': acc1, 'h': h, 'acc2': acc2, 'y': y,
            'decision': acc2.index(max(acc2))}  # ties go to the lowest index


def train_step(net, x, label):
    """Learn from one flower: run it forward, measure the error, send it back, adjust the weights."""
    f = forward(net, x)
    h, y = f['h'], f['y']
    # error = score minus what it should have been (TARGET for the right species, 0 for the others)
    e = [y[k] - (TARGET if k == label else 0) for k in range(OUT)]
    # error of each hidden neuron, with the OLD layer 2 weights; zero where ReLU was off
    dh = [(fits(sum(fits(net['w2'][k][j] * e[k]) for k in range(OUT))) >> 8) if h[j] > 0 else 0
          for j in range(HID)]
    s = LR_SHIFT + 2
    # adjust layer 2 weights and biases
    for k in range(OUT):
        for j in range(HID):
            net['w2'][k][j] = saturate(net['w2'][k][j] - round_shift(fits(e[k] * h[j]), s))
        net['b2'][k] = fits(net['b2'][k] - round_shift(e[k] << 8, LR_SHIFT))
    # adjust layer 1 weights and biases
    for j in range(HID):
        for i in range(IN):
            net['w1'][j][i] = saturate(net['w1'][j][i] - round_shift(fits(dh[j] * x[i]), s))
        net['b1'][j] = fits(net['b1'][j] - round_shift(dh[j] << 8, LR_SHIFT))
    return f


def accuracy(net, flowers):
    """How many flowers the network gets right, and out of how many."""
    hits = sum(forward(net, x)['decision'] == label for x, label in flowers)
    return hits, len(flowers)


# ------------------------------------------------------------------ data
def load_split(model=None):
    """Split the 150 flowers into training flowers and test flowers (the same split the PC trainer uses)."""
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
    """Train from random weights and return the final network. on_epoch (optional) is called after every round."""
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
