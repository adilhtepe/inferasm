#!/usr/bin/env python3
"""T-STUB: the server's requests that wait, over HTTP, with a model that is none.

What the server does with several requests at a time needs minutes of reading before it
shows with the model. This check links the real chat.o, http.o, gen.o, fiber.o, zserve.o
and the small files they need with tests/serve_stub.s, a tokenizer of one token per byte
and a model whose answer is a hash of every id of its sequence and of its whole cache, with
a settable delay per pass; it starts that program on free ports of 127.0.0.1 and asks:

- fast requests, streamed and not, errors, a prompt that goes on from an earlier one: the
  answer byte for byte as this file forms it (the protocol of the server before
  src/zserve.s, and the hash calculated here), so nothing changes for them;
- keep-alive: a stream whose prompt is read for longer than the interval gets the head once
  and chunks with an empty delta in time; a request without "stream" gets nothing early;
- giving way: a long prompt that lets a short one go first has one head and one `created`
  in its stream, is saved once by -L, reports as cached only what it found when it began,
  and the next request in its buffer starts with nothing of it;
- a request whose client leaves while it is queued is dropped: a log line, no file of -L,
  no pass, and the kept sequences as they were;
- the same long beginning twice: the second waits, reads only what the first did not, and
  gets the answer it gets alone; with the first cut, with the second cut, with a short
  request that comes while the second waits (on the first fiber, whose current sequence is
  another one, and with four kept sequences, all untouched by the wait), and when the first
  gives way; and no copy where a kept sequence has more;
- a mix of 120 requests by four clients, some of which leave, and a stop during a wait;
- signs of life in the queue: a stream that has not begun and one that gave way get their
  head, once, and their chunks in time; a request without "stream" gets nothing, nor does
  one that is refused later, whose status and body come as ever; a client that does not
  read holds nothing up; and a stream that is refused after its head gets an event;
- the full queue: the ninth request is not read before there is room, then answered;
- the routes with and without /v1, the bodies of the errors, a header without an end;
- five stop strings, and the longest one that is used;
- a client that sends its request in pieces, to an idle server and to a busy one;
- standard output closed, full, or a pipe nobody reads; SIGINT; no file descriptor left.

usage: serve_stub_check.py <directory of the objects> [<group> ...]
       (the groups are the functions named in main; without one, all.  A build before
       src/zserve.s passes `fast`)
"""
import json
import os
import random
import re
import resource
import select
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

HERE = Path(__file__).parent
OBJECTS = ("chat", "http", "gen", "fiber", "json", "util", "io", "math", "zzio", "zzhook", "zserve", "zpark")
MASK = (1 << 64) - 1
IM_START, IM_END, EOT, THINK, ETHINK = 256, 257, 258, 259, 260
HEAD = (b"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\n"
        b"Connection: close\r\n\r\n")
PAD = "x" * 66000                       # makes a request one that may give way (65,536 bytes)
faults = []


def check(ok, what, note=""):
    if not ok:
        faults.append(what)
        print(f"T-STUB: {what}: {str(note)[:600]}", flush=True)


def build(objects, tmp):
    """The program: the engine's objects with the driver in the place of model and tokenizer."""
    def sh(*command):
        subprocess.run([str(c) for c in command], check=True)
    sh("as", "--64", "-I", HERE.parent / "src", "-o", tmp / "stub.o", HERE / "serve_stub.s")
    parts = []
    for name in OBJECTS:
        source = objects / f"{name}.o"
        if not source.exists() and name == "zserve":
            continue                    # a build before it: the group `fast` only
        change = {"http": ["--redefine-sym", "now_ms=stub_now"], "fiber": ["--globalize-symbol=fb_cur"],
                  "zpark": ["--globalize-symbol=park_age"]}.get(name, [])
        sh("objcopy", *change, source, tmp / f"{name}.o")
        parts.append(tmp / f"{name}.o")
    sh("ld", "-static", "-o", tmp / "stub", *parts, tmp / "stub.o")
    return tmp / "stub"


# ---- what the program must answer: the template, the tokenizer and the model of the stub ----

def tokens(messages):
    def turn(role, text):
        return [IM_START, *f"{role}\n{text}".encode(), IM_END, 10]
    ids = turn("system", "Reasoning effort is set to off.")
    for m in messages:
        if m["role"] == "assistant":
            ids += [IM_START, *b"assistant\n", THINK, ETHINK, *m["content"].encode(), IM_END, 10]
        else:
            ids += turn(m["role"], m["content"])
    return ids + [IM_START, *b"assistant\n", THINK, ETHINK]


def answer(ids, n):
    """The n tokens the stub gives after ids."""
    h, digest, out = 0x1234567, 0, []

    def take(token):
        nonlocal h, digest
        h = ((((h << 7) | (h >> 57)) & MASK) ^ token) * 0x9E3779B97F4A7C15 & MASK
        digest = (((digest << 5) | (digest >> 59)) & MASK) ^ h
    for token in ids:
        take(token)
    for _ in range(n):
        out.append(ord("a") + ((h ^ digest) >> 40) % 26)
        take(out[-1])
    return bytes(out).decode()


def usage(n_ids, n, cached):
    return (f'"usage":{{"prompt_tokens":{n_ids},"completion_tokens":{n},"total_tokens":{n_ids + n},'
            f'"prompt_tokens_details":{{"cached_tokens":{cached}}}}}')


def chunk(made, delta, finish="null"):
    return (f'data: {{"id":"chatcmpl-q4asm","object":"chat.completion.chunk","created":{made},'
            f'"model":"qwen4-35b-a3b","choices":[{{"index":0,"delta":{{{delta}}},"finish_reason":{finish}}}]}}\n\n')


def plain(made, text, n_ids, cached, finish="length", n=None):
    body = (f'{{"id":"chatcmpl-q4asm","object":"chat.completion","created":{made},"model":"qwen4-35b-a3b",'
            f'"choices":[{{"index":0,"message":{{"role":"assistant","content":"{text}"}},'
            f'"finish_reason":"{finish}"}}],{usage(n_ids, len(text) if n is None else n, cached)}}}')
    return reply("200 OK", body)


def reply(status, body):
    return (f"HTTP/1.1 {status}\r\nContent-Type: application/json\r\nAccess-Control-Allow-Origin: *\r\n"
            f"Connection: close\r\nContent-Length: {len(body)}\r\n\r\n{body}").encode()


def refusal(status, message, more=""):
    return reply(status, error(message, more))


def error(message, more=""):
    return f'{{"error":{{"message":"{message}","type":"invalid_request_error"{more}}}}}'


INVALID = "the request body is not a valid JSON object"
NO_MESSAGES = "the request has no messages array"
TOO_LONG = "the prompt does not fit the context of this engine", ',"code":"context_length_exceeded"'
HEALTH = reply("200 OK", '{"status":"ok"}')
MODELS = reply("200 OK", '{"object":"list","data":[{"id":"qwen4-35b-a3b","object":"model","created":0,'
                         '"owned_by":"q4asm"}]}')


def streamed(made, text, n_ids, cached, early=0):
    return HEAD + (chunk(made, "") * early + chunk(made, '"role":"assistant","content":""')
                   + "".join(chunk(made, f'"content":"{c}"') for c in text) + chunk(made, "", '"length"')
                   + f'data: {{"id":"chatcmpl-q4asm","object":"chat.completion.chunk","created":{made},'
                     f'"model":"qwen4-35b-a3b","choices":[],{usage(n_ids, len(text), cached)}}}\n\n'
                     "data: [DONE]\n\n").encode()


# ---- the program and its clients ----

class Server:
    started = []                                # their processes: none outlives this program

    def __init__(self, program, delay_ms, ka_ms=0, speed=1, save=None, most=0, out=None):
        """out: a shell redirection of standard output, which is then not read (no passes)."""
        self.text, self.err = [], []
        for _ in range(20):
            with socket.socket() as s:
                s.bind(("127.0.0.1", 0))
                self.port = s.getsockname()[1]
            words = [program, self.port, int(delay_ms * 1000), ka_ms, speed, save or "-", most]
            if out:
                words = ["sh", "-c", 'exec "$0" "$@" ' + out] + words
            self.p = subprocess.Popen([str(w) for w in words], stderr=subprocess.PIPE,
                                      stdout=subprocess.DEVNULL if out else subprocess.PIPE)
            Server.started.append(self.p)
            if self.listens() if out else b"listening" in self.p.stdout.readline():
                break
            self.p.wait()
        else:
            # (not sys.exit: in the thread of a group that would end the thread and nothing else)
            raise RuntimeError("the program does not listen: " + self.p.stderr.read().decode())
        self.readers = [threading.Thread(target=self.follow, args=a, daemon=True)
                        for a in ((self.p.stdout, self.text), (self.p.stderr, self.err)) if a[0]]
        for r in self.readers:
            r.start()

    def listens(self):
        for _ in range(500):
            if self.p.poll() is not None:
                return False
            try:
                socket.create_connection(("127.0.0.1", self.port)).close()
                return True
            except OSError:
                time.sleep(0.01)
        return False

    @staticmethod
    def follow(pipe, lines):
        for line in pipe:
            lines.append(line.decode())

    def passes(self, since=0):
        """(fiber, position, tokens, (kept lengths), (their ages)) of every pass."""
        found = []
        for line in self.text[since:]:
            v = [int(x) for x in line.split()[1:]]
            k = (len(v) - 3) // 2
            found.append((v[0], v[1], v[2], tuple(v[3:3 + k]), tuple(v[3 + k:])))
        return found

    def wait(self, ready, what, limit=15):
        end = time.time() + limit
        while time.time() < end:
            if ready():
                return True
            time.sleep(0.005)
        check(False, what, "did not come; stderr: " + "".join(self.err)[-400:])
        return False

    def reads(self):
        """How far the second fiber has read."""
        return max((p[1] for p in self.passes() if p[0] == 1), default=0)

    def log(self, pattern):
        return re.findall(pattern, "".join(self.err))

    def stop(self, what, told=signal.SIGTERM):
        alive = self.p.poll() is None
        self.p.send_signal(told)
        try:
            status = self.p.wait(10)
        except subprocess.TimeoutExpired:
            self.p.kill()
            status = "none after 10 s"
        for r in self.readers:
            r.join(5)
        check(alive and status == 0, f"{what}: the server runs to the end and stops when told", f"{alive} {status}")


class Client:
    """One request; a thread notes every piece that arrives and when."""

    def __init__(self, server, messages, n=8, stream=False, pad="", body=None, route="/v1/chat/completions",
                 pieces=1, reads=True, tail=b"", **more):
        """pieces: the request is sent in so many, 50 ms apart; reads: False = nothing is read
        before the attribute is set, and the socket takes little; tail: bytes behind the body."""
        self.ids = tokens(messages) if messages else []
        self.n, self.stream = n, stream
        if body is None:
            document = {"messages": messages, "max_tokens": n, "temperature": 0, **more}
            if stream:
                document.update(stream=True, stream_options={"include_usage": True})
            if pad:
                document["pad"] = pad
            body = json.dumps(document)
        body = body.encode()
        self.s = socket.socket()
        if not reads:
            self.s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4096)
        self.s.connect(("127.0.0.1", server.port))
        self.s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.t0 = time.time()
        whole = b"POST %s HTTP/1.1\r\nContent-Length: %d\r\n\r\n" % (route.encode(), len(body)) + body + tail
        size = -(-len(whole) // pieces)
        for at in range(0, len(whole), size):
            time.sleep(0.05 if at else 0)
            self.s.sendall(whole[at:at + size])
        self.pieces, self.left, self.reads = [], False, reads
        self.t = threading.Thread(target=self.follow, daemon=True)
        self.t.start()

    def follow(self):
        while not self.left:
            if not self.reads:
                time.sleep(0.01)
                continue
            if not select.select([self.s], [], [], 0.05)[0]:
                continue
            try:
                piece = self.s.recv(1 << 16)
            except OSError:
                break
            if not piece:
                break
            self.pieces.append((time.time() - self.t0, piece))
        self.took = time.time() - self.t0

    def leave(self):
        self.left = True
        self.t.join()
        self.s.close()

    def got(self):
        return b"".join(p for _, p in self.pieces)

    def end(self, limit=30):
        self.t.join(limit)
        if self.t.is_alive():
            self.leave()
        self.s.close()
        return self.got()

    def beats(self):
        """When the chunks without text came, of a stream."""
        return [t for t, p in self.pieces for _ in range(p.count(b'"delta":{},"finish_reason":null'))]

    def right(self, what, cached, early=None):
        """The whole answer is, byte for byte, the one this file forms.  cached: a number, or a
        test of one; early: chunks before the role's, None = any number."""
        data = self.end()
        made = re.search(rb'"created":(\d+)', data)
        found = re.search(rb'"cached_tokens":(\d+)', data)
        if not made or not found:
            check(False, what, data)
            return
        made, found = int(made.group(1)), int(found.group(1))
        ok = cached(found) if callable(cached) else found == cached
        check(ok, f"{what}: cached_tokens", found)
        text = answer(self.ids, self.n)
        if self.stream:
            empty = data.count(chunk(made, "").encode())
            check(early is None or early(empty), f"{what}: chunks while the prompt was read", empty)
            want = streamed(made, text, len(self.ids), found, empty)
        else:
            want = plain(made, text, len(self.ids), found)
        check(data == want, f"{what}: the answer", data[:300] + b" ... instead of " + want[:300])


    def right_is(self, want, what):
        got = self.end()
        check(got == want, what, got)


def user(text):
    return [{"role": "user", "content": text}]


def words(seed, n):
    """n bytes of text that no other seed gives."""
    out, x = [], seed * 7919 + 13
    while len(out) < n:
        x = (x * 1103515245 + 12345) & 0x7FFFFFFF
        out.append(chr(97 + (x >> 16) % 26))
    return "".join(out)


# ---- the cases ----

def fast(program):
    s = Server(program, 0)
    for stream in (False, True):
        for size in (5, 300, 3000):
            m = user(words(size + stream, size))
            what = f"fast, {size} bytes, {'stream' if stream else 'plain'}"
            Client(s, m, 12, stream).right(what, lambda c: c < 60, lambda e: e == 0)
            ids = tokens(m)
            Client(s, m, 12, stream).right(what + ", again", len(ids), lambda e: e == 0)
            m = m + [{"role": "assistant", "content": answer(ids, 12)}] + user("go on")
            Client(s, m, 3, stream).right(what + ", next turn", lambda c: len(ids) <= c <= len(ids) + 12,
                                          lambda e: e == 0)
    for body, want in (
            ("[1]", refusal("400 Bad Request", INVALID)),
            ('{"stream":true}', refusal("400 Bad Request", NO_MESSAGES)),
            (json.dumps({"stream": True, "messages": user("y" * 140000)}), refusal("400 Bad Request", *TOO_LONG))):
        got = Client(s, None, body=body).end()
        check(got == want, f"fast, the refusal of {body[:20]}", got)
    s.stop("fast")


def alive(program):
    """40 ms a pass, 6000 tokens: 47 passes, about 2 s; an interval of 300 ms."""
    s = Server(program, 40, 300)
    a = Client(s, user(words(1, 6000)), 6, True)
    a.right("a slow stream", lambda c: c == 0, lambda e: 4 <= e <= 8)
    times = [t for t, p in a.pieces if chunk(0, "").encode()[-40:] in p][:5]
    gaps = [y - x for x, y in zip([0] + times, times)]
    check(times and all(0.28 < g < 0.60 for g in gaps[:4]), "a slow stream: a chunk every 300 ms", gaps)
    b = Client(s, user(words(2, 6000)), 6)
    b.right("a slow request without stream", lambda c: c < 60)
    check(b.pieces and b.pieces[0][0] > 1.5, "a slow request without stream: nothing early", b.pieces[:1])
    c = Client(s, user(words(3, 6000)), 6, True)     # it leaves after its first chunk
    s.wait(lambda: c.pieces, "a slow stream: its first chunk")
    lines = len(s.err)
    c.leave()
    n = len(s.text)
    s.wait(lambda: len(s.err) > lines, "a slow stream whose client leaves: its log line", 3)
    check(len(s.text) - n < 5, "a slow stream whose client leaves: it ends at once", len(s.text) - n)
    s.stop("keep-alive")
    s = Server(program, 40)                          # the constant is far above 2 s
    Client(s, user(words(1, 6000)), 6, True).right("a stream of 2 s, the interval as built", 0, lambda e: e == 0)
    s.stop("keep-alive as built")


def gives_way(program):
    """The clock of http.s is 20 times as fast: the long prompt gives way after 0.5 s to a
    short request when both fibers are in use, then after 1.5 s."""
    with tempfile.TemporaryDirectory() as save:
        s = Server(program, 20, 200, 20, save)
        other = Client(s, user(words(10, 9000)), 4, True, PAD)    # on the first fiber: it gives way
        s.wait(lambda: s.text, "giving way: the first pass")
        a = Client(s, user(words(11, 9000)), 5, True, PAD)
        s.wait(lambda: len({p[0] for p in s.passes()}) == 2, "giving way: both fibers read")
        time.sleep(1.1)                              # `created` of a second start would differ
        shorts = []
        for i in range(2):
            shorts.append(Client(s, user(f"short {i}"), 3))
            shorts[-1].right(f"giving way: the short request {i}", lambda c: c < 60)
        done = a.t.is_alive() or other.t.is_alive()
        check(done, "giving way: the short requests are answered before the long ones")
        a.right("giving way: the stream on the second fiber", lambda c: c < 60, lambda e: e >= 3)
        other.right("giving way: the stream that gave way", lambda c: c < 60, lambda e: e >= 3)
        began = min(next((t for t, p in c.pieces if b'"role"' in p), 0) for c in (a, other))
        names = sorted(os.listdir(save))
        check(len(names) == 8, "giving way: every request saved once by -L", names)
        s.wait(lambda: len(s.log("q4asm: prompt ")) == 4, "giving way: a log line for each request", 3)
        for cached, shared, ms in s.log(r"prompt 90\d\d tokens \((\d+) cached of (\d+) shared\) in (\d+) ms"):
            check(int(cached) < 60 and int(shared) < 60 and int(ms) > began * 1000 - 300,
                  "giving way: the log line has the counts of the first start and the whole time",
                  (cached, shared, ms, began))
        starts = [p for p in s.passes() if p[2] > 16 and p[1] > 0]
        check(any(x[0] != y[0] or x[1] > y[1] for x, y in zip(starts, starts[1:])), "giving way: it happened")
        for i in range(12):                          # every buffer is used again
            Client(s, user(words(20 + i, 40)), 3, i % 2).right(f"giving way: request {i} after it",
                                                               lambda c: c < 60, lambda e: e == 0)
        check(len(os.listdir(save)) == 32, "giving way: the requests after it are saved", len(os.listdir(save)))
        s.stop("giving way")


def dropped(program):
    with tempfile.TemporaryDirectory() as save:
        s = Server(program, 15, 0, 1, save)
        for i in range(5):                           # four kept sequences and a current one
            Client(s, user(words(30 + i, 600)), 2).right(f"dropped: conversation {i}", lambda c: c < 60)
        a = Client(s, user(words(40, 6000)), 4)
        n = len(s.text)
        s.wait(lambda: len(s.text) > n + 2, "dropped: the first long request runs")
        b = Client(s, user(words(41, 6000)), 4)
        s.wait(lambda: len({p[0] for p in s.passes(n)}) == 2, "dropped: the second long request runs")
        kept = s.passes()[-1][3:]
        files = len(os.listdir(save))
        c = Client(s, user(words(42, 700)), 4)       # waits in the queue, and leaves
        time.sleep(0.2)
        c.leave()
        a.right("dropped: the first long request", lambda x: x < 60)
        b.right("dropped: the second long request", lambda x: x < 60)
        s.wait(lambda: s.log("a request that waited was dropped, its client had left"), "dropped: its log line", 3)
        check(len(s.log("was dropped")) == 1, "dropped: one line", s.err)
        check(len(os.listdir(save)) == files, "dropped: it is not saved", files)
        check(not any(p[1] == 0 and p[2] > 60 for p in s.passes()[-20:]), "dropped: no pass for it")
        ages = set(kept[1])
        last = set(s.passes()[-1][4])
        check(len(ages - last) <= 1, "dropped: only what the second fiber keeps itself takes a place", (ages, last))
        s.stop("dropped")


def total(s, since=0):
    return sum(p[2] for p in s.passes(since) if p[2] > 1)


def twice(program):
    common = words(50, 6000)
    # The same beginning, the second 0.2 s after the first; the second a stream or not.
    for stream in (False, True):
        s = Server(program, 20, 200)
        a = Client(s, user(common + words(51, 300)), 6)
        s.wait(lambda: len(s.text) > 5, "twice: the first request runs")
        b = Client(s, user(common + words(52, 300)), 6, stream)
        if stream:                               # (behind the copy it reads for a while, too)
            s.wait(lambda: s.log("went on from"), "twice: the wait ends")
            heard = b.got().count(b'"delta":{}')
            check(heard >= 2, "twice: a stream gets its chunks while it waits", heard)
        a.right("twice: the first", 0)
        b.right("twice: the second", lambda c: c >= 5800, lambda e: e >= 2)
        check(total(s) < 6400 + 700, "twice: the common part is read once", total(s))
        check(len(s.log(r"went on from \d+ tokens that were read for another request")) == 1, "twice: the log line", s.err)
        batches = [p[2] for p in s.passes()]
        check(batches.count(128) > 40, "twice: the first reads in whole batches while the second waits", batches)
        s.stop("twice")
    # Equal prompts, and one whose prompt ends inside the other's.
    s = Server(program, 20)
    a = Client(s, user(common), 6)
    s.wait(lambda: len(s.text) > 3, "equal: the first request runs")
    b = Client(s, user(common), 6)
    a.right("equal: the first", 0)
    b.right("equal: the second", lambda c: c >= 5800)
    a = Client(s, user("z" + common), 6)
    n = len(s.text)
    s.wait(lambda: len(s.text) > n + 3, "shorter: the first request runs")
    b = Client(s, user("z" + common[:3000]), 6)
    b.right("shorter: the second", lambda c: c >= 2800)
    a.right("shorter: the first", lambda c: c < 60)
    s.stop("equal")
    # The prompt of the first ends 16 tokens behind the checkpoint the second waits for (15 of
    # them end its message): its last batch is as small as a pass that is shared (fwd_run),
    # and must not be; on a new server, where the second fiber never waited for a pass.
    s = Server(program, 20)
    over = len(tokens(user("w"))) - 1
    a = Client(s, user("w" + common[:3087 - over]), 6)
    n = len(s.text)
    s.wait(lambda: len(s.text) > n + 3, "a short end: the first request runs")
    b = Client(s, user("w" + common), 6)
    a.right("a short end: the first", lambda c: c < 60)
    b.right("a short end: the second", lambda c: c >= 3072)
    check(not any(line[0] == "J" for line in s.text), "a short end: no pass is shared")
    s.stop("a short end")


def cut(program):
    common = words(60, 6000)
    # The first is cut: the second goes on from what it had read.
    s = Server(program, 20)
    a = Client(s, user(common + "first"), 6)
    s.wait(lambda: len(s.text) > 5, "first cut: it runs")
    b = Client(s, user(common + "second"), 6)
    s.wait(lambda: sum(p[2] for p in s.passes()) > 3000, "first cut: half is read")
    a.leave()
    b.right("first cut: the second", lambda c: c >= 2500)
    check(total(s) < 6100 + 600, "first cut: what was read is not read again", total(s))
    # The second is cut while it waits: the first does not notice.
    a = Client(s, user("y" + common), 6)
    n = len(s.text)
    s.wait(lambda: len(s.text) > n + 5, "second cut: the first runs")
    b = Client(s, user("y" + common + "second"), 6)
    time.sleep(0.3)
    lines = len(s.log("q4asm: prompt "))
    b.leave()
    s.wait(lambda: len(s.log("q4asm: prompt ")) > lines, "second cut: its log line", 1)
    check(a.t.is_alive(), "second cut: it ends while the first still reads")
    check(s.log(r"prompt 60\d\d tokens \(0 cached of 0 shared\) in \d+ ms; generated 0"),
          "second cut: its counts", s.err[-3:])
    a.right("second cut: the first", lambda c: c < 60)
    s.stop("cut")


def waiting(program, common, what):
    """The reader is on the second fiber and the request that waits on the first, with the end
    of another conversation as its current sequence and four kept ones.  http.s's clock is 20
    times as fast, so the one that waits gives way to a short request after 0.5 s.
    -> the server, the reader, the one that waits, the conversation on the first fiber."""
    s = Server(program, 20, 0, 20)
    talks = [user(words(80 + i, 600)) for i in range(5)]
    for i, m in enumerate(talks):
        Client(s, m, 2).right(f"{what}: conversation {i}", lambda c: c < 60)
    talk = talks[4] + [{"role": "assistant", "content": answer(tokens(talks[4]), 2)}] + user("more")
    first = Client(s, talk, 60)
    n = len(s.text)
    s.wait(lambda: len(s.text) > n + 3, f"{what}: the first fiber generates")
    reader = Client(s, user(common + "reader"), 6, pad=PAD)
    s.wait(lambda: any(p[0] == 1 for p in s.passes()), f"{what}: the second fiber reads")
    first.right(f"{what}: the conversation on the first fiber", lambda c: c > 500)
    kept = s.passes()[-1][3:]
    check(all(kept[0]), f"{what}: four sequences are kept", kept)
    waiter = Client(s, user(common + "waiter"), 6, True, PAD)
    time.sleep(0.3)
    n = len(s.text)
    s.wait(lambda: len(s.text) > n + 8, f"{what}: the reader goes on")
    seen = s.passes(n)
    check(all(p[0] == 1 and p[2] == 128 for p in seen if p[2] > 16), f"{what}: only the reader runs", seen)
    check(all(p[3:] == kept for p in seen), f"{what}: the kept sequences stay as they are", (kept, seen[-1]))
    return s, reader, waiter, talk + [{"role": "assistant", "content": answer(tokens(talk), 60)}]


def short_while_waiting(program):
    s, reader, waiter, _ = waiting(program, words(70, 9000), "waiting")
    m = user(words(83, 600))                         # a prompt kept with its logits: no reading, so
    short = Client(s, m, 3)                          # its first pass has the settings the wait left
    short.end()
    at = s.reads()
    short.right("waiting: a short request", len(tokens(m)))
    check(reader.t.is_alive() and waiter.t.is_alive(), "waiting: the short request is answered meanwhile")
    check(at < 8000, "waiting: the short request does not wait for the reader", (at, short.took))
    reader.right("waiting: the reader", lambda c: c < 60)
    waiter.right("waiting: the one that waited", lambda c: c >= 8800)
    s.wait(lambda: len(s.log("q4asm: prompt ")) >= 9, "waiting: the log lines", 3)
    check(len(s.log("q4asm: prompt ")) == 9, "waiting: one log line a request, none for giving way", s.err)
    s.stop("waiting")


def copy_keeps_own(program):
    """The one that waits takes its copy: the conversation that was the current one of its
    fiber goes to the kept ones, once, and is found there."""
    s, reader, waiter, talk = waiting(program, words(71, 5000), "copy")
    n = len(s.text)
    waiter.right("copy: the one that waited", lambda c: c >= 4800)
    reader.right("copy: the reader", lambda c: c < 60)
    ages = [set(p[4]) for p in s.passes(n)]
    check(all(len(y - x) <= 1 for x, y in zip(ages, ages[1:])) and len(set().union(*ages[1:]) - ages[0]) <= 2,
          "copy: one conversation of each fiber is kept, and once", ages[-1])
    Client(s, talk + user("again"), 3).right("copy: the conversation goes on", lambda c: c > 680)
    s.stop("copy")


def reader_gives_way(program):
    """The reader is on the first fiber and gives way to a short request while the second
    waits: the second takes over what was read, and the first then waits for it."""
    common = words(90, 9000)
    s = Server(program, 20, 200, 20)
    a = Client(s, user(common + "first"), 6, True, PAD)
    s.wait(lambda: len(s.text) > 5, "taking over: the first reads")
    b = Client(s, user(common + "second"), 6, True, PAD)
    time.sleep(0.2)
    short = Client(s, user("quick"), 3)
    short.right("taking over: the short request", lambda c: c < 60)
    check(a.t.is_alive() and b.t.is_alive(), "taking over: the short request is answered meanwhile")
    a.right("taking over: the first", lambda c: c < 60)
    b.right("taking over: the second", lambda c: c >= 256)
    check(total(s) < 9100 + 1200, "taking over: the common part is read once", total(s))
    s.stop("taking over")
    # The first again, but its client leaves while it waits for the second: its log line has
    # the counts of its first start.
    s = Server(program, 20, 0, 20)
    a = Client(s, user(common + "first"), 6, pad=PAD)
    s.wait(lambda: len(s.text) > 5, "leaving late: the first reads")
    b = Client(s, user(common + "second"), 6, pad=PAD)
    time.sleep(0.2)
    Client(s, user("quick"), 3).right("leaving late: the short request", lambda c: c < 60)
    n = len(s.text)
    s.wait(lambda: len(s.text) > n + 5, "leaving late: the second goes on")
    check(all(p[0] == 1 for p in s.passes(n + 1)), "leaving late: the first waits", s.passes(n))
    a.leave()
    s.wait(lambda: s.log("generated 0 tokens"), "leaving late: its log line", 1)
    check(s.log(r"prompt 90\d\d tokens \(0 cached of 0 shared\) in \d+ ms; generated 0"),
          "leaving late: its counts", s.err)
    b.right("leaving late: the second", lambda c: c >= 256)
    s.stop("leaving late")


def kept_has_more(program):
    """A kept sequence has more of a prompt than the other fiber's: it comes back, and nothing
    is copied from the other fiber first."""
    common, own = words(120, 3000), words(121, 400)
    s = Server(program, 10)
    Client(s, user(common + own), 2).right("kept: the first", 0)
    Client(s, user(common + words(122, 400)), 2).right("kept: another", lambda c: c >= 2800)
    reader = Client(s, user(common + words(123, 6000)), 2)
    n = len(s.text)
    s.wait(lambda: len(s.text) > n + 3, "kept: the reader runs")
    Client(s, user(common + own + "more"), 4).right("kept: the first goes on", lambda c: c >= 3300)
    check(not s.log("went on from"), "kept: no copy for it", s.err)
    reader.right("kept: the reader", lambda c: c >= 2800)
    s.stop("kept")


def mixed(program):
    """Four clients at once with requests drawn from a fixed seed: beginnings they share in
    part, short and long, streams or not, some that leave: every answer that is waited for is
    the right one.  Then a stop signal while a request waits for another's reading."""
    s = Server(program, 3, 60, 100)
    bases = [words(100 + i, 5000) for i in range(3)]

    def client(seed):
        r = random.Random(seed)
        for i in range(30):
            if r.random() < 0.3:
                m, pad = user(f"short {r.randrange(6)}"), ""
            else:
                m = user(bases[r.randrange(3)][:r.choice((700, 2600, 5000, 5000))] + r.choice(("", "a", "b", "c" * 300)))
                pad = r.choice(("", PAD))
            c = Client(s, m, r.randrange(1, 12), r.random() < 0.5, pad)
            if r.random() < 0.25:
                time.sleep(r.random() * 0.2)
                c.leave()
            else:
                c.right(f"mixed: request {i} of client {seed}", lambda n: 0 <= n <= len(c.ids))
    clients = [threading.Thread(target=client, args=(seed,)) for seed in range(4)]
    for t in clients:
        t.start()
    for t in clients:
        t.join()
    check(len(s.log("went on from")) > 0, "mixed: a copy was made at least once")
    s.stop("mixed")
    s = Server(program, 30)
    a = Client(s, user(bases[0]), 4)
    s.wait(lambda: len(s.text) > 3, "stop: the first runs")
    b = Client(s, user(bases[0]), 4)
    time.sleep(0.2)
    began = time.time()
    s.stop("stop")
    check(time.time() - began < 1, "stop: a request that waits does not hold the end up")
    a.end(2)
    b.end(2)


def busy(s, what):
    """Two requests that generate until their clients leave, one on each fiber."""
    n = len(s.text)
    both = [Client(s, user(f"busy {i}"), 100000) for i in range(2)]
    s.wait(lambda: any(line[0] == "J" for line in s.text[n:]), f"{what}: both fibers generate")
    return both


def leave(clients):
    for c in clients:
        c.leave()


def queue_signs(program):
    """Seven requests wait while two generate; chunks are due every 200 ms, a pass takes 20 ms."""
    s = Server(program, 20, 200)
    both = busy(s, "queue")
    said = json.dumps(user("hello"))
    a = Client(s, user(words(130, 6000)), 6, True)
    b = Client(s, user("short"), 6, True, tail=b"}\r\n")     # (what follows the body does not count)
    silent = [Client(s, user("without stream"), 6), Client(s, user("stream false"), 6, stream=False, tools=[])]
    refused = [(Client(s, None, body='{"stream":true}'), refusal("400 Bad Request", NO_MESSAGES)),
               (Client(s, None, body='{"stream":true,"messages":{}}'), refusal("400 Bad Request", NO_MESSAGES)),
               (Client(s, None, body='{"stream":true,"messages":%s' % said), refusal("400 Bad Request", INVALID))]
    time.sleep(1.5)
    check(all(c.t.is_alive() for c in both), "queue: the two that run still do")
    for c, name in ((a, "a long"), (b, "a short")):
        check(5 <= len(c.beats()) <= 7, f"queue: {name} stream gets a chunk every 200 ms", c.beats())
        check(c.got().startswith(HEAD) and c.got().count(b"HTTP/1.1") == 1, f"queue: {name} stream has its head", c.got())
    for c in silent + [c for c, _ in refused]:
        check(not c.pieces, "queue: nothing for a request without stream or one that will be refused", c.got())
    leave(both)
    a.right("queue: the long stream", lambda c: c < 60, lambda e: e >= 8)
    beats = a.beats()
    gaps = [y - x for x, y in zip([0] + beats, beats)]
    check(all(0.1 < g < 0.45 for g in gaps), "queue: chunks in time, also from the queue into the reading", gaps)
    b.right("queue: the short stream", lambda c: c < 60, lambda e: e >= 5)
    for c in silent:
        c.right("queue: a request without stream", lambda x: x < 60)
    for c, want in refused:
        got = c.end()
        check(got == want, "queue: a refusal has its status and its body", got)
    s.stop("queue")
    s = Server(program, 20)                          # the constant is far above 1 s
    both = busy(s, "queue as built")
    a = Client(s, user("short"), 6, True)
    time.sleep(1)
    check(not a.pieces, "queue as built: nothing within a second", a.got())
    leave(both)
    a.right("queue as built", lambda c: c < 60, lambda e: e == 0)
    s.stop("queue as built")
    s = Server(program, 20, 700)                     # 0.4 s in the queue, then it is read
    both = busy(s, "queue, then read")
    a = Client(s, user(words(131, 6000)), 6, True)
    time.sleep(0.4)
    leave(both)
    a.right("queue, then read", lambda c: c < 60, lambda e: e >= 1)
    check(a.beats() and 0.65 < a.beats()[0] < 1.0, "queue, then read: the interval begins when it came", a.beats())
    s.stop("queue, then read")


def queue_too_long(program):
    """Prompts just beyond the context, made of what the template adds the most to: none may be
    promised a stream (sv_fits), all are refused with a status.  With that limit taken away
    the refusal of one that has its head is an event of the stream."""
    def body(messages, more=""):
        return '{"stream":true,"messages":[%s]%s}' % (messages, more)

    def call(arguments):
        return '{"role":"assistant","tool_calls":[{"function":{"name":"f","arguments":%s}}]}' % arguments
    forms = {
        "text": body('{"role":"user","content":"%s"}' % ("y" * 131020)),
        "messages": body(",".join(['{"role":1}'] * 13200)),
        "calls": body('{"role":"assistant","tool_calls":[%s]}' % ",".join("1" * 4900)),
        "tools": body('{"role":"user","content":"x"}', ',"tools":[%s]' % ",".join(["{}"] * 3700)),
        "arguments": body(call("{%s}" % ",".join(['"a":1'] * 4600))),
        "arguments in a string": body(call('"{%s}"' % ",".join(['\\"a\\":1'] * 4600))),
        "commas in a string": body(call('"{\\"a\\":[%s]}"' % ",".join("1" * 45000))),
    }
    want = refusal("400 Bad Request", *TOO_LONG)
    s = Server(program, 5, 50)
    both = busy(s, "too long")
    told = Client(s, user("z" * 60000), 3, True)
    waiting = [(name, Client(s, None, body=text)) for name, text in forms.items()]
    time.sleep(1)
    check(len(told.beats()) > 5, "too long: a stream of 60,000 tokens beside them gets its chunks", told.beats())
    leave(both)
    for name, c in waiting:
        got = c.end()
        check(got == want, f"too long: {name}: refused with a status", got)
    told.right("too long: the stream beside them", lambda c: c < 60)
    s.stop("too long")
    s = Server(program, 5, 50, most=1 << 30)
    both = busy(s, "too long, promised")
    c = Client(s, None, body=forms["text"])
    s.wait(lambda: len(c.beats()) > 2, "too long, promised: its chunks")
    leave(both)
    got = c.end()
    made = re.search(rb'"created":(\d+)', got)
    early = chunk(int(made.group(1)) if made else 0, "").encode()
    check(got == HEAD + early * got.count(early) + f"data: {error(*TOO_LONG)}\n\ndata: [DONE]\n\n".encode(),
          "too long, promised: one head, the error as an event, the end", got[:200] + b" ... " + got[-300:])
    Client(s, None, body=forms["text"]).right_is(want, "too long, promised: the next one has nothing of it")
    s.stop("too long, promised")


def queue_gave_way(program):
    """A long prompt lets a short request go first that generates for more than a second: the
    stream in the queue goes on hearing of its request."""
    s = Server(program, 20, 200, 20)
    other = Client(s, user(words(140, 9000)), 4, True, PAD)
    s.wait(lambda: s.text, "in the queue again: the first pass")
    a = Client(s, user(words(141, 9000)), 4, False, PAD)
    s.wait(lambda: len({p[0] for p in s.passes()}) == 2, "in the queue again: both fibers read")
    time.sleep(1.1)                                  # (another `created` than the one that waits)
    short = Client(s, user("short"), 90, True)
    short.right("in the queue again: the short request", lambda c: c < 60)
    began, ended = other.t0, short.t0 + short.took
    check(other.t.is_alive() and short.took > 1.2, "in the queue again: the short one took its time", short.took)
    other.right("in the queue again: the stream", lambda c: c < 60, lambda e: e >= 8)
    made = [int(re.search(rb'"created":(\d+)', c.got() + b'"created":0').group(1)) for c in (other, short)]
    check(0 < made[0] < made[1], "in the queue again: its chunks leave the running request its `created`", made)
    beats = other.beats()
    gaps = [y - x for x, y in zip(beats, beats[1:])]
    check(beats and beats[-1] > ended - began - 0.45 and max(gaps) < 0.45, "in the queue again: chunks all the time", gaps)
    a.right("in the queue again: the one without stream", lambda c: c < 60)
    s.stop("in the queue again")
    # The same for one that was too large for a promise when it first lay in the queue.
    s = Server(program, 2, 200, 20)
    both = busy(s, "a large one")
    big = Client(s, user(words(142, 9000)), 4, True, PAD * 2)
    time.sleep(0.5)
    check(not big.pieces, "a large one: nothing before it has begun", big.got())
    both[0].leave()
    s.wait(big.beats, "a large one: a chunk when it is read")
    short = Client(s, user("short"), 600)
    short.right("a large one: the short request", lambda c: c < 60)
    began, ended = big.t0, short.t0 + short.took
    check(big.t.is_alive() and short.took > 1.2, "a large one: the short one took its time", short.took)
    both[1].leave()
    big.right("a large one: the stream", lambda c: c < 60, lambda e: e >= 5)
    beats = big.beats()
    gaps = [y - x for x, y in zip(beats, beats[1:])]
    check(beats and beats[-1] > ended - began - 0.45 and max(gaps) < 0.45, "a large one: chunks all the time", gaps)
    s.stop("a large one")


def queue_not_read(program):
    """A stream in the queue whose client reads nothing, with a chunk due at every look: its
    socket fills, the two that run go on, and it gets a whole answer once it reads."""
    s = Server(program, 0.05, 1)
    both = busy(s, "not read")
    c = Client(s, user("late"), 6, True, reads=False)
    ends = f":{s.port:04X}", f":{c.s.getsockname()[1]:04X}"

    def unsent():
        for line in open("/proc/net/tcp").read().splitlines()[1:]:
            v = line.split()
            if v[1].endswith(ends[0]) and v[2].endswith(ends[1]):
                return int(v[4].split(":")[0], 16)
        return 0
    last, since, end = 0, time.time(), time.time() + 60
    while time.time() < end and time.time() - since < 1:
        time.sleep(0.1)
        now = unsent()
        if now != last or now == 0:
            last, since = now, time.time()
    n = len(s.text)
    time.sleep(0.5)
    check(last > 10000 and time.time() < end, "not read: its socket fills", last)
    check(len(s.text) - n > 100, "not read: the others go on beside it", len(s.text) - n)
    c.reads = True
    beats = len(c.beats())
    s.wait(lambda: len(c.beats()) > beats + 100, "not read: chunks come when it reads")
    leave(both)
    c.right("not read: the whole answer", lambda x: x < 60)
    s.stop("not read")


def queue_full(program):
    s = Server(program, 10)
    both = busy(s, "full")
    waiting = [Client(s, user(f"waits {i}"), 4, i % 2) for i in range(7)]
    time.sleep(0.3)
    check(ask(s, b"GET /health HTTP/1.1\r\n\r\n") == HEALTH, "full: /health is answered beside seven that wait")
    waiting.append(Client(s, user("waits 7"), 4))
    time.sleep(0.3)
    waiting.append(Client(s, user("waits 8"), 4))    # the ninth: it stays with the system
    late = []
    t = threading.Thread(target=lambda: late.append(ask(s, b"GET /health HTTP/1.1\r\n\r\n")), daemon=True)
    t.start()
    time.sleep(0.5)
    check(not late and not any(c.pieces for c in waiting), "full: nothing for the ninth, nor for what comes behind it", late)
    check(all(c.t.is_alive() for c in both + waiting), "full: no connection is closed")
    leave(both)
    for i, c in enumerate(waiting):
        c.right(f"full: request {i} of nine", lambda x: x < 60)
    t.join(10)
    check(late == [HEALTH], "full: what came behind the ninth", late)
    s.stop("full")


def ask(s, data, limit=30):
    """The whole answer to these bytes."""
    with socket.create_connection(("127.0.0.1", s.port), limit) as c:
        got = b""
        try:
            c.sendall(data)
        except OSError:                              # closed before it had all: the answer is there
            pass
        try:
            while piece := c.recv(1 << 16):
                got += piece
        except OSError as e:
            got += f" ... {type(e).__name__}".encode()
        return got


def routes(program):
    """Every route and every error with its whole body, from an idle server and from one that
    reads the request beside a running one."""
    s = Server(program, 5)
    get, post = b"GET %s HTTP/1.1\r\n\r\n", b"POST %s HTTP/1.1\r\n%s\r\n"
    lost = refusal("404 Not Found", "no such route")
    large = refusal("413 Content Too Large", "the request is larger than 16 MiB")
    cases = [(get % b"/health", HEALTH), (get % b"/v1/models", MODELS), (get % b"/models", MODELS),
             (get % b"/models?x=1", MODELS), (get % b"/v1/health", lost), (get % b"/chat/completions", lost),
             (post % (b"/models", b"Content-Length: 2\r\n") + b"{}", lost),
             (post % (b"/v1/chat/completions", b"") + b"{}",
              refusal("411 Length Required", "a POST needs a Content-Length")),
             (post % (b"/chat/completions", b"Content-Length: 16777217\r\n"), large),
             (post % (b"/chat/completions", b"Content-Length: 16777210\r\n"), large)]
    both = []
    for where in ("idle", "busy"):
        if where == "busy":
            both = busy(s, "routes")
        for data, want in cases:
            got = ask(s, data)
            check(got == want, f"routes, {where}: {data[:60]}", got)
        if where == "idle":
            for body, want in (("[1]", INVALID), ("{}", NO_MESSAGES)):
                Client(s, None, body=body, route="/chat/completions").right_is(
                    refusal("400 Bad Request", want), f"routes: /chat/completions with {body}")
            for stream in (False, True):
                Client(s, user("no v1"), 6, stream, route="/chat/completions").right(
                    f"routes: /chat/completions, {'stream' if stream else 'plain'}", lambda c: True)
    leave(both)
    s.stop("routes")


def no_end(program):
    """A header that fills the buffer of 16 MiB without an end."""
    s = Server(program, 0)
    want = refusal("431 Request Header Fields Too Large", "the header of the request does not end within 16 MiB")
    start = b"GET /health HTTP/1.1\r\nX: "
    got = ask(s, start + b"a" * ((16 << 20) - 1 - len(start)), 90)
    check(got == want, "no end: status 431", got)
    check(ask(s, start + b"a\r\n\r\n") == HEALTH, "no end: the server goes on")
    s.stop("no end")


def stops(program):
    """What docs/usage.md says of "stop": four strings are used, and none that is longer than
    253 bytes as it is written."""
    s = Server(program, 0)
    m = user("stops")
    text = answer(tokens(m), 300)

    def one(what, stop, at, length):
        """The answer ends before text[at:at + length], or nowhere (at = None)."""
        c = Client(s, m, 300, stop=stop)
        got = c.end()
        made, cached = (re.search(rb'"%s":(\d+)' % k, got) for k in (b"created", b"cached_tokens"))
        if not made or not cached:
            check(False, what, got)
            return
        made, cached = int(made.group(1)), int(cached.group(1))
        want = (plain(made, text, len(c.ids), cached) if at is None else
                plain(made, text[:at], len(c.ids), cached, "stop", at + length))
        check(got == want, what, got)
    here = next(i for i in range(20, 280) if text.find(text[i:i + 4]) == i)
    word = text[here:here + 4]
    none = ["NO1", "NO2", "NO3", "NO4"]
    one("stops: one string", word, here, 4)
    one("stops: the fourth of four", none[:3] + [word], here, 4)
    one("stops: the fifth is not used", none + [word], None, 0)
    one("stops: 253 bytes", [text[10:263]], 10, 253)
    one("stops: 254 bytes are not used", [text[10:264]], None, 0)
    one("stops: 256 bytes are not used", [text[10:266]], None, 0)
    one("stops: a string that is not used takes no place", [text[10:266]] + none[:3] + [word], here, 4)
    s.stop("stops")


def pieces(program):
    s = Server(program, 5)
    for stream in (False, True):
        c = Client(s, user(words(150 + stream, 900)), 6, stream, pieces=8)
        c.right("pieces: to an idle server", lambda x: x < 60)
        check(c.took > 0.35, "pieces: they were sent one by one", c.took)
    first = Client(s, user("runs"), 150)
    s.wait(lambda: s.passes()[-1][2] < 16, "pieces: a request generates")
    c = Client(s, user(words(152, 900)), 6, True, pieces=8)
    c.right("pieces: beside a running request", lambda x: x < 60)
    first.right("pieces: the running request", lambda x: x < 60)
    s.stop("pieces")


def no_output(program):
    """What the server writes to standard output is dropped when it cannot be written, and what
    it sends to its clients is not touched (the stub writes a line there for every pass)."""
    for out in (">&-", "> /dev/full", "| true"):
        if out == "| true":                          # a pipe whose reader is gone
            r, w = os.pipe()
            os.close(r)
            out = f"> /proc/{os.getpid()}/fd/{w}"
            reader = os.open(f"/proc/self/fd/{w}", os.O_RDONLY | os.O_NONBLOCK)
            closing = threading.Timer(0.5, os.close, (reader,))
            closing.start()
            s = Server(program, 1, out=out)
            closing.join()
            os.close(w)
        else:
            s = Server(program, 1, out=out)
        for stream in (False, True):
            Client(s, user(words(160 + stream, 500)), 20, stream).right(f"no output, {out}", lambda c: c < 60)
        s.stop(f"no output, {out}")


def interrupted(program):
    """SIGINT ends the server as SIGTERM does: idle, and with a request that runs."""
    s = Server(program, 5)
    Client(s, user("one"), 4).right("SIGINT: a request before it", 0)
    s.stop("SIGINT, idle", signal.SIGINT)
    s = Server(program, 20)
    both = busy(s, "SIGINT")
    began = time.time()
    s.stop("SIGINT, two requests run", signal.SIGINT)
    check(time.time() - began < 1, "SIGINT: at once", time.time() - began)
    leave(both)


def no_descriptor(program):
    """accept fails for want of a file descriptor (EMFILE) as long as the limit is 4."""
    s = Server(program, 0)
    limit = resource.prlimit(s.p.pid, resource.RLIMIT_NOFILE)
    resource.prlimit(s.p.pid, resource.RLIMIT_NOFILE, (4, limit[1]))
    Client(s, user("before"), 6).right("no descriptor: the accept that waited had its own", 0)
    c = Client(s, user("patience"), 6)

    def used():
        v = open(f"/proc/{s.p.pid}/stat").read().rsplit(")", 1)[1].split()
        return (int(v[11]) + int(v[12])) / os.sysconf("SC_CLK_TCK")
    s.wait(lambda: s.log("cannot take a connection"), "no descriptor: a line on stderr", 3)
    began = used()
    time.sleep(1.5)
    check(used() - began < 0.2, "no descriptor: the server does not spin", used() - began)
    check(s.log(r"q4asm: cannot take a connection \(error (\d+) of accept\); trying again until it can\n") == ["24"],
          "no descriptor: one line, with the error", s.err[-3:])
    check(not c.pieces and c.t.is_alive(), "no descriptor: the connection waits", c.got())
    resource.prlimit(s.p.pid, resource.RLIMIT_NOFILE, limit)
    c.right("no descriptor: answered when there is one again", 0)
    s.stop("no descriptor")


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    began = time.time()
    groups = [fast, alive, gives_way, dropped, twice, cut, short_while_waiting, copy_keeps_own, reader_gives_way,
              kept_has_more, mixed, queue_signs, queue_too_long, queue_gave_way, queue_not_read, queue_full, routes,
              no_end, stops, pieces, no_output, interrupted, no_descriptor]
    if sys.argv[2:]:
        if unknown := set(sys.argv[2:]) - {g.__name__ for g in groups}:
            sys.exit(f"T-STUB: no group {', '.join(unknown)}")
        groups = [g for g in groups if g.__name__ in sys.argv[2:]]
    with tempfile.TemporaryDirectory() as tmp:
        program = build(Path(sys.argv[1]), Path(tmp))

        def run(group):
            try:
                group(program)
            except Exception as e:              # a thread: the check must not pass over it
                check(False, f"{group.__name__} ended with {type(e).__name__}", e)
        threads = [threading.Thread(target=run, args=(g,), daemon=True) for g in groups]
        signal.signal(signal.SIGTERM, lambda *_: sys.exit("T-STUB: told to stop"))
        try:
            for t in threads:
                t.start()
            for t in threads:
                t.join()
        finally:
            for p in Server.started:            # those of a group that did not come to its end
                if p.poll() is None:
                    p.kill()
    if faults:
        sys.exit(f"T-STUB: {len(faults)} faults")
    print(f"T-STUB: {', '.join(g.__name__ for g in groups)}: answers byte for byte as formed here, "
          f"{time.time() - began:.0f} s")


if __name__ == "__main__":
    main()
