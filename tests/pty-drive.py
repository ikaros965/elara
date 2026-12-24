#!/usr/bin/env python3
# pty-drive.py <none|hangup|ctrlc|term> <log> <marker> <command...> — run a command on a real pseudo-terminal for the
# rollback tests. When <marker> appears: hangup = close the terminal, ctrlc = type Ctrl-C, term = SIGTERM.
# Exits with the command's exit code (128+n if a signal killed it, 99 on a 120 s timeout).
import os, pty, select, signal, sys, time
how, log, marker, cmd = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
pid, fd = pty.fork()
if pid == 0: os.execvp(cmd[0], cmd)
out = open(log, "wb"); end = time.time() + 120; acted = how == "none"; status = None
while time.time() < end:
    if fd is not None and select.select([fd], [], [], 0.05)[0]:
        try: d = os.read(fd, 65536)
        except OSError: d = b""
        if d: out.write(d); out.flush()
        else: os.close(fd); fd = None
    elif fd is None: time.sleep(0.05)
    if not acted and os.path.exists(marker):
        time.sleep(0.3); acted = True
        if how == "hangup": os.close(fd); fd = None
        elif how == "ctrlc": os.write(fd, b"\x03")
        elif how == "term": os.kill(pid, signal.SIGTERM)
    p, st = os.waitpid(pid, os.WNOHANG)
    if p:
        status = st
        while fd is not None and select.select([fd], [], [], 0.2)[0]:
            try: d = os.read(fd, 65536)
            except OSError: break
            if not d: break
            out.write(d)
        break
if status is None: os.kill(pid, signal.SIGKILL); os.waitpid(pid, 0); print("timeout"); sys.exit(99)
if not acted: print("never reached the hang point")
sys.exit(os.WEXITSTATUS(status) if os.WIFEXITED(status) else 128 + os.WTERMSIG(status))
