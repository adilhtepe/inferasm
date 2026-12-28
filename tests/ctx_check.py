#!/usr/bin/env python3
"""T-CTX: a conversation of about 250,000 tokens, near the limit of the build (MAX_CTX).

    ctx_check.py <port> <inferasm> <model file> [<second split>] [server options ...]
    CTX_CHARS=<characters> ctx_check.py ...     a shorter text, to try this script

Starts a server of its own (-k build/check-ctx.bin) and sends one request: the project's
documents and then its sources, with four code words, in the first lines, behind position
98,304, behind position 131,072 (the two limits before this one) and near the end, and the
question for all four.  The answer (temperature 0) must name each.  The server is then ended
with SIGTERM, which writes the conversation to the file, and started again without drafts
(-s 0): the same request must take its prompt from the file and give the same answer, token
for token.  A prompt beyond the limit of the build must be refused with status 400 by a
server that goes on answering.  Last, a short question that shares nothing with the long
prompt, and the long one again, which must come back from the kept conversations.

How it knows that a word lies behind a position: the server tells how many tokens the whole
prompt has (usage.prompt_tokens), and this file how many of its bytes lie before the word.
The part before it has about the same share of the tokens as of the bytes; a case passes
when nine tenths of that share are still behind the position.  Counted with the model's
vocabulary, the share is off by one in a hundred at the most for the second, third and
fourth word: they lie at 114,100, 155,900 and 245,800 of 252,900 tokens (2026-12-26).

Every case prints PASS or FAIL; the exit status is 1 when a case failed.  The first prompt
takes about 50 minutes on the server the engine was written for, so `make check` does not
run this test; `make check-ctx` does.  With CTX_CHARS every position above is smaller in the
same measure as the text: 30,000 characters are some 12,600 tokens.  That tries the script
and not the limit, and the last line says so.
"""
import glob
import http.client
import json
import os
import re
import signal
import subprocess
import sys
import time
import urllib.error
import urllib.request

port, exe, rest = sys.argv[1], sys.argv[2], sys.argv[3:]
at = next((i for i, a in enumerate(rest) if a.startswith("-")), len(rest))
files, more = rest[:at], rest[at:]        # the model's files, one or several, then the server's options
here = os.path.dirname(os.path.abspath(__file__))
root = os.path.join(here, "..")
build = os.path.join(root, "build")
log = open(os.path.join(build, "check-ctx.log"), "wb")
kept = os.path.join(build, "check-ctx.bin")
with open(os.path.join(root, "src", "defs.inc")) as f:
    MAX_CTX = int(re.search(r"^\.equ MAX_CTX, (\d+)", f.read(), re.M).group(1))
FULL = int(MAX_CTX * 3.166)     # characters: 829,947, about 253,000 tokens of these texts
CHARS = int(os.environ.get("CTX_CHARS") or FULL)
SCALE = CHARS / FULL
ANSWER = 160                    # tokens an answer may have
# The code words: how much of the text lies before each, and the position it must lie behind.
WORDS = [("first", "ALBATROSS-7391", 0, 0), ("second", "HERON-2864", 0.45, 98304),
         ("third", "PELICAN-5518", 0.62, 131072), ("fourth", "CORMORANT-4077", 0.975, 200000)]
BACK = 200000                   # tokens of the long prompt that must come back at the end
failed = []


def case(name, ok, note=""):
    print(("PASS " if ok else "FAIL ") + name + (" : " + note if note else ""), flush=True)
    if not ok:
        failed.append(name)


def start(options):
    server = subprocess.Popen([exe] + list(options) + ["serve", port] + files, stdout=log, stderr=log)
    for _ in range(600):
        if server.poll() is not None:
            raise SystemExit("the server did not start, see build/check-ctx.log")
        try:
            urllib.request.urlopen("http://127.0.0.1:%s/health" % port, timeout=2).read()
            return server
        except OSError:
            time.sleep(1)
    server.kill()
    raise SystemExit("the server did not answer /health within ten minutes")


def stop(server):
    server.send_signal(signal.SIGTERM)      # it writes the conversations it keeps
    try:
        server.wait(600)
    except subprocess.TimeoutExpired:
        server.kill()
        server.wait()


def ask(content, n, timeout=6 * 3600):
    """-> status, answer, prompt tokens, cached tokens, seconds; status 0 = no answer.  (The
    reading takes about an hour on a quiet server; one that dies closes the connection.)"""
    req = {"messages": [{"role": "user", "content": content}], "temperature": 0, "max_tokens": n}
    r = urllib.request.Request("http://127.0.0.1:%s/v1/chat/completions" % port,
                               json.dumps(req).encode(), {"Content-Type": "application/json"})
    t0 = time.time()
    try:
        d = json.load(urllib.request.urlopen(r, timeout=timeout))
    except urllib.error.HTTPError as e:
        return e.code, "", 0, 0, time.time() - t0
    except (OSError, http.client.HTTPException, ValueError) as e:
        print("no answer: %r" % e)
        return 0, "", 0, 0, time.time() - t0
    usage = d["usage"]
    cached = (usage.get("prompt_tokens_details") or {}).get("cached_tokens", 0)
    return 200, d["choices"][0]["message"]["content"], usage["prompt_tokens"], cached, time.time() - t0


def document():
    """The documents, then the sources: together about twice the text that is needed."""
    names = [os.path.join(root, "SPEC.md"), os.path.join(root, "README.md")]
    for part in ("docs/*.md", "docs/machines/*.md", "docs/reviews/*.md", "src/*.s"):
        names += sorted(glob.glob(os.path.join(root, part)))
    text = ""
    for name in names:
        with open(name, encoding="utf-8") as f:
            text += f.read()
    return text


def without(options, name):
    """The options but for one that has a value."""
    at = options.index(name) if name in options else len(options)
    return options[:at] + options[at + 2:]


all_ = document()
too_long = all_[:int(MAX_CTX * 3.8)]        # 996,147 characters: 300,000 tokens or more
if len(all_) < max(CHARS, int(MAX_CTX * 3.8)):
    raise SystemExit("the documents and sources hold %d characters, too few for this test" % len(all_))
if any(word in all_ for _, word, _, _ in WORDS):
    raise SystemExit("a code word of this test stands in the documents or the sources")
text, body, last = "\n\n" + all_[:CHARS], "", 0
for i, (nth, word, share, _) in enumerate(WORDS):       # each a paragraph between two of the text
    cut = text.rfind("\n\n", 0, int(CHARS * share) + 2)
    if cut < last or cut == last and i:
        raise SystemExit("the text is too short for four places")
    body += text[last:cut] + "\n\nNote %d: the %s code word of this test is %s." % (i + 1, nth, word)
    last = cut
question = ("Here are the notes of a project:" + body + text[last:] + "\n\nFour notes in the text above each give a "
            "code word of this test. Write the four code words, then say in two sentences what the "
            "project is.")

for f in (kept, kept + ".tmp"):
    if os.path.exists(f):
        os.remove(f)
server = start(["-k", kept] + more)
try:
    status, first, n, _, took = ask(question, ANSWER)
    case("a prompt of about 250,000 tokens is answered" if SCALE == 1 else "the prompt is answered", status == 200,
         "status %d, %d prompt tokens in %.0f s" % (status, n, took))
    case("it is longer than %d tokens, and there is room for the answer" % (0.92 * MAX_CTX * SCALE),
         0.92 * MAX_CTX * SCALE < n < MAX_CTX - ANSWER)
    size = len(question.encode())
    for nth, word, _, border in WORDS:
        before = len(question[:question.index(word)].encode())
        about, border = n * before // size, int(border * SCALE)
        if border:
            case("the %s word lies behind position %d" % (nth, border), about * 0.9 > border,
                 "about %d: %d of %d bytes before it" % (about, before, size))
        case("the answer names the %s word" % nth, word in first, "" if word in first else repr(first[:200]))
    case("the server is alive", server.poll() is None)
finally:
    stop(server)
case("the conversation was written", os.path.exists(kept) and os.path.getsize(kept) > n * 20000 > 0,
     "%d bytes" % (os.path.getsize(kept) if os.path.exists(kept) else 0))

if status:                                  # without an answer the rest would read it all again
    server = start(["-s", "0", "-k", kept] + without(more, "-s"))
    try:
        status, again, n2, cached, took = ask(question, ANSWER)
        case("the prompt comes from the kept conversation", status == 200 and n2 == n and cached > BACK * SCALE,
             "%d of %d tokens cached, %.0f s" % (cached, n2, took))
        case("plain decoding gives the answer of the drafted run", again == first and len(first) > 0,
             "" if again == first else "%r against %r" % (again[:80], first[:80]))
        status, *_ = ask("Here are notes:\n\n" + too_long + "\n\nSummarize them.", 20)
        case("a prompt beyond the limit of the build is refused", status == 400, "status %d" % status)
        ok = False
        try:
            ok = b"ok" in urllib.request.urlopen("http://127.0.0.1:%s/health" % port, timeout=10).read()
        except OSError:
            pass
        case("and the server goes on answering", ok and server.poll() is None)
        status, short, n3, cached, _ = ask("What is the capital of France?", 20)
        case("a short question that shares nothing is answered", status == 200 and len(short) > 0 and cached < 100 and n3 < 200,
             "status %d, %d of %d tokens cached: %r" % (status, cached, n3, short[:60]))
        status, again, n4, cached, took = ask(question, ANSWER)
        case("then the long one comes back from the kept places", status == 200 and n4 == n and cached > BACK * SCALE,
             "%d of %d tokens cached, %.0f s" % (cached, n4, took))
        case("with the same answer", again == first and len(first) > 0,
             "" if again == first else "%r against %r" % (again[:80], first[:80]))
    finally:
        stop(server)
for f in (kept, kept + ".tmp"):
    if os.path.exists(f):
        os.remove(f)
print("T-CTX: %d failed" % len(failed) + ("" if SCALE == 1 else
      " (a text of %d characters in the place of %d: this tried the script, not the limit)" % (CHARS, FULL)))
sys.exit(1 if failed else 0)
