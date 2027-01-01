#!/usr/bin/env python3
"""Starts an inferasm server of its own, runs T-SRV (serve_check.py --hostile) against it, then
kills it once it has been idle long enough to have written its conversations (-K), starts it
again and checks that a conversation came back from the file of kept conversations (-k);
then the same with SIGTERM, which makes the server write the file itself.  The server
saves every chat request (-L): the last one saved before the first restart must be the
document that was sent and the token ids of its prompt.

    serve_run.py <port> <inferasm> <split 1> <split 2>
    serve_run.py --other <port> <inferasm> <model.gguf>

--other: a model of another architecture (docs/usage.md, With another model).  Its server writes no
conversations to a file, so nothing is asked of one across a restart; SIGTERM must end it all the same.
SERVE_OPTIONS in the environment: more options for the server (-c 1 where memory is short).
"""
import json
import os
import subprocess
import sys
import time
import urllib.request

other = [a for a in sys.argv if a == "--other"]
sys.argv = [a for a in sys.argv if a != "--other"]
port, exe, files = sys.argv[1], sys.argv[2], sys.argv[3:5]
here = os.path.dirname(os.path.abspath(__file__))
build = os.path.join(here, "..", "build")
SLOW = float(os.environ.get("CHECK_SLOW", 1))     # limits of time, times this: a slow machine or an emulator
log = open(os.path.join(build, "check-srv.log"), "wb")
kept = os.path.join(build, "check-kept.bin")
note = os.path.join(build, "check-kept.json")
reqs = os.path.join(build, "check-requests")
check = [sys.executable, os.path.join(here, "serve_check.py"), port] + other
options = ([] if other else ["-k", kept, "-K", "5"]) + ["-L", reqs] + os.environ.get("SERVE_OPTIONS", "").split()


def start(more=()):
    server = subprocess.Popen([exe] + options + list(more) + ["serve", port] + files,
                              stdout=log, stderr=log)
    for _ in range(int(600 * SLOW)):    # one that ended is seen at once; the disk may be busy
        if server.poll() is not None:
            raise SystemExit("the server did not start, see build/check-srv.log")
        try:
            urllib.request.urlopen("http://127.0.0.1:%s/health" % port, timeout=2).read()
            return server
        except OSError:
            time.sleep(1)
    server.kill()
    raise SystemExit("the server did not answer /health within ten minutes")


smp = os.path.join(build, "check-sampler.json")
for f in (kept, kept + ".tmp", note, smp):
    if os.path.exists(f):
        os.remove(f)
os.makedirs(reqs, exist_ok=True)
for f in os.listdir(reqs):
    os.remove(os.path.join(reqs, f))
server = start()
try:
    status = subprocess.call(check + ["--hostile"])
    if server.poll() is not None:
        print("FAIL the server ended during the test (status %s)" % server.returncode)
        status = 1
    else:
        status |= subprocess.call(check + ["--sampler", smp])
        status |= subprocess.call(check + ["--keep-before", note])
        names = sorted(int(f[:-5]) for f in os.listdir(reqs) if f.endswith(".json"))
        ok = False
        if names and os.path.exists(note):
            last = os.path.join(reqs, str(names[-1]))
            was = json.load(open(note))
            ids = os.path.getsize(last + ".ids") if os.path.exists(last + ".ids") else -1
            ok = (json.load(open(last + ".json")) == was["k2"] and ids == 4 * was["p2"]
                  and len([f for f in os.listdir(reqs) if f.endswith(".ids")]) == len(names)
                  and oct(os.stat(last + ".json").st_mode & 0o777) == "0o600")
        print(("PASS " if ok else "FAIL ") + "-L saves each request and its token ids : %d requests" % len(names),
              flush=True)
        if not ok:
            status = 1
        t0 = time.time()                    # idle for five seconds: the file is written
        ok = False
        if other:
            server.terminate()              # no file there: the server ends, and that is all
            try:
                code = server.wait(timeout=120 * SLOW)
            except subprocess.TimeoutExpired:
                code = None
            print(("PASS " if code == 0 else "FAIL ") + "SIGTERM ends the server : status %s" % code, flush=True)
            status |= code != 0
            print("NOT HERE the conversations in a file, across a restart", flush=True)
            if code is None:
                raise SystemExit(1)
            server = start(["-G"])          # the sampler without its short cuts: the same answers
            sys.exit(status | subprocess.call(check + ["--sampler", smp]))
        for _ in range(int(120 * SLOW)):
            if os.path.exists(kept) and os.path.getmtime(kept) > t0 and not os.path.exists(kept + ".tmp"):
                ok = True
                break
            time.sleep(1)
        print(("PASS " if ok else "FAIL ") + "an idle server writes the file : %s bytes"
              % (os.path.getsize(kept) if ok else "no"), flush=True)
        server.kill()                       # SIGKILL: nothing is written now
        server.wait()
        if not ok:
            status = 1
        else:
            server = start()
            status |= subprocess.call(check + ["--keep-after", note])
        server.terminate()                  # SIGTERM: the server writes its conversations and ends
        try:
            code = server.wait(timeout=120 * SLOW)
        except subprocess.TimeoutExpired:
            code = None
        ok = code == 0 and os.path.exists(kept)
        print(("PASS " if ok else "FAIL ") + "SIGTERM ends the server and leaves the file : status %s, %s bytes"
              % (code, os.path.getsize(kept) if os.path.exists(kept) else "no"), flush=True)
        if not ok:
            status = 1
        else:
            server = start()
            status |= subprocess.call(check + ["--keep-after", note])
            server.terminate()
            server.wait(timeout=120 * SLOW)
            server = start(["-G"])              # the sampler without its short cuts: the same answers
            status |= subprocess.call(check + ["--sampler", smp])
finally:
    if server.poll() is None:
        server.terminate()
        try:
            server.wait(timeout=120 * SLOW)
        except subprocess.TimeoutExpired:
            server.kill()
    for f in (kept, kept + ".tmp"):
        if os.path.exists(f):
            os.remove(f)
sys.exit(status)
