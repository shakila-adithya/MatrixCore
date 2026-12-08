"""Serve the demo page for Mode B (the FPGA trains itself) and answer its requests.

    python software/training/training_server.py                 # Python model of the chip
    python software/training/training_server.py --port COM5     # the real board (training bitstream)

Requests the page makes:
    GET  /mode       {"mode": "training", "backend": "cpu" | "fpga"}
    POST /train      {"seed": 44257, "epochs": 100}   start training from random weights
    GET  /status     progress, accuracy, and the weights before and after training
    POST /classify   {"x": [4 int8]}                  run the trained network on a flower
    POST /forward    {"x": [4 int8], "engine": 0|1|2}  the same flower for the animation: the chip's
                     answer plus the 8-bit version of the learned weights, which the board runs on
                     the chosen matrix engine (it gets them right after training, LOADW)
    GET  /panel      what the buttons and switches on the board did (the page follows them)
    GET  /trained_model  the learned weights converted to 8-bit, in Mode 1's model format, so the
                     page can show them in the systolic animation

Without --port the Python integer model of the chip does the work (same arithmetic, proven
bit for bit against the Verilog in simulation). With --port every step runs on the board, and
the weights read back from the chip are compared with the model.
"""
import argparse
import copy
import json
import sys
import threading
import time
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import train_on_fpga as host  # noqa: E402
import quantise_for_inference as quant  # noqa: E402

fp, nc = host.fp, host.nc
WEB = Path(__file__).resolve().parents[2] / 'web'
MAX_EPOCHS = 500
CPU_EPOCH_SECONDS = 0.0    # optional pause per epoch (tests use it to keep a training running)


class Busy(Exception):
    pass


def copy_net(net):
    return {k: [list(r) if isinstance(r, list) else r for r in v] for k, v in net.items()}


def snapshot(net, epoch, split):
    """The network after `epoch` epochs, with its accuracy and its error on the training flowers.
    loss = mean squared error between the outputs and the one-hot target, in real units."""
    train_set, test_set = split
    loss = 0
    for x, label in train_set:
        y = fp.forward(net, x)['y']
        loss += sum((v - (fp.TARGET if k == label else 0)) ** 2 for k, v in enumerate(y))
    snap = copy_net(net)
    snap.update(epoch=epoch, train_hits=fp.accuracy(net, train_set)[0],
                test_hits=fp.accuracy(net, test_set)[0],
                loss=round(loss / len(train_set) / fp.TARGET ** 2, 4))
    return snap


def train_with_history(seed, epochs, split, on_epoch=None):
    """Train with the model and record the network after every epoch (epoch 0 = random start)."""
    history = [snapshot(fp.initial_weights(seed), 0, split)]

    def record(epoch, net):
        history.append(snapshot(net, epoch, split))
        if on_epoch:
            on_epoch(epoch, net)
    net = fp.train(seed, epochs, split, record)
    return net, history


class TrainingService:
    """One training at a time. backend 'cpu' uses the Python model, 'fpga' uses a Board."""

    def __init__(self, port=None, board=None, model=None):
        self.port = port
        self.board = board or (host.Board(port) if port else None)
        self.backend = 'fpga' if self.board else 'cpu'
        self.model = model or nc.load_model()
        self.split = fp.load_split(self.model)
        self.lock = threading.Lock()
        self.board_lock = threading.Lock()
        self.net = None
        self.model8 = None          # the learned network in 8 bit (Mode A's model format)
        self.engines_ready = False  # ... and the board's matrix engines hold it
        self.engines_note = None
        self.panel_timeouts = 0
        self.run_counter = 0        # counts trainings, from the PC or from the board's buttons
        self.state = self._fresh()
        if self.board:
            threading.Thread(target=self._watch_board_trainings, daemon=True).start()

    @staticmethod
    def _fresh():
        return {'phase': 'idle', 'epoch': 0, 'epochs': 0, 'seed': None, 'train_hits': None,
                'test_hits': None, 'initial': None, 'net': None, 'matches': None, 'error': None,
                'seconds': None, 'history': None, 'test_results': None, 'run_id': 0}

    def status(self):
        with self.lock:
            out = dict(self.state)
        if out['phase'] != 'done':
            out.pop('history'), out.pop('test_results')   # only sent once, when training is over
        out.update(backend=self.backend, train_total=len(self.split[0]), test_total=len(self.split[1]))
        return out

    def start(self, seed, epochs):
        if not isinstance(seed, int) or not 0 < seed < 65536:
            raise ValueError('seed must be a whole number from 1 to 65535')
        if not isinstance(epochs, int) or not 0 < epochs <= MAX_EPOCHS:
            raise ValueError(f'epochs must be a whole number from 1 to {MAX_EPOCHS}')
        with self.lock:
            if self.state['phase'] == 'running':
                raise Busy('training is already running')
            self.state = self._fresh()
            self.run_counter += 1
            self.state.update(phase='running', seed=seed, epochs=epochs, run_id=self.run_counter,
                              initial=fp.initial_weights(seed))   # the chip draws exactly these
            self.net = None
            self.model8 = None
            self.engines_ready = False
            self.engines_note = None
        threading.Thread(target=self._run, args=(seed, epochs), daemon=True).start()

    def _set(self, **kw):
        with self.lock:
            self.state.update(kw)

    def _run(self, seed, epochs):
        try:
            train_set, test_set = self.split
            if self.board:
                self._run_board(seed, epochs)
            else:
                begin = time.perf_counter()
                net, history = train_with_history(
                    seed, epochs, self.split,
                    lambda e, n: (self._set(epoch=e), time.sleep(CPU_EPOCH_SECONDS)))
                self.net = net
                self._prepare_model8(net)
                self._set(train_hits=fp.accuracy(net, train_set)[0], test_hits=fp.accuracy(net, test_set)[0],
                          net=copy_net(net), matches=None, seconds=round(time.perf_counter() - begin, 3),
                          history=history, test_results=self._test_results(net), phase='done')
        except Exception as e:  # shown on the page
            self._set(phase='error', error=str(e))

    def _test_results(self, net):
        """What the trained network says about each of the 30 test flowers."""
        return [{'x': list(x), 'label': label, 'pred': fp.forward(net, x)['decision']}
                for x, label in self.split[1]]

    def _run_board(self, seed, epochs, started=False):
        """Train on the board and read the result back. started=True when the board's own buttons
        already started this training (the chip is working or done), so TRAIN is not sent again."""
        begin = time.perf_counter()
        with self.board_lock:
            if not started:
                self.board.call(host.train_request(seed, epochs))
            while True:
                status = host.decode_status(self.board.call(host.request(host.CMD_STATUS))[1])
                self._set(epoch=status['epoch'])
                if not status['working']:
                    break
                time.sleep(0.02)
            learned = host.decode_dump(self.board.call(host.request(host.CMD_DUMP))[1])
        seconds = round(time.perf_counter() - begin, 3)
        # The chip is done in milliseconds. For the page's slowed-down playback the same training
        # is replayed epoch by epoch with the Python model; the chip's final weights must equal it.
        expected, history = train_with_history(seed, epochs, self.split)
        results = self._test_results(learned)
        replay_ok = (learned == expected and
                     sum(r['pred'] == r['label'] for r in results) == status['test_hits'])
        self.net = learned
        self._prepare_model8(learned)
        self._set(train_hits=status['train_hits'], test_hits=status['test_hits'], net=copy_net(learned),
                  matches=replay_ok, seconds=seconds, history=history, test_results=results, phase='done')

    def _watch_board_trainings(self):
        """A training started with the board's buttons is not a request the server made, so the
        page would never hear of it. The panel counts them (train_seq): when the count moves, take
        over like a PC-started training: remember the seed and epochs, wait for the chip to finish,
        read the weights back, replay the learning for the page."""
        last = None
        while True:
            time.sleep(0.3)
            try:
                if self.panel_timeouts >= 3:
                    return                       # a bitstream without the panel
                with self.lock:
                    running = self.state['phase'] == 'running'
                if running:
                    continue
                with self.board_lock:
                    _, payload = self.board.call(host.panel_request())
                self.panel_timeouts = 0
                p = nc.decode_panel_payload(payload)
                if last is not None and p['train_seq'] != last and 0 < p['seed'] < 65536 and 0 < p['epochs'] <= MAX_EPOCHS:
                    self._adopt_board_training(p['seed'], p['epochs'])
                last = p['train_seq']
            except TimeoutError:
                self.panel_timeouts += 1
            except Exception:
                pass                             # the board was busy; look again

    def _adopt_board_training(self, seed, epochs):
        with self.lock:
            if self.state['phase'] == 'running':
                return
            self.state = self._fresh()
            self.run_counter += 1
            self.state.update(phase='running', seed=seed, epochs=epochs, run_id=self.run_counter,
                              initial=fp.initial_weights(seed))
            self.net = None
            self.model8 = None
            self.engines_ready = False
            self.engines_note = None
        threading.Thread(target=self._run_board_guarded, args=(seed, epochs), daemon=True).start()

    def _run_board_guarded(self, seed, epochs):
        try:
            self._run_board(seed, epochs, started=True)
        except Exception as e:
            self._set(phase='error', error=str(e))

    def _prepare_model8(self, net):
        """Convert the learned weights to 8 bit and, on the board, write them to the matrix engines
        (15 LOADW words) so the chip can run the network on all three engines. An older bitstream
        without those commands is not fatal: the page then falls back to the animation alone."""
        model, report = quant.quantise(net, self.split, self.model)
        model['stats'][0][1] = f"test flowers right on the {'chip' if self.board else 'Python model of the chip'} (16-bit)"
        self.model8 = model
        if not self.board:
            return
        try:
            with self.board_lock:
                for packet in host.load_requests(model):
                    self.board.call(packet)
            self.engines_ready = True
        except Exception as e:
            self.engines_ready = False
            self.engines_note = str(e)

    def panel(self):
        """What the board's buttons did, so the page can follow them. None without a board."""
        if not self.board or self.panel_timeouts >= 3:   # no board, or a bitstream without the panel
            return {'available': False}
        try:
            with self.board_lock:
                _, payload = self.board.call(host.panel_request())
        except TimeoutError:
            self.panel_timeouts += 1
            raise
        self.panel_timeouts = 0
        state = nc.decode_panel_payload(payload)
        state['available'] = True
        return state

    def trained_model(self):
        """The learned weights as a Mode 1 model (8-bit), plus how well the conversion went."""
        with self.lock:
            ready = self.state['phase'] == 'done' and self.model8 is not None
        if not ready:
            raise ValueError('train the network first')
        return copy.deepcopy(self.model8)

    def forward(self, x, engine=2):
        """What the page's systolic animation needs. The animation runs the 8-bit version of the
        learned weights, so h and y come from that model; the chip's own answer (16-bit weights,
        computed on the board when there is one) comes along as chip_decision."""
        if engine not in (0, 1, 2):
            raise ValueError('engine must be 0 (sequential), 1 (parallel) or 2 (systolic)')
        chip = self.classify(x)
        model = self.trained_model()
        ref = nc.reference(x, model)
        out = {'h': ref['hidden'], 'y': ref['scores'], 'decision': ref['decision'],
               'chip_decision': chip['decision'], 'chip_sums': chip['sums'],
               'backend': self.backend}
        if self.board and self.engines_ready:
            with self.board_lock:
                _, payload = self.board.call(host.infer_request(engine, x))
            got = host.decode_infer(payload)
            if (got['hidden'], got['scores'], got['decision']) != (ref['hidden'], ref['scores'], ref['decision']):
                raise RuntimeError('the matrix engine and the Python model disagree on this flower')
            out.update(engine=got['engine'], cycles=got['cycles'], cycles_l1=got['cycles_l1'],
                       cycles_l2=got['cycles_l2'])
        elif self.board and self.engines_note:
            out['engines_note'] = self.engines_note
        return out

    def classify(self, x):
        nc.validate(x)
        if self.state['phase'] == 'running':
            raise Busy('training is still running')
        if self.state['phase'] != 'done' or self.net is None:
            raise ValueError('train the network first')
        if self.board:
            with self.board_lock:
                got = host.decode_classify(self.board.call(host.classify_request(x))[1])
        else:
            got = None
        expected = fp.forward(self.net, x)
        if got is not None and (got['acc2'] != expected['acc2'] or got['decision'] != expected['decision']):
            raise RuntimeError('the chip and the Python model disagree on this flower')
        result = got or {'acc2': expected['acc2'], 'decision': expected['decision']}
        return {'h': expected['h'], 'sums': result['acc2'], 'decision': result['decision'],
                'backend': self.backend}


def make_handler(service):
    class Handler(SimpleHTTPRequestHandler):
        def __init__(self, *a, **kw):
            super().__init__(*a, directory=str(WEB), **kw)

        def _send(self, code, obj):
            body = json.dumps(obj).encode()
            self.send_response(code)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(body)))
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            if self.path == '/mode':
                return self._send(200, {'mode': 'training', 'backend': service.backend})
            if self.path == '/status':
                return self._send(200, service.status())
            if self.path == '/panel':
                try:
                    return self._send(200, service.panel())
                except Exception as e:  # the board may be busy or not answer: the page just tries again
                    return self._send(200, {'available': True, 'error': str(e)})
            if self.path == '/trained_model':
                try:
                    return self._send(200, service.trained_model())
                except ValueError as e:
                    return self._send(400, {'error': str(e)})
            super().do_GET()

        def do_POST(self):
            if self.path not in ('/train', '/classify', '/forward'):
                return self.send_error(404)
            try:
                n = int(self.headers.get('Content-Length', 0))
                data = json.loads(self.rfile.read(n) or b'{}')
                if self.path == '/train':
                    service.start(data.get('seed'), data.get('epochs'))
                    return self._send(200, {'started': True})
                if self.path == '/forward':
                    engine = data.get('engine', 2)
                    return self._send(200, service.forward(data.get('x'), engine))
                return self._send(200, service.classify(data.get('x')))
            except Busy as e:
                self._send(409, {'error': str(e)})
            except Exception as e:  # report the reason to the page
                self._send(400, {'error': str(e)})

        def log_message(self, *a):
            pass

    return Handler


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('--port', help='FPGA COM port. Omit to use the Python model of the chip.')
    p.add_argument('--http', type=int, default=8000, help='HTTP port (default 8000)')
    args = p.parse_args()
    service = TrainingService(args.port)
    srv = ThreadingHTTPServer(('127.0.0.1', args.http), make_handler(service))
    where = f'FPGA {args.port}' if args.port else 'the Python model of the chip'
    print(f'Training demo at http://localhost:{args.http}  (computing on {where})')
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == '__main__':
    main()
