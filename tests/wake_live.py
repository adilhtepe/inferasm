#!/usr/bin/env python3
"""A server whose model has left the memory brings it back at once (src/zzwake.s, D111).

usage: systemd-run --user --scope -q -p Delegate=yes python3 tests/wake_live.py <inferasm> <model files...>

By hand: it needs the model, a system with cgroup v2 whose memory controller the user's scopes
have, the model files owned by the user (mincore) and room for all expert stacks.  In a scope
of its own, so that memory.reclaim takes back only what this check has brought in.

The server answers two requests; then the clean pages of the model files are taken back, and
the first of the two is asked again.  Checked: the answer is the same, the server lives, and
soon after it the expert stacks are in the page cache as a whole, which the page faults of one
request do not do (they bring in about half).  Printed: how long the requests took.  The copy in
the swap is not checked: to push it out takes a minute and the disks of the other programs.
"""
import json
import os
import subprocess
import sys
import time
import urllib.request

PORT = int(os.environ.get("PORT", "8197"))
EXE, FILES = sys.argv[1], sys.argv[2:]
GROUP = "/sys/fs/cgroup" + open("/proc/self/cgroup").read().strip().split(":", 2)[2]
WAIT = 61                               # WAKE_MS: a server that has just loaded has asked for all already


def ask(text):
    body = {"messages": [{"role": "user", "content": text}], "max_tokens": 24, "temperature": 0, "reasoning_effort": "none"}
    r = urllib.request.Request(f"http://127.0.0.1:{PORT}/v1/chat/completions", json.dumps(body).encode(), {"Content-Type": "application/json"})
    t = time.time()
    answer = json.loads(urllib.request.urlopen(r, timeout=600).read())["choices"][0]["message"]["content"]
    return answer, time.time() - t


def cached():
    out = subprocess.run(["fincore", "--bytes", "-n", "-o", "RES", *FILES], capture_output=True, text=True, check=True).stdout
    return sum(map(int, out.split()))


def stacks():
    """Bytes of the expert stacks, by `list`."""
    size = {12: 144, 13: 176, 14: 210}
    n = 0
    for line in subprocess.run([EXE, "list", *FILES], capture_output=True, text=True, check=True).stdout.splitlines():
        name, kind, dims, _ = line.split("\t")
        if name.endswith("_exps.weight") and not name.startswith("blk.40."):
            a, b, c = map(int, dims.split(","))
            n += a * b * c // 256 * size[int(kind)]
    return n


def main():
    if not GROUP.endswith(".scope") or not os.access(GROUP + "/memory.reclaim", os.W_OK):
        sys.exit("wake_live: run it in a scope of its own: systemd-run --user --scope -q -p Delegate=yes python3 tests/wake_live.py ...")
    for f in FILES:                     # pages that another program has brought in are not of this scope
        fd = os.open(f, os.O_RDONLY)
        os.posix_fadvise(fd, 0, 0, os.POSIX_FADV_DONTNEED)
        os.close(fd)
    if cached() > 1 << 30:
        sys.exit("wake_live: another program holds the model files in memory: not run")
    whole, failed = stacks(), 0
    server = subprocess.Popen([EXE, "serve", str(PORT), *FILES], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for _ in range(3000):
            try:
                urllib.request.urlopen(f"http://127.0.0.1:{PORT}/health", timeout=2).read()
                break
            except OSError:
                time.sleep(0.1)
        questions = ["Write one sentence about the sea.", "Name three rivers of Asia."]
        warm = [ask(q) for q in questions]
        time.sleep(WAIT)
        for _ in range(20):
            if cached() < whole // 50:
                break
            try:
                with open(GROUP + "/memory.reclaim", "w") as f:
                    f.write("30G swappiness=0")
            except OSError:
                pass                    # less was there than was asked for
        before = cached()
        if before > whole // 20:
            sys.exit(f"wake_live: {before / 1e9:.1f} GB of the model stayed in memory: not run")
        answer, took = ask(questions[0])
        for _ in range(100):
            if cached() > whole * 0.98:
                break
            time.sleep(0.1)
        after = cached()
        _, second = ask(questions[1])
        for ok, what in ((answer == warm[0][0], "the same answer"), (after > whole * 0.98, "all expert stacks in memory"),
                         (server.poll() is None, "the server lives")):
            failed += not ok
            print("PASS" if ok else "FAIL", what)
        print(f"wake_live: {failed} failed; {before / 1e9:.1f} GB in memory before the request, {after / 1e9:.1f} of {whole / 1e9:.1f} after it; "
              f"first request {took:.2f} s, second {second:.2f} s; in memory {warm[0][1]:.2f} and {warm[1][1]:.2f} s")
    finally:
        server.terminate()
        server.wait(120)
    sys.exit(failed > 0)


main()
