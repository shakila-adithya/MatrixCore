"""Older standalone tool: multiplies two 4x4 tables on the CPU, and can also send them to the board to compare."""
import argparse
import json
import struct
import time
from functools import reduce
from operator import xor

N = 4   # table size
# example tables used when none are given
A_DEFAULT = [[1,2,3,4],[-1,0,2,1],[0,1,0,1],[2,-2,1,0]]
B_DEFAULT = [[2,-1,0,1],[1,2,1,0],[0,1,-2,1],[1,0,2,-1]]

def validate(matrix):
    # check it is a 4x4 table of whole numbers from -128 to 127, and return it as one flat list
    if not isinstance(matrix, list) or len(matrix) != N or any(not isinstance(row,list) or len(row)!=N for row in matrix):
        raise ValueError('Expected a 4x4 matrix')
    flat = [v for row in matrix for v in row]
    if any(type(v) is not int or not -128 <= v <= 127 for v in flat):
        raise ValueError('Inputs must be signed integers from -128 to 127')
    return flat

def reference(a,b):
    # the correct answer, worked out on the CPU
    validate(a); validate(b)
    return [[sum(a[i][k]*b[k][j] for k in range(N)) for j in range(N)] for i in range(N)]

def checksum(payload):
    # XOR of all bytes, to spot damaged messages
    return reduce(xor,payload,0)

def request(a,b):
    # build the message for the board: start bytes, the 32 numbers, checksum
    payload = struct.pack('<32b',*(validate(a)+validate(b)))
    return b'\xA5\x5A'+payload+bytes([checksum(payload)])

def decode(packet):
    # check the board's reply and turn it back into a 4x4 table
    if len(packet)!=67 or packet[:2]!=b'\x5A\xA5':
        raise ValueError('Invalid response length or header')
    payload=packet[2:-1]
    if checksum(payload)!=packet[-1]:
        raise ValueError('Invalid response checksum')
    vals=struct.unpack('<16i',payload)
    return [list(vals[i:i+N]) for i in range(0,N*N,N)]

def transact(port,a,b,baud=115200):
    # send the tables to the board, wait for the reply and time it
    import serial
    with serial.Serial(port,baudrate=baud,timeout=0.1,write_timeout=2) as conn:
        conn.reset_input_buffer()
        start=time.perf_counter()
        conn.write(request(a,b)); conn.flush()
        deadline=time.monotonic()+3
        buf=bytearray()
        while len(buf)<67 and time.monotonic()<deadline:
            buf.extend(conn.read(67-len(buf)))
        elapsed=time.perf_counter()-start
    if len(buf)!=67:
        raise TimeoutError(f'Received {len(buf)}/67 bytes. Check port, bitstream, baud and reset.')
    return decode(bytes(buf)), elapsed

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--port',help='FPGA COM port, e.g. COM5. Omit for software-only calculation.')
    p.add_argument('--input',help='JSON file with A and B matrices')
    p.add_argument('--relu',action='store_true',help='Apply ReLU on host to demonstrate a small integer neural layer')
    args=p.parse_args()
    a,b=A_DEFAULT,B_DEFAULT
    if args.input:
        with open(args.input,encoding='utf-8') as f: data=json.load(f)
        a,b=data['A'],data['B']
    expected=reference(a,b)   # the CPU's answer
    print('A:',a,'\nB:',b,'\nCPU reference:',expected)
    result=expected
    # with a board: get its answer and compare it with the CPU's
    if args.port:
        result,elapsed=transact(args.port,a,b)
        print('FPGA result:',result)
        print(f'UART round-trip: {elapsed*1000:.3f} ms (not core compute latency)')
        if result!=expected: raise SystemExit('FAIL: FPGA result differs from CPU reference')
        print('PASS: FPGA result matches CPU reference')
    else: print('Software reference only; FPGA not tested.')
    if args.relu: print('Host ReLU output:',[[max(0,v) for v in row] for row in result])

if __name__=='__main__': main()
