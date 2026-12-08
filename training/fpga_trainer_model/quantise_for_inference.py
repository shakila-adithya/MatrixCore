"""Convert the weights the FPGA learned (16-bit) into Mode 1's 8-bit model.

Mode 1 runs   hidden = ReLU((W1 x + b1) >> shift),   scores = W2 hidden + b2   with int8 weights.
The trainer learns int16 weights with 8 fraction bits, so the weights must be scaled down. The
scaling is the same idea as training/pc_trainer/train.py:

    W1q = round(W1 * s1)        s1 = 127 / max|W1|           b1q = round(b1 * s1)
    shift = the smallest shift that keeps every hidden value within 0..127 on the training flowers
    W2q = round(W2 * s2)        s2 = 127 / max|W2|           b2q = round(b2 * s2 * c)
    with c = 256 * s1 / 2**shift  (how much the hidden values were scaled)

A positive scale does not change which score is the biggest, so the species stays the same
except where rounding to 8 bits tips a close call. quantise() measures that.

Pure Python standard library. Used by software/training/training_server.py.
"""
import copy
import math
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import fixed_point_trainer as fp  # noqa: E402

nc = fp.nc


def _round(v):
    return math.floor(v + 0.5)


def _clamp8(v):
    return max(-127, min(127, v))


def quantise(net, split=None, model=None):
    """Return (model, report). model has the same layout as software/inference/nn_model.json,
    so Mode 1's code (run_inference.reference, the web page) can run it directly."""
    base = model or nc.load_model()
    train_set, test_set = split or fp.load_split(base)

    w1, w2 = net['w1'], net['w2']
    s1 = 127 / max(1, max(abs(w) for row in w1 for w in row))
    w1q = [[_clamp8(_round(w * s1)) for w in row] for row in w1]
    b1q = [_round(b * s1) for b in net['b1']]

    # smallest shift that keeps every hidden value (after bias) within 0..127 on the training data
    peak = 0
    for x, _ in train_set:
        for row, b in zip(w1q, b1q):
            peak = max(peak, sum(w * v for w, v in zip(row, x)) + b)
    shift = 0
    while (peak >> shift) > 127:
        shift += 1

    c = 256 * s1 / 2 ** shift
    s2 = 127 / max(1, max(abs(w) for row in w2 for w in row))
    w2q = [[_clamp8(_round(w * s2)) for w in row] for row in w2]
    b2q = [_round(b * s2 * c) for b in net['b2']]

    out = copy.deepcopy(base)
    out['task'] = 'Iris flower classification (weights learned on the FPGA, converted to 8 bit)'
    out['layer1'] = {'weights': w1q, 'bias': b1q, 'shift': shift}
    out['layer2'] = {'weights': w2q, 'bias': b2q}

    def hits(flowers, predict):
        return sum(predict(x) == label for x, label in flowers)

    q_predict = lambda x: nc.reference(x, out)['decision']
    c_predict = lambda x: fp.forward(net, x)['decision']
    all_flowers = train_set + test_set
    report = {
        'train_total': len(train_set), 'test_total': len(test_set),
        'chip_train': hits(train_set, c_predict), 'chip_test': hits(test_set, c_predict),
        'int8_train': hits(train_set, q_predict), 'int8_test': hits(test_set, q_predict),
        'agree': sum(q_predict(x) == c_predict(x) for x, _ in all_flowers),
        'agree_total': len(all_flowers), 'shift': shift,
    }
    r = report
    out['accuracy'] = {'test_size': r['test_total'], 'int8_test': r['int8_test'] / r['test_total'],
                       'cross_validation_int8': None}
    out['stats'] = [
        [f"{r['chip_test']}/{r['test_total']}", 'test flowers right on the chip (16-bit)'],
        [f"{r['int8_test']}/{r['test_total']}", 'right after converting to 8-bit'],
        [f"{r['agree']}/{r['agree_total']}", 'flowers where both agree'],
    ]
    return out, report


def main():
    split = fp.load_split()
    for seed in (fp.DEFAULT_SEED, 0x1234, 0xBEEF):
        net = fp.train(seed, fp.DEFAULT_EPOCHS, split)
        _, r = quantise(net, split)
        print(f"seed {seed:#06x}: chip test {r['chip_test']}/{r['test_total']}, 8-bit copy test "
              f"{r['int8_test']}/{r['test_total']} (train {r['int8_train']}/{r['train_total']}), "
              f"agree {r['agree']}/{r['agree_total']}, shift {r['shift']}")


if __name__ == '__main__':
    main()
