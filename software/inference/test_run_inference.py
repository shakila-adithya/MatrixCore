"""Tests for run_inference. Run: python software/inference/test_run_inference.py"""
import csv
import struct
import unittest
from pathlib import Path

import run_inference as nc

IRIS_CSV = Path(__file__).resolve().parents[2] / 'training' / 'pc_trainer' / 'iris.csv'


def fake_response(hidden, scores, decision):
    payload = struct.pack('<4i3iB', *hidden, *scores, decision)
    return nc.RESPONSE_HEADER + payload + bytes([nc.checksum(payload)])


def load_flowers():
    with open(IRIS_CSV, encoding='utf-8') as f:
        rows = list(csv.DictReader(f))
    return [([float(v) for v in list(r.values())[:4]], r['species']) for r in rows]


class TrainedModel(unittest.TestCase):
    def setUp(self):
        self.model = nc.load_model()

    def test_model_shape(self):
        m = self.model
        self.assertEqual(len(m['features']), 4)
        self.assertEqual(m['classes'], ['setosa', 'versicolor', 'virginica'])
        self.assertEqual(len(m['layer1']['weights']), 4)
        self.assertEqual(len(m['layer2']['weights']), 3)
        for layer in ('layer1', 'layer2'):
            for row in m[layer]['weights']:
                self.assertEqual(len(row), 4)
                self.assertTrue(all(-128 <= w <= 127 for w in row))

    def test_typical_flowers_are_classified_correctly(self):
        for example in self.model['examples']:
            species, _ = nc.classify(example['features'], self.model)
            self.assertEqual(species, example['class'])

    def test_int8_accuracy_over_all_flowers(self):
        flowers = load_flowers()
        hits = sum(nc.classify(raw, self.model)[0] == name for raw, name in flowers)
        self.assertGreaterEqual(hits / len(flowers), 0.95, f'{hits}/{len(flowers)} correct')

    def test_recorded_test_accuracy_is_good(self):
        acc = self.model['accuracy']
        self.assertGreaterEqual(acc['int8_test'], 0.93)
        self.assertGreaterEqual(acc['cross_validation_int8'], 0.93)

    def test_hidden_values_stay_in_range(self):
        for raw, _ in load_flowers():
            r = nc.reference(nc.quantize_features(raw, self.model), self.model)
            self.assertTrue(all(0 <= v <= 127 for v in r['activated']))


class IntegerModel(unittest.TestCase):
    def test_relu_clamp(self):
        self.assertEqual(nc.relu_clamp(-5), 0)
        self.assertEqual(nc.relu_clamp(127), 127)
        self.assertEqual(nc.relu_clamp(500), 127)

    def test_bias_and_arithmetic_shift(self):
        model = {
            'layer1': {'weights': [[1, 0, 0, 0], [1, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0]],
                       'bias': [0, -1], 'shift': 1},
            'layer2': {'weights': [[0, 0, 0, 0]] * 3, 'bias': [0, 0, 0]},
        }
        # (-5 + 0) >> 1 = -3 and (-5 - 1) >> 1 = -3: rounds towards minus infinity
        r = nc.reference([-5, 0, 0, 0], model)
        self.assertEqual(r['hidden'][:2], [-3, -3])
        self.assertEqual(r['activated'][:2], [0, 0])

    def test_tie_goes_to_lowest_index(self):
        model = {
            'layer1': {'weights': [[0] * 4] * 4, 'bias': [0] * 4, 'shift': 0},
            'layer2': {'weights': [[0] * 4] * 3, 'bias': [5, 5, 5]},
        }
        self.assertEqual(nc.reference([0, 0, 0, 0], model)['decision'], 0)
        model['layer2']['bias'] = [1, 7, 7]
        self.assertEqual(nc.reference([0, 0, 0, 0], model)['decision'], 1)

    def test_feature_quantisation_rounds_half_up_and_clamps(self):
        model = {'features': [{'mean': 0.0, 'std': 1.0}] * 4, 'input_scale': 32}
        self.assertEqual(nc.quantize_features([0.015625, -0.015625, 100.0, -100.0], model),
                         [1, 0, 127, -128])

    def test_rejects_bad_inputs(self):
        for bad in ([1, 2, 3], [1, 2, 3, 128], [1, 2, 3, 1.5], 'abcd'):
            with self.assertRaises(ValueError):
                nc.validate(bad)


class NewSample(unittest.TestCase):
    def test_new_sample_is_not_in_the_data_set(self):
        self.assertFalse(nc.is_in_dataset(nc.NEW_SAMPLE))
        self.assertTrue(nc.is_in_dataset([5.1, 3.5, 1.4, 0.2]))

    def test_new_sample_gets_a_species(self):
        species, result = nc.classify(nc.NEW_SAMPLE)
        self.assertIn(species, nc.load_model()['classes'])
        self.assertEqual(len(result['scores']), 3)


class Packets(unittest.TestCase):
    def test_request_layout(self):
        pkt = nc.request([3, 2, -1, 1])
        self.assertEqual(pkt, bytes([0xA5, 0x6B, 3, 2, 0xFF, 1, 3 ^ 2 ^ 0xFF ^ 1]))

    def test_decode_round_trip(self):
        r = nc.reference([10, -20, 30, -40])
        got = nc.decode(fake_response(r['hidden'], r['scores'], r['decision']))
        self.assertEqual(got, {k: r[k] for k in ('hidden', 'scores', 'decision')})

    def test_response_is_32_bytes(self):
        self.assertEqual(len(fake_response([1, 2, 3, 4], [5, 6, 7], 2)), nc.RESPONSE_LENGTH)

    def test_decode_rejects_corruption(self):
        good = fake_response([1, 2, 3, 4], [5, 6, 7], 1)
        with self.assertRaises(ValueError):
            nc.decode(good[:-1])
        with self.assertRaises(ValueError):
            nc.decode(good[:-1] + bytes([good[-1] ^ 1]))
        with self.assertRaises(ValueError):
            nc.decode(b'\x00\x00' + good[2:])


if __name__ == '__main__':
    unittest.main(verbosity=1)
