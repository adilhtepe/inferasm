#!/usr/bin/env python3
"""T-THREAD: the thread pool (src/thread.s) by itself, without a model.

Links build/thread.o with tests/thread_driver.s, which gives it jobs of every kind in an order made at random: rows
in chunks of a fixed size, of a falling one and in fixed shares, jobs that every thread runs once, a handful of calls
for the first helpers, targets for the threads without work, and pauses in which the workers fall asleep.  Every row, index
and call has to be done exactly once, on the right node, nothing behind the end, and the registers that a call keeps are
looked at.  With 1, 2, 3, 5, 8 and 48 threads, with workers that sleep at once and ones that look for long.

That the workers take part is asked too: a pool in which the main thread does everything alone does every row once
as well, and would pass without that (T-LINEAR does).  Each thread has to have made calls of row jobs, in one of three
runs at least, or of ten where there are more threads than processors.  pool_pair is for the first two workers: where they look for long before they sleep, and have a processor
each, both have to have taken calls of it in one of three runs, and never may another worker.

What it cannot see: an order of memory accesses that this processor never shows.  The port has T-POOL for its own pool.

No model needed.  Usage: thread_check.py <directory with the objects> [<jobs> [<seed>]]
"""
import os
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

import objtools

HELPERS = 2             # AUX_HELPERS of src/thread.s
SLOW = float(os.environ.get("CHECK_SLOW", 1))
CPUS = len(os.sched_getaffinity(0))     # those this program may use, not all there are


def main():
    objects = Path(sys.argv[1])
    jobs = int(sys.argv[2]) if sys.argv[2:] else 3000
    seed = int(sys.argv[3]) if sys.argv[3:] else 1
    failed = runs = done = 0
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        sh = objtools.tools(objects)
        sh("as", "--64", "-I", "src", "-o", tmp / "driver.o", "tests/thread_driver.s")
        sh("ld", "-static", "-e", "_start", "-o", tmp / "thread", tmp / "driver.o", objects / "thread.o")
        for threads in (1, 2, 3, 5, 8, 48):
            for looks in (1, 20000):
                idle = set(range(threads))
                away = set(range(1, min(threads, HELPERS + 1))) if looks > 1 and threads <= CPUS else set()
                for again in range(3 if threads <= CPUS else 10):
                    # (more threads than processors: a job waits for the system to run each of them)
                    n = jobs if threads <= CPUS else max(jobs // 10, 50)
                    order = struct.pack("<4Q", threads, seed * 1000003 + threads * 101 + looks + again, n, looks)
                    runs += 1
                    what = f"{threads} threads, {looks} looks, run {again}"
                    try:
                        p = subprocess.run([tmp / "thread"], input=order, capture_output=True, timeout=30 * SLOW)
                    except subprocess.TimeoutExpired:
                        failed += 1
                        print(f"FAIL {what}: no end after {30 * SLOW:.0f} s", flush=True)
                        break
                    if p.returncode or len(p.stdout) != 2 * 64 * 8:
                        failed += 1
                        print(f"FAIL {what}: status {p.returncode}: {p.stdout[:100]!r}", flush=True)
                        break
                    done += n
                    counts = struct.unpack("<128Q", p.stdout)
                    pairs = {i for i, calls in enumerate(counts[64:]) if calls}
                    if others := {i for i in pairs if i > HELPERS} | {i for i, calls in enumerate(counts[:64]) if calls and i >= threads}:
                        failed += 1
                        print(f"FAIL {what}: calls by threads they are not for: {sorted(others)}", flush=True)
                        break
                    idle -= {i for i, calls in enumerate(counts[:64]) if calls}
                    away -= pairs
                    if not idle and not away:
                        break
                else:
                    failed += 1
                    print(f"FAIL {threads} threads, {looks} looks: these never took part in a row job: {sorted(idle)}, "
                          f"these never in pool_pair: {sorted(away)}", flush=True)
    if failed:
        sys.exit(f"T-THREAD: {failed} of {runs} runs failed")
    print(f"T-THREAD: {done:,} jobs in {runs} runs with 1 to 48 threads: every row, index and call exactly once, every thread took part, and the helpers in pool_pair")


if __name__ == "__main__":
    main()
