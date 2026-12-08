"""Tests for the Mode B host code (packets only, no board needed).
Run: python software/training/test_train_on_fpga.py"""
import struct
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import train_on_fpga as host  # noqa: E402
fp = host.fp


def response(cmd, payload):
    body = bytes([cmd]) + payload
    return host.RESPONSE_HEADER + body + bytes([host.checksum(body)])


class Requests(unittest.TestCase):
    def test_status_request_layout(self):
        self.assertEqual(host.request(host.CMD_STATUS),
                         bytes([0xA5, 0x7C, 0x02, 0, 0, 0, 0, 0x02]))

    def test_train_request_has_seed_then_epochs_little_endian(self):
        pkt = host.train_request(0xACE1, 100)
        self.assertEqual(pkt[:3], bytes([0xA5, 0x7C, 0x01]))
        self.assertEqual(pkt[3:7], bytes([0xE1, 0xAC, 100, 0]))
        self.assertEqual(pkt[7], 0x01 ^ 0xE1 ^ 0xAC ^ 100)

    def test_classify_request_carries_signed_bytes(self):
        pkt = host.classify_request([9, -18, 15, 8])
        self.assertEqual(pkt[3:7], bytes([9, 0xEE, 15, 8]))

    def test_classify_rejects_out_of_range(self):
        with self.assertRaises(ValueError):
            host.classify_request([0, 0, 0, 200])


class Responses(unittest.TestCase):
    def test_status_round_trip(self):
        payload = struct.pack('<BHBB', 0b10, 100, 117, 29)
        cmd, got = host.parse_response(response(host.CMD_STATUS, payload))
        self.assertEqual(host.decode_status(got),
                         {'working': False, 'trained': True, 'epoch': 100,
                          'train_hits': 117, 'test_hits': 29})

    def test_classify_round_trip(self):
        payload = struct.pack('<3iB', -1302, 2096, -844, 1)
        _, got = host.parse_response(response(host.CMD_CLASSIFY, payload))
        self.assertEqual(host.decode_classify(got), {'acc2': [-1302, 2096, -844], 'decision': 1})

    def test_dump_has_the_layout_of_the_chip(self):
        net = fp.train(0xACE1, 1)
        payload = struct.pack('<16h4i12h3i',
                              *[w for r in net['w1'] for w in r], *net['b1'],
                              *[w for r in net['w2'] for w in r], *net['b2'])
        self.assertEqual(len(payload), 84)
        self.assertEqual(host.decode_dump(payload), net)

    def test_corruption_is_rejected(self):
        good = response(host.CMD_TRAIN, b'\x00')
        for bad in (good[:-1], good[:-1] + bytes([good[-1] ^ 1]), b'\x00\x00' + good[2:],
                    response(host.CMD_STATUS, b'\x00\x00')):
            with self.assertRaises(ValueError):
                host.parse_response(bad)


class FakeSerial:
    """Stands in for the serial port: hands out a prepared answer a few bytes at a time."""
    def __init__(self, answer):
        self.answer, self.sent = bytearray(answer), b''

    def write(self, data):
        self.sent += data

    def flush(self):
        pass

    def read(self, count):
        out, self.answer = self.answer[:min(count, 4)], self.answer[min(count, 4):]
        return bytes(out)


def board_with(answer):
    board = host.Board.__new__(host.Board)
    board.conn = FakeSerial(answer)
    return board


class BoardLink(unittest.TestCase):
    def test_reads_an_answer_that_arrives_in_pieces(self):
        payload = struct.pack('<BHBB', 1, 7, 0, 0)
        board = board_with(response(host.CMD_STATUS, payload))
        cmd, got = board.call(host.request(host.CMD_STATUS))
        self.assertEqual((cmd, host.decode_status(got)['epoch']), (host.CMD_STATUS, 7))
        self.assertEqual(board.conn.sent, host.request(host.CMD_STATUS))

    def test_a_refusal_becomes_an_error_with_the_reason(self):
        board = board_with(response(host.CMD_NACK, bytes([host.CMD_CLASSIFY, 2])))
        with self.assertRaisesRegex(RuntimeError, 'not been trained'):
            board.call(host.classify_request([0, 0, 0, 0]))


if __name__ == '__main__':
    unittest.main(verbosity=1)
