#!/usr/bin/env python3
"""T-LOCK: option -w, the weights stay in memory (src/zzlock.s, D159).

What is locked is read from the system (the flag "lo" in /proc/<pid>/smaps), not from what the
program says.

- tests/lock_driver.s calls lock_weights for a table of seven tensors: private copies,
  matrices in a mapped file (one from the middle of a page on, one whose rows have another
  length there than its entry says, one at the end of the file) and the two lookup tables,
  which are locked only where -P has copied them.  Exactly the pages of those are locked; none
  without the option, without the memory for it, or where the limit of the process allows
  nothing or only the first of them (then what was locked is given back).
- The same under a limit of the memory (systemd-run --user, where there is one): of the group of
  the program, of the one around it, memory.max and memory.high, with what this program and
  others in the group have by then: with room it locks, without
  room it says so and goes on, where the system would end the program.
- The same with files of a control group that the check writes (unshare -rm, where that is
  allowed): what is taken off the group's memory, and what is in the swap.
- The program itself with small models of T-DNGEN, the weights copied and in the file: the
  answer is the one without the option, the matrices are locked while it runs and the lookup
  table is not, and with a limit of 0 it says so and answers all the same.
- The loading of the large model, whose files are not read here, calls the routine at its end
  (env_tab_local, zenv.s).

A process that may lock what it likes (root, CAP_IPC_LOCK) has no such limit, and one that may lock
less than the models need cannot show the locks: the check then says what was not run.  Under qemu
smaps is that of qemu: the first four are not run.  No model needed.

usage: lock_check.py <directory of the objects> <inferasm>
"""
import os
import re
import resource
import select
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import objtools
import dngen_check as dg

PAGE = 4096
OK = re.compile(rb"inferasm: -w: weights that stay in memory: (\d+) MiB\n")
ROOM = b"inferasm: -w: not enough memory, of the machine or for its container or service, to keep the weights there: they can leave it, as without -w\n"
LIMIT = b"inferasm: -w: the system does not let this program lock its weights in memory "
SIZE = {0: (1, 4), 1: (1, 2), 6: (32, 22), 7: (32, 24), 8: (32, 34)}        # types of the models here
bad = checks = 0


def check(ok, what, note=""):
    global bad, checks
    checks += 1
    if not ok:
        bad += 1
        print(f"T-LOCK: {what}: {str(note)[:500]}", flush=True)


def limited(most):
    """To run in the child: at most so many bytes locked."""
    hard = resource.getrlimit(resource.RLIMIT_MEMLOCK)[1]
    return lambda: resource.setrlimit(resource.RLIMIT_MEMLOCK, (most, hard))


def room():
    """Bytes that a program started here may still have, by the machine and the limits of its groups."""
    have = int(re.search(r"MemAvailable:\s*(\d+)", Path("/proc/meminfo").read_text())[1]) << 10
    own = re.search(r"^0::(.*)$", Path("/proc/self/cgroup").read_text(), re.M)
    at = Path("/sys/fs/cgroup" + own[1]) if own else None
    while at and at.is_relative_to("/sys/fs/cgroup"):
        for name in ("memory.max", "memory.high"):
            if (at / name).exists() and (at / name).read_text().strip().isdigit():
                stat = dict(line.split() for line in (at / "memory.stat").read_text().splitlines())
                there = int((at / "memory.current").read_text()) - sum(int(stat[k]) for k in ("active_file", "inactive_file"))
                swap = at / "memory.swap.current"
                have = min(have, int((at / name).read_text()) - there - (int(swap.read_text()) if swap.exists() else 0))
        at = at.parent
    return have


def locked(smaps):
    """The locked ranges: (start, end, offset in the file, file)."""
    out, now = [], None
    for line in smaps.splitlines():
        m = re.match(r"([0-9a-f]+)-([0-9a-f]+) \S+ ([0-9a-f]+) \S+ \d+ *(.*)", line)
        if m:
            now = (int(m[1], 16), int(m[2], 16), int(m[3], 16), m[4])
        elif line.startswith("VmFlags:") and "lo" in line.split()[1:]:
            out.append(now)
    return out


def pages(ranges):
    return {p for a, b in ranges for p in range(a // PAGE, (b + PAGE - 1) // PAGE)}


def table(objects, free):
    """The routine alone, on the table of the driver."""
    cases = 0
    with tempfile.TemporaryDirectory() as folder:
        driver, file = os.path.join(folder, "lock_driver"), os.path.join(folder, "file")
        sh = objtools.tools(objects)
        sh("as", "--64", "-I", HERE.parent / "src", "-o", driver + ".o", HERE / "lock_driver.s")
        sh("ld", "-static", "-o", driver, driver + ".o", Path(objects) / "zzlock.o", Path(objects) / "zzwake.o")
        with open(file, "wb") as f:
            f.write(os.urandom(64 * PAGE))
        always = {("file", p) for p in (*range(12, 16), *range(40, 45), 63)} | {("copy", p) for p in (*range(10, 14), 24)}
        second = {("file", p) for p in range(20, 30)}
        copies = {("copy", p) for p in (*range(10), *range(14, 24))}
        all_ = 1 << 20
        for name, args, most, want, said in (
                ("the pass with two lookup tables", "1011", all_, always, OK),
                ("the same with -P", "1111", all_, always | copies, OK),
                ("the other pass", "0011", all_, always | second, OK),
                ("the other pass with -P", "0111", all_, always | second, OK),
                ("without the option", "1010", all_, set(), None),
                ("no memory for it", "1001", all_, set(), ROOM),
                ("copies that could not be had again", "1021", all_, set(), LIMIT),
                ("a limit of 0", "1011", 0, set(), LIMIT),
                ("a limit that the first matrix keeps", "1011", 5 * PAGE, set(), LIMIT),
                ("a limit one page short", "1011", (len(always) - 1) * PAGE, set(), LIMIT),
                ("a limit that is just enough", "1011", len(always) * PAGE, always, OK)):
            if free and most < all_:
                continue
            cases += 1
            r = subprocess.run([driver, file, *args], capture_output=True, timeout=60, preexec_fn=limited(most))
            if r.returncode:
                check(False, name, (r.returncode, r.stderr))
                continue
            at, copy = struct.unpack("<2Q", r.stdout[:16])
            got = set()
            for p in pages((a, b) for a, b, _, _ in locked(r.stdout[16:].decode())):
                got.add(("file", p - at // PAGE) if 0 <= p - at // PAGE < 64 else ("copy", p - copy // PAGE))
            check(got == want, f"{name}: the pages that are locked", (sorted(got - want), sorted(want - got)))
            check(r.stderr == b"" if said is None else OK.fullmatch(r.stderr) if said is OK else r.stderr.startswith(said),
                  f"{name}: what is said", r.stderr)
        def under(name, command, want, said):
            nonlocal cases
            cases += 1
            r = subprocess.run(command, capture_output=True, timeout=60)
            if r.returncode:
                check(False, name, (r.returncode, r.stderr))
                return
            at, copy = struct.unpack("<2Q", r.stdout[:16])
            got = {("file", p - at // PAGE) if 0 <= p - at // PAGE < 64 else ("copy", p - copy // PAGE)
                   for p in pages((a, b) for a, b, _, _ in locked(r.stdout[16:].decode()))}
            check(got == want, f"{name}: the pages that are locked", (sorted(got - want), sorted(want - got)))
            check(OK.fullmatch(r.stderr) if said is OK else r.stderr.startswith(said), f"{name}: what is said", r.stderr)

        # files of a control group that are written here, in the place of the system's: a limit of
        # 1,200 MiB, of which 1,024 have to stay free, and in MiB what the group has, how much of it
        # is in each list of files and in what the kernel can give back, and what is in the swap
        fake = ["unshare", "-rm", "sh", "-c", """grep -q "^0::" /proc/self/cgroup && mount -t tmpfs t /sys/fs/cgroup &&
d=/sys/fs/cgroup$(sed -n "s/^0:://p" /proc/self/cgroup) && mkdir -p "$d" && echo 1258291200 > "$d/memory.max" &&
echo max > "$d/memory.high" && echo $1 > "$d/memory.current" && echo $5 > "$d/memory.swap.current" &&
printf 'anon 7\\nfile 7\\nzswapped 7\\ninactive_anon 7\\nactive_anon 7\\ninactive_file %d\\nactive_file %d\\nunevictable 7
slab_reclaimable %d\\nslab_unreclaimable 7\\nslab 7\\n' $3 $2 $4 > "$d/memory.stat" && shift 5 && exec "$@\"""", "-"]
        if subprocess.run([*fake, *"00000", "true"], capture_output=True).returncode:
            print("T-LOCK: not run: written files of a control group, which need unshare -rm and version 2 of the groups")
        else:
            for name, numbers, want in (
                    ("files that can be dropped are taken off", (500, 100, 200, 100, 0), always),
                    ("the active ones once", (500, 200, 50, 50, 0), set()),
                    ("the others once", (500, 50, 200, 50, 0), set()),
                    ("the kernel's once", (500, 50, 50, 200, 0), set()),
                    ("more than there is, beside the swap", (100, 200, 200, 200, 200), set()),
                    ("what is in the swap", (100, 0, 0, 0, 100), set()),
                    ("a little in the swap", (100, 0, 0, 0, 50), always)):
                under(name, [*fake, *(str(n << 20) for n in numbers), driver, file, "1", "0", "1", "1"], want, OK if want else ROOM)
        # limits of the memory: the property, whether the program goes into a group below, then as above
        run = ["systemd-run", "--user", "--scope", "-q", "-p", "MemorySwapMax=0", "-p", "Delegate=yes"]
        below = 'd=/sys/fs/cgroup$(sed -n "s/^0:://p" /proc/self/cgroup); mkdir $d/below && echo 0 > $d/below/cgroup.procs && exec "$@"'
        try:
            there = subprocess.run([*run, "-p", "MemoryMax=300M", "sh", "-c", below + "; exit 1", "-", "grep", "-q", "below", "/proc/self/cgroup"],
                                   capture_output=True, timeout=30).returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            there = False
        if not there:
            print("T-LOCK: not run: limits of the memory, which need systemd-run --user")
            return cases
        moved = ["sh", "-c", below, "-"]
        holds = [sys.executable, "-c", "import mmap, subprocess, sys; a = %s; sys.exit(subprocess.run(sys.argv[1:]).returncode)"]
        other = [*holds[:2], holds[2] % "b'1' * (300 << 20)"]
        shared = [*holds[:2], holds[2] % "mmap.mmap(-1, 300 << 20); [a.__setitem__(i, 1) for i in range(0, 300 << 20, 4096)]"]
        # 300 MiB of a file, locked by 60 processes, since one may lock 8 MiB
        locks = """import ctypes, mmap, os, subprocess, sys, tempfile
f = tempfile.TemporaryFile(dir=sys.argv[1]); [f.write(b'1' * (1 << 20)) for i in range(300)]; f.flush()
libc = ctypes.CDLL(None); libc.mmap.restype = ctypes.c_void_p; r, w = os.pipe(); hold, end = os.pipe()
for i in range(60):
    if os.fork() == 0:
        os.close(end); a = libc.mmap(None, ctypes.c_size_t(5 << 20), 1, 1, f.fileno(), ctypes.c_long(i * 5 << 20))
        os.write(w, b"n" if libc.mlock(ctypes.c_void_p(a), ctypes.c_size_t(5 << 20)) else b"y"); os.read(hold, 1); os._exit(0)
assert b"".join(os.read(r, 1) for i in range(60)) == b"y" * 60
sys.exit(subprocess.run(sys.argv[2:]).returncode)"""
        disk = "/var/tmp"       # (pages of a file in memory alone count as shared memory)
        kind = subprocess.run(["stat", "-f", "-c", "%T", disk], capture_output=True, text=True).stdout.strip()
        files = kind not in ("", "tmpfs", "ramfs")
        if not files:
            print(f"T-LOCK: not run: files that others have locked, since {disk} is on no disk")
        for name, prop, front, own, want, said in (
                *[("what another program has locked", "MemoryMax=1200M", [sys.executable, "-c", locks, disk], "1", set(), ROOM),
                  ("the same beside its memory", "MemoryMax=1500M", [*other, sys.executable, "-c", locks, disk], "1", set(), ROOM)][:2 * files],
                ("a memory limit with room", "MemoryMax=1200M", [], "1", always, OK),
                ("a memory limit without room", "MemoryMax=900M", [], "1", set(), ROOM),
                ("one of the group around it", "MemoryMax=900M", moved, "1", set(), ROOM),
                ("one of the group around it, with room", "MemoryMax=1200M", moved, "1", always, OK),
                ("what the program has by now", "MemoryMax=1200M", [], "3", set(), ROOM),
                ("what another program in the group has", "MemoryMax=1200M", other, "1", set(), ROOM),
                ("the same as shared memory", "MemoryMax=1200M", shared, "1", set(), ROOM),
                ("memory.high", "MemoryHigh=900M", [], "1", set(), ROOM)):
            under(name, [*run, "-p", prop, *front, driver, file, "1", "0", own, "1"], want, said)
    return cases


def called(objects):
    """The end of the loading of the large model calls the routine, behind its first pass."""
    with tempfile.TemporaryDirectory() as folder:
        folder, sh = Path(folder), objtools.tools(objects)
        sh("as", "--64", "-I", HERE.parent / "src", "--defsym", "LK_CALL=1", "-o", folder / "driver.o", HERE / "lock_driver.s")
        sh("objcopy", "--redefine-sym", "tab_local=lk_tab", "--redefine-sym", "lock_weights=lk_lock", Path(objects) / "zenv.o",
           folder / "zenv.o")
        rest = [o for o in sorted(Path(objects).glob("*.o")) if o.name != "zenv.o"]
        sh("ld", "-static", "-e", "lk_begin", "-o", folder / "called", folder / "driver.o", folder / "zenv.o", *rest)
        r = subprocess.run([folder / "called"], capture_output=True, timeout=60)
        check(r.returncode == 0 and r.stdout == b"tw", "the loading of the large model", r)


def program(binary, free):
    """The program with small models."""
    models = {"f32": dg.model("qwen3", "qwen2", KL=32, qknorm=True, FF=4096, context=None),
              "Q8_0": dg.model("llama", "llama-bpe", kinds={"": "q8"}, FF=160, context=None),
              "Q5": dg.model("qwen2", "qwen2", bias="qkv", D=96, FF=288, H=2, KV=1, kinds={"": "q50", "down": "q51"}, context=None)}
    cases = 0
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder).resolve() / "m.gguf"
        for name, m in models.items():
            m.write(path)
            tensors = []
            for line in dg.run(binary, ["list", path]).stdout.decode().splitlines():
                tensor, kind, dims, offset = line.split("\t")
                n = 1
                for d in dims.split(","):
                    n *= int(d)
                block, size = SIZE[int(kind)]
                tensors.append((tensor, int(offset), int(offset) + n // block * size))
            table = pages([t[1:] for t in tensors if t[0] == "token_embd.weight"])
            rest = pages([t[1:] for t in tensors if t[0] != "token_embd.weight"])
            check(table - rest, f"{name}: the case is one: pages of the lookup table alone")
            for memory in ("copy", "file"):
                what = f"{name}, INFERASM_MEM={memory}"
                env = {**os.environ, "INFERASM_MEM": memory}
                words = ["-t", "2", "-w", "gen", "9", "the cat", path]
                plain = dg.run(binary, [w for w in words if w != "-w"], env)
                cases += 1
                r = dg.run(binary, words, env)
                check(plain.returncode == r.returncode == 0 and plain.stdout == r.stdout and not plain.stderr, f"{what}: the answer", (plain, r))
                said = OK.fullmatch(r.stderr)
                amount = sum(b - a for t, a, b in tensors if t != "token_embd.weight") >> 20
                check(said and (name != "f32" or 1 < amount == int(said[1])), f"{what}: what is said", (r.stderr, amount))
                if not free:
                    r = subprocess.run([binary, *words], capture_output=True, env=env, timeout=600, preexec_fn=limited(0))
                    check(r.returncode == 0 and r.stdout == plain.stdout and r.stderr.startswith(LIMIT), f"{what}: a limit of 0", r)
                with subprocess.Popen([binary, "-t", "1", "-w", "gen", "100000", "x", path], env=env, stdout=subprocess.PIPE,
                                      stderr=subprocess.DEVNULL, bufsize=0) as p:
                    ready = select.select([p.stdout], [], [], 600)[0]
                    os.read(p.stdout.fileno(), 64)
                    with open(f"/proc/{p.pid}/smaps") as f:
                        got = locked(f.read()) if ready else []
                    p.kill()
                in_file = {q + o // PAGE for a, b, o, f in got if f == str(path) for q in range((b - a) // PAGE)}
                private = sum(b - a for a, b, _, f in got if f != str(path))
                if memory == "file":
                    check(in_file == rest, f"{what}: the pages of the file that are locked", (sorted(in_file - rest), sorted(rest - in_file)))
                else:
                    check(private and not in_file & (table - rest), f"{what}: the copy is locked, the lookup table is not", (private, sorted(in_file)))
    return cases


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    objects, binary = sys.argv[1:]
    hard = resource.getrlimit(resource.RLIMIT_MEMLOCK)[1]
    caps = re.search(r"CapEff:\s*([0-9a-f]+)", Path("/proc/self/status").read_text())
    free = bool(int(caps[1], 16) >> 14 & 1)             # CAP_IPC_LOCK
    called(objects)
    if room() < 1300 << 20:
        print("T-LOCK: not run: the program and the routine, for which this machine or container has no memory to spare")
        return bad > 0
    if not free and hard != resource.RLIM_INFINITY and hard < 4 << 20:
        print(f"T-LOCK: not run: this process may lock no more than {hard} bytes")
        return bad > 0
    if not free:
        resource.setrlimit(resource.RLIMIT_MEMLOCK, (hard, hard))
    if free:
        print("T-LOCK: not run: the limits, which do not hold for a process with CAP_IPC_LOCK")
    if os.sysconf("SC_PAGE_SIZE") != PAGE:
        print("T-LOCK: not run: the pages of this system are no 4,096 bytes")
        return bad > 0
    if objtools.emulated(objects):
        print(f"T-LOCK: not run: the routine and the program, whose locks qemu does not show; {checks} check, failures: {bad}")
        return bad > 0
    n, k = table(objects, free), program(binary, free)
    print(f"T-LOCK: {n} tables of tensors, {k} runs of small models; {checks} checks, failures: {bad}")
    return bad > 0


if __name__ == "__main__":
    sys.exit(main())
