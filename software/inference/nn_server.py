"""Serve the neural network demo page and answer its /forward requests.

Without --port the CPU model is used. With --port (e.g. COM5) each request is
sent to the FPGA, which runs the whole network by itself, and the answer is
checked against the CPU model.
"""
import argparse
import json
import sys
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_inference as nc  # noqa: E402

WEB = Path(__file__).resolve().parent.parent.parent / 'web'
COMPARED = ('hidden', 'scores', 'decision')


def forward(port, x):
    expected = nc.reference(x)
    result = expected
    if port:
        result, _ = nc.transact(port, x)
        if any(result[k] != expected[k] for k in COMPARED):
            raise RuntimeError('FPGA result differs from CPU model')
    return {
        'h': result['hidden'],
        'y': result['scores'],
        'decision': result['decision'],
        'backend': 'fpga' if port else 'cpu',
    }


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
            super().do_GET()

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
    where = f'FPGA {args.port}' if args.port else 'CPU'
    print(f'Demo at http://localhost:{args.http}  (computing on {where})')
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == '__main__':
    main()
