"""Serve the neural network demo with CPU, legacy UART, or dual-control UART.

Use --port with an existing inference bitstream, or --port and --dual with
the inference_dual bitstream. Without --port the CPU model is used.
"""
import argparse
import json
import sys
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_inference as nc  # noqa: E402
from serial_session import Conflict, LinkError, SerialSession  # noqa: E402

WEB = Path(__file__).resolve().parent.parent.parent / 'web'
COMPARED = ('hidden', 'scores', 'decision')


def forward(port, x, engine=None, transact=None):
    """Run one flower. engine 0, 1 or 2 asks the board for that engine and its cycle counts
    (the board needs the all-engines bitstream); without a board the counts are not available."""
    if engine is not None and engine not in (0, 1, 2):
        raise ValueError('engine must be 0, 1 or 2')
    expected = nc.reference(x)
    result = expected
    out = {}
    if port:
        if transact is None:
            raise ValueError('FPGA inference requires a coordinated serial session')
        result, _ = transact(port, x, engine=engine)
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


def make_handler(port, session=None):
    if port and session is None:
        raise ValueError('The FPGA web server requires a serial session')
    dual = session is not None and session.dual

    class Handler(SimpleHTTPRequestHandler):
        def __init__(self, *a, **kw):
            super().__init__(*a, directory=str(WEB), **kw)

        def reply(self, value, status=200):
            body = json.dumps(value).encode()
            self.send_response(status)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(body)))
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            return self.wfile.write(body)

        def do_GET(self):
            if self.path == '/mode':
                mode = {'mode': 'inference', 'backend': 'fpga' if port else 'cpu'}
                if dual:
                    mode['sync'] = True
                    mode['poll_interval_ms'] = round(session.poll_interval * 1000)
                return self.reply(mode)
            if self.path == '/state' and dual:
                return self.reply(session.state())
            return super().do_GET()

        def do_POST(self):
            configure = self.path == '/configuration' and dual
            if self.path != '/forward' and not configure:
                return self.send_error(404)
            try:
                n = int(self.headers.get('Content-Length', 0))
                if not 0 < n <= 4096:
                    raise ValueError('Expected a JSON body of up to 4096 bytes')
                data = json.loads(self.rfile.read(n))
                if not isinstance(data, dict):
                    raise ValueError('Expected a JSON object')
                if configure:
                    return self.reply(session.configure(data['inputs'], data['engine'],
                                                        data['revision'], data['generation']))

                def transact(_port, inputs, engine=None):
                    return session.infer(inputs, engine, revision=data.get('revision'),
                                         generation=data.get('generation'))

                return self.reply(forward(port, data['x'], data.get('engine'),
                                          transact if session else None))
            except (KeyError, TypeError, ValueError) as exc:
                return self.reply({'error': str(exc)}, 400)
            except Conflict as exc:
                return self.reply({'error': str(exc)}, 409)
            except LinkError as exc:
                return self.reply({'error': str(exc)}, 503)
            except RuntimeError as exc:
                return self.reply({'error': str(exc)}, 502)

        def log_message(self, *a):
            pass

    return Handler


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--port', help='FPGA COM port. Omit to compute on the CPU.')
    p.add_argument('--dual', action='store_true', help='Enable state sync for the inference_dual bitstream.')
    p.add_argument('--poll-ms', type=int, default=100, help='Dual-control poll interval (default 100 ms).')
    p.add_argument('--http', type=int, default=8000, help='HTTP port (default 8000)')
    args = p.parse_args()
    if args.dual and not args.port:
        p.error('--dual requires --port')
    if not 0 < args.poll_ms <= 60000:
        p.error('--poll-ms must be 1 through 60000')
    session = SerialSession(args.port, dual=args.dual, poll_interval=args.poll_ms / 1000) if args.port else None
    where = f'FPGA {args.port}' if args.port else 'CPU'
    print(f'Demo at http://localhost:{args.http}  (computing on {where})')
    try:
        with ThreadingHTTPServer(('127.0.0.1', args.http), make_handler(args.port, session)) as srv:
            srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        if session:
            session.close()


if __name__ == '__main__':
    main()
