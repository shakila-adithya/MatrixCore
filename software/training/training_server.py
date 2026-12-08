"""Serve the demo page for Mode B (the FPGA trains itself) and answer its requests.

    python software/training/training_server.py                 # Python model of the chip
    python software/training/training_server.py --port COM5     # the real board (training bitstream)

Requests the page makes:
    GET  /mode       {"mode": "training", "backend": "cpu" | "fpga"}
    POST /train      {"seed": 44257, "epochs": 100}   start training from random weights
    GET  /status     progress, accuracy, and the weights before and after training
    POST /classify   {"x": [4 int8]}                  run the trained network on a flower
    GET  /trained_model  the learned weights converted to 8-bit, in Mode 1's model format, so the
                     page can show them in the systolic animation (open /?trained)

Without --port the Python integer model of the chip does the work (same arithmetic, proven
bit for bit against the Verilog in simulation). With --port every step runs on the board, and
the weights read back from the chip are compared with the model.
"""
import argparse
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
CPU_EPOCH_SECONDS = 0.03   # the model is fast; slow it a little so progress can be watched


class Busy(Exception):
    pass


def copy_net(net):
    return {k: [list(r) if isinstance(r, list) else r for r in v] for k, v in net.items()}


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
        self.state = self._fresh()

    @staticmethod
    def _fresh():
        return {'phase': 'idle', 'epoch': 0, 'epochs': 0, 'seed': None, 'train_hits': None,
                'test_hits': None, 'initial': None, 'net': None, 'matches': None, 'error': None}

    def status(self):
        with self.lock:
            out = dict(self.state)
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
            self.state.update(phase='running', seed=seed, epochs=epochs,
                              initial=fp.initial_weights(seed))   # the chip draws exactly these
            self.net = None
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
                net = fp.train(seed, epochs, self.split,
                               lambda e, n: (self._set(epoch=e), time.sleep(CPU_EPOCH_SECONDS)))
                self.net = net
                self._set(train_hits=fp.accuracy(net, train_set)[0], test_hits=fp.accuracy(net, test_set)[0],
                          net=copy_net(net), matches=None, phase='done')
        except Exception as e:  # shown on the page
            self._set(phase='error', error=str(e))

    def _run_board(self, seed, epochs):
        with self.board_lock:
            self.board.call(host.train_request(seed, epochs))
            while True:
                status = host.decode_status(self.board.call(host.request(host.CMD_STATUS))[1])
                self._set(epoch=status['epoch'])
                if not status['working']:
                    break
                time.sleep(0.02)
            learned = host.decode_dump(self.board.call(host.request(host.CMD_DUMP))[1])
        expected = fp.train(seed, epochs, self.split)
        self.net = learned
        self._set(train_hits=status['train_hits'], test_hits=status['test_hits'], net=copy_net(learned),
                  matches=(learned == expected), phase='done')

    def trained_model(self):
        """The learned weights as a Mode 1 model (8-bit), plus how well the conversion went."""
        with self.lock:
            net = self.net if self.state['phase'] == 'done' else None
        if net is None:
            raise ValueError('train the network first')
        model, report = quant.quantise(net, self.split, self.model)
        model['stats'][0][1] = f"test flowers right on the {'chip' if self.board else 'Python model of the chip'} (16-bit)"
        return model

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
            if self.path == '/trained_model':
                try:
                    return self._send(200, service.trained_model())
                except ValueError as e:
                    return self._send(400, {'error': str(e)})
            super().do_GET()

        def do_POST(self):
            if self.path not in ('/train', '/classify'):
                return self.send_error(404)
            try:
                n = int(self.headers.get('Content-Length', 0))
                data = json.loads(self.rfile.read(n) or b'{}')
                if self.path == '/train':
                    service.start(data.get('seed'), data.get('epochs'))
                    return self._send(200, {'started': True})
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
