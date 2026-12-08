"""Mode A UART codecs and HTTP integration using an in-process fake FPGA."""
import binascii
from concurrent.futures import ThreadPoolExecutor
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
import struct
from threading import Lock, Thread, get_ident
from time import monotonic, sleep
import unittest
from urllib.error import HTTPError
from urllib.request import Request, urlopen

import nn_server
import run_inference as legacy
import snapshot_protocol as wire
from serial_session import Conflict, LinkError, SerialSession


def reset_snapshot():
    return {'flags': 0, 'error': 0, 'state_revision': 0, 'config_revision': 0, 'result_id': 0,
            'inputs': [0] * 4, 'engine': 2, 'result_inputs': [0] * 4, 'result_engine': 0,
            'hidden': [0] * 4, 'scores': [0] * 3, 'decision': 0, 'cycles': (0, 0, 0)}


def frame(sequence, opcode, state=None, *, status=0, version=1, length=60):
    if status:
        payload = bytes([status]) + bytes(59)
    else:
        s = reset_snapshot() if state is None else state
        payload = struct.pack('<BBBIII4bB4bB4i3iB3H', status, s['flags'], s['error'],
                              s['state_revision'], s['config_revision'], s['result_id'],
                              *s['inputs'], s['engine'], *s['result_inputs'], s['result_engine'],
                              *s['hidden'], *s['scores'], s['decision'], *s['cycles'])
    body = struct.pack('<BBHB', version, opcode, sequence, length) + payload
    return b'\x6d\xa5' + body + struct.pack('<H', binascii.crc_hqx(body, 65535))


class FakeFPGA:
    def __init__(self, online=True):
        self.online = online
        self.lock = Lock()
        self.state = reset_snapshot()
        self.owner_ids = set()
        self.writes = []
        self.corrupt_poll = False
        self.drop_update = False
        self.drop_run = False
        self.reject_update = 0

    def change(self, **state):
        with self.lock:
            self.state.update(state)

    def open(self, **settings):
        self.touch()
        return FakePort(self, settings['timeout'])

    def touch(self):
        self.owner_ids.add(get_ident())
        if not self.online:
            raise OSError('USB-UART disconnected')

    def answer(self, request):
        with self.lock:
            self.writes.append((monotonic(), request[:2], request[3] if request[1] == 0x6d else None))
            if request[1] == 0x6d:
                version, opcode, sequence, length = struct.unpack_from('<BBHB', request, 2)
                assert version == 1 and length == len(request) - 9
                assert binascii.crc_hqx(request[2:-2], 65535) == int.from_bytes(request[-2:], 'little')
                if opcode == 1:
                    good = frame(sequence, 1, self.state)
                    if self.corrupt_poll:
                        self.corrupt_poll = False
                        return b'noise' + good[:-1] + bytes([good[-1] ^ 1]) + frame(
                            (sequence - 1) & 0xffff, 1) + good
                    return good
                if self.reject_update:
                    code = self.reject_update
                    self.reject_update = 0
                    return frame(sequence, 2, status=code)
                revision, engine, *inputs = struct.unpack('<IB4b', request[7:-2])
                if revision != self.state['config_revision']:
                    return frame(sequence, 2, status=6)
                if self.state['flags'] & 7:
                    return frame(sequence, 2, status=4)
                self.commit(inputs, engine)
                if self.drop_update:
                    self.drop_update = False
                    return b''
                return frame(sequence, 2, self.state)
            extended = request[1] == 0x6c
            engine = request[2] if extended else 2
            inputs = list(struct.unpack('<4b', request[-5:-1]))
            assert request[-1] == legacy.checksum(request[2:-1])
            self.commit(inputs, engine)
            result = legacy.reference(inputs)
            cycles = legacy.ENGINE_CYCLES[engine]
            self.state.update(result_inputs=inputs, result_engine=engine, hidden=result['hidden'],
                              scores=result['scores'], decision=result['decision'], cycles=cycles)
            self.state['flags'] |= 24
            self.state['result_id'] += 1
            self.state['state_revision'] += 2
            if self.drop_run:
                self.drop_run = False
                self.online = False
                return b''
            payload = struct.pack('<4i3iB', *result['hidden'], *result['scores'], result['decision'])
            if extended:
                payload += struct.pack('<B3H', engine, *cycles)
            return bytes([request[1], 0xa5]) + payload + bytes([legacy.checksum(payload)])

    def commit(self, inputs, engine):
        if inputs != self.state['inputs'] or engine != self.state['engine']:
            self.state.update(inputs=inputs, engine=engine)
            self.state['flags'] &= ~16
            self.state['config_revision'] += 1
            self.state['state_revision'] += 1


class FakePort:
    def __init__(self, fpga, timeout):
        self.fpga, self.timeout = fpga, timeout
        self.pending = bytearray()

    @property
    def in_waiting(self):
        self.fpga.touch()
        return len(self.pending)

    def reset_input_buffer(self):
        self.fpga.touch()
        self.pending.clear()

    def write(self, request):
        self.fpga.touch()
        assert not self.pending, 'A request was sent before the previous reply was read'
        self.pending.extend(self.fpga.answer(request))
        return len(request)

    def read(self, size):
        self.fpga.touch()
        if not self.pending:
            sleep(self.timeout)
            return b''
        size = min(5, size)
        result = bytes(self.pending[:size])
        del self.pending[:size]
        return result

    def close(self):
        self.fpga.owner_ids.add(get_ident())


def eventually(predicate, limit=3):
    deadline = monotonic() + limit
    while monotonic() < deadline:
        value = predicate()
        if value:
            return value
        sleep(.005)
    raise AssertionError('Expected state was not reached')


class ProtocolTests(unittest.TestCase):
    def test_golden_frames(self):
        self.assertEqual(wire.request(0x1234).hex(' '), 'a5 6d 01 01 34 12 00 9d b1')
        self.assertEqual(wire.request(0x1234, 2, revision=0, engine=2,
                                     inputs=[-128, 127, -1, 1]).hex(' '),
                         'a5 6d 01 02 34 12 09 00 00 00 00 02 80 7f ff 01 35 a2')
        reset = bytes.fromhex('6d a5 01 01 34 12 3c') + bytes(19) + b'\x02' + bytes(40) + b'\x1a\x64'
        self.assertEqual(wire.decode(reset, sequence=0x1234, opcode=1)[2]['engine'], 2)

    def test_full_payload_signed_and_unsigned(self):
        expected = dict(reset_snapshot(), flags=63, error=11, state_revision=0xffffffff,
                        config_revision=0x87654321, result_id=42, inputs=[-128, 127, -1, 1],
                        engine=3, result_inputs=[127, -128, 0, -1], result_engine=1,
                        hidden=[-2**31, 2**31-1, 0, -1], scores=[2**31-1, -2**31, -1],
                        decision=2, cycles=(65535, 32768, 5))
        _, _, state = wire.decode(frame(13, 1, expected))
        self.assertTrue(all(state[k] for k in ('board_active', 'handoff_pending', 'busy',
                                              'result_present', 'result_current', 'board_requested')))
        for key in expected.keys() - {'flags', 'error', 'cycles'}:
            self.assertEqual(state[key], expected[key], key)
        self.assertEqual(state['last_error'], 11)
        self.assertEqual([state[k] for k in ('cycles', 'cycles_l1', 'cycles_l2')], [65535, 32768, 5])

    def test_reject_invalid_envelopes(self):
        good = frame(7, 1)
        cases = [good[1:], b'\0' + good[1:], good[:-1] + bytes([good[-1] ^ 1]),
                 frame(7, 1, version=2), frame(7, 3), frame(7, 1, length=59),
                 frame(8, 1), frame(7, 2)]
        for bad in cases:
            with self.subTest(bad=bad.hex()[:16]), self.assertRaises(wire.ProtocolError):
                wire.decode(bad, sequence=7, opcode=1)
        self.assertEqual(wire.decode(frame(7, 2, status=7), sequence=7, opcode=2)[2], {'status': 7})


class SessionTests(unittest.TestCase):
    def connect(self, fpga, dual=True):
        session = SerialSession('mock', dual=dual, poll_interval=.03, response_timeout=.08,
                                reconnect_interval=.04, serial_factory=fpga.open)
        self.addCleanup(session.close)
        return session

    def state(self, session):
        return eventually(lambda: session.state()['snapshot'])

    def configure(self, session, inputs, engine):
        return session.configure(inputs, engine, self.state(session)['config_revision'],
                                 session.state()['generation'])

    def test_polling_interval_partial_and_invalid_frames(self):
        fpga = FakeFPGA()
        fpga.corrupt_poll = True
        session = self.connect(fpga)
        self.assertEqual(self.state(session)['inputs'], [0] * 4)
        eventually(lambda: len(fpga.writes) >= 4)
        times = [item[0] for item in fpga.writes[:4]]
        self.assertTrue(all(.025 <= b-a < .5 for a, b in zip(times, times[1:])))
        self.assertEqual(len(fpga.owner_ids), 1)

    def test_concurrent_run_requests_and_legacy_formats(self):
        fpga = FakeFPGA()
        session = self.connect(fpga, dual=False)
        inputs = [-128, 127, -1, 1]
        with ThreadPoolExecutor(3) as readers:
            jobs = [readers.submit(session.infer, inputs, engine) for engine in (None, 0, 1)]
            for job in jobs:
                self.assertEqual(job.result()[0]['scores'], legacy.reference(inputs)['scores'])
        self.assertCountEqual([item[1] for item in fpga.writes], [b'\xa5\x6b', b'\xa5\x6c', b'\xa5\x6c'])
        self.assertEqual(len(fpga.owner_ids), 1)

    def test_configuration_is_separate_and_board_controls_refuse_writes(self):
        fpga = FakeFPGA()
        session = self.connect(fpga)
        initial = self.configure(session, [-128, 127, -1, 1], 1)
        self.assertEqual(initial['snapshot']['result_id'], 0)
        self.assertEqual([x[1] for x in fpga.writes if x[1][1] != 0x6d], [])
        result, _ = session.infer(initial['snapshot']['inputs'], 1, revision=1,
                                  generation=initial['generation'])
        self.assertEqual(result['scores'], [4524, -1084, -3394])
        updated = self.configure(session, [1, 2, 3, 4], 0)['snapshot']
        self.assertEqual((updated['result_id'], updated['result_current'], updated['scores']),
                         (1, False, result['scores']))
        with self.assertRaisesRegex(Conflict, 'revision changed'):
            session.configure([2, 3, 4, 5], 2, 1, initial['generation'])
        fpga.reject_update = 6
        with self.assertRaisesRegex(Conflict, 'revision changed'):
            self.configure(session, [4, 3, 2, 1], 0)
        fpga.change(flags=0x29, state_revision=100)
        eventually(lambda: session.state()['snapshot']['board_active'])
        with self.assertRaises(Conflict):
            self.configure(session, [0] * 4, 0)
        with self.assertRaises(Conflict):
            session.infer([0] * 4)
        self.assertEqual(sum(x[1][1] == 0x6c for x in fpga.writes), 1)

    def test_start_disconnected_reconnect_and_reset(self):
        fpga = FakeFPGA(online=False)
        session = self.connect(fpga)
        eventually(lambda: session.state()['connection'] == 'disconnected')
        fpga.change(flags=0x39, inputs=[-128, 3, 4, 127], result_id=9, decision=2,
                    result_inputs=[-128, 3, 4, 127], scores=[-100, 3, 1000],
                    state_revision=22, config_revision=10)
        fpga.online = True
        self.assertEqual(self.state(session)['result_id'], 9)
        generation = session.state()['generation']
        fpga.online = False
        eventually(lambda: session.state()['connection'] == 'disconnected')
        self.assertIsNone(session.state()['snapshot'])
        fpga.change(inputs=[5] * 4, result_id=10, state_revision=24)
        fpga.online = True
        self.assertEqual(self.state(session)['inputs'], [5] * 4)
        self.assertGreater(session.state()['generation'], generation)
        generation = session.state()['generation']
        fpga.change(**reset_snapshot())
        eventually(lambda: session.state()['generation'] > generation)
        self.assertFalse(self.state(session)['result_present'])
        with self.assertRaises(Conflict):
            session.configure([1] * 4, 2, 0, generation)

    def test_lost_update_and_disconnect_during_run_never_replay(self):
        fpga = FakeFPGA()
        session = self.connect(fpga)
        self.state(session)
        fpga.drop_update = True
        with self.assertRaisesRegex(LinkError, 'outcome may be unknown'):
            self.configure(session, [-10, 5, 2, 0], 1)
        self.assertEqual(self.state(session)['inputs'], [-10, 5, 2, 0])
        self.assertEqual(sum(item[2] == 2 for item in fpga.writes), 1)
        fpga.drop_run = True
        with self.assertRaises(LinkError):
            session.infer([-10, 5, 2, 0], 1)
        self.assertIsNone(session.state()['snapshot'])
        fpga.online = True
        self.assertEqual(self.state(session)['result_id'], 1)
        self.assertEqual(sum(item[1][1] == 0x6c for item in fpga.writes), 1)



class HTTPTests(unittest.TestCase):
    def server(self, port=None, session=None):
        http = ThreadingHTTPServer(('127.0.0.1', 0), nn_server.make_handler(port, session))
        thread = Thread(target=http.serve_forever, daemon=True)
        thread.start()

        def close():
            http.shutdown()
            http.server_close()
            thread.join()

        self.addCleanup(close)
        return f'http://127.0.0.1:{http.server_port}'

    def call(self, base, path, data=None, status=200):
        req = Request(base + path, None if data is None else json.dumps(data).encode())
        try:
            stream = urlopen(req, timeout=3)
        except HTTPError as exc:
            stream = exc
        with stream:
            self.assertEqual(stream.status, status)
            return stream.read().decode() if path == '/' else json.load(stream)

    def test_existing_cpu_routes(self):
        base = self.server()
        self.assertEqual(self.call(base, '/mode'), {'mode': 'inference', 'backend': 'cpu'})
        self.assertIn('MatrixCore Neural Network', self.call(base, '/'))
        self.assertEqual(self.call(base, '/forward', {'x': [0] * 4})['backend'], 'cpu')
        self.assertIn('error', self.call(base, '/forward', {'x': [1]}, status=400))

    def test_dual_routes_and_authoritative_state(self):
        fpga = FakeFPGA()
        session = SerialSession('mock', dual=True, poll_interval=.03, serial_factory=fpga.open)
        self.addCleanup(session.close)
        eventually(lambda: session.state()['snapshot'])
        base = self.server('mock', session)
        self.assertEqual(self.call(base, '/mode')['poll_interval_ms'], 30)
        self.assertIn('fpgaSync', self.call(base, '/'))
        state = self.call(base, '/state')
        data = {'inputs': [-128, 127, -1, 1], 'engine': 1,
                'generation': state['generation'], 'revision': 0}
        applied = self.call(base, '/configuration', data)['snapshot']
        self.assertEqual(applied['inputs'], data['inputs'])
        self.assertEqual(applied['result_id'], 0)
        self.assertIn('revision', self.call(base, '/configuration', data, 409)['error'])
        run = {'x': data['inputs'], 'engine': 1, 'generation': data['generation'], 'revision': 1}
        out = self.call(base, '/forward', run)
        self.assertEqual(self.call(base, '/state')['snapshot']['scores'], out['y'])
        fpga.change(flags=0x39, state_revision=12)
        self.assertIn('unavailable', self.call(base, '/forward', run, 409)['error'])


if __name__ == '__main__':
    unittest.main()
