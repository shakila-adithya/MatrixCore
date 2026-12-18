"""Runs the website and passes its requests to the FPGA board (or to a Python copy of it).

    python software/training/training_server.py              # no board, Python copy only
    python software/training/training_server.py --port COM5  # the real board"""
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
MAX_EPOCHS = 500          # the most training rounds the page may ask for
CPU_EPOCH_SECONDS = 0.0   # extra pause per round when using the Python copy (0 = none)


class Busy(Exception):
    """Raised when something is asked while training is still running."""


def copy_net(net):
    """Make an independent copy of the network's numbers."""
    return {k: [list(r) if isinstance(r, list) else r for r in v] for k, v in net.items()}


def snapshot(net, epoch, split):
    """Record the network after one round: its numbers, how many flowers it gets right, and its error."""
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
    """Train with the Python model and save the network after every round (round 0 = the random start)."""
    history = [snapshot(fp.initial_weights(seed), 0, split)]

    def record(epoch, net):
        history.append(snapshot(net, epoch, split))
        if on_epoch:
            on_epoch(epoch, net)
    net = fp.train(seed, epochs, split, record)
    return net, history


class TrainingService:
    """Does the training work for the website. One training at a time.
    'cpu' means the Python copy does it, 'fpga' means the real board does it."""

    def __init__(self, port=None, board=None, model=None):
        self.port = port
        self.board = board or (host.Board(port) if port else None)
        self.backend = 'fpga' if self.board else 'cpu'
        self.model = model or nc.load_model()
        self.split = fp.load_split(self.model)
        self.lock = threading.Lock()
        self.board_lock = threading.Lock()
        self.net = None
        self.model8 = None
        self.engines_ready = False  # True once the 8-bit weights are loaded into the board's matrix engines
        self.engines_note = None
        self.panel_timeouts = 0
        self.run_counter = 0
        self.state = self._fresh()
        if self.board:
            threading.Thread(target=self._watch_board_trainings, daemon=True).start()

    @staticmethod
    def _fresh():
        """An empty status, as before any training."""
        return {'phase': 'idle', 'epoch': 0, 'epochs': 0, 'seed': None, 'train_hits': None,
                'test_hits': None, 'initial': None, 'net': None, 'matches': None, 'error': None,
                'seconds': None, 'history': None, 'test_results': None, 'run_id': 0}

    def status(self):
        """What the page asks for while training: progress now, and the full results once finished."""
        with self.lock:
            out = dict(self.state)
        if out['phase'] != 'done':
            out.pop('history'), out.pop('test_results')   # only sent once, when training is over
        out.update(backend=self.backend, train_total=len(self.split[0]), test_total=len(self.split[1]))
        return out

    def start(self, seed, epochs):
        """Check the settings and start training in the background."""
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
        """The background job: train, then store the results (or the error)."""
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
                # also make the 8-bit copy of the weights for the matrix engines
                self._prepare_model8(net)
                self._set(train_hits=fp.accuracy(net, train_set)[0], test_hits=fp.accuracy(net, test_set)[0],
                          net=copy_net(net), matches=None, seconds=round(time.perf_counter() - begin, 3),
                          history=history, test_results=self._test_results(net), phase='done')
        except Exception as e:  # shown on the page
            self._set(phase='error', error=str(e))

    def _test_results(self, net):
        """The trained network's answer for each of the 30 test flowers."""
        return [{'x': list(x), 'label': label, 'pred': fp.forward(net, x)['decision']}
                for x, label in self.split[1]]

    def _run_board(self, seed, epochs, started=False):
        """Train on the board and read the results back.
        started=True means the board's own buttons already started the training."""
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
        # The chip finishes in milliseconds, too fast to watch. So the page replays the same training
        # slowly using the Python model. The chip's final weights should be identical to that replay.
        expected, history = train_with_history(seed, epochs, self.split)
        results = self._test_results(learned)
        replay_ok = (learned == expected and
                     sum(r['pred'] == r['label'] for r in results) == status['test_hits'])
        self.net = learned
        self._prepare_model8(learned)
        self._set(train_hits=status['train_hits'], test_hits=status['test_hits'], net=copy_net(learned),
                  matches=replay_ok, seconds=seconds, history=history, test_results=results, phase='done')

    def _watch_board_trainings(self):
        """Watch the board in the background. If someone starts training with the board's buttons,
        the website needs to notice and follow it."""
        last = None
        while True:
            time.sleep(0.3)
            try:
                if self.panel_timeouts >= 3:
                    return                       # this board design has no button panel, stop watching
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
                last = p['train_seq']            # a changed counter means a new training was started
            except TimeoutError:
                self.panel_timeouts += 1
            except Exception:
                pass                             # the board was busy, try again next time

    def _adopt_board_training(self, seed, epochs):
        """Start following a training that was begun with the board's buttons."""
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
        """Shrink the learned weights to 8 bits and, if there is a board, load them into its matrix engines."""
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
        """What the board's buttons are doing, so the page can follow them. Not available without a board."""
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
        """The 8-bit copy of the learned weights (and how well the shrinking went)."""
        with self.lock:
            ready = self.state['phase'] == 'done' and self.model8 is not None
        if not ready:
            raise ValueError('train the network first')
        return copy.deepcopy(self.model8)

    def forward(self, x, engine=2):
        """Give the page what its animation needs: the numbers inside the network, the answer,
        and (with a board) the clock cycles the chosen engine took."""
        if engine not in (0, 1, 2):
            raise ValueError('engine must be 0 (sequential), 1 (parallel) or 2 (systolic)')
        nc.validate(x)
        model = self.trained_model()
        ref = nc.reference(x, model)
        out = {'h': ref['hidden'], 'y': ref['scores'], 'decision': ref['decision'],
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
        """Classify one flower with the trained network (on the board if there is one)."""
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
        result = got or {'acc2': expected['acc2'], 'decision': expected['decision']}
        return {'h': expected['h'], 'sums': result['acc2'], 'decision': result['decision'],
                'backend': self.backend}


def make_handler(service):
    """Build the web server's request handler, tied to this service."""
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
            # simple questions from the page; anything else is a normal file (the web page itself)
            if self.path == '/mode':
                return self._send(200, {'mode': 'training', 'backend': service.backend})
            if self.path == '/status':
                return self._send(200, service.status())
            if self.path == '/panel':
                try:
                    return self._send(200, service.panel())
                except Exception as e:
                    return self._send(200, {'available': True, 'error': str(e)})
            if self.path == '/trained_model':
                try:
                    return self._send(200, service.trained_model())
                except ValueError as e:
                    return self._send(400, {'error': str(e)})
            super().do_GET()

        def do_POST(self):
            # actions from the page: train, classify, or run on a matrix engine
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
            pass   # keep the terminal quiet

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
