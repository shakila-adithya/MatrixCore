"""Serve the neural network demo and run its matrix multiplications on MatrixCore.

Without --port the CPU reference is used. With --port (e.g. COM5) every layer is
sent to the FPGA over UART and checked against the CPU reference.
"""
import argparse
import json
import sys
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import matrixcore_host as mc  # noqa: E402

WEB = Path(__file__).resolve().parent.parent / 'web'

# Same weights as web/app.js, padded to the 4x4 size the engine works on.
W1 = [[2, 1, 0, 0], [0, 2, -1, 0], [1, 0, 0, 2], [-2, -1, 1, 0]]
W2 = [[2, 1, 1, -2], [-2, -1, -1, 2], [0, 0, 0, 0], [0, 0, 0, 0]]


def layer(port, weights, vec):
    """weights x vec as one 4x4 job: the vector sits in column 0 of matrix B."""
    b = [[v, 0, 0, 0] for v in vec]
    expected = mc.reference(weights, b)
    result = expected
    if port:
        result, _ = mc.transact(port, weights, b)
        if result != expected:
            raise RuntimeError('FPGA result differs from CPU reference')
    return [row[0] for row in result]


def forward(port, x):
    if not isinstance(x, list) or len(x) != 4:
        raise ValueError('x must be a list of 4 integers')
    h = layer(port, W1, x)
    y = layer(port, W2, [max(0, v) for v in h])
    return {'h': h, 'y': y[:2], 'backend': 'fpga' if port else 'cpu'}


def make_handler(port):
    class Handler(SimpleHTTPRequestHandler):
        def __init__(self, *a, **kw):
            super().__init__(*a, directory=str(WEB), **kw)

        def do_POST(self):
            if self.path != '/forward':
                return self.send_error(404)
            try:
                n = int(self.headers.get('Content-Length', 0))
                out = forward(port, json.loads(self.rfile.read(n))['x'])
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
    print(f'Demo at http://localhost:{args.http}  (computing on {"FPGA " + args.port if args.port else "CPU"})')
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == '__main__':
    main()
