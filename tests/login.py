#!/usr/bin/env python3
"""login.py <name> <password> [--stay SECONDS] [--game HOST:PORT] [--files URL]

Logs a character in to the game, as the client of revision 274 and later does, and prints
what the server answers: 2 is in the game, 3 a wrong password, 5 already in the game. The
character stands there until the program ends. Only Python's own library is needed.
"""

import argparse
import secrets
import socket
import struct
import time
import urllib.request

# The public half of the key that goscape has built in.
N = int(
    "88c38748a58228f7261cdc340b5691d7d0975dee0ecdb717609e6bf971eb3fe7"
    "23ef9d130e4686813739768ad9472eb46d8bfcc042c1a5fcb05e931f632eea5d", 16)
E = 0x81F390B2CF8CA7039EE507975951D5A0B15A87BF8B3F99C966834118C50FD94D


def read(sock, count):
    data = b""
    while len(data) < count:
        more = sock.recv(count - len(data))
        if not more:
            raise SystemExit("the server has closed the connection")
        data += more
    return data


p = argparse.ArgumentParser()
p.add_argument("name")
p.add_argument("password")
p.add_argument("--revision", type=int, default=291)
p.add_argument("--stay", type=float, default=0)
p.add_argument("--game", default="127.0.0.1:43594")
p.add_argument("--files", default="http://127.0.0.1:8080")
a = p.parse_args()

# The client shows that it has the game's files by their checksums.
checksums = urllib.request.urlopen(f"{a.files}/crc", timeout=10).read()[:36]
host, _, port = a.game.rpartition(":")
with socket.create_connection((host, int(port)), timeout=20) as sock:
    sock.sendall(bytes([14, 0]))
    answer = read(sock, 9)
    if answer[8]:
        raise SystemExit(f"turned away with {answer[8]}")
    seed = read(sock, 8)
    secret = b"\x0a" + secrets.token_bytes(8) + seed + struct.pack(">I", 1)
    secret += f"{a.name}\n{a.password}\n".encode("ascii")
    block = pow(int.from_bytes(secret), E, N)
    block = block.to_bytes((block.bit_length() + 7) // 8)
    body = struct.pack(">BHB", 255, a.revision, 0) + checksums + bytes([len(block)]) + block
    sock.sendall(bytes([16, len(body)]) + body)
    print(read(sock, 1)[0], flush=True)
    time.sleep(a.stay)
