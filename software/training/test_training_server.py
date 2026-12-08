"""Tests for the Mode B server (no board needed: a simulated chip stands in for it).
Run: python software/training/test_training_server.py"""
import json
import struct
import sys
import threading
import time
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import training_server as srv  # noqa: E402

host, fp = srv.host, srv.fp


class FakeChip:
    """Answers like the board does, using the integer model. TRAIN keeps it 'working' for a
    few STATUS polls, and DUMP/CLASSIFY are refused while it works, as on the real chip."""
    def __init__(self, split):
        self.split, self.net, self.polls_left, self.epochs, self.trained = split, None, 0, 0, False
        self.log = []
        self.words = {}
        self.panel_seq = 0           # trainings started with the board's buttons
        self.panel_seed = 0xACE1

    def press_train(self, seed):
        """Someone pressed the board's train button: the chip trains by itself."""
        self.net = fp.train(seed, 100, self.split)
        self.polls_left, self.trained, self.epochs, self.words = 3, False, 100, {}
        self.panel_seed, self.panel_seq = seed, (self.panel_seq + 1) % 256

    def _model8(self):
        w = [self.words[i] for i in range(host.WORD_COUNT)]
        m = srv.nc.load_model()
        m['layer1'] = {'weights': [list(struct.unpack('<4b', r)) for r in w[0:4]],
                       'bias': [struct.unpack('<i', b)[0] for b in w[4:8]], 'shift': struct.unpack('<I', w[8])[0]}
        m['layer2'] = {'weights': [list(struct.unpack('<4b', r)) for r in w[9:12]],
                       'bias': [struct.unpack('<i', b)[0] for b in w[12:15]]}
        return m

    def call(self, packet):
        cmd = packet[2]
        args = packet[3:7]
        self.log.append(cmd)
        if cmd == host.CMD_TRAIN:
            seed, self.epochs = struct.unpack('<HH', args)
            self.net = fp.train(seed, self.epochs, self.split)
            self.polls_left, self.trained = 3, False
            return cmd, b'\x00'
        if cmd == host.CMD_STATUS:
            working = self.polls_left > 0
            if working:
                self.polls_left -= 1
                if self.polls_left == 0:
                    self.trained = True
            tr, te = (fp.accuracy(self.net, self.split[0])[0], fp.accuracy(self.net, self.split[1])[0]) \
                if self.trained and self.net else (0, 0)
            epoch = self.epochs if not working and self.trained else 1
            return cmd, struct.pack('<BHBB', int(working) | (int(self.trained) << 1), epoch, tr, te)
        if cmd == host.CMD_PANEL:
            return cmd, struct.pack('<4bBBBBHBHHB', 59, 28, 43, -2, 3, 2, 7, 0b01000101, 18, 1,
                                    self.panel_seed, 100, self.panel_seq)
        if self.polls_left > 0:
            raise RuntimeError(f'Command {cmd:02X} refused: the chip is busy')
        if host.CMD_LOAD_FIRST <= cmd < host.CMD_LOAD_FIRST + host.WORD_COUNT:
            self.words[cmd - host.CMD_LOAD_FIRST] = bytes(args)
            return cmd, bytes(1)
        if host.CMD_INFER_FIRST <= cmd <= host.CMD_INFER_FIRST + 2:
            if len(self.words) < host.WORD_COUNT:
                raise RuntimeError(f'Command {cmd:02X} refused: the 8-bit network is not loaded')
            engine = cmd - host.CMD_INFER_FIRST
            r = srv.nc.reference(list(struct.unpack('<4b', args)), self._model8())
            total, l1, l2 = srv.nc.ENGINE_CYCLES[engine]
            return cmd, struct.pack('<4i3iBBHHH', *r['hidden'], *r['scores'], r['decision'], engine, total, l1, l2)
        if cmd == host.CMD_DUMP:
            n = self.net
            return cmd, struct.pack('<16h4i12h3i', *[w for r in n['w1'] for w in r], *n['b1'],
                                    *[w for r in n['w2'] for w in r], *n['b2'])
        x = list(struct.unpack('<4b', args))
        f = fp.forward(self.net, x)
        return cmd, struct.pack('<3iB', *f['acc2'], f['decision'])


def wait_for(service, phase, timeout=30):
    end = time.time() + timeout
    while time.time() < end:
        st = service.status()
        if st['phase'] == phase:
            return st
        if st['phase'] == 'error':
            raise AssertionError(st['error'])
        time.sleep(0.02)
    raise AssertionError(f'never reached {phase}: {service.status()}')


class ModelBackend(unittest.TestCase):
    def setUp(self):
        srv.CPU_EPOCH_SECONDS = 0
        self.service = srv.TrainingService()

    def test_no_board_no_panel(self):
        self.assertEqual(self.service.panel(), {'available': False})

    def test_fresh_state(self):
        st = self.service.status()
        self.assertEqual((st['phase'], st['backend'], st['train_total'], st['test_total']),
                         ('idle', 'cpu', 120, 30))

    def test_train_then_classify(self):
        self.service.start(0xACE1, 100)
        st = wait_for(self.service, 'done')
        self.assertEqual((st['train_hits'], st['test_hits'], st['epoch']), (117, 29, 100))
        self.assertEqual(st['initial'], fp.initial_weights(0xACE1))
        self.assertEqual(st['net'], fp.train(0xACE1, 100))
        got = self.service.classify([9, -18, 15, 8])
        self.assertEqual(got['decision'], 1)
        self.assertEqual(got['sums'], fp.forward(st['net'], [9, -18, 15, 8])['acc2'])

    def test_forward_gives_the_chip_answer_and_the_8_bit_walkthrough(self):
        self.service.start(0xACE1, 100)
        wait_for(self.service, 'done')
        import run_inference as ri
        for x in ([9, -18, 15, 8], [-40, 30, -50, -45], [30, -5, 60, 70]):
            got = self.service.forward(x)
            chip = self.service.classify(x)
            ref = ri.reference(x, self.service.trained_model())
            self.assertEqual(got['chip_decision'], chip['decision'])
            self.assertEqual(got['chip_sums'], chip['sums'])
            self.assertEqual((got['h'], got['y'], got['decision']), (ref['hidden'], ref['scores'], ref['decision']))

    def test_forward_before_training_is_refused(self):
        with self.assertRaisesRegex(ValueError, 'train the network first'):
            self.service.forward([0, 0, 0, 0])

    def test_classify_before_training_is_refused(self):
        with self.assertRaisesRegex(ValueError, 'train the network first'):
            self.service.classify([0, 0, 0, 0])

    def test_bad_settings_are_refused(self):
        for seed, epochs in ((0, 10), (70000, 10), ('a', 10), (5, 0), (5, 501), (5, 1.5)):
            with self.assertRaises(ValueError):
                self.service.start(seed, epochs)

    def test_second_start_while_running_is_refused(self):
        srv.CPU_EPOCH_SECONDS = 0.01
        self.service.start(0x1234, 50)
        with self.assertRaises(srv.Busy):
            self.service.start(0x1234, 50)
        with self.assertRaises(srv.Busy):
            self.service.classify([0, 0, 0, 0])
        wait_for(self.service, 'done')

    def test_history_for_the_playback(self):
        srv.CPU_EPOCH_SECONDS = 0.01
        self.service.start(0xACE1, 40)
        running = self.service.status()
        self.assertNotIn('history', running)          # only sent once training is over
        self.assertNotIn('test_results', running)
        srv.CPU_EPOCH_SECONDS = 0
        st = wait_for(self.service, 'done')
        h = st['history']
        self.assertEqual([e['epoch'] for e in h], list(range(41)))
        self.assertEqual({k: h[0][k] for k in ('w1', 'b1', 'w2', 'b2')}, fp.initial_weights(0xACE1))
        self.assertEqual({k: h[-1][k] for k in ('w1', 'b1', 'w2', 'b2')}, st['net'])
        self.assertEqual(h[-1]['test_hits'], st['test_hits'])
        self.assertEqual(h[-1]['train_hits'], st['train_hits'])
        self.assertLess(h[-1]['loss'], h[0]['loss'])
        self.assertGreater(h[-1]['train_hits'], h[0]['train_hits'])
        self.assertGreater(st['seconds'], 0)

    def test_every_test_flower_has_a_result_that_adds_up(self):
        self.service.start(0xACE1, 100)
        st = wait_for(self.service, 'done')
        results = st['test_results']
        self.assertEqual(len(results), 30)
        self.assertEqual(sum(r['pred'] == r['label'] for r in results), st['test_hits'])
        self.assertTrue(all(len(r['x']) == 4 and r['label'] in (0, 1, 2) for r in results))

    def test_trained_model_for_the_systolic_view(self):
        with self.assertRaisesRegex(ValueError, 'train the network first'):
            self.service.trained_model()
        self.service.start(0xACE1, 100)
        wait_for(self.service, 'done')
        m = self.service.trained_model()
        self.assertEqual(len(m['layer1']['weights']), 4)
        self.assertEqual(len(m['layer2']['weights']), 3)
        self.assertEqual(len(m['stats']), 3)
        self.assertEqual(m['features'], srv.nc.load_model()['features'])

    def test_a_new_training_replaces_the_old_network(self):
        self.service.start(0xACE1, 20)
        a = wait_for(self.service, 'done')['net']
        self.service.start(0x1234, 20)
        b = wait_for(self.service, 'done')['net']
        self.assertNotEqual(a, b)


class BoardBackend(unittest.TestCase):
    def setUp(self):
        split = fp.load_split()
        self.chip = FakeChip(split)
        self.service = srv.TrainingService(board=self.chip)

    def test_board_run_matches_the_model(self):
        self.service.start(0xACE1, 100)
        st = wait_for(self.service, 'done')
        self.assertEqual(st['backend'], 'fpga')
        self.assertTrue(st['matches'])
        self.assertEqual((st['train_hits'], st['test_hits']), (117, 29))
        self.assertEqual(len(st['history']), 101)
        self.assertEqual(len(st['test_results']), 30)
        self.assertLess(self.chip.log.index(host.CMD_DUMP), len(self.chip.log))
        # the weights are only read after the chip stopped working
        last_status = len(self.chip.log) - 1 - self.chip.log[::-1].index(host.CMD_STATUS)
        self.assertGreater(self.chip.log.index(host.CMD_DUMP), last_status)
        got = self.service.classify([9, -18, 15, 8])
        self.assertEqual(got['backend'], 'fpga')
        self.assertEqual(got['decision'], 1)

    def test_trained_network_is_written_to_the_matrix_engines_and_run_on_each(self):
        self.service.start(0xACE1, 100)
        wait_for(self.service, 'done')
        self.assertEqual(sum(host.CMD_LOAD_FIRST <= c < host.CMD_LOAD_FIRST + 15 for c in self.chip.log), 15)
        self.assertEqual(self.chip.log.index(host.CMD_DUMP) < self.chip.log.index(host.CMD_LOAD_FIRST), True)
        for engine in (0, 1, 2):
            got = self.service.forward([9, -18, 15, 8], engine)
            self.assertEqual(got['engine'], engine)
            self.assertEqual((got['cycles'], got['cycles_l1'], got['cycles_l2']), srv.nc.ENGINE_CYCLES[engine])
        self.assertEqual(got['decision'], 1)
        with self.assertRaisesRegex(ValueError, 'engine must be'):
            self.service.forward([9, -18, 15, 8], 3)

    def test_a_training_started_with_the_board_buttons_reaches_the_page(self):
        import time
        before = self.service.status()['run_id']
        time.sleep(0.5)                      # the watcher has seen the board's training count
        self.chip.press_train(0x1234)
        end = time.time() + 20
        while time.time() < end and self.service.status()['phase'] != 'done':
            time.sleep(0.05)
        st = self.service.status()
        self.assertEqual(st['phase'], 'done')
        self.assertEqual((st['seed'], st['epochs']), (0x1234, 100))
        self.assertEqual(st['net'], fp.train(0x1234, 100))
        self.assertEqual(st['initial'], fp.initial_weights(0x1234))
        self.assertGreater(st['run_id'], before)
        self.assertEqual(len(st['history']), 101)
        self.assertEqual(len(self.chip.words), 15)          # the 8-bit network was written to the matrix engines
        self.assertEqual(self.service.forward([9, -18, 15, 8], 2)['cycles'], srv.nc.ENGINE_CYCLES[2][0])

    def test_pc_trainings_get_their_own_run_id(self):
        self.service.start(0xACE1, 20)
        first = wait_for(self.service, 'done')['run_id']
        self.service.start(0xACE1, 20)
        self.assertGreater(wait_for(self.service, 'done')['run_id'], first)

    def test_a_bitstream_without_the_engines_still_works(self):
        real_call = self.chip.call

        def old(packet):
            if host.CMD_LOAD_FIRST <= packet[2] < host.CMD_INFER_FIRST + 3:
                raise TimeoutError('no answer')
            return real_call(packet)
        self.chip.call = old
        self.service.start(0xACE1, 100)
        wait_for(self.service, 'done')
        got = self.service.forward([9, -18, 15, 8], 2)
        self.assertNotIn('cycles', got)
        self.assertIn('engines_note', got)
        self.assertEqual(got['chip_decision'], 1)

    def test_panel_state_comes_from_the_board(self):
        got = self.service.panel()
        self.assertTrue(got['available'])
        self.assertEqual((got['tenths'], got['selected'], got['engine'], got['run_seq']), ([59, 28, 43, -2], 3, 2, 7))
        self.assertEqual((got['decision'], got['cycles'], got['engine_used']), (1, 18, 1))
        self.assertEqual(host.PAYLOAD_LENGTH[host.CMD_PANEL], 16)

    def test_a_chip_that_disagrees_is_reported(self):
        real_call = self.chip.call

        def liar(packet):
            cmd, payload = real_call(packet)
            if cmd == host.CMD_DUMP:
                values = list(struct.unpack('<16h4i12h3i', payload))
                values[0] += 1
                payload = struct.pack('<16h4i12h3i', *values)
            return cmd, payload
        self.chip.call = liar
        self.service.start(0xACE1, 100)
        self.assertFalse(wait_for(self.service, 'done')['matches'])

    def test_board_errors_reach_the_page(self):
        def broken(packet):
            raise TimeoutError('Received 0/3 bytes')
        self.chip.call = broken
        self.service.start(0xACE1, 10)
        st = wait_for(self.service, 'error')
        self.assertIn('Received 0/3 bytes', st['error'])


class PageMathAgrees(unittest.TestCase):
    def test_the_javascript_forward_pass_gives_the_same_integers(self):
        import shutil
        import subprocess
        if not shutil.which('node'):
            self.skipTest('node is not installed')
        split = fp.load_split()
        cases = []
        for seed, epochs in ((0xACE1, 1), (0xACE1, 100), (0x1234, 30)):
            net = fp.train(seed, epochs, split)
            inputs = [x for x, _ in split[1][::3]] + [[127, -128, 127, -128], [-128, 127, -128, 127], [0, 0, 0, 0]]
            for x in inputs:
                f = fp.forward(net, x)
                cases.append({'net': net, 'x': list(x),
                              'expected': {'h': f['h'], 'acc2': f['acc2'], 'decision': f['decision']}})
        out = subprocess.run(['node', str(Path(__file__).with_name('js_forward_check.js'))],
                             input=json.dumps({'cases': cases}), capture_output=True, text=True)
        self.assertEqual(out.returncode, 0, out.stdout + out.stderr)
        self.assertEqual(json.loads(out.stdout)['bad'], 0)

    def test_blend_rounds_to_whole_numbers_and_hits_both_ends(self):
        import shutil
        import subprocess
        if not shutil.which('node'):
            self.skipTest('node is not installed')
        a, b = fp.initial_weights(1), fp.initial_weights(2)
        script = ("const m=require(process.argv[1]);const [a,b]=JSON.parse(process.argv[2]);"
                  "console.log(JSON.stringify([m.blend(a,b,0),m.blend(a,b,1),m.blend(a,b,0.5)]));")
        out = subprocess.run(['node', '-e', script, str(srv.WEB / 'trainer_math.js'), json.dumps([a, b])],
                             capture_output=True, text=True)
        start, end, mid = json.loads(out.stdout)
        self.assertEqual(start, a)
        self.assertEqual(end, b)
        flat = [w for r in mid['w1'] for w in r]
        self.assertTrue(all(isinstance(w, int) for w in flat))


class PageAgrees(unittest.TestCase):
    def test_the_page_uses_the_same_new_flower_as_the_python_code(self):
        import re
        js = (srv.WEB / 'train.js').read_text(encoding='utf-8')
        found = re.search(r'NEW_SAMPLE = \[([^\]]*)\]', js).group(1)
        self.assertEqual([float(v) for v in found.split(',')], srv.nc.NEW_SAMPLE)


class Http(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        srv.CPU_EPOCH_SECONDS = 0
        cls.service = srv.TrainingService()
        cls.httpd = ThreadingHTTPServer(('127.0.0.1', 0), srv.make_handler(cls.service))
        cls.base = f'http://127.0.0.1:{cls.httpd.server_address[1]}'
        threading.Thread(target=cls.httpd.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.httpd.shutdown()
        cls.httpd.server_close()

    def get(self, path):
        with urllib.request.urlopen(self.base + path) as r:
            return json.loads(r.read())

    def post(self, path, obj):
        req = urllib.request.Request(self.base + path, data=json.dumps(obj).encode(), method='POST')
        try:
            with urllib.request.urlopen(req) as r:
                return r.status, json.loads(r.read())
        except urllib.error.HTTPError as e:
            raw = e.read()
            try:
                return e.code, json.loads(raw)
            except ValueError:
                return e.code, {'error': raw.decode(errors='replace')}

    def test_endpoints(self):
        self.assertEqual(self.get('/mode'), {'mode': 'training', 'backend': 'cpu'})
        with self.assertRaises(urllib.error.HTTPError):
            self.get('/trained_model')
        code, body = self.post('/classify', {'x': [0, 0, 0, 0]})
        self.assertEqual(code, 400)
        self.assertIn('train the network first', body['error'])
        self.assertEqual(self.post('/train', {'seed': 0xACE1, 'epochs': 100})[0], 200)
        wait_for(self.service, 'done')
        st = self.get('/status')
        self.assertEqual((st['phase'], st['test_hits']), ('done', 29))
        code, body = self.post('/classify', {'x': [9, -18, 15, 8]})
        self.assertEqual((code, body['decision']), (200, 1))
        self.assertEqual(self.post('/train', {'seed': 0, 'epochs': 5})[0], 400)
        tm = self.get('/trained_model')
        self.assertEqual(len(tm['layer2']['weights']), 3)
        code, body = self.post('/forward', {'x': [9, -18, 15, 8]})
        self.assertEqual(code, 200)
        self.assertEqual(body['chip_decision'], 1)
        self.assertEqual(len(body['h']), 4)
        self.assertEqual(self.post('/forward', {'x': [1]})[0], 400)
        self.assertEqual(self.post('/nothing', {})[0], 404)

    def test_the_page_is_served(self):
        with urllib.request.urlopen(self.base + '/') as r:
            self.assertIn(b'MatrixCore Neural Network', r.read())


if __name__ == '__main__':
    unittest.main(verbosity=1)
