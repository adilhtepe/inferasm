#!/usr/bin/env python3
"""T-ROWS: how the rows of a product are handed out by machine (src/zzrows.s, D148).

usage: rows_check.py <directory of the engine's objects>

tests/rows_driver.s calls rows_out in a program of its own and says what reached pool_rows.  With
the AVX-512 kernels (env_isa 3) and one memory node that is known to be the only one, chunks are guided (bit 32 of the
chunk) and fixed shares begin below 1 MB (mv_static); a fixed share (chunk 0) stays one.  On every other
machine nothing changes, nor where the cpus are not known (env_na 0, as in the macOS builds): env_nnode is 1 there too.  The function and the rows arrive as they were everywhere, in one call.  The call
in src/blas.s is looked for too: without it the rule would be there and never used.  That the rule is worth it is a
measurement (docs/decisions.md, D148).  No model needed.
"""
import itertools
import os
import re
import struct
import subprocess
import sys
import tempfile

GUIDED = 1 << 32


def main():
    objects = sys.argv[1]
    here = os.path.dirname(os.path.abspath(__file__))
    fails = 0
    calls = []
    for isa, cpus, nodes, static, chunk in itertools.product(
            range(4), (0, 1, 32), (1, 2), (4 << 20, 1 << 20), (0, 1, 7, 4096, 0xffffffff, 5 | GUIDED)):
        calls.append((isa, cpus, nodes, static, 0x401000, 1000 + chunk % 97, 900, chunk))
    with tempfile.TemporaryDirectory() as folder:
        driver = folder + "/rows_driver"
        subprocess.run(["as", "--64", "-I", here + "/../src", "-o", driver + ".o", here + "/rows_driver.s"], check=True)
        subprocess.run(["ld", "-static", "-o", driver, driver + ".o", objects + "/zzrows.o"], check=True)
        done = subprocess.run([driver], input=b"".join(struct.pack("<8Q", *c) for c in calls), capture_output=True)
    if done.returncode or len(done.stdout) != 56 * len(calls):
        print(f"T-ROWS: the driver ended with {done.returncode} after {len(done.stdout) // 56} of {len(calls)} cases")
        return 1
    for call, got in zip(calls, struct.iter_unpack("<7Q", done.stdout)):
        isa, cpus, nodes, static, fn, rows0, rows1, chunk = call
        here_it_runs = isa == 3 and cpus > 0 and nodes == 1
        want = (fn, rows0, rows1, chunk | GUIDED if here_it_runs and chunk else chunk,
                1 << 20 if here_it_runs else static, 1, 0)
        if got != want:
            fails += 1
            print(f"T-ROWS: kernels {isa}, {cpus} cpus known, {nodes} memory nodes, mv_static {static}, chunk {chunk:#x}: {got}, not {want}")
    blas = re.sub(r"#.*", "", open(here + "/../src/blas.s").read())
    if len(re.findall(r"\bcall rows_out\b", blas)) != 1 or re.search(r"\bcall pool_rows\b", blas):
        fails += 1
        print("T-ROWS: src/blas.s does not hand its rows out through rows_out")
    print(f"T-ROWS: {len(calls) + 1} cases, {fails} failed")
    return 1 if fails else 0


sys.exit(main())
