"""Tests for neuralcore_host. Run: python software/test_neuralcore_host.py"""
import struct
import unittest

import neuralcore_host as nc


def fake_response(hidden, scores, decision):
    payload = struct.pack('<4i2iB', *hidden, *scores, decision)
    return nc.RESPONSE_HEADER + payload + bytes([nc.checksum(payload)])


class ReferenceModel(unittest.TestCase):
    def test_rainy_day_takes_umbrella(self):
        r = nc.reference([3, 2, -1, 1])
        self.assertEqual(r['hidden'], [12, 8, 8, -11])
        self.assertEqual(r['activated'], [12, 8, 8, 0])
        self.assertEqual(r['scores'], [68, -28])
        self.assertEqual(r['decision'], 0)

    def test_sunny_day_leaves_umbrella(self):
        r = nc.reference([-3, -2, 2, 0])
        self.assertEqual(r['hidden'], [-12, -11, -6, 12])
        self.assertEqual(r['activated'], [0, 0, 0, 12])
        self.assertEqual(r['scores'], [-12, 24])
        self.assertEqual(r['decision'], 1)

    def test_mixed_day_has_two_positive_scores(self):
        # average cloud, slightly dry, warm and windy: both choices get support
        r = nc.reference([0, -1, 1, 1])
        self.assertEqual(r['hidden'], [-2, -5, 3, 2])
        self.assertEqual(r['activated'], [0, 0, 3, 2])
        self.assertEqual(r['scores'], [4, 1])
        self.assertEqual(r['decision'], 0)

    def test_weights_are_varied_not_mostly_zero(self):
        w = nc.load_weights()
        for name in ('layer1', 'layer2'):
            zeros = sum(v == 0 for row in w[name] for v in row)
            self.assertLessEqual(zeros, 2, f'{name} has {zeros} zero weights')

    def test_clamp_limits_hidden_values_to_int8(self):
        self.assertEqual(nc.relu_clamp(-5), 0)
        self.assertEqual(nc.relu_clamp(127), 127)
        self.assertEqual(nc.relu_clamp(500), 127)

    def test_rejects_bad_inputs(self):
        for bad in ([1, 2, 3], [1, 2, 3, 128], [1, 2, 3, 1.5], 'abcd'):
            with self.assertRaises(ValueError):
                nc.reference(bad)


class Packets(unittest.TestCase):
    def test_request_layout(self):
        pkt = nc.request([3, 2, -1, 1])
        self.assertEqual(pkt, bytes([0xA5, 0x6B, 3, 2, 0xFF, 1, 3 ^ 2 ^ 0xFF ^ 1]))

    def test_decode_round_trip(self):
        r = nc.reference([3, 2, -1, 1])
        got = nc.decode(fake_response(r['hidden'], r['scores'], r['decision']))
        self.assertEqual(got, {k: r[k] for k in ('hidden', 'scores', 'decision')})

    def test_decode_rejects_corruption(self):
        good = fake_response([1, 2, 3, 4], [5, 6], 1)
        with self.assertRaises(ValueError):
            nc.decode(good[:-1])
        with self.assertRaises(ValueError):
            nc.decode(good[:-1] + bytes([good[-1] ^ 1]))
        with self.assertRaises(ValueError):
            nc.decode(b'\x00\x00' + good[2:])


if __name__ == '__main__':
    unittest.main(verbosity=1)
