"""Trains the flower network on the PC (plain Python), shrinks it to 8-bit numbers and saves it to software/inference/nn_model.json.
Run scripts/generate/generate_nn_artifacts.py afterwards."""
import csv
import json
import math
import random
import statistics
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(ROOT / 'software' / 'inference'))
import run_inference as nc  # noqa: E402  the Python copy of the chip's maths

DATA_FILE = ROOT / 'training' / 'pc_trainer' / 'iris.csv'
MODEL_FILE = ROOT / 'software' / 'inference' / 'nn_model.json'

SEED = 7
TEST_PER_CLASS = 10          # 30 of the 150 flowers are kept aside for testing
RESTARTS = 4                 # train a few times and keep the best one
EPOCHS = 400                 # rounds of training
BATCH = 16                   # flowers looked at before each adjustment
LEARNING_RATE = 0.05         # how big each adjustment is
MOMENTUM = 0.9               # keeps the adjustments moving in a steady direction
WEIGHT_DECAY = 1e-3          # slightly pulls weights toward 0 to avoid extreme values
INPUT_SCALE = 32             # a standard value of 1.0 becomes the whole number 32

FEATURES = [
    ('Sepal length', 'cm'),
    ('Sepal width', 'cm'),
    ('Petal length', 'cm'),
    ('Petal width', 'cm'),
]


# ---------------------------------------------------------------- data
def load_data():
    """Read the flowers from iris.csv: the measurements, the species number and the species names."""
    with open(DATA_FILE, encoding='utf-8') as f:
        rows = list(csv.DictReader(f))
    classes = sorted({r['species'] for r in rows})
    x = [[float(r[k]) for k in list(rows[0])[:4]] for r in rows]
    y = [classes.index(r['species']) for r in rows]
    return x, y, classes


def stratified_folds(y, classes, folds, seed):
    """Split indices into `folds` groups with the same class mix in each."""
    rng = random.Random(seed)
    groups = [[] for _ in range(folds)]
    for c in range(len(classes)):
        idx = [i for i, v in enumerate(y) if v == c]
        rng.shuffle(idx)
        for n, i in enumerate(idx):
            groups[n % folds].append(i)
    return groups


def standardise_stats(x_train):
    # the average and spread of each measurement, used to put them on the same scale
    cols = list(zip(*x_train))
    mean = [statistics.fmean(c) for c in cols]
    std = [statistics.pstdev(c) for c in cols]
    return mean, std


# ---------------------------------------------------------------- float training
def softmax(a):
    # turns the three scores into probabilities that add up to 1
    m = max(a)
    e = [math.exp(v - m) for v in a]
    s = sum(e)
    return [v / s for v in e]


def forward_float(net, z):
    # run one flower through the network (normal decimal numbers)
    w1, b1, w2, b2 = net
    a1 = [sum(w * v for w, v in zip(row, z)) + b for row, b in zip(w1, b1)]
    h = [max(0.0, v) for v in a1]
    a2 = [sum(w * v for w, v in zip(row, h)) + b for row, b in zip(w2, b2)]
    return a1, h, a2


def train_float(z_train, y_train, seed):
    # train the network: show the flowers in small batches and adjust the weights each time
    rng = random.Random(seed)
    n_in, n_hid, n_out = 4, 4, 3
    w1 = [[rng.gauss(0, math.sqrt(2 / n_in)) for _ in range(n_in)] for _ in range(n_hid)]
    b1 = [0.1] * n_hid
    w2 = [[rng.gauss(0, math.sqrt(2 / n_hid)) for _ in range(n_hid)] for _ in range(n_out)]
    b2 = [0.0] * n_out
    net = [w1, b1, w2, b2]
    vel = [[[0.0] * len(r) for r in w1], [0.0] * n_hid, [[0.0] * len(r) for r in w2], [0.0] * n_out]
    order = list(range(len(z_train)))

    for _ in range(EPOCHS):
        rng.shuffle(order)
        for start in range(0, len(order), BATCH):
            batch = order[start:start + BATCH]
            g = [[[0.0] * n_in for _ in range(n_hid)], [0.0] * n_hid,
                 [[0.0] * n_hid for _ in range(n_out)], [0.0] * n_out]
            for i in batch:
                z, t = z_train[i], y_train[i]
                a1, h, a2 = forward_float(net, z)
                p = softmax(a2)
                d2 = [p[o] - (1.0 if o == t else 0.0) for o in range(n_out)]
                for o in range(n_out):
                    g[3][o] += d2[o]
                    for j in range(n_hid):
                        g[2][o][j] += d2[o] * h[j]
                for j in range(n_hid):
                    dh = sum(net[2][o][j] * d2[o] for o in range(n_out))
                    da = dh if a1[j] > 0 else 0.0
                    g[1][j] += da
                    for k in range(n_in):
                        g[0][j][k] += da * z[k]
            scale = 1.0 / len(batch)

            def step(param, grad, v):
                v_new = MOMENTUM * v - LEARNING_RATE * (grad * scale + WEIGHT_DECAY * param)
                return param + v_new, v_new

            for j in range(n_hid):
                for k in range(n_in):
                    net[0][j][k], vel[0][j][k] = step(net[0][j][k], g[0][j][k], vel[0][j][k])
                net[1][j], vel[1][j] = step(net[1][j], g[1][j], vel[1][j])
            for o in range(n_out):
                for j in range(n_hid):
                    net[2][o][j], vel[2][o][j] = step(net[2][o][j], g[2][o][j], vel[2][o][j])
                net[3][o], vel[3][o] = step(net[3][o], g[3][o], vel[3][o])
    return net


def loss_float(net, z_set, y_set):
    # the average error of the network (lower is better)
    total = 0.0
    for z, t in zip(z_set, y_set):
        total -= math.log(max(softmax(forward_float(net, z)[2])[t], 1e-12))
    return total / len(z_set)


def best_of_restarts(z_train, y_train, base_seed):
    # train several times from different random starts and keep the one with the lowest error
    best = None
    for r in range(RESTARTS):
        net = train_float(z_train, y_train, base_seed * 100 + r)
        loss = loss_float(net, z_train, y_train)
        if best is None or loss < best[0]:
            best = (loss, net)
    return best[1]


def accuracy_float(net, z_set, y_set):
    # the share of flowers the network gets right
    hits = sum(1 for z, t in zip(z_set, y_set)
               if max(range(3), key=lambda o: forward_float(net, z)[2][o]) == t)
    return hits / len(y_set)


# ---------------------------------------------------------------- quantisation
def quantise(net, mean, std, x_train):
    """Turn the decimal network into whole numbers (8-bit) that the chip can use."""
    w1, b1, w2, b2 = net
    s1 = 127.0 / max(abs(v) for row in w1 for v in row)
    w1q = [[round(v * s1) for v in row] for row in w1]
    b1q = [round(v * s1 * INPUT_SCALE) for v in b1]

    model = {
        'features': [{'mean': mean[i], 'std': std[i]} for i in range(4)],
        'input_scale': INPUT_SCALE,
        'layer1': {'weights': w1q, 'bias': b1q, 'shift': 0},
        'layer2': {'weights': [[0] * 4] * 3, 'bias': [0] * 3},
    }
    # find the smallest shift that keeps every middle value within 0..127 on the training flowers
    peak = 1
    for raw in x_train:
        xq = nc.quantize_features(raw, model)
        for row, bias in zip(w1q, b1q):
            peak = max(peak, sum(w * v for w, v in zip(row, xq)) + bias)
    shift = max(0, math.ceil(math.log2(peak / 127.0)))
    model['layer1']['shift'] = shift

    hidden_scale = s1 * INPUT_SCALE / (2 ** shift)  # integer hidden ~= float hidden * hidden_scale
    s2 = 127.0 / max(abs(v) for row in w2 for v in row)
    model['layer2'] = {
        'weights': [[round(v * s2) for v in row] + [] for row in w2],
        'bias': [round(v * s2 * hidden_scale) for v in b2],
    }
    return model


def accuracy_int(model, x_set, y_set):
    # the share of flowers the 8-bit network gets right
    hits = 0
    for raw, t in zip(x_set, y_set):
        if nc.reference(nc.quantize_features(raw, model), model)['decision'] == t:
            hits += 1
    return hits / len(y_set)


def fit(x, y, train_idx, seed):
    """Scale the data, train, and shrink to 8 bits, using only the given training flowers."""
    x_train = [x[i] for i in train_idx]
    y_train = [y[i] for i in train_idx]
    mean, std = standardise_stats(x_train)
    z_train = [[(v - mean[k]) / std[k] for k, v in enumerate(row)] for row in x_train]
    net = best_of_restarts(z_train, y_train, seed)
    return net, mean, std, quantise(net, mean, std, x_train)


def evaluate(x, y, net, mean, std, model, idx):
    # accuracy of the decimal network and of the 8-bit network on the chosen flowers
    z = [[(v - mean[k]) / std[k] for k, v in enumerate(x[i])] for i in idx]
    return (accuracy_float(net, z, [y[i] for i in idx]),
            accuracy_int(model, [x[i] for i in idx], [y[i] for i in idx]))


# ---------------------------------------------------------------- main
def main():
    x, y, classes = load_data()
    folds = stratified_folds(y, classes, 5, SEED)

    # keep 30 flowers (10 per species) aside as the test set
    test_idx = sorted(folds[0])
    train_idx = sorted(i for f in folds[1:] for i in f)
    print(f'Training on {len(train_idx)} flowers, testing on {len(test_idx)}.')

    net, mean, std, model = fit(x, y, train_idx, SEED)
    f_test, i_test = evaluate(x, y, net, mean, std, model, test_idx)
    f_train, i_train = evaluate(x, y, net, mean, std, model, train_idx)
    print(f'Float  accuracy: train {f_train:.1%}  test {f_test:.1%}')
    print(f'Int8   accuracy: train {i_train:.1%}  test {i_test:.1%}')

    # table of right and wrong answers on the test flowers
    conf = [[0] * 3 for _ in range(3)]
    for i in test_idx:
        got = nc.reference(nc.quantize_features(x[i], model), model)['decision']
        conf[y[i]][got] += 1
    print('Confusion matrix (rows = true, columns = predicted):')
    for c, row in zip(classes, conf):
        print(f'  {c:11s}', row)

    # repeat with 5 different test sets and average, which is a more reliable score than one test set
    cv_float, cv_int = [], []
    for k in range(5):
        te = sorted(folds[k])
        tr = sorted(i for j, f in enumerate(folds) if j != k for i in f)
        n_k, m_k, s_k, q_k = fit(x, y, tr, SEED + 1 + k)
        a, b = evaluate(x, y, n_k, m_k, s_k, q_k, te)
        cv_float.append(a)
        cv_int.append(b)
    print(f'5-fold cross-validation: float {statistics.fmean(cv_float):.1%}, '
          f'int8 {statistics.fmean(cv_int):.1%}')

    # add the extra details the web page needs (names, ranges, example flowers) and save
    ranges = list(zip(*x))
    features = []
    for i, (name, unit) in enumerate(FEATURES):
        features.append({
            'name': name, 'unit': unit,
            'min': round(min(ranges[i]) - 0.3, 1), 'max': round(max(ranges[i]) + 0.3, 1),
            'mean': mean[i], 'std': std[i],
        })
    model['features'] = features
    model['classes'] = classes
    model['task'] = 'Iris flower classification'
    model['hidden_names'] = [f'Neuron {i + 1}' for i in range(4)]
    model['accuracy'] = {
        'test_size': len(test_idx),
        'float_test': round(f_test, 4), 'int8_test': round(i_test, 4),
        'cross_validation_float': round(statistics.fmean(cv_float), 4),
        'cross_validation_int8': round(statistics.fmean(cv_int), 4),
    }
    model['examples'] = []
    for c, name in enumerate(classes):
        rows = [x[i] for i in range(len(x)) if y[i] == c]
        typical = [round(statistics.median(col), 1) for col in zip(*rows)]
        got = nc.classify(typical, model)[0]
        model['examples'].append({'class': name, 'features': typical})
        print(f'Typical {name}: {typical} -> {got}')
        if got != name:
            raise SystemExit(f'FAIL: the typical {name} is classified as {got}')

    order = ['task', 'features', 'classes', 'hidden_names', 'input_scale',
             'layer1', 'layer2', 'accuracy', 'examples']
    MODEL_FILE.write_text(json.dumps({k: model[k] for k in order}, indent=2) + '\n', encoding='utf-8')
    print(f'Wrote {MODEL_FILE.relative_to(ROOT)}  (shift1 = {model["layer1"]["shift"]})')


if __name__ == '__main__':
    main()
