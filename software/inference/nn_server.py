"""Serve the neural network demo page and answer its /forward requests.

Without --port the CPU model is used. With --port (e.g. COM5) each request is
sent to the FPGA, which runs the whole network by itself, and the answer is
checked against the CPU model.
"""
import argparse
import json
import sys
import threading
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_inference as nc  # noqa: E402

WEB = Path(__file__).resolve().parent.parent.parent / 'web'
COMPARED = ('hidden', 'scores', 'decision')
SERIAL_LOCK = threading.Lock()   # /forward and /panel run in different threads but share one COM port


def forward(port, x, engine=None, transact=None):
    """Run one flower. engine 0, 1 or 2 asks the board for that engine and its cycle counts
    (the board needs the all-engines bitstream); without a board the counts are not available."""
    if engine is not None and engine not in (0, 1, 2):
        raise ValueError('engine must be 0, 1 or 2')
    expected = nc.reference(x)
    result = expected
    out = {}
    if port:
        with SERIAL_LOCK:
            result, _ = (transact or nc.transact)(port, x, engine=engine)
        if any(result[k] != expected[k] for k in COMPARED):
            raise RuntimeError('FPGA result differs from CPU model')
        if engine is not None:
            if result['engine'] != engine:
                raise RuntimeError('the board ran a different engine than asked')
            out.update(engine=engine, cycles=result['cycles'],
                       cycles_l1=result['cycles_l1'], cycles_l2=result['cycles_l2'])
    out.update({
        'h': result['hidden'],
        'y': result['scores'],
        'decision': result['decision'],
        'backend': 'fpga' if port else 'cpu',
    })
    return out


_panel_timeouts = 0


def panel(port, transact_panel=None):
    """What the board's buttons did, for the page to follow. Without a board there is no panel,
    and a board whose bitstream predates the panel (no answer three times in a row) is given up on."""
    global _panel_timeouts
    if not port or _panel_timeouts >= 3:
        return {'available': False}
    try:
        with SERIAL_LOCK:
            state = (transact_panel or nc.transact_panel)(port)
    except TimeoutError:
        _panel_timeouts += 1
        raise
    _panel_timeouts = 0
    state['available'] = True
    return state


def make_handler(port):
    class Handler(SimpleHTTPRequestHandler):
        def __init__(self, *a, **kw):
            super().__init__(*a, directory=str(WEB), **kw)

        def do_GET(self):
            if self.path == '/mode':
                body = json.dumps({'mode': 'inference', 'backend': 'fpga' if port else 'cpu'}).encode()
                self.send_response(200)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(body)))
                self.send_header('Cache-Control', 'no-store')
                self.end_headers()
                return self.wfile.write(body)
            if self.path == '/panel':
                try:
                    out, code = panel(port), 200
                except Exception as e:  # the board may be busy or not answer: the page just tries again
                    out, code = {'available': True, 'error': str(e)}, 200
                body = json.dumps(out).encode()
                self.send_response(code)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(body)))
                self.send_header('Cache-Control', 'no-store')
                self.end_headers()
                return self.wfile.write(body)
            super().do_GET()

        def do_POST(self):
            if self.path != '/forward':
                return self.send_error(404)
            try:
                n = int(self.headers.get('Content-Length', 0))
                data = json.loads(self.rfile.read(n))
                out = forward(port, data['x'], data.get('engine'))
                body, code = json.dumps(out).encode(), 200
            except Exception as e:  # report the reason to the page
                body, code = json.dumps({'error': str(e)}).encode(), 400
            self.send_response(code)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *a):
            pass

    return Handler


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--port', help='FPGA COM port. Omit to compute on the CPU.')
    p.add_argument('--http', type=int, default=8000, help='HTTP port (default 8000)')
    args = p.parse_args()
    srv = ThreadingHTTPServer(('127.0.0.1', args.http), make_handler(args.port))
    where = f'FPGA {args.port}' if args.port else 'CPU'
    print(f'Demo at http://localhost:{args.http}  (computing on {where})')
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == '__main__':
    main()
