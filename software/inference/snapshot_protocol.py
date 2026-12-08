"""Version 1 UART state and configuration messages for Mode A."""
import binascii
import struct

from run_inference import validate

READ_STATE = 1
UPDATE_CONFIG = 2
REPLY_HEADER = b'\x6d\xa5'
REPLY_LENGTH = 69
PAYLOAD = struct.Struct('<BBBIII4bB4bB4i3iB3H')
STATUS = {
    1: 'Unsupported FPGA protocol version', 2: 'Unsupported FPGA command',
    3: 'Invalid command length', 4: 'PC Control is unavailable or a handoff is pending',
    5: 'Inference is busy', 6: 'FPGA configuration revision changed', 7: 'Invalid matrix engine',
}


class ProtocolError(ValueError):
    pass


def uint32(value):
    if type(value) is not int or not 0 <= value <= 0xffffffff:
        raise ValueError('Expected an unsigned 32-bit revision')
    return value


def check_engine(engine):
    if type(engine) is not int or engine not in (0, 1, 2):
        raise ValueError('Engine must be 0, 1 or 2')
    return engine


def request(sequence, opcode=READ_STATE, *, revision=None, engine=None, inputs=None):
    if opcode == READ_STATE:
        payload = b''
    elif opcode == UPDATE_CONFIG:
        payload = struct.pack('<IB4b', uint32(revision), check_engine(engine), *validate(inputs))
    else:
        raise ValueError('Unknown request opcode')
    body = struct.pack('<BBHB', 1, opcode, sequence, len(payload)) + payload
    return b'\xa5\x6d' + body + struct.pack('<H', binascii.crc_hqx(body, 0xffff))


def decode(frame, *, sequence=None, opcode=None):
    if len(frame) != REPLY_LENGTH or frame[:2] != REPLY_HEADER:
        raise ProtocolError('Invalid FPGA response header or size')
    version, command, echo, length = struct.unpack_from('<BBHB', frame, 2)
    if version != 1 or length != PAYLOAD.size or command not in (READ_STATE, UPDATE_CONFIG):
        raise ProtocolError('Invalid FPGA response version, opcode or payload length')
    if binascii.crc_hqx(frame[2:-2], 0xffff) != int.from_bytes(frame[-2:], 'little'):
        raise ProtocolError('Invalid FPGA response CRC')
    if (sequence is not None and echo != sequence) or (opcode is not None and command != opcode):
        raise ProtocolError('FPGA response does not match the request')
    fields = PAYLOAD.unpack(frame[7:-2])
    status, flags, error, state_revision, config_revision, result_id = fields[:6]
    if status:
        if status not in STATUS or (command == READ_STATE and status > 3) or any(fields[1:]):
            raise ProtocolError('Invalid FPGA error response')
        return echo, command, {'status': status}
    present, current = bool(flags & 8), bool(flags & 16)
    engine, result_engine, decision = fields[10], fields[15], fields[23]
    if flags & 0xc0 or engine > 3 or (current and not present) or (
            present and (result_engine > 2 or decision > 2)):
        raise ProtocolError('Invalid FPGA snapshot fields')
    return echo, command, {
        'status': status,
        'board_active': bool(flags & 1), 'handoff_pending': bool(flags & 2),
        'busy': bool(flags & 4), 'result_present': present, 'result_current': current,
        'board_requested': bool(flags & 32), 'last_error': error,
        'state_revision': state_revision, 'config_revision': config_revision,
        'result_id': result_id, 'inputs': list(fields[6:10]), 'engine': engine,
        'result_inputs': list(fields[11:15]), 'result_engine': result_engine,
        'hidden': list(fields[16:20]), 'scores': list(fields[20:23]), 'decision': decision,
        'cycles': fields[24], 'cycles_l1': fields[25], 'cycles_l2': fields[26],
    }
