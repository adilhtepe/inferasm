#!/usr/bin/env python3
"""What only the server of Qwen4-35B-A3B has, with the shortest texts that still show it.

    serve_large_check.py <port> <inferasm> <split 1> <split 2> [--part keep|four|cache|pin]... [--out <file>]

A part of T-SRV for a machine that reads the model from its disk, where the whole of T-SRV takes days
(docs/testing.md).  serve_run.py and serve_check.py ask the same with longer texts.

keep    a conversation comes back from the file of -k after SIGKILL and after SIGTERM, with the same answer
four    four requests are written at the same time, with the texts they give alone
cache   one conversation of seven turns, longer than N_CK (16) checkpoints CK_STEP (256) tokens apart, so that
        checkpoints have to give way: a request goes back four turns; a request whose end changes twice goes
        back as far the second time
pin     two conversations share more than PIN_MIN (1024) tokens and part; the second grows until checkpoints have
        to give way; a third goes back to the place where the second parted, which is pinned

Every part starts a server of its own.  --out: the answers and the token counts as JSON, to compare two engines.
SERVE_OPTIONS in the environment: more options for the server; CHECK_SLOW: the limits of time, times this.
"""
import http.client
import json
import os
import subprocess
import sys
import threading
import time
import urllib.request

SLOW = float(os.environ.get("CHECK_SLOW", 1))
args, parts, out = sys.argv[1:], [], None
while "--part" in args:
    i = args.index("--part")
    parts.append(args[i + 1])
    del args[i:i + 2]
if "--out" in args:
    i = args.index("--out")
    out = args[i + 1]
    del args[i:i + 2]
PORT, EXE, FILES = int(args[0]), args[1], args[2:4]
parts = parts or ["keep", "four", "cache", "pin"]
assert set(parts) <= {"keep", "four", "cache", "pin"}, parts
BUILD = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "build")
os.makedirs(BUILD, exist_ok=True)
KEPT = os.environ.get("KEPT_FILE", os.path.join(BUILD, "check-large-kept.bin"))
log = open(os.path.join(BUILD, "check-large.log"), "ab")
failed, said, server = [], {}, None
N_CK, CK_STEP = 16, 256             # src/gen.s
PIN_MIN = 1024                      # src/chat.s: a shorter shared beginning gets no pin where two conversations part


def case(name, ok, note=""):
    print("%s %s%s" % ("PASS" if ok else "FAIL", name, " : " + note if note else ""), flush=True)
    if not ok:
        failed.append(name)


def start(more=()):
    global server
    t0 = time.time()
    server = subprocess.Popen([EXE] + list(more) + os.environ.get("SERVE_OPTIONS", "").split()
                              + ["serve", str(PORT)] + FILES, stdout=log, stderr=log)
    while time.time() - t0 < 600 * SLOW:
        if server.poll() is not None:
            sys.exit("the server ended at its start (status %s): build/check-large.log" % server.returncode)
        try:
            urllib.request.urlopen("http://127.0.0.1:%d/health" % PORT, timeout=2).read()
            return
        except OSError:
            time.sleep(0.5)
    sys.exit("the server does not answer")


def end():
    """SIGTERM -> the exit status, None when it does not end."""
    server.terminate()
    try:
        return server.wait(timeout=300 * SLOW)
    except subprocess.TimeoutExpired:
        server.kill()
        server.wait()
        return None


def chat(name, messages, max_tokens):
    """-> the text, the tokens of the prompt, how many came from the cache."""
    c = http.client.HTTPConnection("127.0.0.1", PORT, timeout=max(7200, 1200 * SLOW))
    t0 = time.time()
    c.request("POST", "/v1/chat/completions", json.dumps({"messages": messages, "temperature": 0, "max_tokens": max_tokens}),
              {"Content-Type": "application/json"})
    r = c.getresponse()
    body = r.read()
    c.close()
    assert r.status == 200, (name, r.status, body[:200])
    j = json.loads(body)
    text, u = j["choices"][0]["message"]["content"], j["usage"]
    got = (text, u["prompt_tokens"], u["prompt_tokens_details"]["cached_tokens"])
    said[name] = got
    print("  %-10s %5d tokens, %5d cached, %6.0f s, %r" % (name, got[1], got[2], time.time() - t0, text[:60]), flush=True)
    return got


def user(text):
    return {"role": "user", "content": text}


def system(text):
    return {"role": "system", "content": text}


def answer(text):
    return {"role": "assistant", "content": text}


def part_keep():
    for f in (KEPT, KEPT + ".tmp"):
        if os.path.exists(f):
            os.remove(f)
    start(["-k", KEPT, "-K", "5"])
    # (a conversation under PARK_MIN = 256 tokens is not worth keeping)
    doc = " ".join("Record %d: the depot at mile %d holds %d crates." % (i, 3 * i + 1, 7 * i % 23) for i in range(20))
    m = [system(doc), user("How many crates does the depot of record 4 hold? Answer with the number.")]
    a, p, _ = chat("first", m, 8)
    m += [answer(a), user("And record 10?")]
    want, p2, was = chat("second", m, 8)
    case("a conversation before the restart", p > 256 and was >= p - 8, "%d cached of %d" % (was, p2))
    t0, ok = time.time(), False
    while time.time() - t0 < 300 * SLOW and not ok:     # idle for five seconds: the file is written
        ok = os.path.exists(KEPT) and not os.path.exists(KEPT + ".tmp") and os.path.getsize(KEPT) > 0
        time.sleep(1)
    case("an idle server writes the file", ok, "%d bytes" % (os.path.getsize(KEPT) if ok else 0))
    server.kill()                                       # SIGKILL: nothing is written now
    server.wait()
    for how in ("SIGKILL", "SIGTERM"):
        start(["-k", KEPT, "-K", "5"])
        text, _, cached = chat(how, m, 8)
        case("after %s the conversation comes back from the file" % how, cached >= p, "%d cached of %d" % (cached, p2))
        case("and answers as before", text == want, "%r, %r" % (text, want))
        code = end()
        case("SIGTERM ends the server and leaves the file", code == 0 and os.path.exists(KEPT), "status %s" % code)
    os.remove(KEPT)


def part_four():
    start()
    ask = ("Explain how a refrigerator works, step by step.", "Bir balikci ile oglunun hikayesini yaz.",
           "Describe a walk through an old harbour town.", "Deprem oncesinde evde alinacak onlemleri anlat.")
    got, span = {}, {}

    def timed(k):
        text, when = "", []
        try:
            c = http.client.HTTPConnection("127.0.0.1", PORT, timeout=max(7200, 1200 * SLOW))
            c.request("POST", "/v1/chat/completions", json.dumps({"messages": [user(ask[k])], "temperature": 0,
                      "max_tokens": 96, "stream": True}), {"Content-Type": "application/json"})
            for line in c.getresponse():
                if line.startswith(b"data: {"):
                    for ch in json.loads(line[6:]).get("choices", []):
                        if ch.get("delta", {}).get("content"):
                            text += ch["delta"]["content"]
                            when.append(time.monotonic())
            got[k], span[k] = text, (when[0], when[-1])
        except Exception as e:                          # the case below reports it
            got[k] = "error: %r" % e

    th = [threading.Thread(target=timed, args=(k,)) for k in range(4)]
    t0 = time.monotonic()
    for t in th:
        t.start()
    for t in th:
        t.join()
    case("four requests are written at the same time",
         len(span) == 4 and max(a for a, b in span.values()) < min(b for a, b in span.values()),
         " ".join("%.0f-%.0f s" % (a - t0, b - t0) for a, b in (span[k] for k in sorted(span))))
    together = dict(got)
    for k in range(4):
        timed(k)
    case("with the texts they give alone", got == together and len(span) == 4,
         " | ".join("%d %s" % (k, got[k] == together[k]) for k in range(4)))
    said["four"] = [together[k] for k in range(4)]
    case("SIGTERM ends the server", end() == 0)


def rows(t):
    return " ".join("Turn %d row %d: the meter on line %d shows %d units." % (t, i, 4 * i + t, (17 * i + t) % 53)
                    for i in range(30))


def opened(k, clauses):
    return system(" ".join("Clause %d: a parcel of zone %d pays %d lira." % (i, 3 * i + 1, 7 * i % 41) for i in range(clauses))
                  + "\nSession %d, opened at 09:%02d." % (k, 10 + 7 * k))


def grow(m, turns):
    """The conversation m grows by so many turns -> the tokens of every prompt, how many of each came from the cache."""
    ends, hits = [], []
    for t in range(turns):
        m.append(user(rows(t) + "\n\nWhat does the meter of row %d show? Answer with the number." % t))
        a, p, cached = chat("turn %d" % t, m, 6)
        ends.append(p)
        hits.append(cached)
        m.append(answer(a))
    full = ends[-1] // CK_STEP + len(ends)
    case("the conversation has more checkpoints than are kept", full > N_CK, "%d for %d places" % (full, N_CK))
    return ends, hits


def part_pin():
    start()
    chat("first", [opened(1, 66), user("Which zone has clause 3? Answer with the number.")], 6)
    m = [opened(2, 66)]
    ends, hits = grow(m, 4)
    case("the two share enough for a pin", hits[0] >= PIN_MIN, "%d cached of %d" % (hits[0], ends[0]))
    _, p, cached = chat("third", [opened(3, 66), user("Which zone has clause 4? Answer with the number.")], 6)
    case("a third conversation goes back to where the second parted", hits[0] < cached < p,
         "%d cached of %d, the second %d" % (cached, p, hits[0]))
    case("SIGTERM ends the server", end() == 0)


def part_cache():
    start()
    m = [opened(2, 40)]
    ends, _ = grow(m, 7)
    # the first three turns again, then another question
    _, p, cached = chat("back", m[:1 + 2 * 3] + [user("And the meter of row 9 of turn 2?")], 6)
    case("a request that goes back four turns takes the prompt up to there from the cache", cached >= ends[2],
         "%d cached of %d; the prompts were %s tokens" % (cached, p, ends))
    # the last message of the long conversation with another end, twice
    def changed(k):
        more = " ".join("Appendix %d, row %d: the valve on pipe %d is set to %d turns." % (k, i, 7 * i + k, (13 * i + k) % 29)
                        for i in range(30))
        return m[:-2] + [user(m[-2]["content"] + "\n\n" + more + "\n\nSummarize.")]
    _, p1, c1 = chat("changed 1", changed(1), 1)
    _, p2, c2 = chat("changed 2", changed(2), 1)
    case("a request whose end changed twice goes back as far the second time", ends[-2] <= c1 <= c2 < p2,
         "%d and %d cached of %d; the prompt before %d tokens" % (c1, c2, p2, ends[-1]))
    case("SIGTERM ends the server", end() == 0)


try:
    for part in parts:
        t0 = time.time()
        print("%s begins" % part, flush=True)
        globals()["part_" + part]()
        print("%s: %.0f s" % (part, time.time() - t0), flush=True)
        if out:
            with open(out, "w") as f:
                json.dump(said, f, ensure_ascii=False, indent=1)
finally:
    if server and server.poll() is None:
        end()
print("T-SRV (large, short texts): %d failed" % len(failed))
sys.exit(1 if failed else 0)
