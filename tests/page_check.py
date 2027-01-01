#!/usr/bin/env python3
"""T-PAGE: on which machine the copy of the weights is asked for in large pages (src/zzpage.s, D193).

usage: page_check.py <directory of the engine's objects>

tests/page_driver.s calls loc_alloc in a program of its own and then shows its own memory map.  With
the AVX-512 kernels (env_isa 3) and one memory node that is known to be the only one, an area of 4 MiB or more
has the mark of madvise(MADV_HUGEPAGE), "hg" among its VmFlags, from its start to its end; a smaller one has not, and on every other
machine none has.  The address is that of alloc everywhere.  The call in src/model.s is looked for too: without it
the rule would be there and never used.  Whether the kernel has such pages to give is not asked, nor what
they are worth (a measurement: docs/decisions.md, D193).  No model needed.
"""
import itertools
import os
import re
import struct
import subprocess
import sys
import tempfile

LEAST = 4 << 20


def main():
    objects = sys.argv[1]
    here = os.path.dirname(os.path.abspath(__file__))
    if not os.path.exists("/sys/kernel/mm/transparent_hugepage"):
        print("T-PAGE: this kernel has no large pages to ask for: not tested")
        return 0
    calls = list(itertools.product(range(4), (0, 1, 32), (1, 2), (4096, LEAST - 4096, LEAST, 3 * LEAST)))
    with tempfile.TemporaryDirectory() as folder:
        driver = folder + "/page_driver"
        subprocess.run(["as", "--64", "-I", here + "/../src", "-o", driver + ".o", here + "/page_driver.s"], check=True)
        subprocess.run(["ld", "-static", "-o", driver, driver + ".o", objects + "/zzpage.o"], check=True)
        done = subprocess.run([driver], input=b"".join(struct.pack("<4Q", *c) for c in calls), capture_output=True)
    size = 16 * len(calls)
    if done.returncode or len(done.stdout) <= size:
        print(f"T-PAGE: the driver ended with {done.returncode} after {len(done.stdout)} bytes")
        return 1
    flags, ends, start = {}, {}, None
    for line in done.stdout[size:].decode().splitlines():
        if m := re.match(r"([0-9a-f]+)-([0-9a-f]+) ", line):
            start = int(m[1], 16)
            ends[start] = int(m[2], 16)
        elif line.startswith("VmFlags:"):
            flags[start] = line.split()[1:]
    fails = 0
    for (isa, cpus, nodes, length), (address, broken) in zip(calls, struct.iter_unpack("<2Q", done.stdout[:size])):
        want = isa == 3 and cpus > 0 and nodes == 1 and length >= LEAST
        got = "hg" in flags[address] if address in flags else None
        if got != want or broken or ends.get(address) != address + length:       # (a part of it alone would be an area of its own)
            fails += 1
            print(f"T-PAGE: kernels {isa}, {cpus} cpus known, {nodes} memory nodes, {length} bytes: large pages asked {got}, not {want}; {broken} registers changed; the area ends {ends.get(address, 0) - address} bytes behind its start")
    model = re.sub(r"#.*", "", open(here + "/../src/model.s").read())
    if len(re.findall(r"\bcall loc_alloc\b", model)) != 1:
        fails += 1
        print("T-PAGE: src/model.s does not take the memory of the copy through loc_alloc")
    print(f"T-PAGE: {len(calls) + 1} cases, {fails} failed")
    return 1 if fails else 0


sys.exit(main())
