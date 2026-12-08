"""Tests for the 16-bit -> 8-bit conversion of learned weights.
Run: python training/fpga_trainer_model/test_quantise_for_inference.py"""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import quantise_for_inference as q  # noqa: E402

fp, nc = q.fp, q.nc


class Conversion(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.split = fp.load_split()
        cls.net = fp.train(fp.DEFAULT_SEED, fp.DEFAULT_EPOCHS, cls.split)
        cls.model, cls.report = q.quantise(cls.net, cls.split)

    def test_layout_is_what_mode_1_expects(self):
        m = self.model
        self.assertEqual((len(m['layer1']['weights']), len(m['layer2']['weights'])), (4, 3))
        for layer in ('layer1', 'layer2'):
            for row in m[layer]['weights']:
                self.assertEqual(len(row), 4)
                self.assertTrue(all(-127 <= w <= 127 for w in row))
        self.assertEqual((len(m['layer1']['bias']), len(m['layer2']['bias'])), (4, 3))
        self.assertTrue(0 <= m['layer1']['shift'] < 32)
        for key in ('features', 'classes', 'input_scale', 'examples', 'hidden_names'):
            self.assertEqual(m[key], nc.load_model()[key])

    def test_the_biggest_weight_of_each_layer_uses_the_full_range(self):
        for layer in ('layer1', 'layer2'):
            self.assertEqual(max(abs(w) for r in self.model[layer]['weights'] for w in r), 127)

    def test_hidden_values_stay_in_range_on_the_training_flowers(self):
        for x, _ in self.split[0]:
            hidden = nc.reference(x, self.model)['hidden']
            self.assertLessEqual(max(hidden), 127)

    def test_mode_1_code_can_run_it(self):
        x, label = self.split[1][0]
        result = nc.reference(x, self.model)
        self.assertEqual(len(result['scores']), 3)

    def test_accuracy_survives_the_conversion(self):
        r = self.report
        self.assertGreaterEqual(r['int8_test'], r['chip_test'] - 1)
        self.assertGreaterEqual(r['agree'], r['agree_total'] - 3)
        self.assertGreaterEqual(r['int8_test'] / r['test_total'], 0.90)

    def test_a_rescaled_network_keeps_almost_all_its_answers(self):
        # big diagonal weights: the conversion only rescales, so nearly every flower keeps its
        # species. A few differ legitimately: a value of 1 on the chip's finer scale rounds to
        # 0 in 8 bits, and Mode 1 clamps hidden values at 127.
        big = 20000
        net = {'w1': [[big if i == j else 0 for i in range(4)] for j in range(4)], 'b1': [0] * 4,
               'w2': [[big if i == j else 0 for i in range(4)] for j in range(3)], 'b2': [0] * 3}
        model, _ = q.quantise(net, self.split)
        flowers = self.split[0] + self.split[1]
        same = sum(nc.reference(x, model)['decision'] == fp.forward(net, x)['decision'] for x, _ in flowers)
        self.assertGreaterEqual(same / len(flowers), 0.95)

    def test_stats_are_ready_for_the_page(self):
        self.assertEqual(len(self.model['stats']), 3)
        self.assertTrue(all(len(s) == 2 for s in self.model['stats']))


if __name__ == '__main__':
    unittest.main(verbosity=1)
