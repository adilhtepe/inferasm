#!/usr/bin/env python3
"""T-ROAM: when the threads leave their cpus and when they come back (src/zzroam.s, D144).

usage: roam_check.py <directory of the engine's objects>

tests/roam_driver.s calls the routines with five idle threads, three of the first memory node and two of
the second.  How long the threads ran and waited for a cpu comes from files this check writes, and
every time of the rule is taken from there, so nothing here depends on how busy the machine is.
After every look the cpus each thread may run on are asked of the system and compared with the
rule, which is written here a second time from its description at the head of the source: free when
one thread, the same one, waited more than 1/4 of the time in two looks that count, one behind the other, since
they were bound; bound again when the main thread was not seen waiting like that in any look for the time to hold; that time doubled (2 to 64 s) when it went
wrong within twice the time.  The time is what the main thread ran and waited: a pause in which it sleeps changes
nothing, however long, and a look at less than 50 ms of it is put off.  A file that cannot be read
changes nothing either, and nor does a look less than 100 ms after the last one.

tests/roam_pool.s runs the pool itself (src/thread.s) with threads that are free and so sleep between two
jobs: 6,000 jobs of the five kinds with pauses of all lengths between them.  Every call has to be made
once, none may be lost and the pool may not stop.

The two groups are made of cpus this process may use, four each, which may overlap: the system takes any
of them.  With fewer than four cpus the check says so and passes.  That the placement is worth it is
a measurement on a busy machine, not part of this (docs/decisions.md, D144).
"""
import os
import random
import select
import struct
import subprocess
import sys
import tempfile

S = 10**9
N, HALF = 5, 3
SPIN = 200000, 2000                # how often a worker looks before it sleeps: bound, free


def main():
    objects = sys.argv[1]
    cpus = sorted(os.sched_getaffinity(0))
    if len(cpus) < 4:
        print("T-ROAM: not run: fewer than four cpus")
        return 0
    a, b = cpus[:4], cpus[-4:]
    fails = cases = 0

    def expect(what, holds, more=""):
        nonlocal fails, cases
        cases += 1
        if not holds:
            fails += 1
            print(f"T-ROAM: {what}: {more}")

    with tempfile.TemporaryDirectory() as folder:
        driver = folder + "/roam_driver"
        here = os.path.dirname(os.path.abspath(__file__))
        subprocess.run(["as", "--64", "-I", here + "/../src", "-o", driver + ".o", here + "/roam_driver.s"], check=True)
        subprocess.run(["ld", "-static", "-o", driver, driver + ".o", objects + "/zzroam.o"], check=True)
        files = [f"{folder}/{i}" for i in range(N)]

        def start(nodes="2", threads="0", entry="X=1", known=True):
            for f in files:
                open(f, "w").write("0 0 0\n")
            groups = [str(c) for c in a + b] if known else ["-"] * 8
            return subprocess.Popen([driver, nodes, threads, entry, *groups, *files], stdin=subprocess.PIPE,
                                    stdout=subprocess.PIPE, bufsize=0)

        def read(p, n):
            data = b""
            while len(data) < n:
                more = p.stdout.read(n - len(data))
                if not more:
                    return None
                data += more
            return data

        def look(p, dt):
            p.stdin.write(struct.pack("<q", dt))
            got = read(p, 56)
            return struct.unpack("<7Q", got) if got else None

        # the pool with threads that sleep between the jobs
        pool = folder + "/roam_pool"
        subprocess.run(["as", "--64", "-I", here + "/../src", "-o", pool + ".o", here + "/roam_pool.s"], check=True)
        subprocess.run(["ld", "-static", "-o", pool, pool + ".o", objects + "/thread.o", objects + "/zzroam.o"], check=True)
        for threads in (1, 2, 5, 8):
            p = subprocess.Popen([pool, str(threads)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0)
            stuck = not select.select([p.stdout], [], [], 300)[0]
            got = None if stuck else read(p, 16)
            slept = 0
            if got:
                for t in os.listdir(f"/proc/{p.pid}/task"):
                    if int(t) != p.pid:
                        slept += int(open(f"/proc/{p.pid}/task/{t}/status").read().split("\nvoluntary_ctxt_switches:")[1].split()[0])
            p.kill()
            p.wait()
            expect(f"the pool with {threads} threads", got and struct.unpack("<2Q", got) == (6000, 0) and slept >= 100 * (threads - 1),
                   "it stopped" if stuck else (got, slept))

        # who runs it at all
        for name, args, want, ready in (
                ("two nodes", {}, 0, 1), ("one node", {"nodes": "1"}, 0, 2),
                ("one node and a quota", {"nodes": "11"}, 0, 1), ("one node, a quota, fixed", {"nodes": "11", "entry": "INFERASM_CPUS=fixed"}, 2, 2),
                ("one node, follow", {"nodes": "1", "entry": "INFERASM_CPUS=follow"}, 1, 1),
                ("two nodes, fixed", {"entry": "INFERASM_CPUS=fixed"}, 2, 2),
                ("no cpus known", {"known": False, "entry": "INFERASM_CPUS=follow"}, 1, 2),
                ("a thread has not begun", {"threads": "1"}, 0, 0), ("a thread without its file", {"threads": "2"}, 0, 2)):
            p = start(**args)
            head = read(p, 4 * N + 8)
            got = look(p, 0)
            expect(name, head and struct.unpack_from("<Q", head, 4 * N)[0] == want and got and got[0] == ready
                   and got[1:3] == (0, 0) and got[5:] == (1, SPIN[0]), (head, got))
            p.stdin.close()
            p.wait()
        for entry in ("INFERASM_CPUS=", "INFERASM_CPUS=1", "INFERASM_CPUS=fixedly"):
            p = start(entry=entry)
            p.stdin.close()
            expect(entry, p.wait() == 7)

        # the rule, in the order of a run
        rng = random.Random(124)
        frees = binds = longest = short = bad = early = single = 0
        for run in range(6):
            p = start()
            tids = struct.unpack_from(f"<{N}I", read(p, 4 * N + 8))
            before = [os.sched_getaffinity(t) for t in tids]
            first = look(p, 0)
            expect("the first look changes nothing", first and first[0] == 1 and first[5] == 1 and [os.sched_getaffinity(t) for t in tids] == before)
            waited, ran, now, since, hold, free, moves, calls = [0] * N, 0, 0, 0, S, 0, 0, first[4]
            back = 0                        # what the clock was set back by
            left = [0] * N                  # waited since the last look that counted
            over = [False] * N              # more than 1/4 in that look
            kind = "quiet"
            masks = before
            for step in range(120):
                dt = rng.choice((S, S, S, 3 * S, 9 * S, 40 * S, 300 * S))
                if rng.random() < 0.5:      # as often the same as in the step before
                    kind = rng.choice(("quiet", "quiet", "main", "all", "one", "other", "turns", "less"))
                if run % 2:                 # a machine that stays crowded: held back as soon as bound
                    dt, kind = (40 * S, kind) if free else (S, rng.choice(("all", "one")))
                add = {"quiet": [0] * N, "main": [dt // 3] + [0] * (N - 1), "all": [0] + [dt // 3] * (N - 1),
                       "one": [0, 0, 0, dt * 2 // 7, 0], "other": [0, 0, 0, 0, dt * 9], "less": [dt * 2 // 9] * N,
                       "turns": [dt // 2 if i == step % N else 0 for i in range(N)]}[kind]
                wall = dt
                if rng.random() < 0.2:      # a short request behind a long pause
                    dt //= 1000
                    add = [x // 1000 for x in add]
                    short += 1
                broken = rng.random() < 0.05
                soon = rng.random() < 0.05  # less than 100 ms after the last look: the clock is set back
                bad += broken
                early += soon
                waited = [w + x for w, x in zip(waited, add)]
                left = [w + x for w, x in zip(left, add)]
                ran += dt - add[0]
                for i, (f, w) in enumerate(zip(files, waited)):
                    with open(f, "w") as out:
                        if not (broken and i == step % N):
                            out.write(f"{rng.randrange(10**12) if i else ran} {w} {rng.randrange(10**6)}\n")
                took = ran + waited[0] - now
                counts = took >= S // 20 and not broken and not soon
                if counts:
                    now += took
                    now_over = [4 * w > took for w in left]
                    held = now_over[0] if free else any(x and y for x, y in zip(over, now_over))
                    over = now_over
                    single += not free and any(now_over) and not held
                    left = [0] * N
                if not counts:
                    pass
                elif not free and held:
                    hold = min(2 * hold, 64 * S) if now - since < 2 * hold else 2 * S
                    free, moves, since, over = 1, moves + 1, now, [False] * N
                    masks = [set(a)] * HALF + [set(b)] * (N - HALF)
                    frees += 1
                elif free and held:
                    since = now
                elif free and now - since >= hold:
                    free, since, over = 0, now, [False] * N
                    masks = [{a[i]} for i in range(HALF)] + [{b[i]} for i in range(N - HALF)]
                    binds += 1
                longest = max(longest, hold)
                got = look(p, -1000 * S if soon else max(wall, S // 5) + back)
                back = 1000 * S + back if soon else 0
                seen = [os.sched_getaffinity(t) for t in tids]
                ok = got and got[0] == 1 and got[1:4] == (free, moves, hold) and got[5:] == (1, SPIN[free]) and got[4] > calls and seen == masks
                expect(f"run {run}, step {step} ({kind}, {dt / S} of {wall / S} s, {broken}, {soon})", ok, f"{got} {seen}, asked: {(free, moves, hold)} {masks}")
                if not ok:
                    break
                calls = got[4]
            p.stdin.close()
            p.wait()
        expect("the runs reach every part of the rule", frees > 20 and binds > 20 and longest == 64 * S
               and min(short, bad, early, single) > 10, (frees, binds, longest, short, bad, early, single))
    print(f"T-ROAM: {cases} cases, {fails} failures; set free {frees} times, bound again {binds} times")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
