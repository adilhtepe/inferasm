#!/usr/bin/env python3
"""T-INSTALL: deploy/install, the installer of the systemd user service.

The program runs in a directory of its own with a home of its own, stand-ins for
`systemctl`, `loginctl` and `journalctl` first in PATH, a stand-in for the engine, model
files that are a GGUF header and a hole, and a /proc and /sys written here.  The stand-in
for systemctl keeps the units of one directory, each by its name, as systemd does where the
installer depends on it: it loads the unit files, and the files beside them, at
`daemon-reload` only, starts what the last ExecStart says, starts a process that fails
again, and refuses the fifth start until `reset-failed`; it knows units of a second
directory, enables and disables only a unit that has a file, and can take its time over a
stop, which then goes on when the one who asked for it is gone.  Asked is:

- the choices: whether the engine copies the weights, -P, -c, -s, the times, against
  numbers worked out by hand; the name and the header of the file of kept conversations
  against a second calculation; the constants the installer repeats against src/;
- that `plan`, every refusal (each named below) and a model the engine refuses leave the
  directory tree and the service as they were;
- installing, changing and going back: the commands given, the release directories, the
  unit before byte for byte, a new server that ends at once, ends later, never answers, is
  another program or names another model, commands that fail, units written by hand (a %h,
  a program started through another), output that nobody reads, two runs at once, and an
  installer that is gone before, at or after any of its renames, on the way back too;
- which build `plan` and `status` name, of programs that say it and that do not;
- an installation of before D107, when the program was q4asm (the unit q4asm.service, the
  directories ~/.local/lib/q4asm and ~/.local/state/q4asm): that `plan` names it and changes
  nothing; that `apply` moves it, with the options of its command line where no model is
  named (of the process, of the unit, of a file beside it that replaces the line) and with
  an option that is given before the one carried; what cannot be carried and is refused;
  that its directories stay as they were, byte for byte, and its conversations go on where
  they lie; the way back to it and forth again; a new server that fails; the same with the
  installer gone at any rename or removal, there and back, and `rollback` from what that
  leaves; two units in place;
- what the review of that move found: an installer that gets SIGINT, SIGTERM or SIGHUP
  while the old service stops, and before and after the new start is asked for; a service
  that could not be brought back (its unit elsewhere, gone, a link without an end, masked),
  two units of which none is in use, and the lock of the installer of before D107, all
  refused before anything is stopped; a signal to the whole process group of the installer,
  as a terminal sends it, and again on the way back; a command that fails on the way back,
  which has to be named; two units before in `previous`; a new service that
  cannot be stopped; lines that are carried (quotes, %%, -s, -L, -k without -K, the
  variables in systemd's order) and that are not (a program that starts the engine, other
  variables, a file of them, a % or $ in a unit that does not run, a path without its
  directory); a file of -k that is of other model files or not written yet;
- the line of options and the listing with the real program, which must take them, and
  must refuse the model file, which has no metadata.

What this cannot show: that systemd takes the unit and does what the stand-in does, which
holds for its answers to `enable` and `disable` without a unit file and for a stop whose
asker is gone as well.  No model, no systemd, no root, no network but 127.0.0.1.

Usage: install_check.py <inferasm> [<installer>]    (deploy/install beside tests/ otherwise)
"""
import ctypes
import fcntl
import importlib.machinery
import importlib.util
import json
import os
import random
import re
import shutil
import signal
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
INSTALLER = os.path.join(HERE, "..", "deploy", "install")
GIB, MIB = 1 << 30, 1 << 20
failures = checks = 0
counting = threading.Lock()


def load(path):
    sys.dont_write_bytecode = True
    loader = importlib.machinery.SourceFileLoader("inferasm_install", path)
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader("inferasm_install", loader))
    loader.exec_module(module)
    return module


# How the program is started below: `install_check.py --run <directory> <installer> <words>`.
# The places of /proc and /sys, the free space and a failing rename come from here, so the
# installer itself has no switch for tests.
def run_installer(world, path, words):
    m = load(path)
    m.PROC, m.SYS = world + "/proc", world + "/sys"
    if os.path.exists(world + "/free"):
        m.free_bytes = lambda path: int(open(world + "/free").read())
    if os.path.exists(world + "/rename"):
        how, count = open(world + "/rename").read().split()
        left, replace = [int(count)], os.replace

        def failing(a, b):
            left[0] -= 1
            if left[0] == 0 and how == "fail":
                raise OSError(5, "Input/output error", b)
            if left[0] == 0 and how == "before":
                os._exit(99)
            replace(a, b)
            if left[0] == 0:
                os._exit(99)
        os.replace = failing
        remove = os.remove

        def removing(a):                # a file that is taken away is a step of the same kind
            left[0] -= 1
            if left[0] == 0 and how == "fail":
                raise OSError(5, "Input/output error", a)
            if left[0] == 0 and how == "before":
                os._exit(99)
            remove(a)
            if left[0] == 0:
                os._exit(99)
        os.remove = removing
    # The installer is started as from a terminal: no signal is turned off, whatever started
    # this check (a job in the background ignores SIGINT), but for SIGHUP where the file
    # nohup says so.
    signal.signal(signal.SIGINT, signal.default_int_handler)
    signal.signal(signal.SIGTERM, signal.SIG_DFL)
    signal.signal(signal.SIGHUP, signal.SIG_IGN if os.path.exists(world + "/nohup") else signal.SIG_DFL)
    sys.argv = [path, *words]
    sys.exit(m.main(words))


ENGINE = r'''#!@PYTHON@ -IS
# stand-in for inferasm; @NOTE@
import os, struct, sys, time
W, MODE, KEPT, MANY, a = "@WORLD@", "@MODE@", @KEPT@, @MANY@, sys.argv[1:]
def end(text):
    sys.stderr.write(text + "\n"); sys.exit(1)
USAGE = "usage: inferasm [-t <n>] [-s <n>]" + (" [-c <kept conversations, 1 to 16>]" if KEPT else "") + (" [-R <requests at a time, 1 to 4>]" if MANY else "") + " [-k <file>] <command>"
if not a: end(USAGE)
if a == ["env"]:
    if MODE == "old": end(USAGE)
    print(open(W + "/env").read(), end=""); sys.exit()
o = {}
while a and a[0].startswith("-"):
    n = 0 if a[0] == "-P" else 2 if a[0] == "--lora-scaled" else 1
    if a[0] == "-c" and not KEPT or a[0] == "-R" and not MANY: end(USAGE)
    o[a[0]] = a[1:1 + n]; a = a[1 + n:]
if a[0] == "test-exp":
    sys.stdout.write("x" * 72004)
elif a[0] == "list":
    for path in a[1:]:
        with open(path, "rb") as f: h = f.read(1 << 20)
        if h[:4] != b"GGUF": end("inferasm: not a GGUF version 3 file")
        n, at = struct.unpack_from("<Q", h, 8)[0], 24
        for _ in range(n):
            l = struct.unpack_from("<Q", h, at)[0]; name = h[at + 8:at + 8 + l].decode(); at += 8 + l
            d = struct.unpack_from("<I", h, at)[0]; dims = struct.unpack_from("<%dQ" % d, h, at + 4); at += 4 + 8 * d
            kind, off = struct.unpack_from("<IQ", h, at); at += 12
            print(name, kind, ",".join(map(str, dims)), off, sep="\t")
elif a[0] == "render":
    if MODE == "changes": open(W + "/ids.txt", "a").write("9\n")
    if MODE == "refuses": end("inferasm: a token id in the -F file is not in the vocabulary")
    print("<|im_start|>user\n" + open(a[1]).read())
elif a[0] == "serve":
    import socket
    if MODE == "crash": end("inferasm: cannot listen on that port")
    if MODE == "late": time.sleep(1.2)
    if MODE == "later": time.sleep(8)
    if MODE == "dies": time.sleep(1); end("inferasm: out of memory")
    if MODE == "hang": time.sleep(600)
    s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", int(a[1]))); s.listen(16)
    while True:
        c, _ = s.accept(); r = c.recv(4096)
        b = b'{"status":"ok"}' if b"/health" in r else b'{"data":[{"id":"%s"}]}' % (b"other" if MODE == "other" else b"qwen4-35b-a3b")
        c.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n" % len(b) + b); c.close()
'''

SYSTEMCTL = r'''#!@PYTHON@ -IS
# stand-in for systemctl --user: the units of one directory, each with a state of its own,
# and those of a second directory (elsewhere) that systemd would read after it
import fcntl, json, os, re, signal, subprocess, sys, time
W = "@WORLD@"
UNITS = "@UNITS@"
ELSE = W + "/elsewhere"
a = sys.argv[1:]
if a[:1] != ["--user"]: sys.exit("not --user")
a = a[1:]
lock = open(W + "/state.lock", "w"); fcntl.flock(lock, fcntl.LOCK_EX)     # (a stop that goes on, below)
open(W + "/log", "a").write(" ".join(a[:1] if a[0] == "show" else a) + "\n")
if os.path.exists(W + "/no-manager"): sys.exit("Failed to connect to user scope bus")
units = {}
if os.path.exists(W + "/state"): units = json.load(open(W + "/state"))
def unit(name):
    s = {"loaded": None, "enabled": False, "pid": 0, "restarts": 0, "starts": 0, "active": "inactive", "result": "success", "path": ""}
    s.update(units.get(name, {})); units[name] = s
    return s
def save(): json.dump(units, open(W + "/state", "w"))
def file_of(name):                  # where the unit's file is, or None
    for path in (UNITS + "/" + name, ELSE + "/" + name):
        if os.path.lexists(path): return path if os.path.exists(path) else None
def words(line):                    # systemd's words: "..." and \, then %%, %h and $$; what
                                    # another % or a single $ would become is left out here
    out, word, quoted, i = [], None, False, 0
    while i < len(line):
        ch = line[i]
        if ch == "\\": word = (word or "") + line[i + 1]; i += 1
        elif ch == '"': quoted = not quoted; word = word or ""
        elif ch == " " and not quoted:
            if word is not None: out.append(word); word = None
        else: word = (word or "") + ch
        i += 1
    if word is not None: out.append(word)
    out = [re.sub("%(.?)", lambda m: {"%": "%", "h": os.environ["HOME"]}.get(m[1], ""), w) for w in out]
    return [re.sub(r"\$(\$|\w*)", lambda m: "$" if m[1] == "$" else "", w) for w in out]
def alive(pid):
    try: return open("/proc/%d/stat" % pid).read().rsplit(")", 1)[1].split()[0] != "Z"
    except OSError: return False
def spawn(s):
    s["starts"] += 1
    if s["starts"] > 4:
        s.update(active="failed", result="start-limit-hit", pid=0); return False
    line = [l[10:] for l in s["loaded"].splitlines() if l.startswith("ExecStart=")][-1]
    cmd = words(line)
    p = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=open(W + "/journal", "a"), stderr=subprocess.STDOUT, start_new_session=True)
    s.update(active="active", result="success", pid=p.pid)
    open(W + "/pids", "a").write("%d\n" % p.pid)
    d = W + "/proc/%d" % p.pid
    os.makedirs(d)
    # A program that starts the engine in its own place (env, numactl): the process shows
    # the engine's line without the words of that program, as many as the file says.
    if os.path.exists(W + "/wrapper"): cmd = cmd[int(open(W + "/wrapper").read()):]
    exe = os.path.realpath(cmd[0])
    if os.path.exists(W + "/exe"): exe = open(W + "/exe").read()
    os.symlink(exe, d + "/exe")
    open(d + "/comm", "w").write(os.path.basename(cmd[0])[:15] + "\n")     # the name of the program, as the kernel has it
    open(d + "/cmdline", "w").write("\0".join(cmd) + "\0")
    return True
def kill(s):
    if s["pid"] and alive(s["pid"]):
        os.kill(s["pid"], signal.SIGKILL)
        while alive(s["pid"]): pass
    if s["pid"]:
        import shutil; shutil.rmtree(W + "/proc/%d" % s["pid"], ignore_errors=True)
    s["pid"] = 0
for name in list(units):
    s = unit(name)
    if s["pid"] and not alive(s["pid"]):    # it ended by itself: Restart=on-failure
        kill(s); s["result"] = "exit-code"
        if os.path.exists(W + "/restart-sec"): s["active"] = "activating"   # (it waits for its next start)
        elif spawn(s): s["restarts"] += 1
        save()
if os.path.exists(W + "/fail"):             # lines "<command> <times>" or "<command>:<unit> <times>"
    fails = [line.split() for line in open(W + "/fail")]
    for f in fails:
        if f[0] in (a[0], ":".join(a[:2])) and int(f[1]) > 0:
            f[1] = str(int(f[1]) - 1)
            open(W + "/fail", "w").write("\n".join(" ".join(f) for f in fails)); sys.exit("Failed: Connection timed out")
if os.path.exists(W + "/slow"):             # "<command> <seconds>": once, and the file slowing tells that it has begun
    what, seconds = open(W + "/slow").read().split()
    if a[0] == what:
        os.remove(W + "/slow"); open(W + "/slowing", "w").close(); time.sleep(float(seconds))
if a[0] == "show":
    s = unit(a[1])                          # (asking leaves no unit behind: nothing is saved)
    there = s["loaded"] is not None
    first = a[1] == "@NAME@"                # the files masked and dropins are about the unit of the name of now
    beside = W + ("/dropins" if first else "/dropins-" + a[1])
    masked = first and os.path.exists(W + "/masked") or os.path.exists(W + "/masked-" + a[1])
    for k, v in dict(LoadState="masked" if masked else "loaded" if there else "not-found", ActiveState=s["active"], SubState="running" if s["pid"] else "auto-restart" if s["active"] == "activating" else "dead",
                     UnitFileState="enabled" if s["enabled"] else "disabled" if there else "", MainPID=s["pid"], NRestarts=s["restarts"],
                     Result=s["result"], FragmentPath=s["path"] if there else "",
                     DropInPaths=open(beside).read() if os.path.exists(beside) else "",
                     ControlGroup="/unit" if s["pid"] else "").items(): print("%s=%s" % (k, v))
    sys.exit()
elif a[0] == "daemon-reload":
    for name in set(units) | {n for d in (UNITS, ELSE) for n in (os.listdir(d) if os.path.isdir(d) else []) if n.endswith(".service")}:
        path = file_of(name)
        text = open(path, errors="replace").read() if path else None
        beside = UNITS + "/" + name + ".d"
        for more in sorted(os.listdir(beside)) if text is not None and os.path.isdir(beside) else []:
            if more.endswith(".conf"): text += "\n" + open(beside + "/" + more, errors="replace").read()     # (the last ExecStart counts)
        unit(name).update(loaded=text, path=path or "")
elif a[0] in ("enable", "disable"):
    # systemd works on the unit's file here, loaded or not, and refuses where there is none
    if not file_of(a[1]): sys.exit("Failed to %s unit: Unit file %s does not exist." % (a[0], a[1]))
    unit(a[1])["enabled"] = a[0] == "enable"
elif a[0] == "reset-failed":
    s = unit(a[1])
    s.update(starts=0, restarts=0)
    if s["active"] == "failed": s["active"] = "inactive"
elif a[0] == "stop" and os.path.exists(W + "/slow-stop") and unit(a[1])["pid"]:
    # A service that takes its time to end (the engine writes its conversations first).  As
    # with systemd the stop goes on when the one who asked for it is gone: a process of its
    # own does it, and this one waits for that.
    pid, seconds = unit(a[1])["pid"], float(open(W + "/slow-stop").read())
    fcntl.flock(lock, fcntl.LOCK_UN)
    job = os.fork()
    if job == 0:
        os.setsid()
        null = os.open(os.devnull, os.O_RDWR)
        for fd in (0, 1, 2): os.dup2(null, fd)
        open(W + "/stopping", "w").close()
        time.sleep(seconds)
        try:
            lock = open(W + "/state.lock", "w"); fcntl.flock(lock, fcntl.LOCK_EX)
            units = json.load(open(W + "/state"))
            s = unit(a[1])
            if s["pid"] == pid: kill(s); s["active"] = "inactive"; save()   # (not one that was started since)
        finally: os._exit(0)
    os.waitpid(job, 0)
    sys.exit()
elif a[0] == "stop":
    s = unit(a[1])
    # (one that has a file is loaded for it, without a daemon-reload: tried with systemd 262)
    if s["loaded"] is None and not file_of(a[1]): print("Failed to stop %s: Unit %s not loaded." % (a[1], a[1]), file=sys.stderr); sys.exit(5)
    kill(s); s["active"] = "inactive"
elif a[0] == "restart":
    s = unit(a[1])
    if s["loaded"] is None: sys.exit("Unit not found")
    kill(s)
    if not spawn(s): save(); sys.exit("Start request repeated too quickly")
else: sys.exit("stand-in: " + a[0])
save()
'''

ENV = """processor: AVX
kernels:   avx (qdot.s; kfile.inc for the K blocks if the experts stay in the file)
memory:    {ram} MiB
weights:   decided when a model is loaded, by its size
nodes:     2
threads:   4
cpus:      0 1 | 2 3
"""
MOUNTS = """22 1 8:2 / / rw,relatime shared:1 - ext4 /dev/sda2 rw
30 22 0:40 / @W@/models rw shared:2 - zfs pool/models rw
31 30 8:17 / @W@/models/a\\040b rw shared:3 - xfs /dev/sdb1 rw
"""
# A model of 22.375 GiB of weights, 20 GiB of them experts, 11 GiB of tables (f32, rows of 4 KiB).
MODEL = [("token_embd.weight", 0, [1024, 256 * 1024]), ("per_layer_token_embd.weight", 0, [1024, 10 * 256 * 1024]),
         ("output.weight", 0, [1024, 65536]), ("blk.0.ffn_gate_exps.weight", 0, [1024, 256, 20 * 1024]),
         ("blk.0.attn_q.weight", 0, [1024, 2 * 256 * 1024])]
SMALL = [("token_embd.weight", 0, [1024, 256]), ("per_layer_token_embd.weight", 0, [1024, 256]),
         ("output.weight", 0, [1024, 256]), ("blk.40.nextn.weight", 0, [1024, 256])]
SIZE = {0: (1, 4), 1: (1, 2), 8: (32, 34), 12: (256, 144), 13: (256, 176), 14: (256, 210), 20: (32, 18), 30: (1, 2)}


def gguf(path, tensors, mtime=1_700_000_000):
    """A GGUF file without metadata whose data is a hole; returns its size."""
    head, at = b"GGUF" + struct.pack("<IQQ", 3, len(tensors), 0), 0
    for name, kind, dims in tensors:
        count = 1
        for d in dims:
            count *= d
        head += struct.pack("<Q", len(name)) + name.encode() + struct.pack(f"<I{len(dims)}Q", len(dims), *dims)
        head += struct.pack("<IQ", kind, at)
        at += -(-(count // SIZE[kind][0] * SIZE[kind][1]) // 32) * 32
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(head)
        f.truncate(-(-len(head) // 32) * 32 + at)
    os.utime(path, (mtime, mtime))
    return os.path.getsize(path)


def tree(path):
    """Every file with its content, every directory with its mode."""
    found = {}
    for top, dirs, files in os.walk(path):
        for name in dirs:
            found[os.path.join(top, name)] = stat.S_IMODE(os.stat(os.path.join(top, name)).st_mode)
        for name in files:
            p = os.path.join(top, name)
            if os.path.islink(p):
                found[p] = ("link", os.readlink(p))
                continue
            found[p] = (stat.S_IMODE(os.stat(p).st_mode), open(p, "rb").read() if os.path.getsize(p) < MIB else None)
    return found


def expect(what, holds, more=""):
    global failures, checks
    with counting:
        checks += 1
        failures += not holds
    if not holds:
        print(f"T-INSTALL: {what}" + (f": {str(more)[-900:]}" if more != "" else ""))


NOW, OLD = "inferasm.service", "q4asm.service"      # the unit's name, and its name before D107
BUILD0 = "89abcdef01234567"                         # the build that the program of before D107 names in these checks
# A unit as the installer of before D107 wrote it.
BEFORE = """# Written by deploy/install of q4asm, which shows with `plan` why each option is there.
# Change it by running the installer again; `deploy/install rollback` goes back.
[Unit]
Description=q4asm: Qwen4-35B-A3B inference server in assembly (127.0.0.1:{port}, OpenAI chat API)
# A server that ends four times in ten minutes stays down (`systemctl --user reset-failed q4asm`).
StartLimitIntervalSec=600
StartLimitBurst=4

[Service]
ExecStart={line}
UMask=0077
TimeoutStartSec=300
TimeoutStopSec=600
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
"""


def own_port():
    """A free port that nobody else is given: those for port 0 lie above 32767, and the checks beside this one take theirs there.
    One of these, let go of here, could be another's before the installer looks at it."""
    dice = random.SystemRandom()
    while True:
        port = dice.randrange(20000, 32000)
        with socket.socket() as s:
            try:
                s.bind(("127.0.0.1", port))
                return port
            except OSError:
                pass


class World:
    """A machine of its own: home, stand-ins, /proc and /sys, a model and an engine."""

    def __init__(self, ram=128, available=120, kept=True, model=SMALL, path="models/m.gguf"):
        self.d = os.path.realpath(tempfile.mkdtemp(prefix="inferasm-install-"))
        self.home, self.model = self.d + "/home", os.path.join(self.d, path)
        self.unit = self.home + "/.config/systemd/user/inferasm.service"
        self.lib = self.home + "/.local/lib/inferasm"
        self.state = self.home + "/.local/state/inferasm"
        # The same of an installation of before D107, when the program was q4asm.
        self.unit0 = self.home + "/.config/systemd/user/q4asm.service"
        self.lib0 = self.home + "/.local/lib/q4asm"
        self.state0 = self.home + "/.local/state/q4asm"
        for d in ("bin", "home", "proc/self", "sys/fs/cgroup/unit"):
            os.makedirs(os.path.join(self.d, d))
        gguf(self.model, model)
        self.kept, self.many = kept, False       # has the program -c, has it -R
        self.engine("serves")
        self.put("env", ENV.format(ram=ram * 1024))
        self.memory(ram, available)
        self.put("proc/self/mountinfo", MOUNTS.replace("@W@", self.d))
        self.put("sys/fs/cgroup/unit/memory.stat", f"anon {40 * GIB}\nfile 1\n")
        self.put("free", str(500 * 10 ** 9))
        self.put("linger", "yes")
        self.put("ids.txt", "1\n2\n")
        self.script("bin/systemctl", SYSTEMCTL)
        self.script("bin/loginctl", '#!/bin/sh\ncat "@WORLD@/linger"\n')
        self.script("bin/journalctl", '#!/bin/sh\ntail -n 20 "@WORLD@/journal" 2>/dev/null\n')
        self.port = own_port()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        for pid in self.read("pids").split():       # what the stand-in for systemctl started
            try:
                if self.d in open(f"/proc/{pid}/cmdline").read():
                    os.kill(int(pid), signal.SIGKILL)
            except OSError:
                pass
        shutil.rmtree(self.d, ignore_errors=True)

    def put(self, name, text):
        os.makedirs(os.path.dirname(os.path.join(self.d, name)), exist_ok=True)
        with open(os.path.join(self.d, name), "w") as f:
            f.write(text)

    def read(self, name):
        try:
            with open(os.path.join(self.d, name)) as f:
                return f.read()
        except OSError:
            return ""

    def memory(self, ram, available, swap=0):
        self.put("proc/meminfo", f"MemTotal: {ram * MIB} kB\nMemAvailable: {int(available * MIB)} kB\n"
                                 f"SwapTotal: {8 * MIB} kB\nSwapFree: {(8 - swap) * MIB} kB\n")

    def script(self, name, text, **more):
        for key, value in dict(PYTHON=sys.executable, WORLD=self.d, UNITS=os.path.dirname(self.unit), NAME=NOW, **more).items():
            text = text.replace(f"@{key}@", str(value))
        self.put(name, text)
        os.chmod(os.path.join(self.d, name), 0o755)

    def engine(self, mode, note=""):
        self.script("inferasm", ENGINE, MODE=mode, KEPT=self.kept, MANY=self.many, NOTE=note or mode)

    def line(self, command, *words, binary=None, model=True, ids=True, port=True, environ=()):
        """The words that start the installer, and its environment."""
        line = [command]
        if command in ("plan", "apply"):
            line += ["--binary", binary or self.d + "/inferasm"]
            line += ["--port", str(self.port)] if port else []
            line += ["--model", self.model] if model else []
            line += ["--draft-ids", self.d + "/ids.txt"] if ids else []
        env = {k: v for k, v in os.environ.items() if not k.startswith(("XDG_", "INFERASM_", "Q4ASM_"))}
        env.update(HOME=self.home, PATH=self.d + "/bin:" + env["PATH"], http_proxy="http://127.0.0.1:9")
        env.update(environ)
        return [sys.executable, os.path.abspath(__file__), "--run", self.d, INSTALLER, *line, *words], env

    def run(self, command, *words, **more):
        line, env = self.line(command, *words, **more)
        self.put("log", "")
        got = subprocess.run(line, capture_output=True, text=True, env=env, cwd=self.d, timeout=300)
        self.out = got.stdout + got.stderr
        self.did = [line for line in self.read("log").splitlines() if line != "show"]
        self.no_alarm()
        return got.returncode

    def words(self):
        """The command line of the unit in the plan or installed, read by systemd's rules as
        the stand-in for systemctl has them."""
        line = re.findall(r"^\s*ExecStart=(.*)$", self.out, re.M)
        scope = {"re": re, "os": os}
        exec(SYSTEMCTL[SYSTEMCTL.index("def words"):SYSTEMCTL.index("def alive")], scope)
        return scope["words"](line[0]) if line else []

    def systemctl(self, *words):
        subprocess.run([self.d + "/bin/systemctl", "--user", *words], env=dict(os.environ, HOME=self.home), check=True)

    def by_hand(self, unit, name=NOW, start=True):
        """A unit that the installer has not written, loaded and, unless said, started."""
        self.put("home/.config/systemd/user/" + name, unit)
        self.systemctl("daemon-reload")
        if start:
            self.systemctl("restart", name)

    def units(self):
        """Every unit that lies in place, under either name, or in the directory of the units before."""
        folder = self.lib + "/previous"
        paths = [self.unit, self.unit0] + [os.path.join(folder, n) for n in (os.listdir(folder) if os.path.isdir(folder) else [])]
        return [open(p, "rb").read() for p in paths if os.path.exists(p)]

    def service(self, name=NOW):
        """What the stand-in for systemctl holds of a unit; without one, as before any command: {}."""
        units = json.loads(self.read("state") or "{}")
        return units.get(name, {"loaded": None, "enabled": False, "pid": 0} if units else {})

    def bytes(self, previous=False, name=NOW):
        """The unit in place, or the one before it that the installer has kept, of that name."""
        try:
            with open(f"{self.lib}/previous/{name}" if previous else os.path.dirname(self.unit) + "/" + name, "rb") as f:
                return f.read()
        except OSError:
            return None

    def before(self, line="-c 4 -k @KEPT@ -K 600 -F @IDS@ -P", running=True, enabled=True, ours=True, mode=0o600):
        """An installation of before D107, as the installer of then left it: the program, named
        q4asm, and a draft list in a release under ~/.local/lib/q4asm, an earlier unit in
        previous/ there, a file of kept conversations of the model's files under
        ~/.local/state/q4asm, and q4asm.service in place with that line of options (ours: as
        that installer wrote a unit; else a few lines by hand), loaded, and enabled and running
        as asked.  -> the words of its command line."""
        release = self.lib0 + "/releases/0011223344556677"
        os.makedirs(release)
        self.script(os.path.relpath(release, self.d) + "/q4asm", ENGINE, MODE="serves", KEPT=self.kept, MANY=False, NOTE="q4asm build " + BUILD0)
        self.put(os.path.relpath(release, self.d) + "/draft-ids.txt", "7\n8\n")
        self.put(os.path.relpath(self.lib0, self.d) + "/previous/q4asm.service", "[Service]\nExecStart=/bin/true earlier\n")
        self.put(os.path.relpath(self.lib0, self.d) + "/.lock", "")
        os.makedirs(self.state0, mode=0o700, exist_ok=True)
        self.kept0 = f"{self.state0}/kept-{os.path.getsize(self.model) ^ 1_700_000_000:016x}.bin"
        with open(self.kept0, "wb") as f:
            f.write(load(INSTALLER).kept_header(os.path.getsize(self.model) ^ 1_700_000_000) + b"conversations")
        words = [release + "/q4asm", *line.replace("@KEPT@", self.kept0).replace("@IDS@", release + "/draft-ids.txt").split(),
                 "serve", str(self.port), self.model]
        text = BEFORE.format(port=self.port, line=" ".join(words)) if ours else f"[Service]\nExecStart={' '.join(words)}\n"
        self.put(os.path.relpath(self.unit0, self.d), text)
        self.put(os.path.relpath(release, self.d) + "/q4asm.service", text)
        os.chmod(self.unit0, mode)
        self.systemctl("daemon-reload")
        if enabled:
            self.systemctl("enable", OLD)
        if running:
            self.systemctl("restart", OLD)
        return words

    def unit_before(self, line, *more, beside=()):
        """q4asm.service with that line, lines more in [Service], and files beside it with
        the lines given for each, which systemd names in their order; loaded."""
        text = BEFORE.format(port=self.port, line=line).replace("[Service]\n", "[Service]\n" + "".join(x + "\n" for x in more))
        self.put(os.path.relpath(self.unit0, self.d), text)
        shutil.rmtree(self.unit0 + ".d", ignore_errors=True)
        paths = [f"{self.unit0}.d/{10 * (i + 1)}-more.conf" for i in range(len(beside))]
        for path, lines in zip(paths, beside):
            self.put(os.path.relpath(path, self.d), "[Service]\n" + lines + "\n")
        self.put("dropins-" + OLD, " ".join(paths))
        self.systemctl("daemon-reload")

    def start(self, command, *words, marker, group=False, **more):
        """The installer, started and left alone until the stand-in for systemctl has
        written the file `marker`: it is in a command that takes its time then.  group: in a
        process group of its own, as a shell starts it, for a signal as a terminal sends it."""
        line, env = self.line(command, *words, **more)
        self.put("log", "")
        p = subprocess.Popen(line, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env, cwd=self.d, start_new_session=group)
        self.reached(p, marker)
        return p

    def reached(self, p, marker):
        end = time.monotonic() + 120
        while not os.path.exists(f"{self.d}/{marker}") and p.poll() is None and time.monotonic() < end:
            time.sleep(0.02)
        return os.path.exists(f"{self.d}/{marker}")

    def end(self, p):
        """Waits for an installer of start(); -> its status."""
        self.out = p.communicate(timeout=300)[0]
        self.no_alarm()
        self.did = [line for line in self.read("log").splitlines() if line != "show"]
        return p.returncode

    def no_alarm(self):
        """Where no command was made to fail, none is said to have failed on the way back."""
        if not os.path.exists(self.d + "/fail") and not os.path.exists(self.d + "/no-manager"):
            expect("a failed command of the way back is named where none failed", "A command of the way back failed" not in self.out, self.out)

    def process(self, name=NOW):
        """The words of the process that runs for a unit, or [].  While a program takes the place of another (env, and
        every start), the kernel shows a line without a word for a moment: that one is read again."""
        pid = self.service(name).get("pid", 0)
        words, until = [], time.monotonic() + 10
        try:
            while pid and not words and time.monotonic() < until:
                words = open(f"/proc/{pid}/cmdline").read().split("\0")[:-1]
                if words[:1] == ["/usr/bin/env"]:
                    words = []
                if not words:
                    if open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()[0] == "Z":
                        break                   # (it has ended)
                    time.sleep(0.01)
        except OSError:
            return []
        return words[2:] if words[1:2] == ["-IS"] else words    # (the stand-in for the engine is a script)


def value(words, option):
    return words[words.index(option) + 1] if option in words else None


# ---- the choices ----

def choices(m):
    """Functions of the installer on numbers worked out by hand."""
    for kind, size in {0: 12288, 1: 6144, 8: 3264, 12: 1728, 13: 2112, 14: 2520, 20: 1728, 30: 6144}.items():
        expect(f"bytes of a tensor of type {kind}", m.tensor_bytes(kind, [512, 3, 2]) == size, m.tensor_bytes(kind, [512, 3, 2]))
    w = m.weigh(MODEL)
    expect("bytes of the weights", (w.all, w.experts, w.tables) == (22912 * MIB, 20 * GIB, 11 * GIB), vars(w))
    w2 = m.weigh(MODEL + [("blk.40.x.weight", 0, [1024, 256])], [("blk.40.x.weight", 1, [1024, 256]), ("output.weight", 1, [1, 1])])
    expect("the draft block of -M replaces the model's", w2.all == w.all + MIB // 2, w2.all - w.all)
    # A file of converted matrices before the model: both are copied, the first is used.
    over = [("blk.0.attn_q.weight", 8, [1024, 2 * 256 * 1024])]
    matrix = [("blk.0.attn_q.weight", 30, [1024, 2 * 256 * 1024])]
    w2, w3 = m.weigh(over + MODEL), m.weigh(MODEL + matrix)
    expect("a tensor that comes twice is counted twice", w2.all == w.all + 544 * MIB and w3.all == w.all + GIB, (w2.all, w3.all))
    w3 = m.weigh([("output.weight", 1, [1024, 65536])] + MODEL)
    expect("the draft head has rows of the first output layer", w3.all == w.all + 128 * MIB - 64 * MIB, w3.all - w.all)
    model = [t for t in MODEL if t[0] != "blk.0.attn_q.weight"]
    expect("the hint is about the first of them", m.weigh(over + model + matrix).bf16 == 0 and m.weigh(model + matrix).bf16 == 1)
    for name, dims, hint in (("blk.0.ffn_gate_inp.weight", [2048, 256], 0), ("blk.0.indexer.q_proj.weight", [2048, 8], 0),
                             ("blk.0.ssm_out.weight", [2048, 8], 1), ("blk.0.ssm_out.weight", [100, 8], 0),
                             ("blk.0.ssm_out.weight", [2048], 0), ("blk.0.ssm_out.weight", [2048, 8, 2], 0),
                             ("blk.0.ssm_out.weight", [16384, 8], 0)):
        expect(f"BF16 {name} {dims}: a conversion helps {hint}", m.weigh(MODEL + [(name, 30, dims)]).bf16 == hint)
    for text in ("a\nb\t0\t4\t0\n", "a\t99\t4\t0\n", "a\t0\t4\n"):
        try:
            m.parse_list(text)
            expect(f"a listing that is not one: {text!r}", False)
        except m.Stop as e:
            expect(f"a listing that is not one: {text!r}: status", e.status == 3)
    a, b, c = "/m-00001-of-00002.gguf", "/m-00002-of-00002.gguf", "/over.gguf"
    for given, files in (([a], [a, b]), ([c, a], [c, a, b]), ([a, b], [a, b]), ([c, b, a], [c, b, a]), ([c], [c])):
        expect(f"split files of {given}", m.split_files(given) == files, m.split_files(given))
    for text, seconds in (("", 300), ("TimeoutStopSec=120", 300), ("TimeoutStopSec=540", 540), (" TimeoutStopSec = 15min", 900),
                          ("TimeoutStopSec=1h 1min 5s", 3600), ("TimeoutStopSec=10min 5s 900ms", 605),
                          ("TimeoutSec=400", 400), ("TimeoutStopSec=infinity", 3600), ("TimeoutStartSec=900", 300)):
        got = m.stop_seconds(text.encode() + b"\n", None)
        expect(f"the time for a stop with {text!r}", got == seconds, got)
    # The state set as src/model.s sizes it, and the constants of the format.
    state = 30 * (3 * 8192 * 4 + 128 * 128 * 32 * 4) + 9 * 8192 * 4 + 11 * 32 * 128 * 4 + 8192 * 4 + 16
    expect("size of a state set", m.STATE == state, state)
    with open(os.path.join(HERE, "..", "src", "gen.s")) as f:
        gen = f.read()
    with open(os.path.join(HERE, "..", "src", "model.s")) as f:
        sets = re.search(r"^\.equ N_SETS, (\d+)", f.read(), re.M).group(1)
    equ = {k: int(v) for k, v in re.findall(r"^\.equ (N_CK|KEEP_VER|KEEP_CTX), (\d+)", gen, re.M)}
    head = m.kept_header(0x1122334455667788)
    ctx = equ["KEEP_CTX"]
    want = b"q4kept01" + b"".join(n.to_bytes(8, "little") for n in (
        equ["KEEP_VER"], ctx, equ["N_CK"], state, 11 * (2 * ctx * 1024 + ctx // 4 * 512), 0x1122334455667788))
    expect("header of the file of kept conversations", head == want, head.hex())
    expect("state sets and checkpoints", m.KEPT == state * 17 and equ["N_CK"] == 16 and sets == "17", sets)
    source = {}
    for name in ("defs.inc", "zpark.s"):
        with open(os.path.join(HERE, "..", "src", name)) as f:
            source.update({k: int(v) for k, v in re.findall(r"^\.equ (MAX_CTX|KEEP_FULL|FB_N), (\d+)", f.read(), re.M)})
    most = source.pop("FB_N", None)
    expect("the limit of a conversation and that of all kept ones", source == {"MAX_CTX": m.MAX_CONTEXT, "KEEP_FULL": m.KEPT_FULL}, source)
    # A size on record: 111,252 tokens gave a file of 3.8 GB (D82).  A conversation of 131,072
    # has 17 * 66,371,600 + 131,072 * 23,940 = 4,266,180,880 bytes, and five places hold no
    # more than five of these, 21.3 GB, when conversations are longer.
    expect("size of the file", round(m.kept_bytes(111252, 0) / 1e9, 1) == 3.8 and
           m.kept_bytes(131072, 4) == 5 * 4266180880 + 4 * MIB, m.kept_bytes(111252, 0))
    expect("size of the file, one token below the bound", m.kept_bytes(131071, 4) == 5 * (4266180880 - 23940) + 4 * MIB)
    for tokens in (131073, 210000, 262144):
        expect(f"size of the file with conversations of {tokens:,} tokens", m.kept_bytes(tokens, 4) == 5 * 4266180880 + 4 * MIB,
               m.kept_bytes(tokens, 4))
    # (each request beyond two: 33 * 66,371,600 and its own 110,000 * 23,936)
    expect("work memory of four requests", m.work(110000, 4, 4) == 28672631600 + 2 * (2190262800 + 2632960000), m.work(110000, 4, 4))
    expect("the most requests at a time", m.RUNNING == most, most)
    expect("work memory at 110,000 tokens", m.work(110000, 4) == 28672631600, m.work(110000, 4))
    # 66 state sets and 128 workspaces, 4,598,125,600; two running conversations of 262,144
    # tokens with 23,936 bytes each, 12,549,357,568; five places as above, 21,330,904,400.
    expect("work memory at the limit", m.work(262144, 4) == 38478387568, m.work(262144, 4))
    # The units of the repository keep four: time for their file at the speed the installer reckons with.
    for folder in ("", "dl360p/"):          # (each under the name it has: the server's is the one in use there)
        unit = next((folder + name for name in (NOW, OLD) if os.path.exists(os.path.join(HERE, "..", "deploy", folder + name))),
                    folder + NOW)
        with open(os.path.join(HERE, "..", "deploy", unit)) as f:
            seconds = int(re.search(r"^TimeoutStopSec=(\d+)$", f.read(), re.M).group(1))
        expect(f"deploy/{unit}: the time for a stop", seconds == 600 and 21335098704 / m.WRITE_RATE <= 600, seconds)

    def h(h, size, mtime):
        return ctypes.c_uint64(ctypes.c_uint64(h * 1000003).value + size).value ^ mtime
    first = h(h(0, 10 ** 10, 1_700_000_001), 777, 1_700_000_002)
    expect("identity of two files", m.identity([(10 ** 10, 1_700_000_001), (777, 1_700_000_002)]) == first)
    scaled = ctypes.c_uint64(h(first, 5, 9) * 1000003).value ^ 0x3f000000       # 0.5 as f32
    expect("identity with an adapter", m.identity([(10 ** 10, 1_700_000_001), (777, 1_700_000_002)], [(5, 9, 0.5)]) == scaled)

    said = ENV.format(ram=4096)
    expect("env: the memory", m.parse_env(said).ram == 4 * GIB, said)
    said = said.replace(" MiB\n", " MiB\nlimit:     4096 of 131072 MiB: what the control group may have\n", 1)
    expect("env: the memory of the machine, where the installer itself may have less", m.parse_env(said).ram == 128 * GIB, said)

    class O:
        context, conversations, tables, no_keep, experts_in_file = 110000, None, "auto", False, False
        reserve, disk, requests = 4 * GIB, 10 ** 12, None

    class Avx:
        kernels, nodes = "avx", 2

    class Vnni:
        kernels, nodes = "vnni", 1

    def options(**more):
        return type("P", (O,), more)
    # Weights 22.375 GiB, tables 11, reserve 4, conversations 26.70 with four kept, 3.503 each.
    # (RAM, available, machine, options, -c there, then: copied, -P, kept, refused)
    table = [
        ("a server: everything fits, twice as many conversations", 128, 120, Avx, O, True, (True, True, 8, False)),
        ("six conversations leave an eighth free, seven do not", 128, 90, Avx, O, True, (True, True, 6, False)),
        ("the disk holds five conversations twice, not six", 128, 120, Avx, options(disk=40 * 10 ** 9), True, (True, True, 4, False)),
        ("without -c the engine keeps four", 128, 120, Avx, O, False, (True, True, 4, False)),
        ("-P fits to the last GiB", 128, 64.1, Avx, O, True, (True, True, 4, False)),
        ("and not with less", 128, 64, Avx, O, True, (True, False, 4, False)),
        ("experts in the file need the page cache: no -P", 64, 60, Vnni, O, True, (False, False, 4, False)),
        ("a small machine keeps fewer", 64, 50, Vnni, O, True, (False, False, 3, False)),
        ("and one at least", 32, 30, Vnni, O, True, (False, False, 1, False)),
        ("too little for the copy", 64, 20, Avx, O, True, (True, False, 1, True)),
        ("which the experts in the file avoid", 64, 20, Avx, options(experts_in_file=True), True, (False, False, 1, False)),
        ("memory of 1.5 times the weights", 34, 30, Avx, O, True, (True, False, 1, False)),
        ("and less than that", 33, 30, Avx, O, True, (False, False, 1, False)),
        ("-P and the number as asked", 128, 64, Avx, options(tables="copy", conversations=2), True, (True, True, 2, False)),
        ("no -P as asked", 128, 120, Avx, options(tables="file", conversations=16), True, (True, False, 16, False)),
        ("the spare place counts without -k too", 128, 64, Avx, options(no_keep=True), True, (True, False, 4, False)),
        ("shorter conversations", 64, 51, Vnni, options(context=30000), True, (False, False, 5, False)),
        # At 262,144 tokens conversations take 35.84 GiB with four kept, 73.21 with the rest and
        # the tables, and 3.973 for each more: a kept one counts as 131,072 (else 6.896).
        ("at the limit -P fits to the last GiB", 128, 73.3, Avx, options(context=262144), True, (True, True, 4, False)),
        ("at the limit, and not with less", 128, 73.1, Avx, options(context=262144), True, (True, False, 4, False)),
        ("at the limit eight with 16 GiB free", 128, 105.2, Avx, options(context=262144), True, (True, True, 8, False)),
        ("at the limit seven with less", 128, 105, Avx, options(context=262144), True, (True, True, 7, False)),
        ("at the limit without -c", 128, 120, Avx, options(context=262144), False, (True, True, 4, False)),
        ("at the limit a small machine keeps fewer", 64, 54.5, Vnni, options(context=262144), True, (False, False, 2, False)),
    ]
    for what, ram, available, machine, o, has_c, wanted in table:
        c = m.choose_memory(ram * GIB, int(available * GIB), w, o, machine, has_c, False)
        got = (c.copied, c.tables, c.kept, bool(c.refuse))
        expect(f"memory: {what}: copied, -P, kept, refused", got == wanted, f"{got}, expected {wanted}; {c.why_tables}; {c.why_kept}")
        expect(f"memory: {what}: a warning when it is short", (c.need > available * GIB) <= bool(c.warnings or c.refuse))
    # A build with -R: each request beyond two takes 4.492 GiB (33 state sets, 110,000 tokens).  As many
    # as fit beside what two have, and nothing else is given up for them but kept ones beyond four.
    for available, o, wanted in ((120, O, (4, True, 8)), (73.2, O, (4, True, 4)), (73, O, (3, True, 4)), (68.7, O, (3, True, 4)),
                                 (68.5, O, (2, True, 4)), (64, O, (4, False, 4)), (30, O, (2, False, 1)),
                                 (64.1, options(requests=4), (4, False, 4)), (120, options(requests=1), (1, True, 8))):
        c = m.choose_memory(128 * GIB, int(available * GIB), w, o, Avx, True, True)
        got = c.running, c.tables, c.kept
        expect(f"memory: with -R and {available} GiB: requests at a time, -P, kept", got == wanted, f"{got}, expected {wanted}; {c.why_running}")
    # What cannot be left out: the weights in private memory (22.375 GiB) and the work memory of as many
    # requests as run: 26.66 GiB with two, 30.74 with four, 24.62 with one.
    for available, asked, refused in ((26, 2, True), (27, 2, False), (30, 4, True), (31, 4, False), (24, 1, True), (26, 1, False)):
        c = m.choose_memory(64 * GIB, available * GIB, w, options(requests=asked), Avx, True, True)
        expect(f"memory: refused with {available} GiB and {asked} requests at a time", bool(c.refuse) == refused, c.refuse)
    # A build with batches of 256 (make BATCH=256) takes 0.278 GiB more: 26.94 with two requests.
    for available, batch, refused in ((26.8, 128, False), (26.8, 256, True), (27, 256, False)):
        c = m.choose_memory(64 * GIB, int(available * GIB), w, options(requests=2), Avx, True, True, batch=batch)
        expect(f"memory: refused with {available} GiB and batches of {batch}", bool(c.refuse) == refused, c.refuse)
    # Reckoned with 110,000 tokens four kept ones and the tables need 64.08 GiB, at the limit 73.21.
    for available, warned in ((73.1, True), (73.3, False)):
        c = m.choose_memory(128 * GIB, int(available * GIB), w, options(conversations=4), Avx, True, False)
        text = "at the limit, 262,144 tokens each (the kept ones 131,072 on average: the engine holds no more), memory would be short by 0.1 GiB"
        expect(f"memory: the warning about the limit with {available} GiB", any(text in line for line in c.warnings) == warned
               and len(c.warnings) == warned, c.warnings)

    mounts = MOUNTS.replace("@W@", "/x")
    for path, kind in (("/x/models/m", "zfs"), ("/x/models/a b/m", "xfs"), ("/x/modelsother", "ext4")):
        expect(f"filesystem of {path}", m.mount_of(path, mounts)[0] == kind, m.mount_of(path, mounts))
    odd = '/a b/100%/$HOME/"q"\\'
    expect("a path quoted and read back", m.exec_words("ExecStart=/q " + m.quote(odd) + "\n") == ["/q", odd], m.quote(odd))


def plans():
    """The program: what it prints for a machine, and that it changes nothing."""
    with World(model=MODEL) as w:
        w.memory(128, 120, swap=2)
        w.put("linger", "no")
        before = tree(w.home)
        expect("plan: status", w.run("plan") == 0, w.out)
        words = w.words()
        ident = f"{os.path.getsize(w.model) ^ 1_700_000_000:016x}"
        expect("plan: the command line", words[1:] == ["-c", "8", "-k", f"{w.state}/kept-{ident}.bin", "-K", "600", "-F",
               os.path.dirname(words[0]) + "/draft-ids.txt", "-P", "serve", str(w.port), w.model], words)
        # Nine places of 4,266,180,880 bytes and 4 MiB are 38.400 GB: 1,067 s at 36 MB/s, in whole
        # minutes 1,080; with the model's 33.25 GiB they are read in 371 s at 200 MB/s, and 120 s.
        expect("plan: the times", "TimeoutStopSec=1080\n" in w.out and "TimeoutStartSec=491\n" in w.out, w.out)
        for text in ("Restart=on-failure", "UMask=0077", "StartLimitBurst=4", "StartLimitIntervalSec=600"):
            expect(f"plan: the unit has {text}", text in w.out)
        unit = w.out[w.out.index("[Unit]"):w.out.index("[Service]")]
        expect("plan: the start limit stands in [Unit]", "StartLimitBurst" in unit)
        expect("plan: warns of linger and swap", "linger is off" in w.out and "2.0 GiB of swap" in w.out, w.out)
        expect("plan: changes nothing", tree(w.home) == before and w.did == [], w.did)
        expect("plan is the default", w.run("--model", w.model, "--binary", w.d + "/inferasm") in (0, 3) and "Release" in w.out, w.out)
        expect("a wrong option", w.run("plan", "--port", "0") == 2 and w.run("apply", model=False) == 2, w.out)
        # Four kept ones need 21.335 GB, which is 593 s at 36 MB/s, whatever length is reckoned with.
        for tokens in ("110000", "262144"):
            expect(f"plan: the time for a stop with -c 4 and {tokens} tokens", w.run("plan", "--conversations", "4", "--context", tokens) == 0
                   and "TimeoutStopSec=600\n" in w.out, w.out)
        expect("plan: the lengths it reckons with", "4 kept, 262,144 tokens each (the kept ones 131,072 on average" in w.out, w.out)
        expect("plan: a length beyond the limit", w.run("plan", "--context", "262145") == 2, w.out)
        w.memory(128, 40)
        w.run("plan")
        expect("plan: tables on a slow filesystem", "lies on zfs" in w.out and "-P" not in w.words(), w.out)
        w.many = True
        w.engine("serves")
        w.memory(128, 120)
        w.run("plan")
        expect("plan: -R of a program that has it", w.words()[1:3] == ["-R", "4"] and "(4 that run and" in w.out, w.out)
        w.run("plan", "--requests", "1")
        expect("plan: -R as asked", w.words()[1:3] == ["-R", "1"] and "(1 that run and" in w.out, w.out)
        expect("--requests beyond the engine's", w.run("plan", "--requests", "5") == 2, w.out)
        w.many = False
        w.engine("serves")
        # The unit's own memory is given back; what its page cache holds is not counted.
        w.put("sys/fs/cgroup/user.slice/memory.max", str(50 * GIB))
        w.memory(128, 120)
        w.run("plan")
        expect("plan: the limit of the control group", "the control group allows 50.0 GiB" in w.out and "-P" not in w.words(), w.out)
        # The engine copies by what the group may have (D188): 1.5 times 22.375 GiB are 33.56.
        for kind, allowed, copied in (("max", 34, True), ("max", 33, False), ("high", 34, True), ("high", 33, False), ("high", 24, False)):
            w.put("sys/fs/cgroup/user.slice/memory.max", str(50 * GIB) if kind == "high" else str(allowed * GIB))
            w.put("sys/fs/cgroup/user.slice/memory.high", str(allowed * GIB) if kind == "high" else "max")
            status = w.run("plan")
            expect(f"plan: memory.{kind} of {allowed} GiB: whether every matrix is copied", status == 0 and f"the control group allows {allowed}.0 GiB" in w.out
                   and ("every matrix, 22.4 GiB" in w.out) == copied and ("the experts stay in the mapped file" in w.out) != copied, (status, w.out))
        # A limit that binds nothing leaves the eighth of the machine free, not an eighth of the limit.
        for name in ("max", "high"):
            w.put(f"sys/fs/cgroup/user.slice/memory.{name}", "max")
        w.memory(128, 89)
        w.run("plan")
        free = w.words()
        w.put("sys/fs/cgroup/user.slice/memory.max", str(96 * GIB))
        w.run("plan")
        expect("plan: a limit above what is there changes nothing", w.words() == free and "the control group" not in w.out, (free, w.words(), w.out))
        w.put("sys/fs/cgroup/user.slice/memory.max", "max")
        w.memory(128, 120)
        for text, allowed in (("MemoryMax=24G", 24), ("MemoryHigh = 24576M", 24), ("MemoryMax=25%", 32), ("MemoryMax=24G\nMemoryHigh=20G", 20), ("MemoryMax=24G\nMemoryMax=40G", 40), ("MemoryMax=24G\nMemoryMax=infinity", None),
                              ("MemoryMax=24G\nMemoryMax=", None), ("MemoryMax=\nMemoryHigh=20G", 20), ("MemoryMax=25769803776", 24), ("#MemoryMax=24G", None), ("MemorySwapMax=0", None)):
            w.put("60-limit.conf", f"[Service]\n{text}\n")
            w.put("dropins", w.d + "/60-limit.conf")
            w.run("plan")
            expect(f"plan: a file beside the unit with {text!r}", ("every matrix, 22.4 GiB" in w.out) == (allowed is None or allowed >= 34)
                   and (f"the control group allows {allowed}.0 GiB" in w.out if allowed else "the control group allows" not in w.out), w.out)
        w.put("dropins", "")

    with World() as w:                          # what else is told, on a small model
        extra = [("blk.0.hc_attn_down.weight", 30, [256, 8]), ("blk.0.hc_odd.weight", 30, [100, 8]),
                 ("blk.3.indexer.q_proj.weight", 30, [2048, 8]), ("blk.0.norm.weight", 30, [256])]
        w.run("plan")
        expect("no word of BF16 without such a matrix", "BF16 matrices" not in w.out)
        gguf(w.model, SMALL + extra)
        w.run("plan")
        expect("BF16 matrices that a conversion helps", re.search(r"\b1 BF16 matrices .*tools/q8_convert\.py", w.out), w.out)
        for cpus, text in (("0 1 | 2", "groups of cpus differ in size (2 and 1)"), ("threads are not pinned", "threads are not pinned")):
            w.put("env", re.sub(r"cpus:.*", "cpus:      " + cpus, ENV.format(ram=128 * 1024)))
            w.run("plan")
            expect(f"plan: warns of cpus {cpus!r}", text in w.out, w.out)
        block = w.d + "/block.gguf"
        gguf(block, [("blk.40.nextn.weight", 8, [1024, 256])], 1_600_000_000)
        gguf(w.d + "/adapter.gguf", [("x.lora_a", 0, [8, 8])])
        vnni = ENV.format(ram=128 * 1024).replace("avx (qdot.s", "vnni (kfile.inc")
        for env, args, spec in ((ENV.format(ram=128 * 1024), ["--draft-block", block], "gain"), (vnni, ["--draft-block", block], None),
                                (ENV.format(ram=128 * 1024), ["--draft-block", block, "--no-draft-ids"], None),
                                (ENV.format(ram=128 * 1024), ["--lora", w.d + "/adapter.gguf"], None),
                                (vnni, ["--spec", "hermes"], "hermes"), (vnni, ["--spec", "0"], "0")):
            w.put("env", env)
            status = w.run("plan", *args)
            expect(f"-s with {args[:2]} on {env.split()[3]}", status == 0 and value(w.words(), "-s") == spec, w.out)
        expect("no draft list", w.run("plan", "--no-draft-ids") == 0 and "-F" not in w.words(), w.out)
        w.run("plan", "--lora-scaled", w.d + "/adapter.gguf", "0.5", "--lora", w.d + "/adapter.gguf", "--threads", "3",
              "--save-requests", "--experts-in-file", "--idle-seconds", "60", "--conversations", "2")
        words = w.words()
        expect("options as asked, in one order", words[1:7] == ["-t", "3", "-c", "2", "-k", words[6]] and words[7:9] == ["-K", "60"]
               and words[11:-3] == ["-L", w.state + "/requests", "-P", "--lora-scaled", w.d + "/adapter.gguf", "0.5", "--lora",
                                    w.d + "/adapter.gguf"] and "Environment=INFERASM_MEM=file\n" in w.out, words)
        # A split model by its first file.
        for i in (1, 2):
            gguf(w.d + f"/models/s-0000{i}-of-00002.gguf", SMALL[i * 2 - 2:i * 2])
        w.run("plan", "--model", w.d + "/models/s-00001-of-00002.gguf")
        expect("the files of a split model", w.words()[-2:] == [w.d + f"/models/s-0000{i}-of-00002.gguf" for i in (1, 2)], w.out)
        # The files of kept conversations.
        w.run("plan")
        path = value(w.words(), "-k")
        ident = os.path.getsize(w.model) ^ 1_700_000_000
        os.makedirs(w.state)
        head = load(INSTALLER).kept_header(ident)
        for data, text in ((head, "will be read at the next start"), (head[:8] + b"\2" + head[9:], "will not be read"),
                           (head[:48] + b"\0" * 8, "will not be read")):
            with open(path, "wb") as f:
                f.write(data + bytes(8))
            w.run("plan")
            expect(f"a kept file: {text}", text in w.out, w.out)
        w.put("home/.local/state/inferasm/kept-old.bin", "x" * 100)
        w.run("plan")
        expect("a kept file without use is named", "kept-old.bin (0.0 MB, 0 days old) is not used" in w.out, w.out)


# ---- what must be refused, with nothing changed ----

def refusals():
    with World(ram=64, available=60) as w:
        dropin = w.d + "/50-mine.conf"

        def refused(what, text, *words, status=3, **more):
            before, service = tree(w.home), w.service()
            got = w.run("apply", *words, **more)
            if os.path.exists(w.lib + "/.lock"):    # (all that a run leaves that got so far)
                os.remove(w.lib + "/.lock")
                for d in (w.lib, w.home + "/.local/lib", w.home + "/.local"):
                    if d not in before:
                        os.rmdir(d)
            expect(f"refused: {what}: status {status}", got == status, f"{got}: {w.out}")
            expect(f"refused: {what}: the reason", text in w.out, w.out)
            expect(f"refused: {what}: nothing changed", tree(w.home) == before and w.did == [] and
                   w.service().get("pid", 0) == service.get("pid", 0), w.did)
        for name in ("inferasm", "q4asm"):      # (a program of before D107 is one too)
            w.put("proc/4242/comm", name + "\n")
            refused(f"another engine, named {name}", "process 4242")
            shutil.rmtree(w.d + "/proc/4242")
        w.put("proc/4242/comm", "inferasm2\n")
        expect("a process of another name is none", w.run("plan") == 0, w.out)
        shutil.rmtree(w.d + "/proc/4242")
        with socket.socket() as s:
            s.bind(("127.0.0.1", w.port))
            s.listen(1)
            refused("the port is taken", f"port {w.port} of 127.0.0.1 cannot be taken")
        w.put("50-mine.conf", "[Service]\nExecStart=\nExecStart=/other\n")
        w.put("40-env.conf", "[Service]\nEnvironment=A=1\n")
        w.put("dropins", f"{w.d}/40-env.conf {dropin}")
        refused("a drop-in with a command line of its own", "replace its command line, so a new unit would change nothing: " + dropin + ".")
        w.put("dropins", f"{w.d}/40-env.conf")
        w.put("home/.config/systemd/user/inferasm.service.d/60-new.conf", "[Service]\nExecStart=\nExecStart=/other\n")
        refused("a drop-in that systemd has not loaded yet", "/inferasm.service.d/60-new.conf.")
        w.put("home/.config/systemd/user/inferasm.service.d/60-new.conf", "[Service]\nNice=5\n")
        expect("one without a command line", w.run("plan") == 0 and "60-new.conf" in w.out, w.out)
        shutil.rmtree(w.unit + ".d")
        w.put("dropins", f"{w.d}/40-env.conf {w.d}/gone.conf")
        expect("a drop-in moved away and still loaded is not named", w.run("plan") == 0 and "gone.conf" not in w.out, w.out)
        w.put("masked", "")
        refused("a masked unit", "the unit is masked")
        os.remove(w.d + "/masked")
        expect("a drop-in without one does not stop it", w.run("plan") == 0 and "add to it and stay" in w.out, w.out)
        os.remove(w.d + "/dropins")
        w.put("free", str(7 * 10 ** 9))         # one conversation of 110,000 tokens is 3.77 GB, twice
        refused("no disk space", "not enough disk space")
        w.put("free", str(8 * 10 ** 9))
        expect("little disk space is a warning", w.run("plan") == 0 and "disk space is short" in w.out, w.out)
        # One of 262,144 tokens is 17 * 66,371,600 + 262,144 * 23,940 + 4 MiB = 7.408 GB, twice 14.82.
        w.put("free", str(148 * 10 ** 8))
        refused("no disk space for a conversation at the limit", "not even one (7.4 GB twice) fits", "--context", "262144")
        w.put("free", str(149 * 10 ** 8))
        expect("and just enough", w.run("plan", "--context", "262144") == 0 and "disk space is short" in w.out, w.out)
        w.put("free", str(500 * 10 ** 9))
        w.memory(64, 4)
        refused("no memory", "not enough memory")
        expect("no memory, forced", w.run("plan", "--force-memory") == 0 and "not enough memory" in w.out, w.out)
        w.memory(64, 60)
        w.engine("old")
        refused("a binary without env", "does not tell the machine")
        w.engine("refuses")
        refused("files the engine does not take", "is not in the vocabulary", status=4)
        w.engine("changes")
        refused("a draft list that changes while the engine reads", "or a file has changed since the plan was made")
        w.engine("serves")
        w.put("no-manager", "")
        refused("no user manager", "no systemd user manager")
        os.remove(w.d + "/no-manager")
        refused("a long path of -L", "more than 400 bytes", "--save-requests", w.d + "/" + "/".join(["d" * 99] * 4))
        refused("a plan that is another now", "not 0123", "--expect", "0123")
        w.put("bad.gguf", "no model")
        refused("no model file", "not a GGUF version 3 file", "--model", w.d + "/bad.gguf")
        refused("no such file", "No such file", "--model", w.d + "/none.gguf")
        gguf(w.d + "/part.gguf", SMALL[:1])
        refused("a file that is no whole model", "no tensor per_layer_token_embd.weight", "--model", w.d + "/part.gguf")
        w.kept = False
        w.engine("serves")
        refused("-c of a binary without it", "no option -c", "--conversations", "6")
        refused("-R of a binary without it", "no option -R", "--requests", "4")
        expect("a binary without -c", w.run("plan") == 0 and "-c" not in w.words(), w.out)
        expect("rollback without a unit before", w.run("rollback") == 3 and w.did == [], w.out)
        expect("status without a service", w.run("status") == 1 and "not installed" in w.out, w.out)

        # A port whose last connections wait in TIME_WAIT: free for the engine, not for a plain bind.
        with socket.socket() as s:
            s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            s.bind(("127.0.0.1", w.port))
            s.listen(1)
            client = socket.create_connection(("127.0.0.1", w.port))
            server, _ = s.accept()
            server.close()                      # the side of the port closes first
            client.recv(1)
            client.close()
        plain = socket.socket()
        try:
            plain.bind(("127.0.0.1", w.port))
            expect("the case of TIME_WAIT is one", False, "a plain bind succeeds")
        except OSError:
            pass
        plain.close()
        expect("a port in TIME_WAIT is free", w.run("plan") == 0, w.out)


# ---- installing, changing, going back ----

START = ["daemon-reload", "enable inferasm.service", "reset-failed inferasm.service", "restart inferasm.service"]


def life():
    # A path with a space, % and $ goes through the unit.
    with World(path="models/a b/100% $HOME.gguf") as w:
        expect("first installation", w.run("apply") == 0 and w.did == START, f"{w.did} {w.out}")
        first, s, words = w.bytes(), w.service(), w.words()
        release = os.path.dirname(words[0])
        expect("the process has the model's path", open(f"/proc/{s['pid']}/cmdline").read().split("\0")[-2] == w.model)
        expect("the release", sorted(os.listdir(release)) == ["draft-ids.txt", "inferasm", "inferasm.service"] and
               open(release + "/inferasm.service", "rb").read() == first and os.access(release + "/inferasm", os.X_OK) and
               os.path.dirname(os.path.dirname(release)) == w.lib, release)
        expect("the state directory is private", stat.S_IMODE(os.stat(w.state).st_mode) == 0o700)
        expect("no unit before the first", w.bytes(previous=True) is None and s["enabled"])
        expect("status of a service that answers", w.run("status") == 0 and "answers on port" in w.out, w.out)
        expect("the same again: nothing to do", w.run("apply", "--restart") == 0 and w.did == [] and w.bytes() == first and
               w.service()["pid"] == s["pid"], w.out)
        w.memory(128, 50)
        w.run("plan")
        expect("the memory of the service counts as free", "40.0 GiB that the installed service holds" in w.out and
               "To be had: 90.0 GiB" in w.out, w.out)
        w.memory(128, 120)

        # Another draft list under the same options: a release of its own.
        w.put("ids.txt", "3\n4\n5\n")
        expect("staged without --restart", w.run("apply") == 0 and w.did == [] and w.bytes() == first and
               w.service()["pid"] == s["pid"] and "--restart" in w.out, w.out)
        second = os.path.dirname(w.words()[0])
        expect("a changed draft list is another release", second != release and
               open(second + "/draft-ids.txt").read() == "3\n4\n5\n" and open(release + "/draft-ids.txt").read() == "1\n2\n", second)
        expect("the change", w.run("apply", "--restart") == 0 and w.did == START and w.service()["pid"] != s["pid"], w.out)
        new = w.bytes()
        expect("the unit before is kept", new != first and w.bytes(previous=True) == first)

        # Another run at the same time, and a release that is not what was installed.
        w.put("ids.txt", "6\n")
        with open(w.lib + "/.lock", "w") as f:
            fcntl.flock(f, fcntl.LOCK_EX)
            for command in ("apply", "rollback"):
                expect(f"{command} while another run is at work", w.run(command, "--restart") == 3 and w.did == [] and
                       "another run" in w.out and w.bytes() == new, w.out)
        w.put("ids.txt", "1\n2\n")
        os.rename(release + "/draft-ids.txt", w.d + "/kept-ids")
        w.put(os.path.relpath(release, w.d) + "/draft-ids.txt", "1\n")
        expect("a release that was changed", w.run("apply", "--restart") == 3 and w.did == [] and w.bytes() == new and
               "is not what was installed there" in w.out, w.out)
        os.replace(w.d + "/kept-ids", release + "/draft-ids.txt")

        # Back, first without a restart.
        pid = w.service()["pid"]
        expect("rollback without --restart", w.run("rollback") == 0 and w.bytes() == first and w.did == ["daemon-reload"] and
               w.service()["pid"] == pid and "systemctl --user restart" in w.out, w.out)
        expect("and back again, with it", w.run("rollback", "--restart") == 0 and w.bytes() == new and w.did == START, w.out)
        expect("rollback", w.run("rollback", "--restart") == 0 and w.bytes() == first and w.service()["pid"] != pid and
               w.run("status") == 0, w.out)
        before = w.bytes(previous=True)

        # A new server that fails.  The stand-in for systemd refuses the fifth start.
        for mode, more in (("crash", ""), ("dies", ""), ("other", ""), ("serves", "another program")):
            w.engine(mode, "fails " + mode + more)
            if more:
                w.put("exe", "/usr/bin/other")
            pid = w.service()["pid"]
            status = w.run("apply", "--restart")
            if more:                            # the unit before is another program then too
                expect("not the program that was installed", status == 6 and "is /usr/bin/other" in w.out, w.out)
                os.remove(w.d + "/exe")
                expect("the unit before is in place all the same", w.bytes() == first)
                w.systemctl("restart", "inferasm.service")
                continue
            expect(f"a server that fails ({mode}): status", status == 1, f"{status}: {w.out}")
            expect(f"a server that fails ({mode}): the unit before, byte for byte", w.bytes() == first and
                   w.bytes(previous=True) == before)
            expect(f"a server that fails ({mode}): the service before runs", w.service()["pid"] not in (0, pid) and
                   w.run("status") == 0 and w.words() == [] and release in w.out, w.out)
        # Commands that fail.
        w.engine("serves", "commands")
        for command, times, status in (("daemon-reload", 1, 1), ("enable", 1, 1), ("restart", 1, 1), ("restart", 9, 6)):
            w.put("fail", f"{command} {times}")
            got = w.run("apply", "--restart")
            os.remove(w.d + "/fail")
            expect(f"{command} fails {times} times: status {status}, the unit before",
                   got == status and w.bytes() == first, f"{got}: {w.out}")
        w.systemctl("restart", "inferasm.service")
        # No answer while the process lives: reported, not undone.
        w.engine("hang")
        got = w.run("apply", "--restart", "--start-timeout", "2")
        expect("no answer in time: status 5, the new unit stays", got == 5 and w.bytes() not in (first, None) and
               w.service()["pid"] and w.did == START, f"{got}: {w.out}")
        expect("status of a server that does not answer", w.run("status") == 1, w.out)
        expect("the way back from there", w.run("rollback", "--restart") == 0 and w.bytes() == first, w.out)
        w.engine("late")
        expect("a server that takes its time", w.run("apply", "--restart") == 0 and w.did == START, w.out)


def first():
    """A first installation that fails, and units that were written by hand."""
    with World() as w:                          # the first installation fails: nothing is left in use
        w.engine("crash")
        got = w.run("apply")
        expect("a first installation that fails: no unit", got == 1 and w.bytes() is None and not w.service()["enabled"] and
               not w.service()["pid"] and w.service()["loaded"] is None, f"{got}: {w.out}")
        # A unit written by hand, not running, with bytes of its own.
        old = b"[Service]\nExecStart=/bin/true serve 1 \xff\n# no line end"
        os.makedirs(os.path.dirname(w.unit), exist_ok=True)
        with open(w.unit, "wb") as f:
            f.write(old)
        got = w.run("apply")
        expect("a unit written by hand comes back", got == 1 and w.bytes() == old and not w.service()["pid"] and
               not w.service()["enabled"], f"{got}: {w.out}")

    # A unit written by hand that names its program with %h, or starts it through another
    # one: it runs, though the process is not what the first word says.
    for exe in (None, "/usr/bin/other"):
        with World() as w:
            shutil.copy(w.d + "/inferasm", w.d + "/home/inferasm")
            w.by_hand(f"[Service]\nExecStart=%h/inferasm serve {w.port} {w.model}\n")
            old, name = w.bytes(), f"a unit by hand ({exe or '%h'})"
            os.chmod(w.unit, 0o600)
            w.engine("crash")
            if exe:
                w.put("exe", exe)
            got = w.run("apply", "--restart")
            expect(f"{name} comes back and runs", got == 1 and w.bytes() == old and w.service()["pid"] and
                   stat.S_IMODE(os.stat(w.unit).st_mode) == 0o600 and not w.service()["enabled"], f"{got}: {w.out}")
            if exe:
                os.remove(w.d + "/exe")
            w.engine("serves")
            first = w.run("apply", "--restart")
            w.put("ids.txt", "8\n")
            second = w.run("apply", "--restart")
            expect(f"{name}: a copy is left after two changes", (first, second) == (0, 0) and w.bytes(previous=True) != old and
                   old in w.units(), w.out)
            for path in os.listdir(w.lib + "/previous"):
                if open(f"{w.lib}/previous/{path}", "rb").read() == old:
                    expect("which others cannot read", stat.S_IMODE(os.stat(f"{w.lib}/previous/{path}").st_mode) == 0o600)
            w.put("home/.local/lib/inferasm/previous/inferasm.service", old.decode())
            if exe:
                w.put("exe", exe)
            got = w.run("rollback", "--restart")
            expect(f"{name}: rollback to it", got == 0 and w.bytes() == old and w.service()["pid"], f"{got}: {w.out}")

    # Who reads the output goes away while the service starts: that is no failure of it.
    with World() as w:
        w.engine("late")
        line, env = w.line("apply")
        p = subprocess.Popen(line, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env, cwd=w.d)
        for text in p.stdout:
            if text.startswith("Asking the engine"):
                break
        p.stdout.close()
        said = p.stderr.read()
        expect("output that nobody reads", p.wait() == 0 and w.bytes() is not None and w.service()["pid"], f"{p.returncode}: {said}")


def builds():
    """Which build the program is and which one is installed: read from the files, and words
    for a program that does not name it or cannot be read."""
    one, two = "0123456789abcdef", "fedcba9876543210"

    def shown(text):
        return re.findall(r"^\s*build +(.*)$", w.out, re.M) == [text]
    with World() as w:
        unnamed = "not known (the program does not name it)"
        expect("the builds: a program from before", w.run("plan") == 0 and shown(unnamed + "; none is installed"), w.out)
        expect("status without a service names no build", w.run("status") == 1 and "build" not in w.out, w.out)
        expect("installed", w.run("apply") == 0, w.out)
        expect("status: a program from before", w.run("status") == 0 and shown(unnamed), w.out)
        w.engine("serves", f"inferasm build {one}")
        w.run("plan")
        expect("plan: the new build and the installed one", shown(f"{one}; installed now: {unnamed}"), w.out)
        expect("installed over it", w.run("apply", "--restart") == 0 and w.run("status") == 0 and shown(one), w.out)
        w.engine("serves", f"inferasm build {two}")
        w.run("plan")
        expect("plan: two builds", shown(f"{two}; installed now: {one}"), w.out)
        expect("status: the program that runs, not the new one", w.run("status") == 0 and shown(one), w.out)
        w.systemctl("stop", "inferasm.service")
        w.run("plan")
        expect("plan: the build of a service that does not run", shown(f"{two}; installed now: {one}"), w.out)
        w.put("home/.config/systemd/user/inferasm.service", "[Service]\nExecStart=%h/none serve 1 m\n")
        w.run("status")
        expect("status: a program that cannot be read", shown("not known (the program cannot be read)"), w.out)


def older():
    """A program that takes shorter conversations drops the whole file of -k for a longer one:
    whoever installs it or goes back to it is told, and nobody else."""
    text = "takes 131,072 tokens at the most. If one conversation in "
    with World() as w:
        w.engine("serves", "inferasm: the context is capped at 131072 tokens")
        w.run("plan")
        path = value(w.words(), "-k")
        expect("an older program, no kept file", w.run("apply") == 0 and text not in w.out, w.out)
        os.makedirs(w.state, exist_ok=True)
        with open(path, "wb") as f:
            f.write(load(INSTALLER).kept_header(os.path.getsize(w.model) ^ 1_700_000_000) + bytes(8))
        expect("an older program over a kept file", w.run("plan") == 0 and text + path in w.out, w.out)
        w.engine("serves", "inferasm: the context is capped at 262144 tokens")
        expect("a program of today", w.run("plan") == 0 and text not in w.out, w.out)
        expect("and installed", w.run("apply", "--restart") == 0 and text not in w.out, w.out)
        expect("back to the older one", w.run("rollback") == 0 and text + path in w.out, w.out)
        expect("and forward again", w.run("rollback", "--restart") == 0 and text not in w.out, w.out)


def cut_off():
    """An installer that ends half-way."""
    # A rename that fails, or before or after which the installer is gone (a crash, a power
    # cut): one unit or the other, whole.
    for how in ("fail", "before", "gone"):
        reached = False
        for n in range(1, 9):
            with World() as w:
                w.put("home/.config/systemd/user/inferasm.service", "[Service]\nExecStart=/bin/true\n")
                old = w.bytes()
                w.put("rename", f"{how} {n}")
                status = w.run("apply")
                os.remove(w.d + "/rename")
                now = w.bytes()
                whole = now == old or now is not None and now.startswith(b"# Written by") and now.endswith(b"WantedBy=default.target\n")
                expect(f"rename {n} {how}: a whole unit", whole and "Traceback" not in w.out, f"{status}: {now} {w.out}")
                expect(f"rename {n} {how}: a new unit only with the old one kept", now == old or
                       w.bytes(previous=True) == old)
                expect(f"rename {n} {how}: the next run goes through", w.run("apply", "--restart") == 0, w.out)
                reached = reached or status == 0
            if status == 0:
                break
        expect(f"every rename was tried ({how})", reached and n == 7, n)


def cut_off_back():
    # The same for the way back: neither of the two units is lost.
    for restart in ([], ["--restart"]):
        with World() as w:
            w.by_hand("[Service]\nExecStart=/bin/sleep 600\n")
            hand = w.bytes()
            expect("installed over a unit by hand", w.run("apply", "--restart") == 0, w.out)
            shutil.rmtree(w.lib + "/previous")          # (as if the copies were not there)
            for n in range(1, 6):
                w.put("home/.local/lib/inferasm/previous/inferasm.service", hand.decode())
                now = w.bytes()
                w.put("rename", f"before {n}")
                status = w.run("rollback", *restart)
                os.remove(w.d + "/rename")
                expect(f"rollback {restart}, gone before rename {n}: both units are there", {hand, now} <= set(w.units()), w.out)
                if status != 99:
                    break
                for path in os.listdir(w.lib + "/previous"):
                    os.remove(f"{w.lib}/previous/{path}")
                w.put("home/.config/systemd/user/inferasm.service", now.decode())
            expect(f"rollback {restart}: every rename was tried", status in (0, 5) and n == 5, f"{n} {status}")


# ---- an installation of before D107, when the program was q4asm ----

MOVE = [f"stop {OLD}", f"disable {OLD}", "daemon-reload", f"enable {NOW}", f"reset-failed {NOW}", f"restart {NOW}"]
BACK = [f"stop {NOW}", f"disable {NOW}", "daemon-reload", f"enable {OLD}", f"reset-failed {OLD}", f"restart {OLD}"]
NO_MODEL = dict(model=False, ids=False, port=False)     # the installer's line without --model: the options are carried


def new_line(old, release):
    """The command line of the new unit for the one of before D107: the same words, but for
    the program and the draft list, which lie in the new release."""
    return [release + "/inferasm"] + [release + "/draft-ids.txt" if x.endswith("/draft-ids.txt") else x for x in old[1:]]


def ours(unit):
    return unit is not None and unit.startswith(b"# Written by deploy/install of inferasm") and unit.endswith(b"WantedBy=default.target\n")


def in_use(service):
    return bool(service.get("enabled") or service.get("pid"))


def copies(w):
    """The copies of replaced units that stay, by their content."""
    folder = w.lib + "/previous"
    return [open(f"{folder}/{n}", "rb").read() for n in (os.listdir(folder) if os.path.isdir(folder) else [])
            if re.fullmatch(r"[0-9a-f]{16}\.service", n)]


def before_plans():
    """What `plan` and `status` say of an installation of before D107, and that they change nothing."""
    with World() as w:
        old = w.before()
        home, service = tree(w.home), w.service(OLD)
        got = w.run("plan", **NO_MODEL)
        words = w.words()
        release = os.path.dirname(words[0])
        expect("before D107: plan: status", got == 0, f"{got}: {w.out}")
        expect("before D107: plan names the unit, its process and its program",
               f"before D107  {OLD} is installed and runs, process {service['pid']}; its program is {old[0]}. "
               f"`apply` moves it to {NOW}" in w.out, w.out)
        expect("before D107: plan shows the options it carries, as a line for the installer",
               f"options      those of {OLD}, since no --model is given: --model {w.model} --port {w.port} --no-spec "
               f"--conversations 4 --kept-file {w.kept0} --idle-seconds 600 --draft-ids {old[8]} --tables copy\n" in w.out, w.out)
        expect("before D107: plan: the command line of before, in a release of the new directory",
               os.path.dirname(os.path.dirname(release)) == w.lib and words == new_line(old, release), words)
        expect("before D107: plan: the build of the program that runs", f"; installed now: {BUILD0}\n" in w.out, w.out)
        expect("before D107: plan: what would change",
               f"the installation of before D107 is moved: {OLD} is stopped and disabled, and its file goes from {w.unit0} "
               f"to {w.lib}/previous/{OLD}, for `rollback`" in w.out and f"new: {w.unit}\n" in w.out and
               f"the service runs, as {OLD}: it is stopped, and the new one started, only with --restart" in w.out, w.out)
        expect("before D107: plan says what the new service goes on writing to",
               "its programs, its releases and its files of conversations stay where they are: the installer moves and deletes "
               f"nothing of them; the new service goes on writing to {w.kept0}\n" in w.out, w.out)
        expect("before D107: plan says that the unit before of the installer of then is not gone back to",
               f"{w.lib0}/previous/{OLD} is the unit before of the installer of before D107. It stays there" in w.out, w.out)
        expect("before D107: plan changes nothing", tree(w.home) == home and w.did == [] and w.service(OLD) == service, w.did)
        expect("before D107: status names the unit", w.run("status") == 0 and f"unit      {w.unit0}, enabled\n" in w.out and
               "the unit of before D107, when the program was q4asm" in w.out and f"build     {BUILD0}\n" in w.out and
               "rollback  nothing to go back to\n" in w.out and
               f"{w.lib0}/previous/{OLD}, the unit before of the installer of before D107, stays there" in w.out, w.out)
        expect("before D107: status changes nothing", tree(w.home) == home and w.did == [], w.did)
        w.systemctl("stop", OLD)
        got = w.run("plan", **NO_MODEL)
        expect("before D107: plan for a service that does not run", got == 0 and f"{OLD} is installed, not running; its program is "
               f"{old[0]}." in w.out and "the service is not running: it is enabled and started" in w.out and
               w.words() == new_line(old, release), w.out)
        w.systemctl("disable", OLD)
        w.run("plan", **NO_MODEL)
        expect("before D107: plan for a service that is not enabled", f"{OLD} is installed, not running, not enabled; " in w.out, w.out)

    m = load(INSTALLER)
    with tempfile.TemporaryDirectory() as d:        # which build a program is, under either name
        for text, build in ((b"\0inferasm build 0123456789abcdef\n\0", "0123456789abcdef"),
                            (b"x q4asm build fedcba9876543210 (macOS)\n", "fedcba9876543210"),
                            (b"inferasm build 0123456789abcde\n", "not known (the program does not name it)"),
                            (b"q4asm: build 0123456789abcdef\n", "not known (the program does not name it)"),
                            (b"asm build 0123456789abcdef\n", "not known (the program does not name it)")):
            with open(d + "/program", "wb") as f:
                f.write(text)
            expect(f"the build of a program with {text!r}", m.build_of(d + "/program") == build, m.build_of(d + "/program"))


def moves():
    """`apply` moves an installation of before D107, `rollback` brings it back, and again."""
    with World() as w:
        old = w.before()
        unit0, pid0 = w.bytes(name=OLD), w.service(OLD)["pid"]
        lib0, state0 = tree(w.lib0), tree(w.state0)
        got = w.run("apply", **NO_MODEL)
        release = os.path.dirname(w.words()[0])
        expect("moving: a service that runs is left alone without --restart", got == 0 and w.did == [] and
               w.bytes(name=OLD) == unit0 and w.bytes() is None and w.service(OLD)["pid"] == pid0 and "--restart" in w.out, w.out)
        expect("moving: the release has the program under its name and the draft list of before",
               sorted(os.listdir(release)) == ["draft-ids.txt", "inferasm", "inferasm.service"] and
               open(release + "/draft-ids.txt").read() == "7\n8\n", release)
        got = w.run("apply", "--restart", **NO_MODEL)
        expect("moved: status and the commands", got == 0 and w.did == MOVE, f"{got} {w.did} {w.out}")
        new = w.bytes()
        expect("moved: the new unit is in place, the one of before is not",
               ours(new) and w.bytes(name=OLD) is None and open(release + "/inferasm.service", "rb").read() == new, new)
        expect("moved: the unit of before is kept for rollback under its name, with its mode, and no other",
               w.bytes(previous=True, name=OLD) == unit0 and w.bytes(previous=True) is None and
               stat.S_IMODE(os.stat(f"{w.lib}/previous/{OLD}").st_mode) == 0o600)
        expect("moved: and a copy of it that stays", copies(w) == [unit0], os.listdir(w.lib + "/previous"))
        s0, s = w.service(OLD), w.service()
        expect("moved: the service of before is stopped, disabled and gone from systemd",
               not s0["pid"] and not s0["enabled"] and s0["loaded"] is None, s0)
        expect("moved: the new service runs and is enabled", s["pid"] and s["enabled"], s)
        expect("moved: its command line is the one of before, but for the release", w.process() == new_line(old, release), w.process())
        expect("moved: the directories of before are as they were, byte for byte", tree(w.lib0) == lib0 and tree(w.state0) == state0)
        expect("moved: no state directory of the new name, the conversations lie where they lay", not os.path.exists(w.state))
        expect("moved: status", w.run("status") == 0 and f"unit      {w.unit}, enabled\n" in w.out and "before D107" not in w.out and
               f"rollback  possible, to {OLD}\n" in w.out, w.out)
        expect("moved: without --model there is nothing to carry now", w.run("apply", **NO_MODEL) == 2 and
               "--model is needed" in w.out and w.did == [], w.out)

        # Back: a unit of another name, so only with --restart.
        pid = w.service()["pid"]
        got = w.run("rollback")
        expect("back without --restart: refused, nothing changed", got == 3 and w.did == [] and w.bytes() == new and
               w.bytes(name=OLD) is None and w.service()["pid"] == pid and "--restart" in w.out and OLD in w.out, f"{got}: {w.out}")
        got = w.run("rollback", "--restart")
        expect("back: status and the commands", got == 0 and w.did == BACK, f"{got} {w.did} {w.out}")
        expect("back: the unit of before is in place, byte for byte and with its mode; the new one is not",
               w.bytes(name=OLD) == unit0 and stat.S_IMODE(os.stat(w.unit0).st_mode) == 0o600 and w.bytes() is None)
        expect("back: the new unit is the one kept now, and no other", w.bytes(previous=True) == new and
               w.bytes(previous=True, name=OLD) is None and sorted(copies(w)) == sorted([unit0, new]))
        expect("back: the service of before runs with its line, enabled; the new one is stopped, disabled, gone",
               w.process(OLD) == old and w.service(OLD)["enabled"] and not w.service()["pid"] and not w.service()["enabled"]
               and w.service()["loaded"] is None, w.service())
        expect("back: the directories of before are as they were", tree(w.lib0) == lib0 and tree(w.state0) == state0)
        expect("back: status", w.run("status") == 0 and "the unit of before D107" in w.out and
               f"rollback  possible, to {NOW}\n" in w.out, w.out)
        got = w.run("rollback", "--restart")
        expect("and forth again", got == 0 and w.did == MOVE and w.bytes() == new and w.bytes(name=OLD) is None and
               w.bytes(previous=True, name=OLD) == unit0 and w.bytes(previous=True) is None and
               w.process() == new_line(old, release), f"{got} {w.did} {w.out}")

        # A change after the move is one of the unit of now: it is the unit before then.
        w.put("ids.txt", "5\n")
        got = w.run("apply", "--restart")
        expect("a change after the move", got == 0 and w.did == START and w.bytes(previous=True) == new and
               w.bytes(previous=True, name=OLD) is None and unit0 in copies(w), f"{got} {w.did} {w.out}")
        expect("the directories of before are still as they were", tree(w.lib0) == lib0 and tree(w.state0) == state0)


def move_fails():
    """The new server of a move fails: the installation of before D107 is back as it was."""
    for running, enabled in ((True, True), (True, False), (False, True), (False, False)):
        with World() as w:
            what = f"a move that fails (ran: {running}, enabled: {enabled})"
            old = w.before(running=running, enabled=enabled)
            unit0, pid0 = w.bytes(name=OLD), w.service(OLD)["pid"]
            lib0, state0 = tree(w.lib0), tree(w.state0)
            w.engine("crash")
            got = w.run("apply", "--restart", **NO_MODEL)
            expect(f"{what}: status 1", got == 1, f"{got}: {w.out}")
            expect(f"{what}: the unit of before is back, byte for byte and with its mode; the new one is gone",
                   w.bytes(name=OLD) == unit0 and stat.S_IMODE(os.stat(w.unit0).st_mode) == 0o600 and w.bytes() is None, w.out)
            s0, s = w.service(OLD), w.service()
            expect(f"{what}: its service runs and is enabled as before", (s0["pid"] not in (0, pid0) if running else not s0["pid"])
                   and s0["enabled"] == enabled and s0["loaded"] == unit0.decode() and w.process(OLD) == (old if running else []), s0)
            expect(f"{what}: the new service is stopped, disabled and gone", not s["pid"] and not s["enabled"] and s["loaded"] is None, s)
            expect(f"{what}: no unit before, as there was none; the copy stays", w.bytes(previous=True) is None and
                   w.bytes(previous=True, name=OLD) is None and copies(w) == [unit0])
            expect(f"{what}: the directories of before are as they were", tree(w.lib0) == lib0 and tree(w.state0) == state0)
            w.engine("serves")
            got = w.run("apply", "--restart", **NO_MODEL)
            expect(f"{what}: and with a server that answers it is moved", got == 0 and ours(w.bytes()) and w.bytes(name=OLD) is None and
                   w.bytes(previous=True, name=OLD) == unit0, f"{got}: {w.out}")
    # The process is not the program of the unit, of the new one and then of the one of
    # before, which the installer of then wrote: it knows what that one must be too.
    with World() as w:
        w.before()
        unit0 = w.bytes(name=OLD)
        w.put("exe", "/usr/bin/other")
        got = w.run("apply", "--restart", **NO_MODEL)
        expect("a move to another program, and back to another: status 6, the unit of before in place", got == 6 and
               "is /usr/bin/other" in w.out and f"{OLD} is in place again and did not start either" in w.out and
               w.bytes(name=OLD) == unit0 and w.bytes() is None, f"{got}: {w.out}")
    # No answer while the process lives: the new unit stays, and the way back is open.
    with World() as w:
        old = w.before()
        unit0 = w.bytes(name=OLD)
        w.engine("hang")
        got = w.run("apply", "--restart", "--start-timeout", "2", **NO_MODEL)
        expect("a move whose server does not answer in time: status 5, the new unit stays", got == 5 and w.did == MOVE and
               ours(w.bytes()) and w.bytes(name=OLD) is None and w.service()["pid"] and not in_use(w.service(OLD)), f"{got}: {w.out}")
        got = w.run("rollback", "--restart")
        expect("a move whose server does not answer in time: the way back", got == 0 and w.did == BACK and
               w.bytes(name=OLD) == unit0 and w.bytes() is None and w.process(OLD) == old, f"{got}: {w.out}")
    # A command of the move that fails: the same way back.
    for command, status in (("stop", 1), ("disable", 1), ("enable", 1), ("restart", 1)):
        with World() as w:
            old = w.before()
            unit0, file0 = w.bytes(name=OLD), os.stat(w.unit0).st_ino
            w.put("fail", f"{command} 1")
            got = w.run("apply", "--restart", **NO_MODEL)
            os.remove(w.d + "/fail")
            expect(f"a move whose {command} fails: status {status}, the unit of before is back and runs", got == status and
                   w.bytes(name=OLD) == unit0 and w.bytes() is None and w.process(OLD) == old and w.service(OLD)["enabled"] and
                   not in_use(w.service()), f"{got}: {w.out}")
            if command in ("stop", "disable"):      # (it had not left its place)
                expect(f"a move whose {command} fails: the unit of before is the same file, not one written anew",
                       os.stat(w.unit0).st_ino == file0)


def whole(w, unit0, what):
    """After an installer that ended half-way through a move or the way back: a unit is in
    place, what is in place is whole, the two are not both in use, the unit of before is not
    lost, and `status` tells."""
    here, there = w.bytes(), w.bytes(name=OLD)
    said = w.out
    expect(f"{what}: a unit is in place", here is not None or there is not None, said)
    expect(f"{what}: what is in place is whole", (here is None or ours(here)) and there in (None, unit0) and "Traceback" not in said,
           f"{here} {there} {said}")
    expect(f"{what}: the two units are not both in use", not (in_use(w.service()) and in_use(w.service(OLD))),
           f"{w.service()} {w.service(OLD)}")
    expect(f"{what}: the unit of before D107 is kept", unit0 in w.units(), said)
    got = w.run("status")
    expect(f"{what}: status tells", got in (0, 1) and "Traceback" not in w.out and "unit      " in w.out and "not installed" not in w.out,
           f"{got}: {w.out}")
    if here is not None and there is None:      # the new unit alone is in place: the way back leads to the one of before
        expect(f"{what}: status names the way back", f"rollback  possible, to {OLD}\n" in w.out, w.out)
        got = w.run("rollback", "--restart")
        expect(f"{what}: rollback reaches the unit of before D107, byte for byte", got == 0 and w.bytes(name=OLD) == unit0 and
               w.bytes() is None and w.service(OLD)["pid"] and not in_use(w.service()), f"{got}: {w.out}")


def cut_off_move():
    """An installer that ends half-way through a move.  A move has eight steps that can be
    cut: three files of the release, the copy of the unit of before that stays, the one for
    rollback, the new unit, the unit of before taken away, and then none."""
    for how in ("fail", "before", "gone"):
        reached = False
        for n in range(1, 12):
            with World() as w:
                w.before()
                unit0 = w.bytes(name=OLD)
                w.put("rename", f"{how} {n}")
                status = w.run("apply", "--restart")
                os.remove(w.d + "/rename")
                whole(w, unit0, f"a move cut at step {n} ({how})")
                got = w.run("apply", "--restart")
                expect(f"a move cut at step {n} ({how}): the next run goes through", got == 0 and ours(w.bytes()) and
                       w.bytes(name=OLD) is None and unit0 in w.units() and w.service()["pid"] and not in_use(w.service(OLD)),
                       f"{got}: {w.out}")
                reached = reached or status == 0
            if status == 0:
                break
        expect(f"every step of a move was tried ({how})", reached and n == 8, n)

    # The same on the way back from a new server that fails.  It has three steps more: the
    # unit of before put in its place again, the new one taken away, the one for rollback too.
    for how in ("fail", "before", "gone"):
        for n in range(8, 14):
            with World() as w:
                old = w.before()
                unit0 = w.bytes(name=OLD)
                w.engine("crash")
                w.put("rename", f"{how} {n}")
                status = w.run("apply", "--restart")
                os.remove(w.d + "/rename")
                whole(w, unit0, f"the way back of a move cut at step {n} ({how})")
                expect(f"the way back of a move cut at step {n} ({how}): status", status == (1 if n == 11 else 6 if how == "fail" else 99),
                       f"{status}: {w.out}")
                w.engine("serves")
                got = w.run("apply", "--restart")
                expect(f"the way back of a move cut at step {n} ({how}): the next run goes through", got == 0 and ours(w.bytes()) and
                       w.bytes(name=OLD) is None and unit0 in w.units() and w.service()["pid"] and not in_use(w.service(OLD)),
                       f"{got}: {w.out}")
            if status == 1:
                break
        expect(f"every step of the way back of a move was tried ({how})", status == 1 and n == 11, f"{n} {status}")


def cut_off_return():
    """An installer that ends half-way through `rollback` to the unit of before D107.  Five
    steps can be cut: the copy of the new unit that stays, the one for rollback, the unit of
    before in its place, the new one taken away, and last, when the service of before
    answers, the old one for rollback taken away.  A failure of that last step is told and
    changes nothing: the run ends well."""
    for how in ("fail", "before", "gone"):
        for n in range(1, 9):
            with World() as w:
                w.before()
                unit0 = w.bytes(name=OLD)
                expect("moved, for the way back", w.run("apply", "--restart") == 0, w.out)
                new = w.bytes()
                w.put("rename", f"{how} {n}")
                status = w.run("rollback", "--restart")
                said = w.out
                os.remove(w.d + "/rename")
                whole(w, unit0, f"rollback to the unit of before cut at step {n} ({how})")
                expect(f"rollback to the unit of before cut at step {n} ({how}): both units are there", {unit0, new} <= set(w.units()), w.out)
                got = w.run("apply", "--restart")
                expect(f"rollback to the unit of before cut at step {n} ({how}): the next run goes through", got == 0 and
                       ours(w.bytes()) and w.bytes(name=OLD) is None and unit0 in w.units() and w.service()["pid"] and
                       not in_use(w.service(OLD)), f"{got}: {w.out}")
            if status == 0:
                break
        expect(f"every step of rollback to the unit of before was tried ({how})", status == 0 and n == (5 if how == "fail" else 6),
               f"{n} {status}")
        if how == "fail":
            expect("the unit before that could not be taken away is told", "could not be taken away" in said, said)


def carrying():
    """Which options of a unit of before D107 are carried, which are not, and what is refused."""
    with World() as w:
        old = w.before(line="-t 2 -c 4 -k @KEPT@ -K 600 -F @IDS@ -P", running=False)
        ident = f"{os.path.getsize(w.model) ^ 1_700_000_000:016x}"

        def plan(*words, **more):
            status = w.run("plan", *words, **(more or NO_MODEL))
            return w.words() if status == 0 else [f"status {status}"]
        words = plan()
        expect("carried: every option of the line", words[1:] == ["-t", "2", "-c", "4", "-k", w.kept0, "-K", "600", "-F",
               os.path.dirname(words[0]) + "/draft-ids.txt", "-P", "serve", str(w.port), w.model], words)
        # An option that is given counts, the others are still carried.
        words = plan("--conversations", "2", "--tables", "file", "--threads", "3")
        expect("given before carried: -c, -P and -t", words[1:] == ["-t", "3", "-c", "2", "-k", w.kept0, "-K", "600", "-F",
               os.path.dirname(words[0]) + "/draft-ids.txt", "serve", str(w.port), w.model], words)
        words = plan("--no-keep")
        expect("given before carried: --no-keep", "-k" not in words and "-K" not in words and value(words, "-c") == "4", words)
        words = plan("--state-dir", w.d + "/st")
        expect("given before carried: --state-dir", value(words, "-k") == f"{w.d}/st/kept-{ident}.bin" and
               f"{OLD} keeps its conversations in {w.kept0}, written with the same files: --kept-file" in w.out, w.out)
        words = plan("--kept-file", w.d + "/k.bin", "--idle-seconds", "5")
        expect("given before carried: --kept-file and --idle-seconds", value(words, "-k") == w.d + "/k.bin" and value(words, "-K") == "5", words)
        expect("given before carried: --no-draft-ids", "-F" not in plan("--no-draft-ids") and "-P" in w.words())
        expect("given before carried: --spec", value(plan("--spec", "auto"), "-s") == "auto")
        other = own_port()
        expect("given before carried: --port", plan("--port", str(other))[-2:] == [str(other), w.model], w.out)
        w.run("apply", "--spec", "gain", "--no-spec", **NO_MODEL)
        expect("--spec and --no-spec exclude each other", "exclude each other" in w.out and w.did == [], w.out)

        # With --model nothing is carried: the plan is the one of a machine without the unit,
        # but for the file of conversations, which is of these model files.
        expect("with --model: status", w.run("plan") == 0, w.out)
        words = w.words()
        expect("with --model nothing is carried", "-t" not in words and value(words, "-c") == "8" and value(words, "-K") == "600" and
               "those of " + OLD not in w.out, w.out)
        expect("with --model: the conversations of before go on where they lie", value(words, "-k") == w.kept0 and
               f"the file of {OLD}, written with these model files: its conversations go on" in w.out, w.out)
        with open(w.kept0, "r+b") as f:             # of other files: the identity at the end of its header
            f.seek(48)
            f.write(bytes(8))
        w.run("plan")
        expect("with --model: a file of other model files is not taken", value(w.words(), "-k") == f"{w.state}/kept-{ident}.bin" and
               "go on" not in w.out and "--kept-file with that path" not in w.out, w.out)
        with open(w.kept0, "r+b") as f:
            f.seek(48)
            f.write(struct.pack("<Q", os.path.getsize(w.model) ^ 1_700_000_000))
        for more, text in ((["--state-dir", w.d + "/st"], f"{w.d}/st/kept-{ident}.bin"), (["--kept-file", w.d + "/k.bin"], w.d + "/k.bin"),
                           (["--no-keep"], None)):
            w.run("plan", *more)
            expect(f"with --model and {more[0]}: the place that is asked for", value(w.words(), "-k") == text, w.out)
        state0 = tree(w.state0)
        got = w.run("apply")                        # (the service does not run: no --restart is needed)
        expect("with --model: moved, and the process has the file of before", got == 0 and w.did == MOVE and
               value(w.process(), "-k") == w.kept0 and tree(w.state0) == state0 and not os.path.exists(w.state), f"{got}: {w.out}")

    # What the installer cannot say with its own options is refused, with nothing changed.
    with World() as w:
        old = w.before(running=False)
        end = f"serve {w.port} {w.model}"
        for line, word in ((f"-b 4 {end}", "its command line has -b, which this installer does not set"),
                           (f"-c 2 -q 5 {end}", "its command line has -q, which"), (f"-l {end}", "its command line has -l, which"),
                           (f"-P -G {end}", "its command line has -G, which"),
                           (f"--verbose {end}", "the word '--verbose', which is no option this installer knows"),
                           (f"-k serve {w.port} {w.model}", f"the word '{w.port}', which is no option"),
                           (f"-t 2 -t 3 {end}", "its command line has -t twice"), ("-c", "its command line ends inside -c"),
                           ("test-exp", "the word 'test-exp'"), (f"-c 4 serve {w.port}", "is not `<program> [options] serve <port> <model files>`"),
                           (f"-c 99 {end}", "--conversations"), (f"-s nine {end}", "--spec"), (f"-t 0 {end}", "--threads"),
                           (f"--lora-scaled {w.model} much {end}", "the scale must be a finite number")):
            w.put(os.path.relpath(w.unit0, w.d), BEFORE.format(port=w.port, line=f"{old[0]} {line}"))
            home = tree(w.home)
            for command in ("plan", "apply"):
                got = w.run(command, **NO_MODEL)
                expect(f"not carried: {line.split(' serve')[0]!r}: {command} is refused with status 3", got == 3, f"{got}: {w.out}")
                expect(f"not carried: {line.split(' serve')[0]!r}: {command} says what and what to do",
                       f"the options of {OLD} cannot be carried over: " in w.out and word in w.out and "Give --model" in w.out, w.out)
                expect(f"not carried: {line.split(' serve')[0]!r}: {command} changes nothing", tree(w.home) == home and w.did == [], w.did)
        expect("and with --model the same unit is moved", w.run("plan") == 0 and f"{OLD} is installed, not running" in w.out, w.out)


def beside():
    """Files beside the unit of before D107, a unit of then written by hand, and two units in place."""
    with World() as w:                              # files that replace its command line, or add to it
        old = w.before(line="-c 2", running=False)
        # The unit's own line names a program that is not there: the line that counts is the
        # one of the file beside it.
        w.put(os.path.relpath(w.unit0, w.d), BEFORE.format(port=w.port, line=" ".join(["/none/q4asm"] + old[1:])))
        os.chmod(w.unit0, 0o600)
        unit0 = w.bytes(name=OLD)
        dropin, env = w.unit0 + ".d/50-live.conf", w.unit0 + ".d/40-env.conf"
        first = [old[0], "-c", "3", "serve", str(w.port), w.model]
        live = [old[0], "-c", "5", "-k", w.kept0, "-K", "60", "serve", str(w.port), w.model]
        w.put(os.path.relpath(dropin, w.d), "[Service]\nExecStart=\nExecStart=" + " ".join(first) + "\n")
        w.put(os.path.relpath(env, w.d), "[Service]\nEnvironment=A=1 Q4ASM_MEM=file\n")
        w.systemctl("daemon-reload")
        w.systemctl("restart", OLD)
        w.put(os.path.relpath(dropin, w.d), "[Service]\nExecStart=\nExecStart=" + " ".join(live) + "\n")
        got = w.run("plan", **NO_MODEL)             # the file has changed since the start: the process counts while it runs
        expect("files beside the unit of before: the line of the process that runs", got == 0 and w.process(OLD) == first and
               w.words()[1:] == first[1:], w.out)
        expect("files beside the unit of before: Q4ASM_MEM=file becomes INFERASM_MEM=file", "Environment=INFERASM_MEM=file\n" in w.out and
               "--experts-in-file" in w.out, w.out)
        expect("files beside the unit of before: they are named, and do not stop the plan",
               f"files beside {OLD} stay where they are and do not hold for {NOW}: {dropin}, {env}" in w.out, w.out)
        w.systemctl("stop", OLD)
        got = w.run("plan", **NO_MODEL)
        expect("files beside the unit of before: the line of the file that replaces the unit's", got == 0 and w.words()[1:] == live[1:], w.out)
        expect("files beside the unit of before: status of the stopped service shows the line that would start",
               w.run("status") == 1 and "command   " + " ".join(live) + "\n" in w.out and f"build     {BUILD0}\n" in w.out, w.out)
        # A new server that fails while the service of before runs with the line of that file.
        w.systemctl("daemon-reload")
        w.systemctl("restart", OLD)
        w.engine("crash")
        got = w.run("apply", "--restart", **NO_MODEL)
        expect("files beside the unit of before: a new server that fails, and the service is back with the line of the file",
               got == 1 and w.bytes(name=OLD) == unit0 and w.bytes() is None and w.process(OLD) == live and
               not in_use(w.service()), f"{got}: {w.out}")
        w.engine("serves")
        w.systemctl("stop", OLD)
        files = tree(w.unit0 + ".d")
        got = w.run("apply", **NO_MODEL)
        expect("files beside the unit of before: moved", got == 0 and w.did == MOVE and w.process()[1:] == live[1:] and
               w.bytes(name=OLD) is None and tree(w.unit0 + ".d") == files, f"{got}: {w.out}")
        # They were part of the unit of before, and are again.  The line is not the one the
        # installer of then wrote, so the process need not be the program it names.
        w.put("exe", "/usr/bin/other")
        got = w.run("rollback", "--restart")
        os.remove(w.d + "/exe")
        expect("files beside the unit of before: the way back, to the line of the file", got == 0 and w.did == BACK and
               w.bytes(name=OLD) == unit0 and w.process(OLD) == live and tree(w.unit0 + ".d") == files, f"{got}: {w.out}")
        w.put(os.path.relpath(w.unit, w.d) + ".d/50-mine.conf", "[Service]\nExecStart=\nExecStart=/other\n")
        got = w.run("apply", "--restart", **NO_MODEL)
        expect("a file beside the unit of now that replaces its line still refuses", got == 3 and
               "replace its command line, so a new unit would change nothing" in w.out and w.did == [], f"{got}: {w.out}")

    with World() as w:                              # a unit of then that was written by hand
        block, adapter = w.d + "/block.gguf", w.d + "/adapter.gguf"
        gguf(block, [("blk.40.nextn.weight", 8, [1024, 256])], 1_600_000_000)
        gguf(adapter, [("x.lora_a", 0, [8, 8])])
        old = w.before(line=f"-t 2 -M {block} -F @IDS@ --lora-scaled {adapter} 0.5 --lora {adapter}", ours=False, enabled=False)
        unit0 = w.bytes(name=OLD)
        got = w.run("apply", "--restart", **NO_MODEL)
        words = w.process()
        # No -s, though -M and -F on these kernels would get -s gain; four conversations, which
        # is what an engine without -c keeps; no -k and no -P, as before.
        expect("a unit of before by hand: moved, with its line and what the engine did where it says nothing", got == 0 and
               w.did == MOVE and words[1:] == ["-t", "2", "-c", "4", "-M", block, "-F", os.path.dirname(words[0]) + "/draft-ids.txt",
                                               "--lora-scaled", adapter, "0.5", "--lora", adapter, "serve", str(w.port), w.model],
               f"{got}: {words} {w.out}")
        expect("a unit of before by hand: kept", w.bytes(previous=True, name=OLD) == unit0 and w.bytes(name=OLD) is None)
        got = w.run("rollback", "--restart")
        expect("a unit of before by hand: the way back", got == 0 and w.bytes(name=OLD) == unit0 and w.process(OLD) == old, f"{got}: {w.out}")
        w.engine("crash")
        got = w.run("apply", "--restart", **NO_MODEL)
        expect("a unit of before by hand: a new server that fails", got == 1 and w.bytes(name=OLD) == unit0 and w.bytes() is None and
               w.process(OLD) == old, f"{got}: {w.out}")

    with World() as w:                              # both units in place, and the one of now in use
        expect("two units: the one of now is installed", w.run("apply") == 0, w.out)
        w.put("ids.txt", "3\n")
        expect("two units: and changed, so that there is a unit before", w.run("apply", "--restart") == 0, w.out)
        w.put(os.path.relpath(w.unit0, w.d), "[Service]\nExecStart=/bin/true serve 1 m\n")
        home, pid = tree(w.home), w.service()["pid"]
        for command in (["plan"], ["apply", "--restart"], ["rollback", "--restart"]):
            got = w.run(*command)
            expect(f"two units: {command[0]} is refused and names both", got == 3 and "two units for one service" in w.out and
                   w.unit in w.out and w.unit0 in w.out, f"{got}: {w.out}")
            expect(f"two units: {command[0]} changes nothing", tree(w.home) == home and w.did == [] and w.service()["pid"] == pid, w.did)
        expect("two units: status says so", w.run("status") == 0 and f"unit      {w.unit}, enabled\n" in w.out and
               f"{w.unit0} is in place too: two units for one service" in w.out, w.out)

    with World() as w:                              # both in place, and the one of now neither enabled nor running
        old = w.before()
        unit0 = w.bytes(name=OLD)
        w.put(os.path.relpath(w.unit, w.d), "[Service]\nExecStart=/bin/true left\n")
        left = w.bytes()
        got = w.run("plan", **NO_MODEL)
        expect("a unit of now that is not in use: the plan replaces it", got == 0 and
               f"{w.unit} lies there already and is neither enabled nor running: it is replaced, and a copy stays at" in w.out, w.out)
        expect("a unit of now that is not in use: status", w.run("status") == 0 and f"unit      {w.unit0}, enabled\n" in w.out and
               f"{w.unit} is in place too, neither enabled nor running" in w.out, w.out)
        w.engine("crash")                           # a move that fails puts it back, and the unit of before
        got = w.run("apply", "--restart", **NO_MODEL)
        expect("a unit of now that is not in use: back as it was when the move fails", got == 1 and w.bytes() == left and
               w.bytes(name=OLD) == unit0 and w.process(OLD) == old and not in_use(w.service()), f"{got}: {w.out}")
        w.engine("serves")
        got = w.run("apply", "--restart", **NO_MODEL)
        expect("a unit of now that is not in use: moved over it, and a copy of it stays", got == 0 and w.did == MOVE and
               ours(w.bytes()) and w.bytes(name=OLD) is None and sorted(copies(w)) == sorted([unit0, left]) and
               w.process() == new_line(old, os.path.dirname(w.process()[0])), f"{got}: {w.out}")


# ---- what the review of the move found (D107) ----

def interrupts():
    """An installer that is told to end, by Ctrl-C, SIGTERM or a terminal that is closed,
    while the service of before is being stopped: it goes back, and what it leaves is what
    was there."""
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        with World() as w:
            what = f"a move that {sig.name} interrupts while the service of before stops"
            old = w.before()
            unit0, pid0 = w.bytes(name=OLD), w.service(OLD)["pid"]
            lib0, state0 = tree(w.lib0), tree(w.state0)
            w.put("slow-stop", "4")
            p = w.start("apply", "--restart", marker="stopping", **NO_MODEL)
            p.send_signal(sig)
            got = w.end(p)
            expect(f"{what}: status 1", got == 1, f"{got}: {w.out}")
            # The unit of before allows 600 s, and so does the new one for four kept conversations.
            expect(f"{what}: it had said that the stop takes time",
                   f"Stopping {OLD}: it writes its kept conversations first, which may take up to 600 s\n" in w.out, w.out)
            expect(f"{what}: the unit of before is in place, byte for byte and with its mode; the new one is not there",
                   w.bytes(name=OLD) == unit0 and stat.S_IMODE(os.stat(w.unit0).st_mode) == 0o600 and w.bytes() is None, w.out)
            s0 = w.service(OLD)
            expect(f"{what}: its service runs again with its line, and is enabled", s0["pid"] not in (0, pid0) and s0["enabled"] and
                   w.process(OLD) == old and not in_use(w.service()), s0)
            expect(f"{what}: no unit before, as there was none; the copy stays", w.bytes(previous=True) is None and
                   w.bytes(previous=True, name=OLD) is None and copies(w) == [unit0])
            expect(f"{what}: the directories of before are as they were", tree(w.lib0) == lib0 and tree(w.state0) == state0)
            expect(f"{what}: it advises nothing that would be refused", "rollback --restart" not in w.out and
                   w.run("status") == 0 and "rollback  nothing to go back to\n" in w.out, w.out)
            os.remove(w.d + "/slow-stop")
            got = w.run("apply", "--restart", **NO_MODEL)
            expect(f"{what}: the next run moves it", got == 0 and w.did == MOVE and ours(w.bytes()) and w.bytes(name=OLD) is None and
                   w.bytes(previous=True, name=OLD) == unit0, f"{got}: {w.out}")

    with World() as w:                              # under nohup a terminal that is closed ends nothing
        w.before()
        w.put("slow-stop", "2")
        w.put("nohup", "")
        p = w.start("apply", "--restart", marker="stopping", **NO_MODEL)
        p.send_signal(signal.SIGHUP)
        got = w.end(p)
        expect("a move under nohup that gets SIGHUP while the service of before stops goes on", got == 0 and w.did == MOVE and
               ours(w.bytes()) and w.bytes(name=OLD) is None and w.service()["pid"], f"{got}: {w.out}")

    with World() as w:                              # the same on the way back to the unit of before
        what = "a rollback to the unit of before that is interrupted while the service of now stops"
        w.before()
        unit0 = w.bytes(name=OLD)
        expect("moved, for the interrupted way back", w.run("apply", "--restart", **NO_MODEL) == 0, w.out)
        new, pid, line = w.bytes(), w.service()["pid"], w.process()
        w.put("slow-stop", "4")
        p = w.start("rollback", "--restart", marker="stopping")
        p.send_signal(signal.SIGINT)
        got = w.end(p)
        expect(f"{what}: status 1, and it had said that the stop takes time", got == 1 and f"Stopping {NOW}: " in w.out, f"{got}: {w.out}")
        expect(f"{what}: the unit of now is in place and runs again, enabled; the one of before is not in use",
               w.bytes() == new and w.bytes(name=OLD) is None and w.service()["pid"] not in (0, pid) and w.service()["enabled"] and
               w.process() == line and not in_use(w.service(OLD)), w.out)
        expect(f"{what}: the unit before is the one of before D107, as it was", w.bytes(previous=True, name=OLD) == unit0 and
               w.bytes(previous=True) is None)
        os.remove(w.d + "/slow-stop")
        got = w.run("rollback", "--restart")
        expect(f"{what}: the next run goes back", got == 0 and w.did == BACK and w.bytes(name=OLD) == unit0 and w.bytes() is None,
               f"{got}: {w.out}")

    with World() as w:                              # a change of the unit of now, interrupted before the new start
        what = "a change that is interrupted before the service is started anew"
        expect("installed, for the interrupted change", w.run("apply") == 0, w.out)
        first, pid = w.bytes(), w.service()["pid"]
        w.put("ids.txt", "3\n")
        w.put("slow", "daemon-reload 4")
        p = w.start("apply", "--restart", marker="slowing")
        p.send_signal(signal.SIGTERM)
        got = w.end(p)
        expect(f"{what}: status 1, the unit before byte for byte, and the service runs on with its process", got == 1 and
               w.bytes() == first and w.service()["pid"] == pid and w.service()["enabled"] and
               "its service runs on as it did" in w.out and w.bytes(previous=True) is None, f"{got}: {w.out}")
        # After the start was asked for the new unit stays, and what is advised goes through.
        w.put("slow", "restart 4")
        os.remove(w.d + "/slowing")
        p = w.start("apply", "--restart", marker="slowing")
        p.send_signal(signal.SIGINT)
        got = w.end(p)
        expect("an interrupt after the start was asked for: status 5, the new unit stays", got == 5 and w.bytes() not in (first, None) and
               "interrupted while the new service starts: the new unit is in place" in w.out and
               "`deploy/install rollback --restart` goes back" in w.out and w.bytes(previous=True) == first, f"{got}: {w.out}")
        got = w.run("rollback", "--restart")
        expect("an interrupt after the start was asked for: the way back that it names", got == 0 and w.bytes() == first, f"{got}: {w.out}")


def groups():
    """Ctrl-C and a terminal that is closed: the signal goes to every process of the group,
    and may come again while the installer is on its way back.  The programs it has started
    must not get it: the way back waits for one of them."""
    for sig in (signal.SIGINT, signal.SIGHUP):
        with World() as w:
            what = f"a change that {sig.name} to the whole group interrupts, and again on the way back"
            expect("installed, for the signals to the group", w.run("apply") == 0, w.out)
            first, pid = w.bytes(), w.service()["pid"]
            w.put("ids.txt", "3\n")
            w.put("slow", "daemon-reload 3")
            p = w.start("apply", "--restart", marker="slowing", group=True)
            os.remove(w.d + "/slowing")
            w.put("slow", "daemon-reload 3")        # (the one of the way back)
            os.killpg(p.pid, sig)
            reached = w.reached(p, "slowing")
            expect(f"{what}: the way back was reached", reached)
            for _ in range(3 * reached):
                os.killpg(p.pid, sig)
                time.sleep(0.2)
            got = w.end(p)
            expect(f"{what}: status 1, the unit before byte for byte, and the service runs on with its process", got == 1 and
                   w.bytes() == first and w.service()["pid"] == pid and w.service()["enabled"] and
                   "its service runs on as it did" in w.out and w.bytes(previous=True) is None, f"{got}: {w.out}")
            expect(f"{what}: systemd has loaded the unit before", w.service()["loaded"] == first.decode(), w.service())
        with World() as w:
            what = f"a move that {sig.name} to the whole group interrupts, and again while the service of before is started"
            old = w.before()
            unit0, pid0 = w.bytes(name=OLD), w.service(OLD)["pid"]
            text = open(old[0]).read()              # (started again it takes its time to answer)
            with open(old[0], "w") as f:
                f.write(text.replace('"serves"', '"later"'))
            w.put("slow-stop", "2")
            w.put("slow", "restart 3")
            p = w.start("apply", "--restart", marker="stopping", group=True, **NO_MODEL)
            os.killpg(p.pid, sig)
            reached = w.reached(p, "slowing")
            expect(f"{what}: the way back was reached", reached)
            if reached:
                os.killpg(p.pid, sig)
            got = w.end(p)
            expect(f"{what}: status 1, and the unit of before is in place", got == 1 and w.bytes(name=OLD) == unit0 and w.bytes() is None and
                   f"{OLD} is back in its place, byte for byte, and its service was started again" in w.out, f"{got}: {w.out}")
            expect(f"{what}: its service runs again, enabled", w.service(OLD)["pid"] not in (0, pid0) and w.service(OLD)["enabled"] and
                   w.process(OLD) == old and not in_use(w.service()), w.service(OLD))
            expect(f"{what}: the signal ends the wait for its answer, and that is said",
                   ", when a signal ended the wait, and process " in w.out, w.out)
        with World() as w:
            what = f"a change whose server fails, and {sig.name} to the whole group on the way back"
            expect("installed, for the signals on the way back", w.run("apply") == 0, w.out)
            first, pid = w.bytes(), w.service()["pid"]
            w.engine("crash")
            w.put("slow", "restart 4")
            p = w.start("apply", "--restart", marker="slowing", group=True)
            os.remove(w.d + "/slowing")
            w.put("slow", "restart 3")              # (the one of the way back)
            reached = w.reached(p, "slowing")
            expect(f"{what}: the way back was reached", reached)
            if reached:
                os.killpg(p.pid, sig)
            got = w.end(p)
            expect(f"{what}: status 1, and the unit before runs", got == 1 and w.bytes() == first and w.service()["pid"] not in (0, pid) and
                   w.service()["enabled"] and "The unit before is back, byte for byte, and its service was started again" in w.out, f"{got}: {w.out}")


def back_fails():
    """A command of the way back that fails does not end it, and is named at its end."""
    told = "A command of the way back failed: systemctl --user {}: Failed: Connection timed out\n"
    for running, enabled, command in ((True, True, f"disable {NOW}"), (True, False, f"disable {OLD}"), (False, True, f"enable {OLD}")):
        with World() as w:
            what = f"a move that fails, and then {command} (ran: {running}, enabled: {enabled})"
            old = w.before(running=running, enabled=enabled)
            unit0 = w.bytes(name=OLD)
            w.engine("crash")
            w.put("slow", "restart 4")              # (a command of that name on the way there is past by then)
            p = w.start("apply", "--restart", marker="slowing", **NO_MODEL)
            w.put("fail", f"{command.replace(' ', ':')} 1")
            got, left = w.end(p), w.read("fail")
            expect(f"{what}: it is named, and the rest of the way was gone", left.endswith(" 0") and got == 1 and told.format(command) in w.out and
                   w.bytes(name=OLD) == unit0 and w.bytes() is None and w.process(OLD) == (old if running else []), f"{got}: {left}: {w.out}")
    for enabled in (True, False):
        with World() as w:
            what = f"a change that fails where the unit was {'enabled' if enabled else 'disabled'}, and a disable that fails"
            expect("installed, for a disable that fails", w.run("apply") == 0, w.out)
            first = w.bytes()
            if not enabled:
                w.systemctl("disable", NOW)
            w.engine("crash")
            w.put("fail", f"disable:{NOW} 1")
            got = w.run("apply", "--restart")
            expect(f"{what}: {'not asked for' if enabled else 'named'}", got == 1 and w.bytes() == first and
                   (told.format(f"disable {NOW}") in w.out) == (not enabled), f"{got}: {w.out}")
    # Two things at once: the way back ends with status 6, and the command that failed is named too.
    for moved, running, enabled, exe, fails, said in (
            (True, True, False, True, ("disable {cur}",), "is in place again and did not start either"),
            (False, True, False, True, ("disable {cur}",), "is in place again and did not start either"),
            (True, False, True, False, ("daemon-reload", "enable {cur}"), "is in place again; systemctl --user daemon-reload: "),
            (False, False, False, False, ("daemon-reload", "disable {cur}"), "is in place again; systemctl --user daemon-reload: "),
            (True, True, True, False, (f"disable {NOW}", f"stop {NOW}"), f"is not started beside it. {NOW} is in place; ")):
        with World() as w:
            cur = OLD if moved else NOW
            fails = [f.format(cur=cur) for f in fails]
            what = f"a {'move' if moved else 'change'} that fails, and then {' and '.join(fails)} ({'another program, ' if exe else ''}ran: {running})"
            if moved:
                w.before(running=running, enabled=enabled)
            else:
                expect("installed, for two failures at once", w.run("apply") == 0, w.out)
                for command in ("disable",) * (not enabled) + ("stop",) * (not running):
                    w.systemctl(command, NOW)
            w.engine("serves" if exe else "other", "anew")
            if exe:
                w.put("exe", "/usr/bin/other")
            w.put("slow", "restart 4")
            p = w.start("apply", "--restart", marker="slowing", **(NO_MODEL if moved else {}))
            w.put("fail", "\n".join(f"{f.replace(' ', ':')} 1" for f in fails))
            got = w.end(p)
            expect(f"{what}: status 6, and both are said", got == 6 and said in w.out and
                   told.format(next(f for f in fails if f[:3] in ("dis", "ena"))) in w.out, f"{got}: {w.out}")
    reached = 0
    for n in range(1, 12):                          # a first installation whose unit cannot be written: there is nothing to stop or to disable
        with World() as w:
            w.put("rename", f"fail {n}")
            got = w.run("apply")                    # (no_alarm asks that no command is said to have failed)
            reached += got == 1 and "There was no unit before: the new one is removed" in w.out and "start" not in w.did and w.bytes() is None
    expect("a first installation whose unit cannot be written was tried", reached > 0)
    with World() as w:                              # neither server is the program of its unit, and the unit before is enabled
        expect("installed, for two services that do not start", w.run("apply") == 0, w.out)
        w.engine("serves", "anew")
        w.put("exe", "/usr/bin/other")
        got = w.run("apply", "--restart")
        expect("a change that fails, and a unit before that does not start but is enabled: nothing is said of that", got == 6 and "was enabled" not in w.out, f"{got}: {w.out}")
    with World() as w:
        w.before()
        w.put("exe", "/usr/bin/other")
        got = w.run("apply", "--restart", **NO_MODEL)
        expect("a move that fails, and a service of before that does not start but is enabled: nothing is said of that", got == 6 and "was enabled" not in w.out, f"{got}: {w.out}")
    found = 0
    for n in range(1, 12):                          # a first installation whose unit cannot be taken away either
        with World() as w:
            what = f"a first installation that fails, a disable that fails and a file that cannot be removed (step {n})"
            w.engine("crash")
            w.put("fail", f"disable:{NOW} 1")
            w.put("rename", f"fail {n}")
            got = w.run("apply")
            if "the way back failed" in w.out:
                found += 1
                expect(f"{what}: both are said", got == 6 and told.format(f"disable {NOW}") in w.out, f"{got}: {w.out}")
        if found:
            break
    expect("a first installation whose unit cannot be taken away was tried", found == 1)
    # The new service waits for its next start, without a process, and cannot be stopped: it does not rest.
    with World() as w:
        w.before()
        w.engine("crash")
        w.put("restart-sec", "")
        w.put("fail", f"stop:{NOW} 1")
        got = w.run("apply", "--restart", **NO_MODEL)
        expect("a new service between two starts that cannot be stopped: status 6, and the service of before is not started beside it", got == 6 and
               f"the new service could not be stopped (Failed: Connection timed out), so {OLD} is not started beside it. {NOW} is in place and disabled; " in w.out
               and not in_use(w.service(OLD)), f"{got}: {w.out}")
    with World() as w:
        expect("installed, for a service between two starts", w.run("apply") == 0, w.out)
        w.systemctl("stop", NOW)
        w.engine("crash")
        w.put("restart-sec", "")
        w.put("fail", f"stop:{NOW} 1")
        got = w.run("apply", "--restart")
        expect("a new service between two starts whose stop fails, where none ran before: named", got == 1 and told.format(f"stop {NOW}") in w.out, f"{got}: {w.out}")
    with World() as w:                              # systemd cannot be reached any more: the service of before stays disabled
        w.before()
        w.put("slow", "restart 4")
        p = w.start("apply", "--restart", marker="slowing", **NO_MODEL)
        w.put("fail", f"restart 9\ndaemon-reload 9\nenable:{OLD} 9\nstop 0")
        w.engine("crash")
        for folder in os.listdir(w.lib + "/releases"):
            w.script(os.path.relpath(f"{w.lib}/releases/{folder}", w.d) + "/inferasm", ENGINE, MODE="crash", KEPT=w.kept, MANY=w.many, NOTE="crash")
        got = w.end(p)
        expect("a move that fails, and systemd that loads nothing any more: it says that the service of before is not enabled", got == 6 and
               f"{OLD} was enabled, and systemd does not say that it is: `systemctl --user enable {OLD}`\n" in w.out, f"{got}: {w.out}")
    for command in ("disable", "stop"):
        with World() as w:
            what = f"a first installation that fails, and then the {command}"
            w.engine("other")                       # (its process lives)
            w.put("fail", f"{command}:{NOW} 1")
            got = w.run("apply")
            expect(f"{what}: named, and the unit is gone", got == 1 and told.format(f"{command} {NOW}") in w.out and w.bytes() is None, f"{got}: {w.out}")


def unplaced():
    """A service that the installer could not bring back is not stopped: its unit lies
    elsewhere, is gone, is a link without an end, or masked."""
    def refused(w, what, text, *words, **more):
        home, services = tree(w.home), [w.service(name) for name in NAMES]
        for command in (["plan"], ["apply", "--restart"]):
            got = w.run(*command, *words, **more)
            expect(f"{what}: {command[0]} is refused with status 3", got == 3, f"{got}: {w.out}")
            expect(f"{what}: {command[0]} says why", text in w.out, w.out)
            expect(f"{what}: {command[0]} changes nothing", tree(w.home) == home and w.did == [] and
                   [w.service(name) for name in NAMES] == services, w.did)
    NAMES = (NOW, OLD)
    with World() as w:
        w.before()
        os.makedirs(w.d + "/elsewhere")
        os.rename(w.unit0, f"{w.d}/elsewhere/{OLD}")
        w.systemctl("daemon-reload")
        text = f"{OLD} is {w.d}/elsewhere/{OLD}, not a file in {os.path.dirname(w.unit)}: the installer replaces and brings back only"
        refused(w, "a unit of before that systemd has from another place, running, without --model", text, **NO_MODEL)
        refused(w, "a unit of before that systemd has from another place, running", text)
        expect("a unit of before that systemd has from another place: status names the place", w.run("status") == 0 and
               f"unit      {w.d}/elsewhere/{OLD}, enabled\n" in w.out and "systemd has it from there" in w.out, w.out)
        w.systemctl("stop", OLD)
        refused(w, "a unit of before that systemd has from another place, enabled and not running", text)
        w.systemctl("disable", OLD)
        expect("a unit of before from another place that is neither enabled nor running is no installation",
               w.run("plan") == 0 and "before D107" not in w.out and f"new: {w.unit}\n" in w.out, w.out)
    with World() as w:
        w.before()
        os.remove(w.unit0)
        text = f"{OLD} runs, process {w.service(OLD)['pid']}, and has no file at {w.unit0}: once it is stopped the installer could not start it again"
        refused(w, "a service of before whose unit file is gone, without --model", text, **NO_MODEL)
        refused(w, "a service of before whose unit file is gone", text)
    with World() as w:
        w.before(running=False, enabled=False)
        os.remove(w.unit0)
        os.symlink(w.d + "/nowhere", w.unit0)
        text = f"{w.unit0} is a link to {w.d}/nowhere, which is not there"
        refused(w, "a unit of before that is a link without an end, without --model", text, **NO_MODEL)
        refused(w, "a unit of before that is a link without an end", text)
        os.remove(w.unit0)
        os.symlink("/dev/null", w.unit0)
        w.put("masked-" + OLD, "")
        text = f"{OLD} is masked ({w.unit0} is a link to /dev/null): it cannot run, and there is nothing to move"
        refused(w, "a unit of before that is masked, without --model", text, **NO_MODEL)
        refused(w, "a unit of before that is masked", text)
    with World() as w:                              # the same of the unit of now
        expect("installed, for a unit file that goes", w.run("apply") == 0, w.out)
        os.remove(w.unit)
        w.put("ids.txt", "3\n")
        refused(w, "a service of now whose unit file is gone",
                f"{NOW} runs, process {w.service()['pid']}, and has no file at {w.unit}")
    with World() as w:                              # and on the way back to the unit of before
        w.before()
        expect("moved, for a unit file that goes", w.run("apply", "--restart", **NO_MODEL) == 0, w.out)
        os.remove(w.unit)
        home, pid = tree(w.home), w.service()["pid"]
        got = w.run("rollback", "--restart")
        expect("rollback from a service whose unit file is gone: refused, nothing changed", got == 3 and
               f"{NOW} runs, process {pid}, and has no file at {w.unit}" in w.out and w.did == [] and
               tree(w.home) == home and w.service()["pid"] == pid, f"{got}: {w.out}")
    with World() as w:                              # a link to a unit that is there is moved, and told
        w.before(running=False)
        shutil.move(w.unit0, w.d + "/unit")
        os.symlink(w.d + "/unit", w.unit0)
        got = w.run("plan", **NO_MODEL)
        expect("a unit of before that is a link to a file: the plan goes on and says what comes back", got == 0 and
               f"{w.unit0} is a link to {w.d}/unit: it is taken away, and `rollback` brings the text back, not the link" in w.out,
               f"{got}: {w.out}")

    with World() as w:                              # both in place, none in use, and no change was cut off
        w.before(running=False, enabled=False)
        unit0 = w.bytes(name=OLD)
        w.put(os.path.relpath(w.unit, w.d), "[Service]\nExecStart=/bin/true left\n")
        refused(w, "two units of which none is in use", f"{w.unit} and {w.unit0} are both in place, and neither is enabled or runs: "
                "the installer cannot tell which is the installation")
        expect("two units of which none is in use: status says so", w.run("status") == 1 and
               f"{w.unit0} is in place too, and neither is enabled or runs" in w.out, w.out)
        # What a change that was cut off leaves: the unit it began with is the unit before too.
        os.makedirs(w.lib + "/previous", exist_ok=True)
        with open(f"{w.lib}/previous/{OLD}", "wb") as f:
            f.write(unit0)
        expect("two units of which none is in use, after a change that was cut off: the one of before is the installation",
               w.run("plan") == 0 and f"{OLD} is installed, not running, not enabled" in w.out and
               f"{w.unit} lies there already and is neither enabled nor running: it is replaced" in w.out, w.out)

    with World() as w:                              # the installer of before D107 at work on the same service
        w.before()
        unit0, pid0 = w.bytes(name=OLD), w.service(OLD)["pid"]
        with open(w.lib0 + "/.lock") as f:
            fcntl.flock(f, fcntl.LOCK_EX)
            got = w.run("apply", "--restart", **NO_MODEL)
            expect("the installer of before D107 is at work: refused, nothing done to the service", got == 3 and w.did == [] and
                   f"another run of the installer is at work (one of before D107: {w.lib0}/.lock is held)" in w.out and
                   w.bytes(name=OLD) == unit0 and w.bytes() is None and w.service(OLD)["pid"] == pid0, f"{got}: {w.out}")
        expect("and when it is done, the move goes through", w.run("apply", "--restart", **NO_MODEL) == 0 and w.did == MOVE, w.out)
        with open(w.lib0 + "/.lock") as f:
            fcntl.flock(f, fcntl.LOCK_EX)
            got = w.run("rollback", "--restart")
            expect("the installer of before D107 is at work: rollback is refused too", got == 3 and w.did == [] and
                   "one of before D107" in w.out and ours(w.bytes()), f"{got}: {w.out}")


def two_before():
    """`previous` with a unit of each name, which a change that was cut off leaves: the unit
    before is the one written last, unless that is the unit in place."""
    with World() as w:
        old = w.before()
        unit0 = w.bytes(name=OLD)
        expect("moved, for two units before", w.run("apply", "--restart", **NO_MODEL) == 0, w.out)
        new = w.bytes()
        # A rollback that got no further than keeping the unit in place.
        with open(f"{w.lib}/previous/{NOW}", "wb") as f:
            f.write(new)
        expect("two units before, the later one the unit in place: status names the earlier one",
               w.run("status") == 0 and f"rollback  possible, to {OLD}\n" in w.out, w.out)
        got = w.run("rollback", "--restart")
        expect("two units before, the later one the unit in place: rollback reaches the earlier one", got == 0 and w.did == BACK and
               w.bytes(name=OLD) == unit0 and w.bytes() is None and w.process(OLD) == old, f"{got}: {w.out}")
        expect("and one unit before is left, the one that was in place", w.bytes(previous=True) == new and
               w.bytes(previous=True, name=OLD) is None)
        # The same the other way round.
        with open(f"{w.lib}/previous/{OLD}", "wb") as f:
            f.write(unit0)
        expect("two units before, the other way round: status", w.run("status") == 0 and f"rollback  possible, to {NOW}\n" in w.out, w.out)
        got = w.run("rollback", "--restart")
        expect("two units before, the other way round: rollback", got == 0 and w.did == MOVE and w.bytes() == new and
               w.bytes(name=OLD) is None and w.bytes(previous=True, name=OLD) == unit0 and w.bytes(previous=True) is None,
               f"{got}: {w.out}")
        # A change that was done, but for taking the earlier unit before away: the later one counts.
        w.put("ids.txt", "5\n")
        expect("changed, for two units before", w.run("apply", "--restart") == 0 and w.bytes(previous=True) == new, w.out)
        with open(f"{w.lib}/previous/{OLD}", "wb") as f:
            f.write(unit0)
        os.utime(f"{w.lib}/previous/{OLD}", (1_700_000_000, 1_700_000_000))
        expect("two units before, the later one not the unit in place: status", w.run("status") == 0 and "rollback  possible\n" in w.out, w.out)
        got = w.run("rollback", "--restart")
        expect("two units before, the later one not the unit in place: rollback goes to it", got == 0 and w.did == START and
               w.bytes() == new, f"{got}: {w.out}")


def stops():
    """The stop of a service: how long it may take, and a new service that does not stop."""
    with World() as w:                              # a file beside the unit of before that allows more time
        w.before()
        w.put(os.path.relpath(w.unit0, w.d) + ".d/10-time.conf", "[Service]\nTimeoutStopSec=15min\n")
        w.systemctl("daemon-reload")
        got = w.run("apply", "--restart", **NO_MODEL)
        expect("a stop for which a file beside the unit allows 15 minutes", got == 0 and
               f"Stopping {OLD}: it writes its kept conversations first, which may take up to 900 s\n" in w.out, f"{got}: {w.out}")
    with World() as w:                              # the new server fails, lives on and cannot be stopped
        old = w.before()
        unit0 = w.bytes(name=OLD)
        w.engine("other")                           # (it answers and names another model: a failure with a process that lives)
        w.put("fail", f"stop:{NOW} 1")
        got = w.run("apply", "--restart", **NO_MODEL)
        os.remove(w.d + "/fail")
        expect("a new service that fails and cannot be stopped: status 6, and the service of before is not started beside it",
               got == 6 and f"the new service could not be stopped (Failed: Connection timed out), so {OLD} is not started beside it" in w.out
               and not in_use(w.service(OLD)) and w.bytes(name=OLD) is None, f"{got}: {w.out}")
        expect("a new service that fails and cannot be stopped: its unit is in place, disabled, and the one of before is kept",
               ours(w.bytes()) and w.service()["pid"] and not w.service()["enabled"] and w.bytes(previous=True, name=OLD) == unit0, w.service())
        got = w.run("rollback", "--restart")
        expect("a new service that fails and cannot be stopped: the way back that is named", got == 0 and w.did == BACK and
               w.bytes(name=OLD) == unit0 and w.bytes() is None and w.process(OLD) == old, f"{got}: {w.out}")


def lines():
    """Lines of a unit of before D107 that are carried, and lines that cannot be."""
    with World() as w:
        old = w.before(running=False)
        end = f"serve {w.port} {w.model}"

        def refused(what, line, *texts, more=(), beside=()):
            w.unit_before(line, *more, beside=beside)
            home, dirs = tree(w.home), sorted({"log", *os.listdir(w.d)})    # (nothing new where the installer runs either)
            for command in (["plan"], ["apply", "--restart"]):
                got = w.run(*command, **NO_MODEL)
                expect(f"not carried: {what}: {command[0]} is refused with status 3", got == 3, f"{got}: {w.out}")
                expect(f"not carried: {what}: {command[0]} says what and what to do", all(text in w.out for text in texts), w.out)
                expect(f"not carried: {what}: {command[0]} changes nothing", tree(w.home) == home and w.did == [] and
                       sorted(os.listdir(w.d)) == dirs, f"{w.did} {sorted(os.listdir(w.d))}")
        give = "Give --model and the options that are wanted"
        start = f"Start the service (`systemctl --user start {OLD}`): the line of its process is read then"
        # What systemd would put for a % or a $ is not known to the installer.
        refused("a path with %h", f"{old[0]} -c 4 -k %h/.local/state/q4asm/kept.bin {end}",
                "its line has %h/.local/state/q4asm/kept.bin, and what systemd puts there", start)
        refused("a path with a variable", f"{old[0]} -c 4 serve {w.port} $MODELS/m.gguf", "its line has $MODELS/m.gguf, and", start)
        refused("a path with a variable in braces", f"{old[0]} -c 4 -M ${{BLOCK}} {end}", "its line has ${BLOCK}, and", start)
        # A path that does not begin at the root is meant from where the service runs.
        refused("a file of -k without its directory", f"{old[0]} -c 4 -k kept.bin {end}",
                "its command line names -k by a path that does not begin with /: 'kept.bin'", give)
        refused("a model without its directory", f"{old[0]} -c 4 serve {w.port} models/m.gguf",
                "its command line names the model by a path that does not begin with /: 'models/m.gguf'", give)
        refused("an adapter without its directory", f"{old[0]} --lora a.gguf {end}",
                "its command line names --lora by a path that does not begin with /: 'a.gguf'", give)
        # A program that starts the engine: what it adds is not known.
        wrapped = "its unit starts /usr/bin/env: not the engine itself, inferasm or q4asm by name"
        refused("a program that starts the engine, not running", f"/usr/bin/env A=1 {' '.join(old)}", wrapped, give)
        w.put("wrapper", "2")
        w.systemctl("restart", OLD)
        expect("a program that starts the engine: the process shows the engine's own line", w.process(OLD) == old and
               open(f"{w.d}/proc/{w.service(OLD)['pid']}/cmdline").read().split("\0")[:-1] == old, w.process(OLD))
        refused("a program that starts the engine, running", f"/usr/bin/env A=1 {' '.join(old)}",
                f"its unit starts /usr/bin/env, and its process is {old[0]}: not the engine itself", give)
        w.systemctl("stop", OLD)
        os.remove(w.d + "/wrapper")
        # The engine's variables: one of them, with one value, is the installer's to set.
        memory = "Environment=Q4ASM_MEM="
        for what, more, beside, text in (
                ("Q4ASM_ISA", ["Environment=Q4ASM_ISA=avx"], [], "its unit sets Q4ASM_ISA=avx, which this installer does not set"),
                ("INFERASM_TEST beside others", ['Environment=A=1 "INFERASM_TEST=1 2"'], [],
                 "its unit sets INFERASM_TEST=1 2, which this installer does not set"),
                ("Q4ASM_MEM=copy", [memory + "copy"], [], "its unit sets INFERASM_MEM or Q4ASM_MEM=copy, which this installer does not set"),
                ("copy in a file beside the unit, after file in the unit", [memory + "file"], [memory + "copy"],
                 "its unit sets INFERASM_MEM or Q4ASM_MEM=copy, which"),
                ("a variable in the second of two files", [], ["Environment=A=1", "Environment=Q4ASM_ISA=sse"], "its unit sets Q4ASM_ISA=sse, which"),
                ("a file of variables", ["EnvironmentFile=/etc/q4asm.env"], [],
                 "its unit reads variables from a file (EnvironmentFile=/etc/q4asm.env), which this installer does not read")):
            refused(what, f"{old[0]} -c 4 {end}", text, give, more=more, beside=beside)

        def carried(what, line, *more, beside=(), experts=None, words=None):
            w.unit_before(line, *more, beside=beside)
            got = w.run("plan", **NO_MODEL)
            expect(f"carried: {what}: status", got == 0, f"{got}: {w.out}")
            if experts is not None:
                expect(f"carried: {what}: the experts stay in the file: {experts}",
                       ("Environment=INFERASM_MEM=file\n" in w.out) == experts and ("--experts-in-file" in w.out) == experts, w.out)
            if words is not None:
                expect(f"carried: {what}: the command line", w.words()[1:] == words, w.words())
        for what, more, beside, experts in (
                ("Q4ASM_MEM=file in the unit", [memory + "file"], [], True),
                ("the same in quotes, among others", ['Environment="A=1 2" "Q4ASM_MEM=file" B=3'], [], True),
                ("a variable that is not the engine's", ["Environment=A=1"], [], False),
                ("file in a file beside the unit, after copy in the unit", [memory + "copy"], [memory + "file"], True),
                ("an empty line that forgets what was set", [memory + "file"], ["Environment="], False),
                ("two files in the order systemd names them", [], [memory + "file", "Environment=\nEnvironment=A=1"], False),
                ("the name of now before the one of before D107", ["Environment=Q4ASM_MEM=copy INFERASM_MEM=file"], [], True)):
            carried(what, f"{old[0]} -c 4 {end}", *more, beside=beside, experts=experts)
        # Words in quotes and a %% that stands for %; -s, -L, and -k without -K, which the
        # engine reads as -K 0: it writes the file only at its end.
        odd = f"{w.d}/a b/kept 100%.bin"
        carried("a path in quotes with %%, -s and -L", f'{old[0]} -t 2 -s gain -c 3 -k "{w.d}/a b/kept 100%%.bin" -K 5 -L {w.d}/asked {end}',
                words=["-t", "2", "-s", "gain", "-c", "3", "-k", odd, "-K", "5", "-L", w.d + "/asked", "serve", str(w.port), w.model])
        carried("-k without -K", f"{old[0]} -k {w.d}/k.bin {end}",
                words=["-c", "4", "-k", w.d + "/k.bin", "-K", "0", "serve", str(w.port), w.model])
        # A service that runs tells its line itself, with what systemd has put there.
        w.unit_before(f"{old[0]} -c 4 -k %h/kept.bin {end}")
        w.systemctl("restart", OLD)
        got = w.run("plan", **NO_MODEL)
        expect("carried: a path with %h of a service that runs", got == 0 and
               w.words()[1:] == ["-c", "4", "-k", w.home + "/kept.bin", "-K", "0", "serve", str(w.port), w.model], f"{got}: {w.out}")


def conversations():
    """Where the conversations of an installation of before D107 go on, and where not."""
    with World() as w:                              # the options are carried; the file is of other model files
        w.before(running=False)
        ident = f"{os.path.getsize(w.model) ^ 1_700_000_000:016x}"
        with open(w.kept0, "r+b") as f:
            f.seek(48)
            f.write(bytes(8))
        kept = open(w.kept0, "rb").read()
        got = w.run("plan", **NO_MODEL)
        expect("carried, a file of -k of other model files: not taken over, and said", got == 0 and
               value(w.words(), "-k") == f"{w.state}/kept-{ident}.bin" and
               f"{w.kept0} is not taken over: its header is of other model files or another build. It stays as it is, for the "
               f"program of before; the new unit keeps its conversations in {w.state}/kept-{ident}.bin" in w.out and
               "goes on writing" not in w.out, f"{got}: {w.out}")
        got = w.run("apply", **NO_MODEL)
        expect("carried, a file of -k of other model files: moved, the file as it was, a state directory of its own", got == 0 and
               value(w.process(), "-k") == f"{w.state}/kept-{ident}.bin" and open(w.kept0, "rb").read() == kept and
               stat.S_IMODE(os.stat(w.state).st_mode) == 0o700, f"{got}: {w.out}")
    with World() as w:                              # with --model, and the service has not written its file yet
        w.before()
        os.remove(w.kept0)
        text = (f"{OLD} runs and has not written {w.kept0} yet: it writes its conversations there when it is stopped, and the "
                "new unit, which keeps its own in ")
        got = w.run("plan")
        expect("with --model, a service that has not written its file of -k yet: said, with the option that takes it", got == 0 and
               text in w.out and f"--kept-file {w.kept0} goes on with them, if the model files are the same" in w.out, f"{got}: {w.out}")
        got = w.run("plan", "--kept-file", w.kept0)
        expect("and with that option the file is the service's", got == 0 and value(w.words(), "-k") == w.kept0 and text not in w.out, w.out)
        w.systemctl("stop", OLD)
        expect("and of a service that does not run nothing is said", w.run("plan") == 0 and text not in w.out, w.out)


def real(binary):
    """The program itself: its answers are read, its options taken, a model without
    metadata refused."""
    binary = os.path.abspath(binary)
    with World(model=MODEL) as w:
        adapter = w.d + "/adapter.gguf"
        gguf(adapter, [("x.lora_a", 0, [8, 8])])
        for words in ([], ["--draft-block", w.model, "--spec", "gain", "--save-requests", "--threads", "2", "--tables", "copy"],
                      ["--spec", "hermes", "--no-draft-ids", "--lora", adapter, "--lora-scaled", adapter, "-0.25"],
                      ["--spec", "code", "--no-keep", "--tables", "file"], ["--spec", "auto"], ["--spec", "0"]):
            expect(f"inferasm takes what `plan {' '.join(words)[:40]}` chose", w.run("plan", *words, binary=binary) == 0, w.out)
            expect("the installer reads the build that inferasm version prints",
                   re.search(r"^\s*build +([0-9a-f]{16}); none is installed$", w.out, re.M) and
                   subprocess.run([binary, "version"], capture_output=True, text=True).stdout ==
                   "inferasm build " + re.search(r"^\s*build +(\w+)", w.out, re.M)[1] + "\n", w.out)
            expect("the installer reads the tokens of a batch", load(INSTALLER).batch_of(binary) == int(os.environ.get("BATCH") or 128))
            expect("inferasm list gives the weights", "20.0 GiB of them experts; lookup tables 11.0 GiB" in w.out, w.out)
        # The engine's variables in the installer's own environment, under either name, do not reach the engine.
        for name in ("INFERASM_ISA", "Q4ASM_ISA"):
            expect(f"{name} of the installer's environment is not the engine's",
                   w.run("plan", binary=binary, environ={name: "sse"}) == 0, w.out)
        before = tree(w.home)
        got = w.run("apply", binary=binary)
        expect("inferasm refuses a model without metadata, before anything is changed", got == 4 and tree(w.home) == before and
               "inferasm: " in w.out, f"{got}: {w.out}")
        every = [(f"t{kind}.weight", kind, [512, 3, 2]) for kind in SIZE]
        size = gguf(w.model, every + SMALL)
        listed = subprocess.run([binary, "list", w.model], capture_output=True, text=True)
        m = load(INSTALLER)
        last = [line.split("\t") for line in listed.stdout.splitlines()]
        ends = [int(at) + m.tensor_bytes(int(k), [int(d) for d in dims.split(",")]) for _, k, dims, at in last]
        expect("sizes from `inferasm list`: each tensor ends where the next begins", len(last) == 12 and ends[-1] == size and
               all(0 <= int(b[3]) - e < 32 for e, b in zip(ends, last[1:])), listed.stdout + listed.stderr)


def main():
    global INSTALLER
    if len(sys.argv) > 3 and sys.argv[1] == "--run":
        run_installer(sys.argv[2], sys.argv[3], sys.argv[4:])
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__)
    INSTALLER = os.path.abspath(sys.argv[2] if len(sys.argv) == 3 else INSTALLER)
    start = time.monotonic()
    choices(load(INSTALLER))
    with ThreadPoolExecutor(4) as pool:         # each has machines of its own
        parts = (life, builds, older, cut_off, refusals, plans, first, cut_off_back,
                 before_plans, moves, move_fails, cut_off_move, cut_off_return, carrying, beside,
                 interrupts, groups, back_fails, unplaced, two_before, stops, lines, conversations)
        for part in [pool.submit(f) for f in parts] + [pool.submit(real, sys.argv[1])]:
            part.result()
    got = subprocess.run([INSTALLER, "--help"], capture_output=True, text=True)
    expect("deploy/install --help tells the exit status", got.returncode == 0 and "Exit status:" in got.stdout, got.stderr)
    if failures:
        print(f"T-INSTALL: {failures} of {checks} checks failed")
        sys.exit(1)
    print(f"T-INSTALL: {checks} checks of deploy/install passed: choices, plans, refusals, installing and going back, "
          f"an installation of before D107 moved and brought back, interrupts, and what is refused or not carried, "
          f"with stand-ins for systemd and the engine, and the options and the listing with {os.path.basename(sys.argv[1])} "
          f"({time.monotonic() - start:.0f} s)")


if __name__ == "__main__":
    main()
