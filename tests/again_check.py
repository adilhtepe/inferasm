#!/usr/bin/env python3
"""T-AGAIN: a request asked again is answered as the first time, with every draft option.

    again_check.py <port> <inferasm> <split 1> <split 2> [-M <draft head>] [-F <draft ids>]

The second time the answer is in what the server generated before (the corpus), and the
rounds copy from there; `gen` cannot reach that, so T-SPEC does not cover it.  For each of
-s 0, -s 3, -s auto and -s gain a server of its own gets every request twice at temperature
0: the two answers must be the same, they must be those of -s 0, and with the draft options
the second time at least half of the tokens must have been accepted drafts (the copy was
used).  That part needs a draft head (-M) and is left out without one.

Short answers (src/zzwhole.s): the same servers get seven requests for a decision as a JSON
object, three texts in the order a a a b b a c.  The answers must be those of -s 0, and
with the draft options the second and the third answer to text a must have been one
round: every token but the first a draft, and every draft accepted.  About a minute a
server.
"""
import json
import os
import re
import subprocess
import sys
import time
import urllib.request

port, exe, files, head = sys.argv[1], sys.argv[2], sys.argv[3:5], sys.argv[5:]
LONG = "-M" in head
if not LONG:
    print("T-AGAIN: no draft head (make check MTP=<file>): the short answers only")
here = os.path.dirname(os.path.abspath(__file__))
logname = os.path.join(here, "..", "build", "check-again.log")
N = 120
PROMPTS = [
    "Write a Python function that returns the n-th prime number, with a short docstring.",
    "Bir limon ağacının bir yılını dört mevsime bölerek kısaca anlat.",
]


SHORT = [
    "Yarınki toplantı için sunumun son halini bana gönderir misin?",
    "Günaydın, herkese iyi haftalar dilerim.",
    "Rota servisi sabahtan beri hata veriyor, bakabilir misiniz?",
]
SHORT_ORDER = [0, 0, 0, 1, 1, 0, 2]


def post(body):
    req = urllib.request.Request("http://127.0.0.1:%s/v1/chat/completions" % port, json.dumps(body).encode(), {"Content-Type": "application/json"})
    return json.load(urllib.request.urlopen(req, timeout=600))


def ask(text):
    return post({"messages": [{"role": "user", "content": text}], "max_tokens": N, "temperature": 0})["choices"][0]["message"]["content"]


def decide(text):
    """-> the answer and the number of its tokens."""
    d = post({"messages": [
        {"role": "system", "content": "Verilen metinde alıcıdan bir iş veya yardım isteniyor mu? "
                                      'Yanıtın yalnız {"karar": "..."} biçiminde JSON; değer şunlardan biri: ["evet", "hayır"]'},
        {"role": "user", "content": json.dumps({"metin": text}, ensure_ascii=False)}],
        "temperature": 0, "max_tokens": 60, "enable_thinking": False, "response_format": {"type": "json_object"}})
    return d["choices"][0]["message"]["content"], d["usage"]["completion_tokens"]


def counts(n):
    """The drafts accepted and made after the n-th request.  The server writes that line
    when it has sent the answer, so it may not be there yet when the answer has come."""
    for _ in range(100):
        with open(logname) as f:
            lines = re.findall(r"drafts accepted so far: (\d+) of (\d+)", f.read())
        if len(lines) >= n:
            return int(lines[n - 1][0]), int(lines[n - 1][1])
        time.sleep(0.1)
    raise SystemExit("no line of request %d in build/check-again.log" % n)


def accepted(n):
    return counts(n)[0]


def run(option):
    log = open(logname, "wb")
    server = subprocess.Popen([exe, "-s", option] + head + ["serve", port] + files, stdout=log, stderr=log)
    try:
        for _ in range(120):
            if server.poll() is not None:
                raise SystemExit("the server did not start, see build/check-again.log")
            try:
                urllib.request.urlopen("http://127.0.0.1:%s/health" % port, timeout=2).read()
                break
            except OSError:
                time.sleep(1)
        else:
            raise SystemExit("the server did not answer /health within two minutes")
        out, asked = [], 0
        for k, text in enumerate(PROMPTS if LONG else []):
            first = ask(text)
            before = accepted(2 * k + 1)
            second = ask(text)
            out.append((first, second, accepted(2 * k + 2) - before))
            asked += 2
        short = []
        for i in SHORT_ORDER:
            before = counts(asked) if asked else (0, 0)
            answer, tokens = decide(SHORT[i])
            asked += 1
            after = counts(asked)
            short.append((answer, tokens, after[0] - before[0], after[1] - before[1]))
        return out, short
    finally:
        server.terminate()
        server.wait()
        log.close()


failed = 0
plain, plain_short = run("0")
for option in ("0", "3", "auto", "gain"):
    got, short = (plain, plain_short) if option == "0" else run(option)
    for text, ref, (first, second, drafts) in zip(PROMPTS, plain, got):
        ok = first == second == ref[0] and len(first) > 0 and (option == "0" or drafts >= N // 2)
        print(("PASS " if ok else "FAIL ") + "-s %s, asked again, %r: the same answer%s, %d drafts accepted the second time"
              % (option, text[:28], "" if first == second == ref[0] else " NOT", drafts), flush=True)
        failed += not ok
    same = [a[0] for a in short] == [a[0] for a in plain_short]
    objects = all(a[0].startswith("{") and a[0].endswith("}") and 2 <= a[1] <= 16 for a in short)
    whole = [(a[2], a[3]) == (a[1] - 1, a[1] - 1) for a in short]
    ok = same and objects and (option == "0" or (whole[1] and whole[2]))
    print(("PASS " if ok else "FAIL ") + "-s %s, seven short answers: the answers of -s 0%s, %s; one round each: %s"
          % (option, "" if same else " NOT", sorted({a[0] for a in short}), "".join("yn"[not w] for w in whole)), flush=True)
    failed += not ok
if len({a[0] for a in plain_short}) < 2:
    print("FAIL the short answers are all the same: the check tries no answer that differs from the one before")
    failed += 1
print("T-AGAIN: %d failed" % failed)
sys.exit(1 if failed else 0)
