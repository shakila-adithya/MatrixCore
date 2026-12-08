"""Tests for the integer model of the on-chip trainer.
Run: python training/fpga_trainer_model/test_fixed_point_trainer.py"""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import fixed_point_trainer as fp  # noqa: E402


class Lfsr(unittest.TestCase):
    def test_runs_through_every_nonzero_value(self):
        state, seen = 1, set()
        for _ in range(65535):
            seen.add(state)
            state = fp.lfsr_step(state)
        self.assertEqual(len(seen), 65535)   # maximal length
        self.assertEqual(state, 1)           # and then it repeats

    def test_draw_is_sixteen_steps(self):
        s = 0xACE1
        expected = s
        for _ in range(16):
            expected = fp.lfsr_step(expected)
        self.assertEqual(fp.lfsr_draw(s), expected)


class Arithmetic(unittest.TestCase):
    def test_rounding_shift(self):
        self.assertEqual(fp.round_shift(5, 1), 3)      # 2.5 rounds up
        self.assertEqual(fp.round_shift(-5, 1), -2)    # -2.5 rounds up too
        self.assertEqual(fp.round_shift(-4, 1), -2)
        self.assertEqual(fp.round_shift(1, 9), 0)
        self.assertEqual(fp.round_shift(256, 9), 1)    # exactly 0.5 rounds up

    def test_values_that_do_not_fit_are_refused(self):
        with self.assertRaises(AssertionError):
            fp.fits(2**31)

    def test_saturation(self):
        self.assertEqual(fp.saturate(40000), 32767)
        self.assertEqual(fp.saturate(-40000), -32768)
        self.assertEqual(fp.saturate(5), 5)


class FromScratch(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.split = fp.load_split()

    def test_random_start_is_repeatable_and_small(self):
        a, b = fp.initial_weights(0xACE1), fp.initial_weights(0xACE1)
        self.assertEqual(a, b)
        self.assertNotEqual(a, fp.initial_weights(0x1234))
        flat = [w for row in a['w1'] + a['w2'] for w in row]
        self.assertTrue(all(-128 <= w <= 127 for w in flat))
        self.assertEqual(a['b1'], [0] * 4)

    def test_split_matches_the_pc_trainer(self):
        train, test = self.split
        self.assertEqual((len(train), len(test)), (120, 30))
        self.assertEqual(sorted(c for _, c in test), [0] * 10 + [1] * 10 + [2] * 10)
        # exactly the PC trainer's fold 0, as quantised inputs
        x, y, classes = fp.pc.load_data()
        folds = fp.pc.stratified_folds(y, classes, 5, fp.pc.SEED)
        model = fp.nc.load_model()
        expected = [(fp.nc.quantize_features(x[i], model), y[i]) for i in sorted(folds[0])]
        self.assertEqual(test, expected)
        train_inputs = {tuple(v) for v, _ in train}
        self.assertEqual(len(train), 120)
        self.assertTrue(train_inputs)

    def test_training_is_deterministic(self):
        a = fp.train(0xACE1, 3, self.split)
        b = fp.train(0xACE1, 3, self.split)
        self.assertEqual(a, b)
        self.assertNotEqual(a, fp.train(0x1234, 3, self.split))

    def test_one_step_reduces_the_error_on_that_flower(self):
        net = fp.initial_weights(0xACE1)
        x, label = self.split[0][0]
        target = [fp.TARGET if k == label else 0 for k in range(3)]
        err = lambda: sum((y - t) ** 2 for y, t in zip(fp.forward(net, x)['y'], target))
        before = err()
        for _ in range(5):
            fp.train_step(net, x, label)
        self.assertLess(err(), before)

    def test_learns_the_task_from_scratch(self):
        train, test = self.split
        for seed in (0xACE1, 0x1234, 0xBEEF):
            net = fp.train(seed, fp.DEFAULT_EPOCHS, self.split)
            hits, total = fp.accuracy(net, test)
            self.assertGreaterEqual(hits / total, 0.90, f'seed {seed:#x}: {hits}/{total}')
            hits, total = fp.accuracy(net, train)
            self.assertGreaterEqual(hits / total, 0.93, f'seed {seed:#x}: {hits}/{total}')


if __name__ == '__main__':
    unittest.main(verbosity=1)
