import json
import socket
import struct
import time

def read_exact(stream, length):
    data = b''
    while len(data) < length:
        chunk = stream.recv(length - len(data))
        if not chunk:
            raise EOFError('closed while waiting for SOCKS reply')
        data += chunk
    return data

def connect_guest(port):
    stream = socket.create_connection(('127.0.0.1', 11080), 1.0)
    try:
        stream.sendall(b'\x05\x01\x00')
        assert read_exact(stream, 2) == b'\x05\x00'
        stream.sendall(b'\x05\x01\x00\x01\x7f\x00\x00\x01' + struct.pack('!H', port))
        reply = read_exact(stream, 10)
        assert reply[:2] == b'\x05\x00', reply
        return stream
    except BaseException:
        stream.close()
        raise

held = []
started = time.monotonic()
result = {}
try:
    # Each outer connection targets the guest's own SOCKS listener, leaving an
    # inner handshake pending for at most its existing ten-second timeout.
    for number in range(64):
        held.append(connect_guest(1080))
    with connect_guest(54680) as control:
        control.sendall(b'GET /status HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n')
        # A stream can split the status line across multiple reads.
        with control.makefile("rb") as response:
            line = response.readline(1024)
        if not line.endswith(b"\r\n") or line.split()[1:2] != [b"401"]:
            raise ValueError("unexpected control response")
        result["control_response"] = line.rstrip().decode("ascii")
    result['outcome'] = 'passed'
except BaseException as exc:
    result['outcome'] = 'failed'
    result['error'] = repr(exc)
finally:
    result['held_connections'] = len(held)
    result['elapsed_seconds'] = round(time.monotonic() - started, 3)
    for stream in held:
        stream.close()
print(json.dumps(result))
if result.get('outcome') != 'passed' or '401' not in result.get('control_response', ''):
    raise SystemExit(1)
