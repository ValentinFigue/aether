#!/usr/bin/env python3
"""Run a command under a pty — tests/pty.py.

A manual-trust launch is refused without a TTY, so the trust tests have to
give `murmuration next` a real one. pty.fork is the whole trick: the child
runs with the pty slave as its stdin/stdout, so `[ -t 0 ]` is true and the
attached session it starts shares the terminal like a user's would.

Usage: pty.py VAR=VAL ... -- command arg ...
"""
import os
import pty
import sys

argv = sys.argv[1:]
sep = argv.index("--")
env_pairs = argv[:sep]
command = argv[sep + 1:]

pid, fd = pty.fork()
if pid == 0:
    for pair in env_pairs:
        key, value = pair.split("=", 1)
        os.environ[key] = value
    os.execvp(command[0], command)

output = b""
try:
    while True:
        chunk = os.read(fd, 4096)
        if not chunk:
            break
        output += chunk
except OSError:
    pass
os.close(fd)
_, status = os.waitpid(pid, 0)
sys.stdout.buffer.write(output)
sys.stdout.buffer.flush()
sys.exit(os.WEXITSTATUS(status) if os.WIFEXITED(status) else 1)
