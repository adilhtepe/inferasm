#!/usr/bin/env python3
"""T-TOPO: what the program finds of a machine and chooses for it (src/zenv.s), on machines that
are not there.

The instructions cpuid, xgetbv and syscall of src/zenv.s are replaced in a copy of its text by
calls of tests/topo_driver.s, which answers from a description of a machine; everything else is
the program of the build.  `inferasm env` then reports what it found, and the driver adds what
that report leaves out: the costs `-s gain` counts with, the cpu each thread is bound to, whether
the process may run on all its cpus again, and what env_policy chooses for a model.

The descriptions are made here: a list of cpus with their core, kind, memory node and cache, from
which the leaves of CPUID follow as the manuals of Intel and AMD define them.  What should be
found is worked out from the same list, not from the leaves, by the rules as src/zenv.s states
them in words.  Asked are

- machines by name, the project's own and others, with the expected line written out;
- the same with fewer cpus: taskset, cpus that are not at work, more cpus than the program looks
  at, a system that has no such call;
- random machines, about half of them with a random part of their cpus allowed;
- every level of the processor with every INFERASM_ISA, and each feature a level needs taken away
  alone;
- control groups with a quota of time or a limit of memory, in files of this check: the group of the program, those
  around it, a container, version 1 alone;
- where the experts of a model lie and who reads them ahead, at the borders of the rule.

No model needed.  Usage: topo_check.py <directory of the objects>
"""
import os
import random
import re
import shutil
import struct
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from types import SimpleNamespace

import objtools

SEED, RANDOM = 186, 600
M32 = 2 ** 32 - 1
MAXCPU, MAXTHR, GIB = 256, 48, 1 << 30
LEVELS = ("avx", "avx2", "vnni", "avx512")
SLOW = float(os.environ.get("CHECK_SLOW", 1))     # limits of time, times this
CLEAN = {k: v for k, v in os.environ.items() if not k.startswith(("INFERASM_", "Q4ASM_"))}
failures, cases = [], 0


class NoEnd(Exception):
    pass


def case(name, got, want):
    global cases
    cases += 1
    if got != want:
        failures.append(f"{name}: {got!r}, expected {want!r}")


def build(objects, tmp):
    text = Path("src/zenv.s").read_text()
    for what, by in ((r"^(\s*(?:\w+:)?\s*)cpuid\b", r"\1call t_cpuid"), (r"^(\s*(?:\w+:)?\s*)xgetbv\b", r"\1call t_xgetbv"),
                     (r"^(\s*(?:\w+:)?\s*)syscall\b", r"\1call t_sys"), (r"^(\s*)jmp ver_env\b", r"\1jmp t_done"),
                     (r"^(\s*)jmp _start\b", r"\1jmp t_begin")):
        text, n = re.subn(what, by, text, flags=re.M)
        if not n:
            sys.exit(f"T-TOPO: no place of '{what}' in src/zenv.s")
    left = [line for line in text.splitlines() if re.search(r"\b(cpuid|xgetbv|syscall)\b", line.split("#")[0])]
    if left:
        sys.exit(f"T-TOPO: src/zenv.s still asks the machine: {left}")
    (tmp / "zenv.s").write_text(text + "\n.globl env_tau, env_sig, env_kp, env_q8p, env_kf, env_done, env_xmask, env_test\n")
    sh = objtools.tools(objects)
    lock = Path("src/zzlock.s").read_text()         # where the control groups are read: files of this check
    for name, mine in ("/proc/self/cgroup", "group"), ("/sys/fs/cgroup", "groups"):
        if lock.count(f'"{name}"') != 1:
            sys.exit(f"T-TOPO: {name} is not once in src/zzlock.s")
        lock = lock.replace(f'"{name}"', f'"{tmp / mine}"')
    (tmp / "zzlock.s").write_text(lock)
    sh("as", "--64", "-I", "src", "-o", tmp / "zzlock.o", tmp / "zzlock.s")
    sh("as", "--64", "-I", "src", "-o", tmp / "zenv.o", tmp / "zenv.s")
    sh("as", "--64", "-I", "src", "--defsym", "MACOS=1", "-o", tmp / "mac.o", tmp / "zenv.s")
    sh("as", "--64", "-I", "src", "-o", tmp / "driver.o", "tests/topo_driver.s")
    rest = [o for o in sorted(objects.glob("*.o")) if o.name not in ("zenv.o", "zzlock.o")]
    for program, own in ("topo", "zenv.o"), ("topo-mac", "mac.o"):
        sh("ld", "-static", "-e", "env_start", "-o", tmp / program, *rest, tmp / "zzlock.o", tmp / own, tmp / "driver.o")
    return tmp / "topo", tmp / "topo-mac"


# ------------------------------------------------------------------ a machine

def bits(n):
    """how many bits of an APIC id n of a kind take"""
    return (n - 1).bit_length()


def machine(cpus, vendor="intel", level="avx2", ram=64 * GIB, **more):
    """cpus: (package, cache, core, thread, kind, node) in the order of their numbers; kind P, E
    or L (a low-power core: no third-level cache)."""
    m = SimpleNamespace(vendor=vendor, level=level, ram=ram, unit=1, leafb=True, maxleaf=0x1f, allowed=None, off=(), affinity=None, sysinfo=0,
                        amdmax=0x80000028, topoext=True, amdl3=True, package=True, pins=0, tensors=(), args=("env",), env={}, base=CLEAN, no=(), xcr=None, sub7=1, vnni=None)
    m.cpus = [SimpleNamespace(n=i, pkg=c[0], l3=c[1], core=c[2], thread=c[3], kind=c[4], node=c[5]) for i, c in enumerate(cpus)]
    for k, v in more.items():
        assert hasattr(m, k), k
        setattr(m, k, v)
    return m


def leaves(m):
    """CPUID of every cpu: Intel's manual, volume 2A (leaves 1, 4, 7, 0xB, 0x1A), and AMD's, volume 3, appendix E (0x8000001D).
    Every bit beside those the program has to ask for is set, as some of them are in a real answer."""
    smt, core, l3 = (max(getattr(c, k) for c in m.cpus) + 1 for k in ("thread", "core", "l3"))
    out = []

    def leaf(cpu, number, sub, a=None, b=None, c=None, d=None):
        """a register: its value, or its value and the bits that have a meaning; the others are set"""
        out.append((cpu, number, sub, *(M32 if v is None else v if isinstance(v, int) else v[0] | M32 & ~v[1] for v in (a, b, c, d))))
    need = {"avx": 0, "avx2": 1, "vnni": 2, "avx512": 3}[m.level]
    has = {"avx": 1, "f16c": 1, "osxsave": 1, "avx2": need >= 1, "vnni": need == 2 if m.vnni is None else m.vnni,
           **dict.fromkeys(("f", "dq", "bw", "vl", "v512"), need == 3)}
    has.update(dict.fromkeys(m.no, 0))
    hybrid = m.vendor == "intel" and len({c.kind for c in m.cpus}) > 1 or any(c.kind != "P" for c in m.cpus)
    leaf(-1, 0, -1, m.maxleaf)
    leaf(-1, 1, -1, c=(has["osxsave"] << 27 | has["avx"] << 28 | has["f16c"] << 29, 7 << 27))
    if m.maxleaf >= 7:
        leaf(-1, 7, 0, m.sub7, (has["avx2"] << 5 | has["f"] << 16 | has["dq"] << 17 | has["bw"] << 30 | has["vl"] << 31, 1 << 5 | 3 << 16 | 3 << 30),
             (has["v512"] << 11, 1 << 11), (hybrid << 15, 1 << 15))
        if m.sub7 >= 1:
            leaf(-1, 7, 1, (has["vnni"] << 4, 1 << 4))
    leaf(-1, 0x80000000, -1, m.amdmax if m.vendor == "amd" else 0x80000008)
    if m.vendor == "amd":
        leaf(-1, 0x80000001, -1, c=(m.topoext << 22, 1 << 22))
    for c in m.cpus:
        apic = ((c.pkg << bits(l3) | c.l3) << bits(core) | c.core) << bits(smt) | c.thread
        if m.maxleaf >= 0xb:
            mates = [x for x in m.cpus if x.pkg == c.pkg]
            if m.leafb:
                leaf(c.n, 0xb, 0, (bits(smt), 31), (sum((x.l3, x.core) == (c.l3, c.core) for x in mates), 0xffff), 1 << 8, apic)
                leaf(c.n, 0xb, 1, (bits(smt) + bits(core) + bits(l3), 31), (len(mates), 0xffff), 2 << 8 | 1, apic) if m.package else leaf(c.n, 0xb, 1, 0, 0, 1, apic)
            else:
                leaf(c.n, 0xb, -1, 0, 0, 0, 0)
        if hybrid and m.maxleaf >= 0x1a:
            leaf(c.n, 0x1a, 0, ((0x40 if c.kind == "P" else 0x20) << 24, 0xff << 24))
        for sub, (kind, lev) in enumerate([(1, 1), (2, 1), (3, 2)] + [(3, 3)] * (c.kind != "L") + [(0, 0)]):
            leaf(c.n, 4, sub, (kind | lev << 5, 0xff))
        if m.vendor == "amd" and m.topoext:
            # the cpus that share the cache, as the ids make room for them (the number of cpus that are there, rounded up by the reader)
            leaf(c.n, 0x8000001d, 3, 0) if not m.amdl3 else leaf(c.n, 0x8000001d, 3, (3 | 3 << 5 | sum((x.pkg, x.l3) == (c.pkg, c.l3) for x in m.cpus) - 1 << 14, 0xff | 0xfff << 14))
    return out


def mask(numbers):
    return sum(1 << n for n in numbers if n < MAXCPU).to_bytes(32, "little")


def describe(m):
    may = [c.n for c in m.cpus] if m.allowed is None else list(m.allowed)
    nodes = [0] * MAXCPU
    for c in m.cpus:
        if c.n < MAXCPU:
            nodes[c.n] = c.node
    table = leaves(m)
    possible = max(c.n for c in m.cpus) + 1         # Linux answers the size of its own mask, and EINVAL if that is larger
    size = (-22 if possible > MAXCPU else (possible + 63) // 64 * 8) if m.affinity is None else m.affinity
    xcr = (0xe7 if m.level == "avx512" else 7) if m.xcr is None else m.xcr
    return (struct.pack("<2q3Q", size, m.sysinfo, m.ram // m.unit, m.unit, xcr) + mask(may) + mask({c.n for c in m.cpus} - set(m.off)) + struct.pack("<256I", *nodes)
            + struct.pack("<3Q", m.pins, len(m.tensors), len(table)) + b"".join(struct.pack("<7I", *(v & 0xffffffff for v in t)) for t in table)
            + b"".join(struct.pack("<6Q", *t) for t in m.tensors))


def run(binary, m):
    try:
        done = subprocess.run([binary, *m.args], input=describe(m), capture_output=True, env={**m.base, **m.env}, timeout=20 * SLOW)
    except subprocess.TimeoutExpired:
        raise NoEnd(f"{m.args} {m.env}, {len(m.cpus)} cpus, {m.vendor}, {m.level}, allowed {m.allowed}") from None
    lines = dict(re.match(r"(\w+): *(.*)", line).groups() for line in done.stdout.decode().splitlines() if ":" in line)
    return SimpleNamespace(status=done.returncode, error=done.stderr.decode(), **{k: lines.get(k, "") for k in
                           ("processor", "kernels", "memory", "weights", "nodes", "threads", "cpus", "costs", "back", "bound", "choice", "table", "kept", "added", "arguments", "after", "localize", "quota", "limit")})


# ------------------------------------------------------------------ the rules, in Python

def found(m):
    """-> nodes, threads, the cpus of the first group, those of the second"""
    there = [c for c in m.cpus if (m.allowed is None or c.n in m.allowed) and c.n not in m.off]
    told = m.leafb and m.maxleaf >= 0xb
    first, second, groups = [], [], {}
    for c in there:
        name = (c.pkg, c.l3, c.core) if told else c.n
        (second if name in groups else first).append(c)
        groups[name] = 1
    kinds = m.maxleaf >= 0x1a
    weak = {c.n for c in there if kinds and c.kind == "L"}      # low-power cores only beside efficiency cores that are none
    if not any(c.kind == "E" for c in there):
        weak = set()
    small = {c.n for c in there if kinds and c.kind != "P"}
    nodes = sorted({c.node for c in there})
    part = {c.n: c.node != nodes[0] for c in there}
    chips = sorted({(c.pkg, c.l3) for c in there})
    if len(nodes) == 1 and len(chips) == 2 and told and m.vendor == "amd" and m.topoext and m.amdl3 and m.amdmax >= 0x8000001d:
        share = [[sum((c.pkg, c.l3) == chip for c in kind) for chip in chips] for kind in (there, first)]
        if all(a == b for a, b in share):
            part = {c.n: (c.pkg, c.l3) == chips[1] for c in there}

    def order(group):
        mine = [(kind is second, (c.n in small) + (c.n in weak), c.n) for kind in (first, second) for c in kind if part[c.n] == group]
        return [n for *_, n in sorted(mine)]
    return 1 + (len(nodes) > 1), min(MAXTHR, sum(c.n not in weak for c in first)), order(0), order(1)


def level(m):
    """of the processor, by what it has"""
    no = set(m.no)
    at = LEVELS.index(m.level)
    xcr = 0xe7 if m.xcr is None else m.xcr
    if m.maxleaf < 7 or "avx2" in no:
        return 0
    if at == 3 and not no & {"f", "dq", "bw", "vl", "v512"} and xcr & 0xe6 == 0xe6:
        return 3
    vnni = m.sub7 >= 1 and "vnni" not in no and (at == 2 if m.vnni is None else m.vnni)
    return 2 if vnni else min(at, 1)


def binding(a, b, n):
    """thread i of n: the first half on the first group, the rest on the second"""
    half = (n + 1) // 2 if b else n
    return [a[i % len(a)] if i < half else b[(i - half) % len(b)] for i in range(n)]


def text(a, b):
    return " ".join(map(str, a)) + (" | " + " ".join(map(str, b)) if b else "")


def ask(binary, name, m):
    m.pins = m.pins or 7
    r, (nodes, threads, a, b) = run(binary, m), found(m)
    return [(f"{name}: {what}", got, want) for what, got, want in (
        ("the end", (r.status, r.error), (0, "")), ("nodes", r.nodes, str(nodes)), ("threads", r.threads, str(threads)), ("cpus", r.cpus.strip(), text(a, b)),
        ("its cpus again", r.back, "1"), ("the costs of -s gain", r.costs, "env" if level(m) == 3 and nodes == 1 else "gain"),
        ("memory", r.memory, f"{m.ram >> 20} MiB"), ("threads bound", r.bound.split(), [str(n + 1) for n in binding(a, b, m.pins)]),
        ("the registers of env_policy", r.kept.split(), ["15", "1"]), ("what a Q8_0 value gets added", r.added.split(), ["128" if level(m) >= 2 else "0", "1"]))]


# ------------------------------------------------------------------ machines by name

def grid(packages, caches, cores, threads, nodes=lambda p, l: p, kind="P"):
    """as Linux numbers them: all first hardware threads, then all second ones"""
    return [(p, l, c, t, kind, nodes(p, l)) for t in range(threads) for p in range(packages) for l in range(caches) for c in range(cores)]


def hybrid(p, e, low, smt):
    """P cores with their second threads beside them, then the others, as on a Core i9-12900K"""
    return [(0, 0, c, t, "P", 0) for c in range(p) for t in range(smt)] + [(0, 0, p + c, 0, "E" if c < e else "L", 0) for c in range(e + low)]


def r(*parts):
    return [n for a, b in parts for n in range(a, b)]


XEON = grid(2, 1, 12, 2)
RYZEN = grid(1, 2, 8, 2)
NAMED = [                                   # name, machine, nodes, threads, first group, second group
    ("two Xeon E5-2697 v2", machine(XEON, level="avx"), 2, 24, r((0, 12), (24, 36)), r((12, 24), (36, 48))),
    ("Core Ultra 5 225H", machine(hybrid(4, 8, 2, 1), level="vnni"), 1, 12, r((0, 14)), []),
    ("Core i5-8279U", machine(grid(1, 1, 4, 2)), 1, 4, r((0, 8)), []),
    ("Ryzen 9 7950X", machine(RYZEN, "amd", "avx512"), 1, 16, r((0, 8), (16, 24)), r((8, 16), (24, 32))),
    ("Ryzen 9 5900X", machine(grid(1, 2, 6, 2), "amd"), 1, 12, r((0, 6), (12, 18)), r((6, 12), (18, 24))),
    ("Ryzen 7 7700X", machine(grid(1, 1, 8, 2), "amd", "avx512"), 1, 8, r((0, 16)), []),
    ("Ryzen AI 9 HX 370: caches of 4 and 8 cores", machine([(0, l, c, t, "P", 0) for t in (0, 1) for l, n in ((0, 4), (1, 8)) for c in range(n)], "amd", "avx512", vnni=1),
     1, 12, r((0, 24)), []),
    ("EPYC of four caches, one node", machine(grid(1, 4, 4, 2), "amd", "avx512"), 1, 16, r((0, 32)), []),
    ("EPYC of four caches, four nodes", machine(grid(1, 4, 4, 2, lambda p, l: l), "amd", "avx512"), 2, 16, r((0, 4), (16, 20)), r((4, 16), (20, 32))),
    ("Threadripper of 64 cores", machine(grid(1, 8, 8, 2), "amd", "avx512"), 1, 48, r((0, 128)), []),
    ("Core i9-12900K", machine(hybrid(8, 8, 0, 2), level="vnni"), 1, 16, [*range(0, 16, 2), *range(16, 24), *range(1, 16, 2)], []),
    ("Core Ultra 7 155H", machine(hybrid(6, 8, 2, 2), level="vnni"), 1, 14, [*range(0, 12, 2), *range(12, 22), *range(1, 12, 2)], []),
    ("N100: efficiency cores alone", machine(hybrid(0, 4, 0, 1), level="vnni"), 1, 4, r((0, 4)), []),
    ("efficiency cores without a third-level cache, and no others", machine(hybrid(0, 0, 4, 1)), 1, 4, r((0, 4)), []),
    ("Lakefield: one core and four such", machine(hybrid(1, 0, 4, 1)), 1, 5, r((0, 5)), []),
    ("Xeon with AVX-512, two sockets", machine(grid(2, 1, 20, 2), level="avx512"), 2, 40, r((0, 20), (40, 60)), r((20, 40), (60, 80))),
    ("Xeon with AVX-512, one socket", machine(grid(1, 1, 16, 2), level="avx512"), 1, 16, r((0, 32)), []),
    ("one cpu", machine(grid(1, 1, 1, 1)), 1, 1, [0], []),
    ("no leaf 0xB: every hardware thread a core", machine(grid(1, 1, 4, 2), maxleaf=0xa), 1, 8, r((0, 8)), []),
    ("leaf 0xB with nothing in it", machine(grid(1, 1, 4, 2), leafb=False), 1, 8, r((0, 8)), []),
    ("Ryzen 9 7950X without leaf 0x8000001D", machine(RYZEN, "amd", "avx512", amdmax=0x8000001c), 1, 16, r((0, 32)), []),
    ("Ryzen 9 7950X without TOPOEXT", machine(RYZEN, "amd", "avx512", topoext=False), 1, 16, r((0, 32)), []),
    ("Ryzen 9 7950X, one chiplet allowed", machine(RYZEN, "amd", "avx512", allowed=r((8, 16), (24, 32))), 1, 8, r((8, 16), (24, 32)), []),
    ("Ryzen 9 7950X, 8 cpus of one chiplet and 4 of the other", machine(RYZEN, "amd", "avx512", allowed=r((0, 12))), 1, 12, r((0, 12)), []),
    ("Ryzen 9 7950X, as many cpus and not as many cores", machine(RYZEN, "amd", "avx512", allowed=[0, 1, 16, 17, 8, 9, 10, 11]), 1, 6, [0, 1, 8, 9, 10, 11, 16, 17], []),
    ("Ryzen 9 7950X, more cpus on one chiplet and more cores on the other", machine(RYZEN, "amd", "avx512", allowed=[0, 1, 16, 17, 8, 9, 10]), 1, 5, [0, 1, 8, 9, 10, 16, 17], []),
    ("Ryzen 9 7950X, the last leaves it needs are the last there are", machine(RYZEN, "amd", "avx512", amdmax=0x8000001d, maxleaf=0xb), 1, 16, r((0, 8), (16, 24)), r((8, 16), (24, 32))),
    ("EPYC of four caches, the last two allowed", machine(grid(1, 4, 4, 2), "amd", "avx512", allowed=r((8, 16), (24, 32))), 1, 8, r((8, 12), (24, 28)), r((12, 16), (28, 32))),
    ("AMD, two cpus and no third-level cache", machine(grid(1, 1, 2, 1), "amd", amdl3=False), 1, 2, [0, 1], []),
    ("two Xeon E5-2697 v2, one socket allowed", machine(XEON, level="avx", allowed=r((12, 24), (36, 48))), 1, 12, r((12, 24), (36, 48)), []),
    ("two Xeon E5-2697 v2, second threads alone", machine(XEON, level="avx", allowed=r((24, 48))), 2, 24, r((24, 36)), r((36, 48))),
    ("two Xeon E5-2697 v2, cpus 3 and 30 not at work", machine(XEON, level="avx", off=(3, 30)), 2, 24,
     [0, 1, 2, *range(4, 12), 27, *range(24, 27), 28, 29, *range(31, 36)], r((12, 24), (36, 48))),
    ("nodes 1 and 3 of four", machine(grid(4, 1, 4, 1), allowed=r((4, 8), (12, 16))), 2, 8, r((4, 8)), r((12, 16))),
    ("256 cpus, as many as the program looks at", machine(grid(2, 1, 64, 2)), 2, 48, r((0, 64), (128, 192)), r((64, 128), (192, 256))),
    ("AMD, caches of 8, 4 and 8 cores, half of the first and the last not allowed", machine([(0, l, c, 0, "P", 0) for l, n in ((0, 8), (1, 4), (2, 8)) for c in range(n)], "amd", allowed=r((8, 16))),
     1, 8, r((8, 12)), r((12, 16))),
]


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    with tempfile.TemporaryDirectory() as tmp, ThreadPoolExecutor(4) as pool:
        binary, mac = build(Path(sys.argv[1]), Path(tmp))
        jobs = []
        for name, m, nodes, threads, a, b in NAMED:
            want = (nodes, threads, sorted(a) if name.startswith("two Xeon E5-2697 v2, cpus") else a, b)
            got = found(m)
            case(f"{name}: the rules", (got[0], got[1], sorted(got[2]) if name.startswith("two Xeon E5-2697 v2, cpus") else got[2], got[3]), want)
            for pins in (1, 2, got[1], 48):
                jobs.append((name + f", {pins} threads", machine_like(m, pins=pins)))
        rng = random.Random(SEED)
        jobs += [(f"random machine {i}", chance(rng)) for i in range(RANDOM)]
        try:
            for found_ in pool.map(lambda j: ask(binary, *j), jobs):
                for c in found_:
                    case(*c)
            unbound(binary)
            levels(binary)
            words(binary)
            quotas(binary, Path(tmp))
            limits(binary, Path(tmp))
            weights(binary, 2)
            weights(mac, 0)             # (no read-ahead there where the model fits)
        except NoEnd as e:
            pool.shutdown(cancel_futures=True)
            print(*("T-TOPO: " + f for f in failures[:20]), sep="\n")
            sys.exit(f"T-TOPO: the program does not end: {e}")
    if failures:
        print(*("T-TOPO: " + f for f in failures[:20]), sep="\n")
        sys.exit(f"T-TOPO: {len(failures)} of {cases} comparisons failed")
    print(f"T-TOPO: {cases} comparisons: {len(NAMED)} machines by name and {RANDOM} random ones: nodes, threads, the order of the cpus and the cpu of every thread, the costs of -s gain; "
          "systems that do not tell their cpus; every level of the processor with every INFERASM_ISA; the time and the memory control groups give; where the weights lie and who reads ahead")


def machine_like(m, **more):
    new = SimpleNamespace(**vars(m))
    for k, v in more.items():
        assert hasattr(new, k), k
        setattr(new, k, v)
    return new


def chance(rng):
    """a machine as it may be: packages, caches, kinds, nodes, numbers in any order, a part of the cpus"""
    amd = rng.random() < 0.5
    smt = rng.choice((1, 2, 2))
    cpus = []
    nodes = rng.choice(("one", "package", "cache"))
    packages, caches = rng.choice((1, 1, 2)), rng.choice((1, 2, 2, 3, 4)) if amd else 1
    sizes = [rng.randint(1, 8)] * caches if rng.random() < 0.6 else [rng.randint(1, 8) for _ in range(caches)]
    mixed = not amd and packages == 1 and rng.random() < 0.6
    for p in range(packages):
        for l in range(caches):
            for c in range(sizes[l]):
                kind = rng.choice("PPEEL") if mixed else "P"
                node = {"one": 0, "package": p, "cache": p * caches + l}[nodes]
                cpus += [(p, l, c, t, kind, node) for t in range(smt if kind == "P" else 1)]
    how = rng.randrange(3)
    if how == 0:
        cpus.sort(key=lambda c: c[3])
    elif how == 1:
        rng.shuffle(cpus)
    n = len(cpus)
    allowed = None if rng.random() < 0.5 else sorted(rng.sample(range(n), rng.randint(1, n)))
    may = list(range(n)) if allowed is None else allowed
    off = rng.sample(may, rng.randrange(len(may))) if rng.random() < 0.15 else ()
    return machine(cpus, "amd" if amd else "intel", rng.choice(LEVELS), ram=rng.randint(1, 1 << 20) << 20, unit=rng.choice((1, 4096)), allowed=allowed, off=off,
                   maxleaf=rng.choice((0x20, 0x20, 0x20, 0xa)) if not mixed else 0x20, pins=rng.randint(1, 48))


def unbound(binary):
    """systems that do not tell the cpus of a process: threads are not pinned, one for every core of the package"""
    for name, m, threads in (
            ("more than 256 possible cpus", machine(XEON, affinity=-22), 12), ("288 cpus", machine(grid(2, 1, 72, 2)), 48), ("no such call", machine(RYZEN, "amd", "avx512", affinity=-38), 16),
            ("the same without leaf 0xB", machine(grid(1, 1, 8, 2), maxleaf=0xa, affinity=-38), 4),
            ("the same with an empty leaf 0xB", machine(grid(1, 1, 8, 2), leafb=False, affinity=-38), 4),
            ("the same with the cores of the package not told", machine(grid(1, 1, 8, 2), package=False, affinity=-38), 4),
            ("the same where leaf 0xB is the last, begun on cpu 5", machine(grid(1, 1, 8, 2), maxleaf=0xb, allowed=[5], affinity=-38), 8), ("a system that binds a process to none of them", machine(grid(1, 1, 8, 2), off=range(16)), 8), ("no such call, 64 cores", machine(grid(1, 1, 64, 2), affinity=-38), 48)):
        m.pins = 3
        r = run(binary, m)
        case(name, (r.status, r.error, r.nodes, r.threads, r.cpus, r.bound.split(), r.costs), (0, "", "1", str(threads), "threads are not pinned", ["0"] * 3, "gain"))
    r = run(binary, machine(RYZEN, "amd", sysinfo=-38))
    case("a system that does not tell its memory", r.memory, "not known")


def levels(binary):
    cpus = grid(1, 1, 4, 2)
    names = {0: "AVX", 1: "AVX2", 2: "AVX2 and AVX-VNNI", 3: "AVX2 and AVX-512 with VNNI"}
    kinds = [machine(cpus, level=x) for x in LEVELS] + [machine(cpus, level="avx512", vnni=1)]
    kinds += [machine(cpus, level="avx512", no=(x,), vnni=v) for x in ("f", "dq", "bw", "vl", "v512", "avx2") for v in (0, 1)]
    kinds += [machine(cpus, level="avx512", xcr=x) for x in (7, 0x67, 0xa7, 0xc7, 0xe6, 0x2e7)]
    kinds += [machine(cpus, level=x, sub7=0) for x in LEVELS] + [machine(cpus, level=x, maxleaf=n) for x in LEVELS for n in (6, 7)] + [machine(cpus, level="vnni", no=("avx2",))]
    for m in kinds:
        have, vnni = level(m), m.maxleaf >= 7 and m.sub7 >= 1 and "avx2" not in m.no and (m.level == "vnni" if m.vnni is None else bool(m.vnni))
        what = f"{m.level} without {m.no} xcr {m.xcr} subleaf {m.sub7} leaf {m.maxleaf} vnni {m.vnni}"
        r = run(binary, m)
        case(f"{what}: processor", r.processor, "AVX2, AVX-VNNI and AVX-512 with VNNI" if have == 3 and vnni else names[have])
        case(f"{what}: kernels", r.kernels.split(" ")[0], LEVELS[have])
        for i, asked in enumerate(LEVELS):
            r = run(binary, machine_like(m, env={"INFERASM_ISA": asked}))
            can = i <= have and (i != 2 or vnni)
            case(f"{what}, INFERASM_ISA={asked}", (r.status != 0, r.kernels.split(" ")[0], "does not have" in r.error), (not can, asked if can else "", not can))
    for what in ({"no": ("avx",)}, {"no": ("f16c",)}, {"no": ("osxsave",)}, {"xcr": 3}, {"xcr": 5}):
        r = run(binary, machine(cpus, level="avx2", **what))
        case(f"no AVX that can be used: {what}", (r.status != 0, r.error), (True, "inferasm: this processor or system has no AVX with F16C\n"))


def words(binary):
    """the variables of the environment, and the -t that env_start puts in front of the arguments"""
    m = machine(RYZEN, "amd", "avx512")
    isa = "inferasm: INFERASM_ISA must be avx, avx2, vnni or avx512\n"
    for name, value, says in (("ISA", "avx3", isa), ("ISA", "", isa), ("ISA", "avx5122", isa), ("MEM", "disk", "inferasm: INFERASM_MEM must be copy or file\n"),
                              ("TEST", "x", "inferasm: INFERASM_TEST must be localize\n"), ("CPUS", "x", "inferasm: INFERASM_CPUS must be follow or fixed\n")):
        got = run(binary, machine_like(m, env={"INFERASM_" + name: value}))
        case(f"INFERASM_{name}={value}", (got.status != 0, got.error), (True, says))
    where = {"": "decided when a model is loaded, by its size", "copy": "INFERASM_MEM=copy: every matrix in the private copy", "file": "INFERASM_MEM=file: the expert stacks stay in the mapped file"}
    for before, behind in ((("TEST", "localize"), ("CPUS", "fixed")), (("CPUS", "follow"), ("TEST", "localize"))):
        for mem, line in where.items():         # each is read whatever stands before it
            for isa in ("avx", "avx2", "avx512"):
                names = [before, *([("MEM", mem)] if mem else []), ("ISA", isa), behind]
                for order in (names, names[::-1]):
                    got = run(binary, machine_like(m, env={"INFERASM_" + k: v for k, v in order}))
                    case(f"the variables {order}", (got.status, got.kernels.split(" ")[0], got.weights, got.localize), (0, isa, line, "1"))
    far = machine(grid(4, 1, 4, 1), allowed=r((12, 16)))      # (its lowest node is 3)
    for m, threads in [(machine(grid(1, 1, n, 1)), min(n, MAXTHR)) for n in (1, 9, 10, 11, 40, 48, 70)] + [(far, 4)]:
        for args in ((), ("-t", "3", "x"), ("x",), ("x", "-t", "3"), ("list", "a b", "c", "d"), ("envy",), ("en",)):
            for base, extra in ((CLEAN, {}), (CLEAN, {"A": "1"}), ({}, {}), ({}, {"A": "1"})):
                got = run(binary, machine_like(m, args=args, base=base, env=extra))
                front = ["-t", str(threads)] if args and args[0] != "-t" else []
                want = " ".join([str(len(args) + len(front) + 1), str(binary), *front, *args])
                many = str(len({**base, **extra}))         # (without a new stack the system's own vector is behind them)
                case(f"the arguments {args} with {threads} threads", (got.status, got.arguments.strip(), got.after.split()),
                     (0, want, ["0", many, *(["0", "0"] if front else got.after.split()[2:4]), "0"]))


def quotas(binary, tmp):
    """the time a control group gives: the least of the group of the program and of those around it, rounded up to cpus"""
    rng = random.Random(SEED)
    xeon, ryzen, blind = machine(XEON, level="avx"), machine(RYZEN, "amd", "avx512"), machine(RYZEN, "amd", affinity=-38)
    v1 = "12:cpu,cpuacct:/a\n1:name=systemd:/a/b\n"
    deep = "/" + "/".join("x" * 199 for _ in range(9))
    cases_ = [("a service", xeon, "0::/a/b\n", {"/a/b": "400000 100000"}, 4), ("the group around it", xeon, "0::/a/b\n", {"/a": "300000 100000", "/a/b": "max 100000"}, 3),
              ("the smaller one within", xeon, "0::/a/b\n", {"/a": "900000 100000", "/a/b": "200000 100000"}, 2), ("the smaller one around", xeon, "0::/a/b/c\n", {"/a": "200000 100000", "/a/b/c": "900000 100000"}, 2),
              ("a container", ryzen, "0::/\n", {"": "600000 100000"}, 6), ("a part of a cpu more", ryzen, "0::/\n", {"": "600001 100000"}, 7), ("half a cpu", ryzen, "0::/\n", {"": "50000 100000"}, 1),
              ("another period", ryzen, "0::/\n", {"": "25000 10000"}, 3), ("as many as there are", ryzen, "0::/\n", {"": "1600000 100000"}, 0), ("one less", ryzen, "0::/\n", {"": "1500000 100000"}, 15),
              ("more than there are", ryzen, "0::/\n", {"": "3200000 100000"}, 0), ("no limit", xeon, "0::/a/b\n", {"/a": "max 100000", "/a/b": "max 100000"}, 0), ("no such file", xeon, "0::/a/b\n", {}, 0),
              ("an empty file", xeon, "0::/a\n", {"/a": ""}, 0), ("a time without its period", xeon, "0::/a\n", {"/a": "400000"}, 0), ("no line feed at the end", xeon, "0::/a", {"/a": "400000 100000"}, 4), ("version 1 alone, no line feed", machine_like(xeon, allowed=[0, 1, 2, 3]), "12:cpu:/a", {"/a": "100000 100000"}, 0),   # no cpu 10: nothing behind the text looks like a line feed
              ("a hierarchy whose number ends in 0", xeon, "10::/a\n", {"/a": "100000 100000"}, 0), ("a hierarchy with a name", xeon, "0:x:/a\n", {"/a": "100000 100000"}, 0), ("a group whose name begins as this one's", xeon, "0::/a/bb\n", {"/a/b": "100000 100000"}, 0),
              ("another group's", xeon, "0::/a\n", {"/b": "100000 100000", "/a/b": "100000 100000"}, 0),
              ("behind groups of version 1", xeon, v1 + "0::/a/b\n", {"/a/b": "500000 100000"}, 5), ("version 1 alone", xeon, v1, {"/a": "100000 100000"}, 0), ("no groups", xeon, None, {"/a": "100000 100000"}, 0),
              ("a group outside of what is seen", xeon, "0::/../other\n", {"": "700000 100000"}, 7), ("a long path", xeon, f"0::{deep}\n", {deep: "400000 100000", "/" + "x" * 199: "800000 100000"}, 4),
              ("threads that are not pinned", blind, "0::/\n", {"": "300000 100000"}, 3), ("fewer cpus allowed than time", machine_like(xeon, allowed=[0, 1, 12, 13]), "0::/\n", {"": "800000 100000"}, 0),
              ("fewer cpus allowed, and less time", machine_like(xeon, allowed=[0, 1, 12, 13]), "0::/\n", {"": "300000 100000"}, 3), ("more than 48 cores", machine(grid(1, 1, 64, 2)), "0::/\n", {"": "5000000 100000"}, 0)]
    for i in range(60):
        path = "".join("/" + rng.choice("abc") * rng.randint(1, 9) for _ in range(rng.randint(0, 6)))
        files, least = {}, 0
        for end in [0] + [k for k in range(1, len(path) + 1) if path[k:k + 1] in ("", "/")]:
            if rng.random() < 0.6:
                period = rng.choice((100000, 100000, 10000, 1000000))
                time = rng.choice((None, rng.randint(1000, period * 30)))
                files[path[:end]] = f"{time or 'max'} {period}"
                least = min(least or 1 << 60, -(-time // period)) if time else least
        cases_.append((f"random groups {i}", xeon, f"0::{path or '/'}\n", files, least if least < 24 else 0))
    for i, (name, m, mine, files, least) in enumerate(cases_):
        groups(tmp, mine, {(path, "cpu.max"): line for path, line in files.items()})
        plain = 16 if m is blind else found(m)[1]
        got = run(binary, machine_like(m, pins=least or plain))
        case(f"quota, {name}", (got.status, got.error, got.threads, got.quota), (0, "", str(least or plain), f"{least} of {plain}: what the control group has time for" if least else ""))
        if m is not blind:
            _, _, a, b = found(m)
            case(f"quota, {name}: the cpus stay those of the machine", (got.cpus.strip(), got.bound.split()), (text(a, b), [str(n + 1) for n in binding(a, b, least or plain)]))
        got = run(binary, machine_like(m, args=("x",)))
        case(f"quota, {name}: -t", got.arguments.split()[2:], ["-t", str(least or plain), "x"])
        got = run(binary, machine_like(m, args=("-t", "5", "x")))
        case(f"quota, {name}: -t given", got.arguments.split()[2:], ["-t", "5", "x"])
    groups(tmp, None, {})


def groups(tmp, mine, files):
    """the control groups of the machine: what the program's own are, and their files (a group and a name: a line)"""
    if (tmp / "groups").exists():
        shutil.rmtree(tmp / "groups")
    for (path, name), line in files.items():
        (tmp / "groups" / path.lstrip("/")).mkdir(parents=True, exist_ok=True)
        (tmp / "groups" / path.lstrip("/") / name).write_text(line + "\n" if line else "")
    (tmp / "group").unlink(missing_ok=True)
    if mine is not None:
        (tmp / "group").write_text(mine)


def limits(binary, tmp):
    """the memory a control group may have: the least of both limits of the group of the program and of those around it"""
    rng = random.Random(SEED)
    top, high, swap, now = "memory.max", "memory.high", "memory.swap.max", "memory.current"
    ram = 64 * GIB
    xeon = machine(XEON, level="avx", ram=ram)
    blind, units = machine(XEON, level="avx", ram=ram, sysinfo=-38), machine(XEON, level="avx", ram=ram, unit=4096)
    cases_ = [("a service", xeon, "0::/a/b\n", {("/a/b", top): 16 * GIB}, 16 * GIB), ("a container", xeon, "0::/\n", {("", top): 16 * GIB}, 16 * GIB), ("memory.high alone", xeon, "0::/a\n", {("/a", top): "max", ("/a", high): 9 * GIB}, 9 * GIB),
              ("memory.high below the other", xeon, "0::/a\n", {("/a", top): 12 * GIB, ("/a", high): 9 * GIB}, 9 * GIB), ("memory.high above the other", xeon, "0::/a\n", {("/a", top): 7 * GIB, ("/a", high): 9 * GIB}, 7 * GIB),
              ("the group around it", xeon, "0::/a/b\n", {("/a", top): 5 * GIB, ("/a/b", top): "max"}, 5 * GIB), ("the smaller one around", xeon, "0::/a/b/c\n", {("/a", high): 5 * GIB, ("/a/b/c", top): 6 * GIB}, 5 * GIB),
              ("the smaller one within", xeon, "0::/a/b/c\n", {("/a", high): 7 * GIB, ("/a/b/c", top): 6 * GIB}, 6 * GIB), ("no limit", xeon, "0::/a\n", {("/a", top): "max", ("/a", high): "max"}, None),
              ("no such files", xeon, "0::/a\n", {}, None), ("an empty file", xeon, "0::/a\n", {("/a", top): ""}, None), ("as much as there is", xeon, "0::/a\n", {("/a", top): ram}, None), ("one byte less", xeon, "0::/a\n", {("/a", top): ram - 1}, ram - 1),
              ("one more", xeon, "0::/a\n", {("/a", top): ram + 1}, None), ("more than there is", xeon, "0::/a\n", {("/a", top): 1 << 62}, None), ("one byte", xeon, "0::/a\n", {("/a", top): 1}, 1), ("other files of the group", xeon, "0::/a\n", {("/a", swap): GIB, ("/a", now): GIB}, None),
              ("another group's", xeon, "0::/a\n", {("/b", top): GIB, ("/a/b", top): GIB}, None), ("version 1 alone", xeon, "9:memory:/a\n", {("/a", top): GIB}, None), ("no groups", xeon, None, {("/a", top): GIB}, None),
              ("memory in units", units, "0::/a\n", {("/a", top): 8 * GIB}, 8 * GIB), ("a system that does not tell its memory", blind, "0::/a\n", {("/a", top): 8 * GIB}, None)]
    for i in range(40):
        path = "".join("/" + rng.choice("abc") * rng.randint(1, 9) for _ in range(rng.randint(0, 6)))
        ends = [path[:k] for k in [0] + [k for k in range(1, len(path) + 1) if path[k:k + 1] in ("", "/")]]
        files = {(e, name): rng.choice(("max", rng.randint(1, 2 * ram))) for e in ends for name in (top, high) if rng.random() < 0.6}
        least = min((v for v in files.values() if v != "max"), default=ram)
        cases_.append((f"random groups {i}", xeon, f"0::{path or '/'}\n", files, least if least < ram else None))
    for name, m, mine, files, least in cases_:
        groups(tmp, mine, {k: str(v) for k, v in files.items()})
        got = run(binary, m)
        case(f"limit, {name}", (got.status, got.error, got.memory, got.limit), (0, "", "not known" if m is blind else f"{(least or ram) >> 20} MiB", f"{least >> 20} of {ram >> 20} MiB: what the control group may have" if least else ""))
        case(f"limit, {name}: the threads stay", got.threads, str(found(xeon)[1]))
    groups(tmp, "0::/a/b\n", {("/a", top): str(5 * GIB), ("/a/b", "cpu.max"): "400000 100000"})
    got = run(binary, machine_like(xeon, pins=4))
    case("limit, and a quota", (got.limit, got.quota, got.threads), (f"{5 << 10} of {ram >> 20} MiB: what the control group may have", "4 of 24: what the control group has time for", "4"))
    tensors = [(8, 2048, 512, 1, 1, 0), (8, 2048, 512, 256, 1, 0)]       # the copy: the border is that of the limit, not of the machine
    whole = (512 + 512 * 256) * 2048 // 32 * 34
    for d in (-1, 0, 1):
        groups(tmp, "0::/a\n", {("/a", top): str(whole + whole // 2 + d)})
        case(f"limit, {d:+d} bytes beside 1.5 times the copy", run(binary, machine_like(xeon, tensors=tensors, pins=1)).choice.split()[2], str(int(d >= 0)))
    groups(tmp, None, {})


def weights(binary, fits):
    """the model: matrices of every kind, a stack of experts of each, two lookup tables that count for nothing"""
    size = {0: (1, 4), 1: (1, 2), 8: (32, 34), 12: (256, 144), 13: (256, 176), 14: (256, 210), 30: (1, 2)}
    single = [(t, 2048, 512 + t, 1, 1, 0) for t in size]
    stacks = [(t, 2048, 512, 256, 1, 0) for t in size] + [(8, 2048, 64, 1, 1, 0), (8, 64, 16, 8, 3, 0)]
    tables = [(8, 2048, 300000, 1, 1, 1), (12, 256, 90000000, 1, 1, 2)]
    tensors = [tables[0], *single, *stacks, tables[1]]

    def total(some):
        return sum(a * b * c * d // size[t][0] * size[t][1] for t, a, b, c, d, _ in some)
    whole, experts = total(single + stacks), total(t for t in stacks if t[3] > 1)
    one, two = grid(1, 1, 4, 2), grid(2, 1, 4, 2)
    chips = grid(1, 2, 4, 2)
    borders = [whole + whole // 2 + d for d in (-1, 0, 1)] + [whole + 4 * GIB + d for d in (-1, 0, 1)] + [1, 1 << 42]
    for shape, cpus, vendor in (("one node", one, "intel"), ("two nodes", two, "intel"), ("two chiplets", chips, "amd")):
        for lev in LEVELS:
            for asked in (None, "file", "copy"):
                for ram in borders:
                    r = run(binary, machine(cpus, vendor, lev, ram=ram, tensors=tensors, pins=1, env={} if asked is None else {"INFERASM_MEM": asked}))
                    copied = asked == "copy" if asked else ram >= whole + whole // 2 and (lev == "avx" or shape == "two nodes")
                    ahead = 0 if copied else 1 if ram < whole + 4 * GIB else 0 if shape == "two nodes" else fits
                    table = ("none" if copied else "avx") if lev == "avx" else lev
                    case(f"weights, {shape}, {lev}, INFERASM_MEM {asked}, {ram - whole:+d} bytes beside the copy", (r.choice.split(), r.table),
                         ([str(int(x)) for x in (whole, experts, copied, copied and lev == "avx", lev != "avx", ahead)], table))


if __name__ == "__main__":
    main()
