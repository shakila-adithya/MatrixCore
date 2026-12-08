"""Single-owner serial session for the Mode A web server."""
from concurrent.futures import Future
from copy import deepcopy
from queue import Empty, Full, Queue
from threading import Event, Lock, Thread
from time import monotonic

import run_inference as legacy
import snapshot_protocol as wire


class LinkError(RuntimeError):
    pass


class Conflict(RuntimeError):
    pass


def open_serial(**settings):
    try:
        import serial
    except ImportError as exc:
        raise LinkError('Install pySerial with software/requirements.txt') from exc
    return serial.Serial(**settings)


class SerialSession:
    def __init__(self, port, *, dual=False, poll_interval=.1, response_timeout=.6,
                 reconnect_interval=.4, serial_factory=open_serial):
        if not 0 < poll_interval <= 60 or min(response_timeout, reconnect_interval) <= 0:
            raise ValueError('Serial intervals must be positive, with polling at most 60 seconds')
        self.port, self.dual = port, dual
        self.poll_interval, self.response_timeout = poll_interval, response_timeout
        self.reconnect_interval, self.serial_factory = reconnect_interval, serial_factory
        self._jobs, self._stop, self._lock = Queue(8), Event(), Lock()
        self._view = {'connection': 'connecting', 'generation': 0, 'snapshot': None, 'error': None}
        self._sequence = 0
        self._buffer = bytearray()
        self._worker = Thread(target=self._work, name='matrixcore-serial', daemon=True)
        self._worker.start()

    def close(self):
        with self._lock:
            self._stop.set()
        self._worker.join()

    def state(self):
        with self._lock:
            return deepcopy(self._view)

    def configure(self, inputs, engine, revision, generation):
        if not self.dual:
            raise Conflict('Configuration updates require the dual-control firmware')
        return self._submit('configure', legacy.validate(inputs)[:], wire.check_engine(engine),
                            wire.uint32(revision), wire.uint32(generation))

    def infer(self, inputs, engine=None, *, revision=None, generation=None):
        if engine is not None:
            wire.check_engine(engine)
        if revision is not None or generation is not None:
            wire.uint32(revision)
            wire.uint32(generation)
        return self._submit('infer', legacy.validate(inputs)[:], engine, revision, generation)

    def _submit(self, operation, inputs, engine, revision, generation):
        future = Future()
        with self._lock:
            if self._stop.is_set() or (self.dual and self._view['connection'] != 'connected'):
                raise LinkError('FPGA is disconnected')
            queued_generation = self._view['generation']
            try:
                self._jobs.put_nowait((future, operation, inputs, engine, revision, generation, queued_generation))
            except Full as exc:
                raise Conflict('Serial request queue is full') from exc
        return future.result()

    def _publish(self, snapshot):
        with self._lock:
            previous = self._view['snapshot']
            # Half-range comparison accepts normal uint32 wrap and detects resets
            # that move the state counter backwards.
            if previous is not None and (
                    (snapshot['state_revision'] - previous['state_revision']) & 0xffffffff) >= 0x80000000:
                self._view['generation'] += 1
            self._view.update(connection='connected', snapshot=snapshot, error=None)

    def _disconnect(self, message):
        with self._lock:
            self._view.update(connection='disconnected', snapshot=None, error=message)

    def _take_frame(self):
        sizes = {wire.REPLY_HEADER: wire.REPLY_LENGTH, legacy.RESPONSE_HEADER: legacy.RESPONSE_LENGTH,
                 legacy.RESPONSE_HEADER_2: legacy.RESPONSE_LENGTH_2}
        while len(self._buffer) >= 2:
            header = bytes(self._buffer[:2])
            size = sizes.get(header)
            if size is None:
                del self._buffer[0]
                continue
            if len(self._buffer) < size:
                return None
            frame = bytes(self._buffer[:size])
            try:
                if header == wire.REPLY_HEADER:
                    decoded = wire.decode(frame)
                else:
                    decoded = (legacy.decode(frame) if header == legacy.RESPONSE_HEADER
                               else legacy.decode_with_cycles(frame))
            except ValueError:
                del self._buffer[0]
                continue
            del self._buffer[:size]
            return header, decoded
        return None

    def _exchange(self, conn, request, expected, *, sequence=None, opcode=None):
        if self._stop.is_set():
            raise LinkError('Serial session is closing')
        if conn.write(request) != len(request):
            raise LinkError('Incomplete serial write')
        deadline = monotonic() + self.response_timeout
        while not self._stop.is_set() and monotonic() < deadline:
            frame = self._take_frame()
            if frame is None:
                self._buffer.extend(conn.read(max(1, min(256, conn.in_waiting))))
                continue
            header, response = frame
            if header != expected:
                continue
            if header != wire.REPLY_HEADER:
                return response
            echo, command, snapshot = response
            if (echo, command) == (sequence, opcode):
                return snapshot
        raise LinkError('No valid FPGA response before the serial deadline')

    def _snapshot(self, conn, opcode=wire.READ_STATE, **configuration):
        self._sequence = (self._sequence + 1) & 0xffff
        return self._exchange(conn, wire.request(self._sequence, opcode, **configuration),
                              wire.REPLY_HEADER, sequence=self._sequence, opcode=opcode)

    def _poll(self, conn):
        snapshot = self._snapshot(conn)
        if snapshot['status']:
            raise LinkError(wire.STATUS[snapshot['status']])
        self._publish(snapshot)
        return snapshot

    def _perform(self, conn, operation, inputs, engine, revision, generation, queued_generation):
        if self.dual:
            if self.state()['generation'] != queued_generation:
                raise Conflict('FPGA reconnected. Refresh the configuration before retrying.')
            snapshot = self._poll(conn)
            actual_generation = self.state()['generation']
            if actual_generation != queued_generation or (
                    generation is not None and generation != actual_generation):
                raise Conflict('FPGA session changed. Refresh the configuration before retrying.')
            if snapshot['board_active'] or snapshot['handoff_pending'] or snapshot['busy']:
                raise Conflict('PC Control is unavailable while the board owns control, is switching, or is busy')
            if revision is not None and revision != snapshot['config_revision']:
                raise Conflict('FPGA configuration revision changed')
            if operation == 'configure':
                applied = self._snapshot(conn, wire.UPDATE_CONFIG, revision=revision, engine=engine, inputs=inputs)
                if applied['status']:
                    self._poll(conn)
                    raise Conflict(wire.STATUS[applied['status']])
                changed = inputs != snapshot['inputs'] or engine != snapshot['engine']
                if (applied['inputs'] != inputs or applied['engine'] != engine or
                        applied['config_revision'] != ((revision + changed) & 0xffffffff)):
                    raise LinkError('FPGA update acknowledgement did not match the request')
                self._publish(applied)
                return self.state()
            if revision is not None and (inputs != snapshot['inputs'] or engine != snapshot['engine']):
                raise Conflict('Run requires the currently committed FPGA configuration')

        start = monotonic()
        packet, reply = ((legacy.request(inputs), legacy.RESPONSE_HEADER) if engine is None else
                         (legacy.request_with_engine(engine, inputs), legacy.RESPONSE_HEADER_2))
        result = self._exchange(conn, packet, reply)
        elapsed = monotonic() - start
        if self.dual:
            self._poll(conn)
        return result, elapsed

    def _work(self):
        conn = None
        next_poll = 0
        try:
            while not self._stop.is_set():
                job = None
                try:
                    if conn is None:
                        conn = self.serial_factory(port=self.port, baudrate=115200, timeout=.025,
                                                   write_timeout=self.response_timeout)
                        conn.reset_input_buffer()
                        self._buffer.clear()
                        with self._lock:
                            self._view['generation'] += 1
                        if not self.dual:
                            with self._lock:
                                self._view.update(connection='connected', error=None)
                    if self.dual and monotonic() >= next_poll:
                        self._poll(conn)
                        next_poll = monotonic() + self.poll_interval
                    delay = max(0, next_poll - monotonic()) if self.dual else .1
                    try:
                        job = self._jobs.get(timeout=min(delay, .1))
                    except Empty:
                        continue
                    future, *args = job
                    try:
                        response = self._perform(conn, *args)
                    except Conflict as exc:
                        future.set_exception(exc)
                    else:
                        future.set_result(response)
                    if self.dual:
                        next_poll = min(next_poll, monotonic() + self.poll_interval)
                except (OSError, LinkError) as exc:
                    self._disconnect(str(exc))
                    if job is not None:
                        job[0].set_exception(LinkError(str(exc) + '. The command outcome may be unknown.'))
                    self._fail_pending()
                    self._close_port(conn)
                    conn = None
                    next_poll = 0
                    self._stop.wait(self.reconnect_interval)
        finally:
            self._disconnect('Serial session closed')
            self._close_port(conn)
            self._fail_pending()

    def _fail_pending(self):
        while True:
            try:
                future, *_ = self._jobs.get_nowait()
            except Empty:
                return
            future.set_exception(LinkError('FPGA disconnected before the request was sent'))

    @staticmethod
    def _close_port(conn):
        if conn is not None:
            try:
                conn.close()
            except OSError:
                pass
