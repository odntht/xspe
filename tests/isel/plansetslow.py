#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""plansetslow.py SRC OUT CMAKE...: XSPE_PLAN_SET=auto (cmake/planset.cmake) on a net that takes the connection and never
answers, and on one that sends a byte a second: the configure step says so and goes on, in seconds."""
import os
import socket
import subprocess
import sys
import threading
import time

src, out, cmake = sys.argv[1], sys.argv[2], sys.argv[3:]
os.makedirs(out, exist_ok=True)
server = socket.create_server(('127.0.0.1', 0))
drip = False


def answer(c):
    try:
        c.recv(4096)
        if drip:
            c.sendall(b'HTTP/1.1 200 OK\r\nContent-Length: 9999\r\n\r\n')
        while True:
            time.sleep(1)
            if drip:
                c.sendall(b'x')
    except OSError:
        pass


def serve():
    while True:
        threading.Thread(target=answer, args=(server.accept()[0],), daemon=True).start()


threading.Thread(target=serve, daemon=True).start()
url = 'http://127.0.0.1:%d' % server.getsockname()[1]
bad = 0
for drip in (False, True):
    t = time.monotonic()
    r = subprocess.run(cmake + ['-DSTEP=1', '-DSRC=' + src, '-DOUT=' + out, '-DXSPE_PLAN_SET_URL=' + url,
                                '-DXSPE_CPU_LEVEL=x86-64-v3', '-P', src + '/tests/isel/plansetauto.cmake'],
                       capture_output=True, text=True)
    took, said = time.monotonic() - t, r.stdout + r.stderr
    # the configure's own limit is 5 s; the rest is for a machine with much to do
    if r.returncode or took > 25 or 'none, every plan is searched here: ' + url not in said:
        bad = 1
        print('FAIL drip=%s: exit %d after %.1f s: %s' % (drip, r.returncode, took, said))
sys.exit(bad or print('OK'))
