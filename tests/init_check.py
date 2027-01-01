#!/usr/bin/env python3
"""T-INIT: the first process of a container ends when it is told to (src/zzinit.s, D189).

Linux gives the first process of a PID namespace no signal that it has no handler for.  So SIGTERM,
SIGINT and SIGHUP are sent to a command that waits for its file, to a server that is still waiting
for its model, to the server of an embedding model and to that of a language model, which write
their models themselves:
- the program as any process has it: it ends by the signal itself;
- the program as the first process of a namespace (`unshare`): it ends with 128 and the number, and
  the server of a language model with 0 for the two signals http.s has its own handler for;
- the same with the program linked anew, without the question for the number of the process: so the
  handler is tried where a user may open no namespace, and there the check says what it left out;
- a command started with a signal ignored goes on ignoring it;
- and env_start (src/zenv.s, a64/zenv.s) asks for the handlers before anything that takes time: a signal that comes
  earlier is lost, and no run shows that reliably, so this is read.

No model needed; needs NumPy, gguf-py and jinja2, as the two checks whose models it writes.  Usage: init_check.py <build directory> <inferasm>
"""
import os
import re
import signal
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import objtools

if len(sys.argv) != 3:
    sys.exit(__doc__)
import dnchat_check as dn
import embed_check as em

SIGNALS = signal.SIGTERM, signal.SIGINT, signal.SIGHUP
SPACE = ["unshare", "--user", "--map-root-user", "--pid", "--fork", "--kill-child"]
PATIENCE = 20 * float(os.environ.get("CHECK_SLOW", "1"))
ENV = {k: v for k, v in os.environ.items() if not k.startswith(("INFERASM_", "Q4ASM_"))}
checks = failures = 0


def check(ok, what, note=""):
    global checks, failures
    checks += 1
    if not ok:
        failures += 1
        print(f"T-INIT: {what}: {note}", flush=True)


def build(objects, tmp):
    """the program without the question whether it is process 1"""
    text, n = re.subn(r"^    cmp eax, 1\n    jne 1f\n", "", Path("src/zzinit.s").read_text(), flags=re.M)
    if n != 1:
        sys.exit("T-INIT: the question for the number of the process is not once in src/zzinit.s")
    (tmp / "zzinit_any.s").write_text(text)
    sh = objtools.tools(objects)
    sh("as", "--64", "-I", "src", "-o", tmp / "zzinit.o", tmp / "zzinit_any.s")
    sh("ld", "-static", "-e", "env_start", "-o", tmp / "any", *(o for o in sorted(objects.glob("*.o")) if o.name != "zzinit.o"), tmp / "zzinit.o")
    return tmp / "any"


def until(what, ready):
    end = time.monotonic() + PATIENCE
    while not (got := ready()):
        if time.monotonic() > end:
            raise RuntimeError(f"{what}: not within {PATIENCE:g} s")
        time.sleep(0.005)
    return got


def status(before, binary, words, waits, send, ignored=()):
    """starts the program, waits until it waits, sends the signals one by one -> its status, or None where it goes on"""
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]

    def ignore():
        for n in SIGNALS:                       # (what this check itself was started with does not matter)
            signal.signal(n, signal.SIG_IGN if n in ignored else signal.SIG_DFL)
    p = subprocess.Popen([*before, str(binary), *(str(port) if w is None else str(w) for w in words)], stdin=subprocess.DEVNULL,
                         stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=ENV, preexec_fn=ignore)
    try:
        if not waits and b"listening" not in p.stdout.readline():
            raise RuntimeError("no server")
        pid = p.pid
        if before:
            pid = int(until("the first process", Path(f"/proc/{p.pid}/task/{p.pid}/children").read_text).split()[0])
        if waits:                               # (nobody opens the other end of the file: that would let it go on)
            asleep = [0]

            def waiting():
                name, state = re.fullmatch(r"\d+ \((.*)\) (.).*", Path(f"/proc/{pid}/stat").read_text(), re.S).groups()
                asleep[0] = asleep[0] + 1 if name == Path(binary).name[:15] and state == "S" else 0
                return asleep[0] == 10
            until("the program waits for its file", waiting)
        for n in send:
            os.kill(pid, n)
            try:
                return p.wait(0.5 if n in ignored else PATIENCE)
            except subprocess.TimeoutExpired:
                pass
        return None
    finally:
        p.kill()
        p.wait()
        p.stdout.close()


def main():
    objects, binary = Path(sys.argv[1]), os.path.abspath(sys.argv[2])
    if run := re.match(rb'#!/bin/sh\nexec +"([^"]+)"', open(binary, "rb").read(4096)):
        binary = os.fsdecode(run[1])            # (build/a64/run on an ARM machine: a script; what waits has the program's name)
    if objtools.emulated(objects):
        sys.exit(print("T-INIT: NOT RUN: under an emulator the first process is the emulator"))
    with tempfile.TemporaryDirectory() as folder:
        folder = Path(folder)
        changed = build(objects, folder)
        for name, call, only in ("src/zenv.s", "call", ["mov r15, rsp", ".ifndef MACOS"]), ("a64/zenv.s", "bl", ["mov r15, sp"]):
            before = re.search(rf"^env_start:\n(.*?)^    {call} init_signals\b", Path(name).read_text(), re.M | re.S)
            code = before and [l.strip() for l in re.sub(r"(#|//) .*", "", before[1]).split("\n") if l.strip()]
            check(code == only, f"{name}: env_start asks for the handlers first", code)
        fifo = folder / "fifo"
        os.mkfifo(fifo)
        em.model().write(folder / "embed.gguf")
        dn.listed({b"\n": b"O", b"O": b"k", b"k": b"<|im_end|>"}, dn.CHATML).write(folder / "chat.gguf")
        cases = [("a command that waits for its file", ["test-math", fifo], True), ("a server that waits for its model", ["-t", "2", "serve", None, fifo], True),
                 ("the server of an embedding model", ["-t", "2", "serve", None, folder / "embed.gguf"], False),
                 ("the server of a language model", ["-t", "2", "serve", None, folder / "chat.gguf"], False)]
        space = subprocess.run([*SPACE, "true"], capture_output=True).returncode == 0
        ways = [("any process", [], binary, False), ("no question for its number", [], changed, True)] + [("the first process", SPACE, binary, True)] * space
        for what, words, waits in cases:
            for way, before, program, first in ways:
                for n in SIGNALS:
                    own = what.endswith("language model") and n != signal.SIGHUP
                    want = 0 if own else 128 + n if first else -n
                    got = status(before, program, words, waits, [n])
                    check(got == want, f"{what}, {way}, {n.name}", f"status {got}, expected {want}")
        for n in SIGNALS:
            other = signal.SIGTERM if n != signal.SIGTERM else signal.SIGINT
            got = status([], changed, cases[0][1], True, [n, other], ignored=[n])
            check(got == 128 + other, f"{n.name} was ignored at the start, and {other.name} behind it", f"status {got}, expected {128 + other}")
    print(f"T-INIT: {checks - 2} ends of four programs by three signals, {failures} failures; "
          + ("also as the first process of a namespace" if space else "NOT as the first process of a namespace, which this machine does not let a user open"))
    sys.exit(failures != 0)


if __name__ == "__main__":
    main()
