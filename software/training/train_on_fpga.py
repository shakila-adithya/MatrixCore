"""Tells the FPGA to train, reads the weights back and checks them against the Python model. The website server also uses its helpers.

    python software/training/train_on_fpga.py              # Python model only
    python software/training/train_on_fpga.py --port COM5  # the real board"""
import argparse
import struct
import sys
import time
from functools import reduce
from operator import xor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'software' / 'inference'))
sys.path.insert(0, str(ROOT / 'training' / 'fpga_trainer_model'))
import run_inference as nc          # noqa: E402  quantize_features, NEW_SAMPLE
import fixed_point_trainer as fp    # noqa: E402  the integer model of the chip

# every message starts with two fixed bytes, then a command number (same codes as in trainer_controller.v)
REQUEST_HEADER = b'\xA5\x7C'
RESPONSE_HEADER = b'\x7C\xA5'
CMD_TRAIN, CMD_STATUS, CMD_CLASSIFY, CMD_DUMP, CMD_PANEL, CMD_NACK = 0x01, 0x02, 0x03, 0x04, 0x05, 0xFF
CMD_LOAD_FIRST, WORD_COUNT, CMD_INFER_FIRST = 0x10, 15, 0x20
# how many data bytes each reply carries
PAYLOAD_LENGTH = {CMD_TRAIN: 1, CMD_STATUS: 5, CMD_CLASSIFY: 13, CMD_DUMP: 84, CMD_PANEL: nc.PANEL_PAYLOAD, CMD_NACK: 2}
PAYLOAD_LENGTH.update({CMD_LOAD_FIRST + i: 1 for i in range(WORD_COUNT)})
PAYLOAD_LENGTH.update({CMD_INFER_FIRST + e: 36 for e in range(3)})
# why the board may refuse a command
REASONS = {1: 'the chip is busy', 2: 'the chip has not been trained yet',
           3: 'the 8-bit network is not loaded (train first)'}


def checksum(data):
    """XOR of all the bytes, used to spot damaged messages."""
    return reduce(xor, data, 0)


def request(cmd, args=b'\x00\x00\x00\x00'):
    """Build a complete message for the board: start bytes, command, 4 argument bytes, checksum."""
    if len(args) != 4:
        raise ValueError('a request carries exactly four argument bytes')
    body = bytes([cmd]) + bytes(args)
    return REQUEST_HEADER + body + bytes([checksum(body)])


def train_request(seed, epochs):
    """Message that starts training."""
    return request(CMD_TRAIN, struct.pack('<HH', seed, epochs))


def classify_request(x):
    """Message that asks the trained chip to classify one flower."""
    return request(CMD_CLASSIFY, struct.pack('<4b', *nc.validate(list(x))))


def param_words(model):
    """Pack the 8-bit network into the 15 four-byte words that get loaded (the order matches nn_inference_core)."""
    l1, l2 = model['layer1'], model['layer2']
    words = [struct.pack('<4b', *row) for row in l1['weights']]
    words += [struct.pack('<i', b) for b in l1['bias']]
    words.append(struct.pack('<I', l1['shift']))
    words += [struct.pack('<4b', *row) for row in l2['weights'][:3]]
    words += [struct.pack('<i', b) for b in l2['bias']]
    assert len(words) == WORD_COUNT
    return words


def load_requests(model):
    """The messages that load the 8-bit network into the board's matrix engines."""
    return [request(CMD_LOAD_FIRST + i, w) for i, w in enumerate(param_words(model))]


def infer_request(engine, x):
    """Message that runs one flower on a chosen matrix engine."""
    if engine not in (0, 1, 2):
        raise ValueError('engine must be 0 (sequential), 1 (parallel) or 2 (systolic)')
    return request(CMD_INFER_FIRST + engine, struct.pack('<4b', *nc.validate(list(x))))


def panel_request():
    """Message that asks what the board's buttons did."""
    return request(CMD_PANEL)


def decode_infer(payload):
    """Unpack the matrix engine's reply: inner values, scores, winner, engine and clock cycles."""
    v = struct.unpack('<4i3iBBHHH', payload)
    return {'hidden': list(v[0:4]), 'scores': list(v[4:7]), 'decision': v[7], 'engine': v[8],
            'cycles': v[9], 'cycles_l1': v[10], 'cycles_l2': v[11]}


def parse_response(packet):
    """Check a whole reply (start bytes, length, checksum) and return its command and data."""
    if len(packet) < 5 or packet[:2] != RESPONSE_HEADER:
        raise ValueError('Invalid response header')
    cmd = packet[2]
    payload = packet[3:-1]
    if PAYLOAD_LENGTH.get(cmd) != len(payload):
        raise ValueError(f'Unexpected payload length {len(payload)} for command {cmd:02X}')
    if checksum(packet[2:-1]) != packet[-1]:
        raise ValueError('Invalid response checksum')
    return cmd, payload


def decode_status(payload):
    """Unpack the status reply: still working?, trained?, which round, and the correct counts."""
    flags, epoch, train_hits, test_hits = struct.unpack('<BHBB', payload)
    return {'working': bool(flags & 1), 'trained': bool(flags & 2),
            'epoch': epoch, 'train_hits': train_hits, 'test_hits': test_hits}


def decode_classify(payload):
    """Unpack the classify reply: the three scores and the winning species."""
    *sums, species = struct.unpack('<3iB', payload)
    return {'acc2': sums, 'decision': species}


def decode_dump(payload):
    """Unpack the learned weights and biases sent by the board."""
    v = struct.unpack('<16h4i12h3i', payload)
    return {'w1': [list(v[i:i + 4]) for i in range(0, 16, 4)], 'b1': list(v[16:20]),
            'w2': [list(v[20 + i:24 + i]) for i in range(0, 12, 4)], 'b2': list(v[32:35])}


class Board:
    """The serial cable connection to the board."""
    def __init__(self, port, baud=115200):
        import serial  # pyserial is only needed for the physical board
        self.conn = serial.Serial(port, baudrate=baud, timeout=0.2, write_timeout=2)
        self.conn.reset_input_buffer()

    def close(self):
        self.conn.close()

    def _read(self, count, deadline):
        # keep reading until we have all the bytes or time runs out
        buf = bytearray()
        while len(buf) < count and time.monotonic() < deadline:
            buf.extend(self.conn.read(count - len(buf)))
        if len(buf) != count:
            raise TimeoutError(f'Received {len(buf)}/{count} bytes. Check the port, the bitstream '
                               '(it must be the training one) and that you pressed CPU RESET.')
        return bytes(buf)

    def call(self, packet):
        """Send one message and return the board's reply (or raise an error if it refuses)."""
        self.conn.write(packet)
        self.conn.flush()
        deadline = time.monotonic() + 3
        head = self._read(3, deadline)
        length = PAYLOAD_LENGTH.get(head[2])
        if length is None:
            raise ValueError(f'Unknown response command {head[2]:02X}')
        cmd, payload = parse_response(head + self._read(length + 1, deadline))
        if cmd == CMD_NACK:
            raise RuntimeError(f'Command {payload[0]:02X} refused: {REASONS.get(payload[1], payload[1])}')
        return cmd, payload


def species_name(model, index):
    """Number plus name, like '1 (versicolor)'."""
    return f"{index} ({model['classes'][index]})"


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('--port', help='FPGA COM port, e.g. COM5. Omit to run the Python model of the chip.')
    p.add_argument('--seed', type=lambda s: int(s, 0), default=fp.DEFAULT_SEED, help='random start (16 bits)')
    p.add_argument('--epochs', type=int, default=fp.DEFAULT_EPOCHS)
    p.add_argument('--measurements', nargs=4, type=float, metavar='CM',
                   help='flower to classify afterwards (default: the made-up new sample)')
    args = p.parse_args()
    if not 0 < args.seed < 65536 or not 0 < args.epochs < 65536:
        p.error('seed and epochs must be between 1 and 65535')

    # get the flower and the data ready
    model = nc.load_model()
    flower = args.measurements or nc.NEW_SAMPLE
    x = nc.quantize_features(flower, model)
    known = nc.is_in_dataset(flower)
    split = fp.load_split(model)
    train_set, test_set = split

    # first train the Python copy of the chip, to know what the right answer should be
    print(f'Python model of the chip: training from scratch, seed {args.seed:#06x}, {args.epochs} epochs ...')
    expected = fp.train(args.seed, args.epochs, split)
    e_train, e_test = fp.accuracy(expected, train_set)[0], fp.accuracy(expected, test_set)[0]
    e_class = fp.forward(expected, x)
    print(f'  model: {e_train}/{len(train_set)} training flowers right, {e_test}/{len(test_set)} test flowers right')

    if not args.port:
        print(f'Flower {flower} cm (in the data set: {"yes" if known else "no"}), inputs {x}')
        print('  model says species', species_name(model, e_class['decision']), 'sums', e_class['acc2'])
        print('(Add --port COMx to do this on the board.)')
        return

    # now do the same on the real board and compare
    board = Board(args.port)
    try:
        print(f'FPGA: TRAIN seed {args.seed:#06x}, {args.epochs} epochs')
        board.call(train_request(args.seed, args.epochs))
        start = time.perf_counter()
        # keep asking the board for its progress until it says it is finished
        while True:
            status = decode_status(board.call(request(CMD_STATUS))[1])
            print(f'\r  epoch {status["epoch"]}/{args.epochs}', end='', flush=True)
            if not status['working']:
                break
            time.sleep(0.01)
        print(f'\n  done in {time.perf_counter() - start:.2f} s (includes the UART polling)')
        print(f'  chip: {status["train_hits"]}/{len(train_set)} training flowers right, '
              f'{status["test_hits"]}/{len(test_set)} test flowers right '
              f'({status["test_hits"] / len(test_set):.1%} on flowers it never saw)')

        # read the learned weights back and compare them with the Python copy
        learned = decode_dump(board.call(request(CMD_DUMP))[1])
        same_weights = learned == expected
        print('  weights read back from the chip:', 'identical to the Python model' if same_weights else 'DIFFERENT from the Python model')

        # classify the flower on the chip and compare with the Python copy
        got = decode_classify(board.call(classify_request(x))[1])
        print(f'Flower {flower} cm (in the data set: {"yes" if known else "no"}), inputs {x}')
        print('  chip says species', species_name(model, got['decision']), 'sums', got['acc2'])
        print('  model says species', species_name(model, e_class['decision']), 'sums', e_class['acc2'])
        ok = (same_weights and got['acc2'] == e_class['acc2'] and got['decision'] == e_class['decision']
              and status['train_hits'] == e_train and status['test_hits'] == e_test)
        if not ok:
            raise SystemExit('FAIL: the chip differs from the Python model')
        print('PASS: the chip trained itself and matches the Python model exactly')
    finally:
        board.close()


if __name__ == '__main__':
    main()
