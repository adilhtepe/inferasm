#!/usr/bin/env python3
"""T-STUB: the server's requests that wait, over HTTP, with a model that is none.

What the server does with several requests at a time needs minutes of reading before it
shows with the model. This check links the real chat.o, http.o, gen.o, fiber.o, zserve.o
and the small files they need with tests/serve_stub.s, a tokenizer of one token per byte
and a model whose answer is a hash of every id of its sequence and of its whole cache, with
a settable delay per pass; it starts that program on free ports of 127.0.0.1 and asks:

- fast requests, streamed and not, errors, a prompt that goes on from an earlier one: the
  answer byte for byte as this file forms it (the protocol of the server before
  src/zserve.s but for the id, and the hash calculated here), so nothing changes for them;
  every answer has an id of its own, one in all chunks of a stream;
- keep-alive: a stream whose prompt is read for longer than the interval gets the head once
  and chunks with an empty delta in time; a request without "stream" gets nothing early;
- giving way: a long prompt that lets a short one go first has one head and one `created`
  in its stream, is saved once by -L, reports as cached only what it found when it began,
  and the next request in its buffer starts with nothing of it;
  a prompt far longer than eight slices goes on giving way, and so does the next one in its
  buffer; after a wait its slice begins anew;
- a request whose client leaves while it is queued is dropped: a log line, no file of -L,
  no pass, and the kept sequences as they were;
- the same long beginning twice: the second waits, reads only what the first did not, and
  gets the answer it gets alone; with the first cut, with the second cut, with a short
  request that comes while the second waits (on the first fiber, whose current sequence is
  another one, and with four kept sequences, all untouched by the wait), and when the first
  gives way; and no copy where a kept sequence has more;
- a mix of 120 requests by four clients, some of which leave, and a stop during a wait;
- four requests at a time: passes for all four, a fifth that waits and hears of it, long prompts
  in rounds with the passes of who generates in between, one beginning four times read once, also
  when its reader leaves, a mix of 210 requests by seven clients; and one and three at a time (-R);
- the file of -k: written when the server was idle for the time of -K, and then not again at
  the stop unless a request ran since; read by the next server, which goes on from it; and
  what the server leaves in it after a mix of requests passes the look at its tables;
- what src/zreq.s does: calls of tools with long names; tool lists and tool calls that do
  not fit; what -L saves, with names that are taken and without room; random numbers with a
  seed and without; settings outside their range;
- signs of life in the queue: a stream that has not begun and one that gave way get their
  head, once, and their chunks in time; a request without "stream" gets nothing, nor does
  one that is refused later, whose status and body come as ever; a client that does not
  read holds nothing up; and a stream that is refused after its head gets an event;
- the full queue: the ninth request is not read before there is room, then answered;
- the routes with and without /v1, the bodies of the errors, a header without an end;
- arguments of an earlier call that are no JSON: the members in front of the fault, and the server goes on;
- five stop strings, and the longest one that is used;
- a client that sends its request in pieces, to an idle server and to a busy one;
- clients that send nothing, or a part, or a byte now and then: nobody waits for them (src/zzdoor.s);
- clients whose request is refused while they send it: they see the whole answer (src/zzdoor.s);
- standard output closed, full, or a pipe nobody reads; SIGINT; no file descriptor left.

usage: serve_stub_check.py <directory of the objects> [<group> ...]
       (the groups are the functions named in main; without one, all)
"""
import collections
import json
import math
import os
import random
import re
import resource
import select
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

import objtools

HERE = Path(__file__).parent
SLOW = float(os.environ.get("CHECK_SLOW", 1))     # limits of time, times this: a slow machine or an emulator
OBJECTS = ("chat", "http", "gen", "fiber", "json", "util", "io", "math", "zzio", "zzhook", "zserve", "zreq", "zpark",
           "zver", "zzchat", "zzsys", "zztool", "zzcall", "zzcoder", "zzllama", "zzmist", "zzmtool", "zzplain", "zzxcall", "zzlogp", "zzwhole", "zzwith",
           "zzzjread", "zzzjwalk", "zzzjserve", "zzzschema", "zzzturn", "zzdoor")
MAX_CTX = int(re.search(r"^\.equ MAX_CTX, (\d+)", (HERE.parent / "src" / "defs.inc").read_text(), re.M).group(1))
MASK = (1 << 64) - 1
BATCH = 128 if "a64" in " ".join(sys.argv[1:2]) else int(os.environ.get("BATCH") or 128)     # tokens a batch of this build has at most (Makefile; the port: 128)
IM_START, IM_END, EOT, THINK, ETHINK, TC, ETC = 256, 257, 258, 259, 260, 261, 262
HEAD = (b"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\n"
        b"Connection: close\r\n\r\n")
PAD = "x" * 66000                       # makes a request one that may give way (65,536 bytes)
faults = []


def check(ok, what, note=""):
    if not ok:
        faults.append(what)
        print(f"T-STUB: {what}: {str(note)[:600]}", flush=True)


def build(objects, tmp, driver=None):
    """The program: the engine's objects with the stub in the place of model and tokenizer, and another driver for its start."""
    sh = objtools.tools(objects)
    sh("as", "--64", "-I", HERE.parent / "src", "-o", tmp / "stub.o", HERE / "serve_stub.s")
    parts = []
    emulated = ("macos", "darwin_emu") if (objects / "darwin_emu.o").exists() else ()    # build/macemu
    for name in OBJECTS + emulated:
        source = objects / f"{name}.o"
        if name == "zzio" and not source.exists():          # the port has it in its io.s
            continue
        change = {"chat": ["--weaken-symbol=now_ms"],           # the driver has the clock, for all of them
                  "zzdoor": ["--redefine-sym", "now_ms=door_ms"],         # and a second one, for the door alone
                  "zpark": ["--globalize-symbol=park_age"]}.get(name, [])
        sh("objcopy", *change, source, tmp / f"{name}.o")
        parts.append(tmp / f"{name}.o")
    if driver:
        sh("as", "--64", "-I", HERE.parent / "src", "-o", tmp / "driver.o", HERE / f"{driver}.s")
        parts[:0] = ["-e", "prompt_start", tmp / "driver.o"]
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


def chunk(made, delta, finish="null", name=""):
    return (f'data: {{"id":"{name}","object":"chat.completion.chunk","created":{made},'
            f'"model":"qwen4-35b-a3b","choices":[{{"index":0,"delta":{{{delta}}},"finish_reason":{finish}}}]}}\n\n')


def plain(made, text, n_ids, cached, name, finish="length", n=None):
    body = (f'{{"id":"{name}","object":"chat.completion","created":{made},"model":"qwen4-35b-a3b",'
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
                         '"owned_by":"inferasm"}]}')


def streamed(made, text, n_ids, cached, early, name):
    def one(delta, finish="null"):
        return chunk(made, delta, finish, name)
    return HEAD + (one("") * early + one('"role":"assistant","content":""')
                   + "".join(one(f'"content":"{c}"') for c in text) + one("", '"length"')
                   + f'data: {{"id":"{name}","object":"chat.completion.chunk","created":{made},'
                     f'"model":"qwen4-35b-a3b","choices":[],{usage(n_ids, len(text), cached)}}}\n\n'
                     "data: [DONE]\n\n").encode()


# ---- the program and its clients ----

class Server:
    started = []                                # their processes: none outlives this program

    def __init__(self, program, delay_ms, ka_ms=0, speed=1, save=None, kept=None, seconds=0, script=None, before=(),
                 most=0, out=None, room=0, at_once=2, door=1):
        """out: a shell redirection of standard output, which is then not read (no passes).
        room: park_most of zpark.s, the tokens all kept conversations have memory for, 0 = as built.
        at_once: the option -R, requests computed at a time; 0 = not given, which is 4.  The cases that are about
        two fibers, one of them the first, ask for two; those of four are in `four` and what follows it.
        door: the speed of the clock by which the door lets silent connections go."""
        self.text, self.err = [], []
        for _ in range(20):
            with socket.socket() as s:
                s.bind(("127.0.0.1", 0))
                self.port = s.getsockname()[1]
            words = [program, self.port, int(delay_ms * 1000), ka_ms * speed, speed, save or "-", kept or "-", seconds,
                     script or "-", most, room, at_once, door]
            if out:
                words = ["sh", "-c", 'exec "$0" "$@" ' + out] + words
            self.p = subprocess.Popen([*before, *(str(w) for w in words)], stderr=subprocess.PIPE,
                                      stdout=subprocess.DEVNULL if out else subprocess.PIPE,
                                      restore_signals=False)     # (SIGXFSZ ignored: saving)
            Server.started.append(self.p)
            if out:
                if self.listens():
                    break
                self.p.wait()
                continue
            late = threading.Timer(20, self.p.kill)     # a line that never comes ends the program
            late.start()
            first = self.p.stdout.readline()
            while first and b"listening" not in first:
                self.text.append(first.decode())        # what it says of the file of -k
                first = self.p.stdout.readline()
            if b"listening" in first:
                self.build = self.p.stdout.readline()   # the line behind it, before any request
            late.cancel()
            if b"listening" in first and self.build:
                break
            if self.p.wait() == -signal.SIGKILL:
                raise RuntimeError(f"the program does not say within 20 s where it listens and its build: {first}")
        else:
            # (not sys.exit: in the thread of a group that would end the thread and nothing else)
            raise RuntimeError("the program does not listen: " + self.p.stderr.read().decode())
        self.readers = [threading.Thread(target=self.follow, args=a, daemon=True)
                        for a in ((self.p.stdout, self.text), (self.p.stderr, self.err)) if a[0]]
        for r in self.readers:
            r.start()
        check(out or re.fullmatch(rb"inferasm: build [0-9a-f]{16}( \(macOS[^)]*\))?\n", self.build), "the build stands behind the line about the port",
              None if out else self.build)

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
            if line[0] not in "PJj":
                continue
            v = [int(x) for x in line.split()[1:]]
            k = (len(v) - 3) // 2
            found.append((v[0], v[1], v[2], tuple(v[3:3 + k]), tuple(v[3 + k:])))
        return found

    def wait(self, ready, what, limit=15):
        end = time.time() + limit * SLOW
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
        self.t.join(limit * SLOW)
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
        made, found, name = int(made.group(1)), int(found.group(1)), own_id(what, data)
        ok = cached(found) if callable(cached) else found == cached
        check(ok, f"{what}: cached_tokens", found)
        text = answer(self.ids, self.n)
        if self.stream:
            empty = data.count(chunk(made, "", name=name).encode())
            check(early is None or early(empty), f"{what}: chunks while the prompt was read", empty)
            want = streamed(made, text, len(self.ids), found, empty, name)
        else:
            want = plain(made, text, len(self.ids), found, name)
        check(data == want, f"{what}: the answer", data[:300] + b" ... instead of " + want[:300])


    def right_is(self, want, what):
        got = self.end()
        check(got == want, what, got)


names = set()                           # the ids of all answers of this run, of every server


def own_id(what, data):
    """The id of an answer: of the form it has to have, and no other answer's."""
    found = re.search(rb'"id":"(chatcmpl-[0-9a-f]{16})"', data)
    name = found.group(1).decode() if found else "none"
    check(found and name not in names, f"{what}: an id of its own", data[:200])
    names.add(name)
    return name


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
            (json.dumps({"stream": True, "messages": user("y" * MAX_CTX)}), refusal("400 Bad Request", *TOO_LONG))):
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
    # None early, by the time since the request: one that reaches this program late makes the time
    # to the next one shorter, not the engine's interval.
    check(len(times) > 3 and all(t > 0.28 * n for n, t in enumerate(times, 1)) and all(g < 0.60 for g in gaps[:4]),
          "a slow stream: a chunk every 300 ms", gaps)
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
        s.wait(lambda: len(s.log("inferasm: prompt ")) == 4, "giving way: a log line for each request", 3)
        for cached, shared, ms in s.log(r"prompt 90\d\d tokens \((\d+) cached of (\d+) shared\) in (\d+) ms"):
            check(int(cached) < 60 and int(shared) < 60 and int(ms) / 20 > began * 1000 - 300,
                  "giving way: the log line has the counts of the first start and the whole time",
                  (cached, shared, ms, began))
        # on one fiber: far in a long prompt, then a short request, then far in a long prompt
        where = ["".join("L" if p[1] >= 100 else "s" for p in s.passes() if p[0] == fiber) for fiber in (0, 1)]
        check(any(re.search("Ls+L", w) for w in where), "giving way: it happened", where)
        for i in range(12):                          # every buffer is used again
            Client(s, user(words(20 + i, 40)), 3, i % 2).right(f"giving way: request {i} after it",
                                                               lambda c: c < 60, lambda e: e == 0)
        check(len(os.listdir(save)) == 32, "giving way: the requests after it are saved", len(os.listdir(save)))
        s.stop("giving way")


def turns(s, fiber=0, since=0):
    """How often a fiber went from far in a long prompt to a short request."""
    where = "".join("L" if p[1] >= 200 else "s" for p in s.passes(since) if p[0] == fiber)
    return len(re.findall("L(?=s)", where))


def budget(s, n, left=8, step=256):
    """-> how often the first fiber gave way with a prompt of n tokens when y_left (zserve.s) had left it nothing, and
    what is left: each time costs one, but the last one stays for as long as a slice ends step tokens beyond all before it."""
    far, end, late = 0, 0, 0
    for p in s.passes():
        if p[0]:
            continue
        if p[1] >= 200:                 # (as in turns: far in the long prompt)
            end = p[1] + p[2]
        elif end >= n:                  # (it was read to its end: the next request)
            break
        elif end:
            late += left == 0
            on, end = end - far, 0
            left = max(left - 1, 1 if on >= step else 0)
            far += max(on, 0)
    return late, left


def gives_way_on(program):
    """The clock 200 times as fast (slices of 50, 150 and from the eighth on 300 ms), and short
    requests one after the other while two long prompts are read.  The one on the first fiber gives way
    until its end, far more often than eight times, and reads nothing twice.  With room for 5,000
    tokens it is not kept when it gives way: then that has an end, or it would never get its answer."""
    # The second body is made before the first is read, which a busy machine else ends first.  One so busy that
    # a slice reads no 256 tokens ends the giving way at eight, as it should: then once more, twice at the most.
    beside = json.dumps({"messages": user(words(13, 200000)), "max_tokens": 5, "temperature": 0, "pad": PAD})
    n, slow = 24000, True
    for room, turn in ((0, 1), (0, 2), (0, 3), (5000, 1)):
        if not (room or slow):
            continue
        what = f"giving way on, room {room}"
        s = Server(program, 5, 200, 200, room=room)
        other = Client(s, user(words(12, n)), 4, True, PAD)
        s.wait(lambda: s.text, f"{what}: the first pass")
        a = Client(s, None, body=beside)
        s.wait(lambda: len({p[0] for p in s.passes()}) == 2, f"{what}: both fibers read")
        took, i = [], 0
        while other.t.is_alive() and not (room and budget(s, n)[0]) and i < 100:
            short = Client(s, user(f"short {i}"), 3)
            short.right(f"{what}: short request {i}", lambda c: c < 60)
            took.append(short.took)
            i += 1
        count, (late, left) = turns(s), budget(s, n)
        other.right(f"{what}: the long one", lambda c: c < 60)
        slow = not room and left == 0 and turn < 3
        if room:
            # (How many slices it takes to the 5,000 tokens is a matter of the machine's speed.)
            check(count >= 3 and not late, f"{what}: it stops giving way when it does not get on", (count, late))
        elif not slow:
            check(count >= 12, f"{what}: it gave way more than eight times", (count, late, left, turn))
            check(len(took) > 4 and sorted(took[:-1])[len(took) * 3 // 4 - 1] < 1.2, f"{what}: the short ones do not wait for its end", took)
            read = sum(p[2] for p in s.passes() if p[0] == 0)
            check(read < n + 200 * len(took) + 1000, f"{what}: nothing is read twice", (read, len(took)))
        a.leave()
        s.stop(what)
    # Two with the same beginning: the first gives way, the other goes on from what it had read and gets
    # ahead, and the first waits for it.  To give way during that wait costs it nothing, so
    # afterwards it still lets short ones pass.
    what = "giving way on, the same beginning"
    s = Server(program, 5, 200, 200)
    common = words(14, 48000)
    a = Client(s, user(common + words(15, 16000)), 4, True, PAD)
    s.wait(lambda: s.text, f"{what}: the first pass")
    b = Client(s, user(common + words(16, 90000)), 4, pad=PAD)
    took, i = [], 0
    while a.t.is_alive() and i < 150:
        short = Client(s, user(f"short {i}"), 3)
        short.right(f"{what}: short request {i}", lambda c: c < 60)
        took.append(short.took)
        i += 1
    a.right(f"{what}: the first", lambda c: c < 60)
    check(len(took) > 12, f"{what}: short ones passed until its end", len(took))
    check(max(took[:-1]) < 2, f"{what}: none waits for its end", [round(t, 2) for t in took])
    b.leave()
    s.stop(what)


def gives_way_again(program):
    """Four long prompts one after the other on the first fiber, the clock 200 times as fast.  The next one in
    a buffer starts with nothing of the one before it, so each gives way far more often than eight times
    (without that one that gets a used buffer does it eight times); and from the eighth on not before 60 s of this
    clock, 0.3 s here, have passed.  A slow machine makes the first more likely and the second no less."""
    beside = json.dumps({"messages": user(words(129, 262000)), "max_tokens": 5, "pad": PAD})    # (made before the
    s = Server(program, 5, 200, 200)                                    # first one is read, which takes 0.6 s alone)
    a = None
    for k in range(4):
        before = len(s.text)
        other = Client(s, user(words(130 + k, 16000)), 4, True, PAD)
        if not a:
            s.wait(lambda: s.text, "giving way again: the first pass")
            a = Client(s, None, body=beside)
            s.wait(lambda: len({p[0] for p in s.passes()}) == 2, "giving way again: both fibers read")

        def shorts(who):
            i = 0
            while other.t.is_alive() and i < 100:
                Client(s, user(f"short {k} {who} {i}"), 3).right(f"giving way again: short request {k} {who} {i}",
                                                                 lambda c: c < 60)
                i += 1
        three = [threading.Thread(target=shorts, args=(who,), daemon=True) for who in range(3)]
        for t in three:                              # so that one waits at every end of a slice, however late the
            t.start()                                # next one is sent
        other.right(f"giving way again: the long one {k}", lambda c: c < 60)
        for t in three:
            t.join()
        count = turns(s, since=before)
        check(count >= 12, f"giving way again: the long one {k} gave way more than eight times", count)
        check(other.took > (count - 8) * 0.3, f"giving way again: the long one {k} has slices of 60 s", (count, other.took))
        check(a.t.is_alive(), f"giving way again: the other fiber was busy with the long one {k}")
    a.leave()
    s.stop("giving way again")


def slice_after_wait(program):
    """The clock 20 times as fast, a slice of 10 s takes 0.5 s.  A long prompt on the first fiber waits
    longer than that for the other one's reading.  Its slice begins behind the wait: a short request
    that comes then lets it read for 0.5 s first."""
    s = Server(program, 20, 0, 20)
    common = words(140, 9000)
    talk = Client(s, user(words(141, 300)), 60)      # keeps the first fiber until the reader is on the second
    s.wait(lambda: s.text, "a slice after a wait: the first pass")
    reader = Client(s, user(common + words(142, 12000)), 2, pad=PAD)
    s.wait(lambda: any(p[0] == 1 for p in s.passes()), "a slice after a wait: the reader reads")
    talk.right("a slice after a wait: the first fiber's", lambda c: c < 60)
    waiter = Client(s, user(common + words(143, 9000)), 2, pad=PAD)
    s.wait(lambda: s.log("went on from"), "a slice after a wait: the wait ends")
    waited = int(s.log(r"after a wait of (\d+) ms")[0]) if s.log("went on from") else 0
    check(waited > 10000, "a slice after a wait: it was longer than a slice", waited)
    short = Client(s, user("quick"), 2)
    short.right("a slice after a wait: the short request", lambda c: c < 60)
    check(short.took > 0.4, "a slice after a wait: the one that waited reads first", short.took)
    check(waiter.t.is_alive() and reader.t.is_alive(), "a slice after a wait: the short one is answered meanwhile")
    waiter.right("a slice after a wait: the one that waited", lambda c: c >= 8800)
    reader.leave()
    s.stop("a slice after a wait")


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
        check(batches.count(BATCH) > 40 * 128 // BATCH, "twice: the first reads in whole batches while the second waits", batches)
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
    lines = len(s.log("inferasm: prompt "))
    b.leave()
    s.wait(lambda: len(s.log("inferasm: prompt ")) > lines, "second cut: its log line", 1)
    check(a.t.is_alive(), "second cut: it ends while the first still reads")
    check(s.log(r"prompt 60\d\d tokens \(0 cached of 0 shared\) in \d+ ms; generated 0"),
          "second cut: its counts", s.err[-3:])
    a.right("second cut: the first", lambda c: c < 60)
    s.stop("cut")


def waiting(program, common, what, room=0):
    """The reader is on the second fiber and the request that waits on the first, with the end
    of another conversation as its current sequence and four kept ones.  http.s's clock is 20
    times as fast, so the one that waits gives way to a short request after 0.5 s.
    -> the server, the reader, the one that waits, the conversation on the first fiber."""
    s = Server(program, 20, 0, 20, room=room)
    talks = [user(words(80 + i, 600)) for i in range(5)]
    for i, m in enumerate(talks):
        Client(s, m, 2).right(f"{what}: conversation {i}", lambda c: c < 60)
    talk = talks[4] + [{"role": "assistant", "content": answer(tokens(talks[4]), 2)}] + user("more")
    first = Client(s, talk, 60)
    n = len(s.text)
    s.wait(lambda: len(s.text) > n + 3, f"{what}: the first fiber generates")
    reader = Client(s, user(common + "reader" + "r" * (BATCH - 128)), 6, pad=PAD)      # (as many batches left in both builds)
    s.wait(lambda: any(p[0] == 1 for p in s.passes()), f"{what}: the second fiber reads")
    first.right(f"{what}: the conversation on the first fiber", lambda c: c > 500)
    kept = s.passes()[-1][3:]
    check(all(kept[0]), f"{what}: four sequences are kept", kept)
    waiter = Client(s, user(common + "waiter"), 6, True, PAD)
    time.sleep(0.3)
    n = len(s.text)
    s.wait(lambda: len(s.text) > n + 8, f"{what}: the reader goes on")
    seen = s.passes(n)
    check(all(p[0] == 1 and p[2] == BATCH for p in seen if p[2] > 16), f"{what}: only the reader runs", seen)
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
    s.wait(lambda: len(s.log("inferasm: prompt ")) >= 9, "waiting: the log lines", 3)
    check(len(s.log("inferasm: prompt ")) == 9, "waiting: one log line a request, none for giving way", s.err)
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


def copy_needs_room(program):
    """The same where the kept ones and the copy are more than there is memory for: the oldest
    kept ones give way for the copy, the newer ones stay, and every answer is as before."""
    s, reader, waiter, talk = waiting(program, words(71, 5000), "room", 6500)
    before = [n for n in s.passes()[-1][3] if n]
    n = len(s.text)
    waiter.right("room: the one that waited", lambda c: c >= 4800)
    copied = [int(x) for x in s.log(r"went on from (\d+) tokens")]
    seen = s.passes(n)                              # the first pass behind the copy, and all of them
    after = next(([k for k in p[3] if k] for p in seen if p[0] == 0 and p[1] in copied), [])
    reader.right("room: the reader", lambda c: c < 60)
    check(len(before) == 4 and 1 <= len(after) < 4 and len(copied) == 1 and sum(after) + copied[0] <= 6500
          and all(sum(p[3]) <= 6500 for p in seen),
          "room: kept ones gave way for the copy, and not all", (before, after, copied))
    Client(s, talk + user("again"), 3).right("room: the newest conversation is still there", lambda c: c > 680)
    Client(s, user(words(80, 600)), 2).right("room: the oldest is read again", lambda c: c < 60)
    s.stop("room")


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


def rounds(s, since=0):
    """The passes for several requests -> the set of fibers of each."""
    found = []
    for line in s.text[since:]:
        if line[0] in "Jj":
            if line[0] == "J":
                found.append(set())
            if found:
                found[-1].add(int(line.split()[1]))
    return found


def four(program):
    """Four requests at a time, as built (no -R): they generate in passes for all four, a fifth waits and
    hears of it, and starts when one of them has ended."""
    s = Server(program, 5, 100, at_once=0)
    n = len(s.text)
    all4 = [Client(s, user(words(300 + i, 100 + 90 * i)), 400, i % 2 == 1) for i in range(4)]
    s.wait(lambda: {0, 1, 2, 3} in rounds(s, n), "four: a pass for all four")
    fifth = Client(s, user(words(310, 200)), 5, True)
    s.wait(lambda: len(fifth.beats()) >= 2, "four: the fifth hears that it waits", 3)
    check(all(c.t.is_alive() for c in all4), "four: all of them still run while the fifth waits")
    for i, c in enumerate(all4):
        c.right(f"four: request {i}", lambda c: c < 60)
    fifth.right("four: the fifth", lambda c: c < 60, lambda e: e >= 2)
    made = [len(r) for r in rounds(s, n)]
    # (between a request's last pass and the fifth's first ones there are three)
    runs = "".join(map(str, made)).split("4" * 100)
    check(len(runs) > 1, "four: every pass is for all four while all four generate", made)
    # Each leaves in turn: the others go on, and a request finds the fiber that is free.
    many = [Client(s, user(f"leaving {i}"), 100000) for i in range(4)]
    n = len(s.text)
    s.wait(lambda: {0, 1, 2, 3} in rounds(s, n), "four, leaving: all generate")
    for i, c in enumerate(many):
        c.leave()
        Client(s, user(f"instead of {i}"), 20).right(f"four, leaving: a request in the place of {i}", lambda c: c < 60)
        check(all(o.t.is_alive() for o in many[i + 1:]), f"four, leaving: the others go on behind {i}")
    s.stop("four")
    # As many as -R says and no more.
    for most in (1, 3):
        s = Server(program, 5, at_once=most)
        some = [Client(s, user(words(320 + i, 200)), 60) for i in range(5)]
        for i, c in enumerate(some):
            c.right(f"-R {most}: request {i}", lambda c: c < 60)
        used = {p[0] for p in s.passes()}
        check(used == set(range(most)), f"-R {most}: so many run", used)
        s.stop(f"-R {most}")


def four_in_turn(program):
    """Long prompts are read in rounds, a batch each, and who generates has its passes in between."""
    s = Server(program, 3, at_once=4)
    talk = Client(s, user("talk"), 100000)
    s.wait(lambda: len(s.text) > 5, "in turn: one generates")
    n = len(s.text)
    long = [Client(s, user(words(330 + i, 5000)), 8) for i in range(3)]
    for i, c in enumerate(long):
        c.right(f"in turn: long prompt {i}", lambda c: c < 60)
    talk.leave()
    seen = s.passes(n)
    first = next(i for i, p in enumerate(seen) if {q[0] for q in seen[:i] if q[2] > 16} == {1, 2, 3})
    last = max(i for i, p in enumerate(seen) if p[2] > 16)
    order = [p[0] for p in seen[first:last] if p[2] > 16]
    read = [order[i:i + 3] for i in range(0, 60, 3)]
    check(all(len(set(r)) == 3 for r in read), "in turn: a batch for each of the three in every round", order[:30])
    waits = [0]                                     # batches of prompts between two passes of the one that generates
    for p in seen[first:last]:
        waits = waits + [0] if p[0] == 0 else waits[:-1] + [waits[-1] + 1]
    check(max(waits) <= 3, "in turn: one that generates waits for one round at most", max(waits))
    s.stop("in turn")


def four_alike(program):
    """The same long beginning four times at once: it is read once, whoever reads it, also when the reader's
    client leaves in the middle: another one goes on from what was read, and the rest wait for that one."""
    for leaves in (False, True):
        what = "four alike" + (", the reader leaves" if leaves else "")
        common = words(340 + leaves, 6000)
        s = Server(program, 20, 200, at_once=4)
        a = Client(s, user(common + "reader"), 6)
        s.wait(lambda: len(s.text) > 5, f"{what}: the first one reads")
        rest = [Client(s, user(common + words(345 + i, 300)), 6, i == 1) for i in range(3)]
        if leaves:
            s.wait(lambda: sum(p[2] for p in s.passes()) > 3000, f"{what}: half is read")
            a.leave()
        else:
            a.right(f"{what}: the reader", 0)
        for i, c in enumerate(rest):
            c.right(f"{what}: request {i}", lambda c: c >= 2500 if leaves else c >= 5800)
        check(total(s) < 6100 + 3 * 700, f"{what}: the common part is read once", total(s))
        s.stop(what)
    # What one that generates has already is copied, from the one of several that has the most of it.
    s = Server(program, 5, at_once=4)
    common = words(348, 4000)
    a = Client(s, user(common[:1500] + "short"), 100000)
    s.wait(lambda: len(s.text) > 20, "the most of it: the first generates")
    b = Client(s, user(common + "long"), 100000)
    n = len(s.text)
    s.wait(lambda: rounds(s, n), "the most of it: both generate")
    c = Client(s, user(common + "both"), 6)
    c.right("the most of it: the third", lambda c: c >= 3800)
    leave((a, b))
    s.stop("the most of it")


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


def four_mixed(program):
    """As mixed, with four requests at a time and seven clients."""
    s = mix(program, 4, 7, "four mixed", 120)
    check(max((len(r) for r in rounds(s)), default=0) == 4, "four mixed: there are passes for all four")
    s.stop("four mixed")


def mix(program, at_once, clients, what, longest=11):
    """So many clients at once with requests drawn from a fixed seed: beginnings they share in
    part, short and long, streams or not, some that leave: every answer that is waited for is
    the right one.  -> the server"""
    s = Server(program, 3, 60, 100, at_once=at_once)
    bases = [words(100 + i, 5000) for i in range(3)]

    def client(seed):
        r = random.Random(seed)
        for i in range(30):
            if r.random() < 0.3:
                m, pad = user(f"short {r.randrange(6)}"), ""
            else:
                m = user(bases[r.randrange(3)][:r.choice((700, 2600, 5000, 5000))] + r.choice(("", "a", "b", "c" * 300)))
                pad = r.choice(("", PAD))
            c = Client(s, m, r.randrange(1, longest + 1), r.random() < 0.5, pad)
            if r.random() < 0.25:
                time.sleep(r.random() * 0.2)
                c.leave()
            else:
                c.right(f"{what}: request {i} of client {seed}", lambda n: 0 <= n <= len(c.ids))
    clients = [threading.Thread(target=client, args=(seed,)) for seed in range(clients)]
    for t in clients:
        t.start()
    for t in clients:
        t.join()
    check(len(s.log("went on from")) > 0, f"{what}: a copy was made at least once")
    return s


def mixed(program):
    """The mix; then a stop signal while a request waits for another's reading."""
    mix(program, 2, 4, "mixed").stop("mixed")
    s, same = Server(program, 30), words(100, 5000)
    a = Client(s, user(same), 4)
    s.wait(lambda: len(s.text) > 3, "stop: the first runs")
    b = Client(s, user(same), 4)
    time.sleep(0.2)
    began = time.time()
    s.stop("stop")
    check(time.time() - began < 1, "stop: a request that waits does not hold the end up")
    a.end(2)
    b.end(2)


def kept_file(program):
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "kept.bin"
        said = "the file of kept conversations is not written"

        def state():
            f = path.stat()
            return f.st_ino, f.st_mtime_ns, f.st_size

        def lines(s, text):
            return sum(text in line for line in s.text)

        # An idle second: the file is written, and the stop leaves it as it is.
        s = Server(program, 0, kept=path, seconds=1)
        first = user(words(130, 700))
        Client(s, first, 6).right("the file: the first conversation", 0)
        s.wait(lambda: lines(s, "inferasm: kept 1 conversations"), "the file: written after an idle second", 10)
        before = state()
        s.stop("the file, idle")
        check(state() == before and lines(s, said) == 1 and lines(s, "inferasm: kept ") == 1,
              "the file: a stop after an idle writing leaves it as it is", (before, state(), s.text[-4:]))
        # The next server goes on from it.  A stop without a request leaves it too, ...
        s = Server(program, 0, kept=path, seconds=1)
        check(lines(s, "inferasm: read 1 kept conversations") == 1, "the file: read at the start", s.text)
        time.sleep(1.3)
        s.stop("the file, no request")
        check(state() == before and lines(s, said) == 1, "the file: a server without a request leaves it as it is", s.text[-4:])
        # ... and one that comes before the idle second is over writes it, also after a writing.
        s = Server(program, 0, kept=path, seconds=3)
        talk = first + [{"role": "assistant", "content": answer(tokens(first), 6)}] + user("go on")
        Client(s, talk, 4).right("the file: the conversation goes on", lambda c: c >= len(tokens(first)))
        s.wait(lambda: lines(s, "inferasm: kept 1 conversations"), "the file: written after the next idle second", 10)
        idle = state()
        check(idle != before, "the file: the idle writing makes it anew", idle)
        talk += [{"role": "assistant", "content": answer(tokens(talk), 4)}] + user("and on")
        Client(s, talk, 4).right("the file: a request after the writing", lambda c: c > 700)
        s.stop("the file, a request after the writing")
        check(state() != idle and lines(s, said) == 0 and lines(s, "inferasm: kept 1 conversations") == 2,
              "the file: a stop after a request writes it", (idle, state(), s.text[-4:]))
        check(os.listdir(tmp) == ["kept.bin"], "the file: no other file is left", os.listdir(tmp))
        path.unlink()

        # What both fibers leave after requests that share beginnings, part, are cut and come
        # back: every sequence of the file has tables that park_seq (zpark.s) lets pass.
        s = Server(program, 2, 60, 100, kept=path)
        bases = [words(140 + i, 1400) for i in range(3)]

        def client(seed):
            r = random.Random(seed)
            for i in range(25):
                base = bases[r.randrange(3)]
                m = user(base[:r.choice((300, 900, 1400, 1400))] + r.choice(("", "a", "b", "c" * 300)))
                if r.random() < 0.4:
                    m += [{"role": "assistant", "content": answer(tokens(m), 5)}] + user(f"turn {r.randrange(3)}")
                c = Client(s, m, 5, False, r.choice(("", PAD)))
                if r.random() < 0.2:
                    time.sleep(r.random() * 0.05)
                    c.leave()
                else:
                    c.right(f"the file: request {i} of client {seed}", lambda n: 0 <= n <= len(c.ids))
        clients = [threading.Thread(target=client, args=(200 + i,)) for i in range(4)]
        for t in clients:
            t.start()
        for t in clients:
            t.join()
        s.stop("the file, a mix")
        n = [int(x) for x in re.findall(r"inferasm: kept (\d+) conversations", "".join(s.text))]
        check(len(n) == 1 and n[0] >= 4, "the file: a mix leaves conversations", s.text[-4:])
        s = Server(program, 0, kept=path)
        check(lines(s, f"inferasm: read {min(n[0], 4)} kept conversations") == 1 and not s.log("left out"),
              "the file: what the engine writes is let pass", (s.text, s.err))
        for i, b in enumerate(bases):
            Client(s, user(b + "z"), 5).right(f"the file: beginning {i} after the start", lambda c: 0 <= c <= 1500)
        s.stop("the file, read")


# ---- what src/zreq.s does ----

def ask(s, text="hello", **more):
    """The document of an answer without stream, its first choice, and what differs in no way
    from one request to the next: all bytes but the id, the time and the cached tokens."""
    data = Client(s, None, body=json.dumps({"messages": user(text), **more})).end(60)
    head, _, body = data.partition(b"\r\n\r\n")
    check(head.startswith(b"HTTP/1.1 200 OK"), "a request that is answered", data[:200])
    own_id("a request", body)
    same = re.sub(rb'"(id|created|cached_tokens)":("[^"]*"|\d+)', b"", body)
    try:
        document = json.loads(body.decode(errors="replace"))
    except ValueError as e:
        check(False, "an answer is JSON", (e, body[:200]))
        document = {"choices": [{"message": {}, "finish_reason": None}], "usage": {}}
    return document, document["choices"][0], same


def logprobs(program):
    """Each token once and in order: with drafts that are right and drafts that are not; with an answer that was given before, which is
    expected the second time (zzwith.s); and in two and four requests at the same time.  The numbers themselves are
    T-LOGP's."""
    told, long, drawn = {}, "a longer one, with other tokens", {"temperature": 1.5, "top_k": 0, "seed": 7}
    s = Server(program, 0)
    for text in ("hello", long, "hello"):
        for wish in ({"temperature": 0}, drawn):
            bare = ask(s, text, max_tokens=60, **wish)[1]
            for top in (0, 3, 3):
                c = ask(s, text, max_tokens=60, logprobs=True, top_logprobs=top, **wish)[1]
                entries, what = c["logprobs"]["content"], f"logprobs: {text}, {wish}, {top}"
                check(c["message"] == bare["message"] and c["finish_reason"] == bare["finish_reason"], f"{what}: the answer is the one without", (c["message"], bare["message"]))
                # (Drawn tokens are bytes of any kind: those that are no text are as many U+FFFD here and there as the reader likes.)
                have, want = (re.sub("[^\0-\x7f]", "", t) for t in ("".join(e["token"] for e in entries), c["message"]["content"]))
                check(have == want and len(want) > 15, f"{what}: its tokens", (have, want))
                check(all(e["logprob"] <= 0 and len(e["top_logprobs"]) == top and (not top or e["top_logprobs"][0]["logprob"] >= e["logprob"]) for e in entries), f"{what}: numbers", entries)
                check(all(x["logprob"] > y["logprob"] or x["logprob"] == y["logprob"] and x["bytes"] < y["bytes"] for e in entries for x, y in zip(e["top_logprobs"], e["top_logprobs"][1:]) if len(x["bytes"]) == len(y["bytes"]) == 1),
                      f"{what}: of equal ones the first token first", entries)
                check(told.setdefault((text, wish["temperature"], top), entries) == entries, f"{what}: the same each time", entries)
    check(any(int(n) for n in re.findall(r"drafts accepted so far: (\d+)", "".join(s.err))), "logprobs: there were drafts", "".join(s.err)[-300:])
    clients = [(Client(s, None, body=json.dumps({"messages": user(t), "max_tokens": 60, "temperature": 0, "logprobs": True, "top_logprobs": 3})), t) for t in ("hello", long)]
    for c, t in clients:
        have = json.loads(c.end(60).partition(b"\r\n\r\n")[2])["choices"][0]["logprobs"]["content"]
        check(have == told[t, 0, 3], f"logprobs: two at the same time: {t}", have)
    # four at a time, one of them without the wish
    more = Server(program, 20, at_once=4)            # (slow enough for all four to be there, on a busy machine too)
    for k in range(4):
        four_of = [(t, w, None if n == k else n % 2 * 3) for n, (t, w) in enumerate((t, w) for t in ("hello", long) for w in ({"temperature": 0}, drawn))]
        clients = [Client(more, None, body=json.dumps({"messages": user(t), "max_tokens": 60, **w, **({} if top is None else {"logprobs": True, "top_logprobs": top})})) for t, w, top in four_of]
        for c, (t, w, top) in zip(clients, four_of):
            choice = json.loads(c.end(60).partition(b"\r\n\r\n")[2])["choices"][0]
            check("logprobs" not in choice if top is None else choice["logprobs"]["content"] == told[t, w["temperature"], top], f"logprobs: four at the same time, {k}: {t}, {w}, {top}", choice)
    check({0, 1, 2, 3} in rounds(more), "logprobs: four at a time did share passes")
    more.stop("logprobs, four")
    # A forbidden call: the logits behind the prompt are kept for the same prompt, and stay as the model gave them.
    first, never = {}, {"tools": [tool("f", "a", "a")], "tool_choice": "none"}
    for k, wish in enumerate(({}, never, never, never, {}, never)):
        c = ask(s, "the same prompt each time", max_tokens=6, temperature=0, logprobs=True, top_logprobs=20, **wish)[1]
        check(first.setdefault(0, c["logprobs"]) == c["logprobs"], f"logprobs: a forbidden call changes no number, {k}", (first[0]["content"][0], c["logprobs"]["content"][0]))
    s.stop("logprobs")


def tool(name, properties=(), required=()):
    return {"type": "function", "function": {"name": name, "parameters": {
        "type": "object", "properties": {p: {"type": "string"} for p in properties}, "required": list(required)}}}


def scripted(tmp, name, tokens):
    """A file of the tokens the model of the stub gives in every answer."""
    path = Path(tmp) / name
    path.write_bytes(struct.pack(f"<{len(tokens)}I", *tokens))
    return path


def call_of(name, value):
    return [TC, *f"\n<function={name}>\n<parameter=a>\n".encode(), *value, *b"\n</parameter>\n</function>\n", ETC]


def long_names(program):
    """Calls of tools whose names have up to 509 bytes, the most the table takes (511 as
    written, with the quotes), under the grammar."""
    common = "n" * 400
    with tempfile.TemporaryDirectory() as tmp:
        for i, (name, others) in enumerate((
                ("s" * 255, []), ("s" * 256, []), (words(200, 300), ["f"]), (words(201, 509), []),
                (common + "b" * 60, [common + "a" * 60, common + "b" * 59, common]),
                ("y" + "q" * 299, ["x" + "q" * 299]))):
            tools = [*(tool(n, "b", "b") for n in others), tool(name, "a", "a")]
            s = Server(program, 0, script=scripted(tmp, f"{i}", call_of(name, b"some text")))
            for more in ({}, {"tool_choice": "required"},
                         {"tool_choice": {"type": "function", "function": {"name": name}}},
                         {"temperature": 0}):
                _, choice, _ = ask(s, tools=tools, max_tokens=700, **{"top_k": 1, **more})
                calls = choice["message"].get("tool_calls") or [{"function": {}}]
                check(len(calls) == 1 and calls[0]["function"] == {"name": name, "arguments": '{"a":"some text"}'}
                      and choice["finish_reason"] == "tool_calls",
                      f"a tool name of {len(name)} bytes, {more}", choice)
            s.stop("long names")
        # The model wants another byte in the middle of the name: the grammar holds it to the name.
        name = words(202, 480)
        script = call_of(name, b"v")
        script[1 + len("\n<function=") + 450] = ord("!")
        s = Server(program, 0, script=scripted(tmp, "held", script))
        _, choice, _ = ask(s, tools=[tool("f"), tool(name, "a", "a")], temperature=0, max_tokens=700)
        got = (choice["message"].get("tool_calls") or [{"function": {}}])[0]["function"].get("name")
        check(got == name, "a long tool name is held to the list behind byte 255", choice)
        s.stop("long names")


def too_many(program):
    """Tool lists at the limits of the table and beyond them."""
    line = r"inferasm: the tool list does not fit, .*: (\d+) whole tools, (\d+) parameters and (\d+) bytes of names were in when it was full, (\d+) tools were left\n"
    few = [tool(f"tool{i:03}") for i in range(256)]
    p64 = [f"p{i:02}" for i in range(64)]
    wide = [tool(f"tool{i:03}", p64) for i in range(32)]
    big = [tool(f"{i:03}" + "n" * 497) for i in range(131)]     # 65,500 bytes
    cases = (("256 tools", few, None),
             ("257 tools", few + [tool("one"), tool("two")], (256, 0, 256 * 7, 2)),
             ("2048 parameters", wide, None),
             ("2049 parameters", wide + [tool("more", ["p"])], (32, 2048, 32 * 7 + 2048 * 3 + 4, 1)),
             ("65 parameters in a tool", [tool("f"), tool("g", p64 + ["q"]), tool("h")], (1, 64, 2 + 64 * 3, 2)),
             ("names of 65,500 bytes", big, None),
             ("names of 65,540 bytes", big + [tool("n" * 40)], (131, 0, 65500, 1)),
             ("a name of 509 bytes", [tool("n" * 509)], None),
             ("a name of 510 bytes", [tool("n" * 510)], (0, 0, 0, 1)),
             ("a parameter of 247 bytes", [tool("f", ["n" * 247])], None),
             ("a parameter of 248 bytes", [tool("f", ["n" * 248])], (0, 0, 1, 1)))
    s = Server(program, 0)
    for what, tools, want in cases:
        n = len(s.err)
        document, choice, _ = ask(s, what, tools=tools, max_tokens=5, temperature=0)
        s.wait(lambda: any("inferasm: prompt" in x for x in s.err[n:]), f"{what}: the log line", 5)
        got = re.findall(line, "".join(s.err[n:]))
        check(got == ([tuple(str(v) for v in want)] if want else []), f"{what}: the line on stderr", s.err[n:])
        check(re.fullmatch("[a-z]{5}", choice["message"].get("content") or ""), f"{what}: it is answered", choice)
    s.stop("too many tools")
    types = r"inferasm: the calls of this answer are held to the types only, .*\n"
    odd = {"type": "function", "function": {"name": "f", "parameters": {"type": "object", "properties": {"a": {"$ref": "#/no"}}}}}
    for tools, line in ((few + [tool("one")], line), ([odd], types)):
        s = Server(program, 20, 0, 20)                   # one that gives way: one line all the same
        a = Client(s, None, body=json.dumps({"messages": user(words(210, 3000)), "pad": PAD, "max_tokens": 3,
                                             "tools": tools}))
        s.wait(lambda: len(s.text) > 3, "a list that does not fit: the long request runs")
        b = Client(s, user(words(211, 14000)), 3, pad=PAD)
        s.wait(lambda: len({p[0] for p in s.passes()}) == 2, "a list that does not fit: both fibers read")
        Client(s, user("short"), 3).right("a list that does not fit: a short request", lambda c: c < 60)
        check(a.t.is_alive(), "a list that does not fit: the long request gave way")
        a.end(60)
        b.right("a list that does not fit: the other request", lambda c: c < 60)
        check(len(re.findall(line, "".join(s.err))) == 1, "a list that does not fit: one line a request", s.err)
        s.stop("too many tools")


def long_call(program):
    """The text of a tool call at the end of its buffer (1 MiB - 16 bytes, the last free)."""
    room = (1 << 20) - 17
    frame = len(call_of("f", b"")) - 2
    fits = room - frame
    line = r"inferasm: a tool call was cut after (\d+) bytes, the answer ends there\n"

    def value(n):
        return ([128 + i % 16 for i in range(n >> 12)] + [144 + i % 16 for i in range((n & 4095) >> 6)]
                + [ord("z")] * (n & 63))
    with tempfile.TemporaryDirectory() as tmp:
        for what, n, more, calls, finish in (
                ("the longest call", fits, [], 1, "tool_calls"),
                ("a call one byte too long", fits + 1, [], 1, "length"),
                ("a call far too long", fits + 300000, [], 1, "length"),
                ("a second call that is too long", 5, call_of("f", value(fits + 5000)), 2, "length")):
            s = Server(program, 0, script=scripted(tmp, "script", call_of("f", value(n)) + more))
            for stream in (False, True):
                name = f"{what}, {'stream' if stream else 'plain'}"
                body = {"messages": user(what), "tools": [tool("f", "a", "a")], "stream": stream, "temperature": 0}
                data = Client(s, None, body=json.dumps(body)).end(60)
                own_id(name, data)
                if stream:
                    parts = [json.loads(x[6:]) for x in data.decode().split("\n\n") if '"choices":[{' in x
                             for x in [x[x.index("data: "):]]]
                    got = [c for p in parts for c in p["choices"][0]["delta"].get("tool_calls", [])]
                    end = [p["choices"][0]["finish_reason"] for p in parts][-1]
                else:
                    choice = json.loads(data.partition(b"\r\n\r\n")[2])["choices"][0]
                    got, end = choice["message"].get("tool_calls", []), choice["finish_reason"]
                check(len(got) == calls and end == finish, f"{name}: calls and finish_reason", (len(got), end))
                texts = [json.loads(c["function"]["arguments"])["a"] for c in got]
                size = n if not more else fits + 5000
                want = "y" * (size & ~63) + "z" * (size & 63)
                if finish == "tool_calls":
                    check(texts == [want], f"{name}: the whole text", [len(t) for t in texts])
                elif texts:                          # cut: what fits, without a hole in it
                    check(want.startswith(texts[-1].rstrip("\n</parmetfunciovg>")) and len(texts[-1]) > room - 5000,
                          f"{name}: the text up to the cut", [len(t) for t in texts])
                    if more:
                        check(texts[0] == "z" * 5, f"{name}: the first call is whole", texts[0][:50])
            s.wait(lambda: len(s.log("inferasm: prompt ")) == 2, f"{what}: the log lines", 5)
            cuts = [int(x) for x in s.log(line)]
            check(len(cuts) == (2 if finish == "length" else 0) and all(room - 4096 < x <= room for x in cuts),
                  f"{what}: the line on stderr", s.err)
            for i in range(3 if finish == "length" else 0):     # nothing of the cut is left for the next
                body = {"messages": user(f"{what}, then {i}"), "tools": [tool("f", "a", "a")], "temperature": 0,
                        "max_tokens": 40}
                data = Client(s, None, body=json.dumps(body)).end(60)
                own_id(what, data)
                end = json.loads(data.partition(b"\r\n\r\n")[2])["choices"][0]["finish_reason"]
                check(end == "tool_calls", f"{what}: the requests behind it", end)
            s.stop("a long call")


def saved(directory):
    """What -L has saved: name -> the document and the ids."""
    found = {}
    for path in Path(directory).iterdir():
        found.setdefault(int(path.stem), {})[path.suffix] = path.read_bytes()
    return found


def saving(program):
    with tempfile.TemporaryDirectory() as tmp:
        where = Path(tmp, *("d" * 200 for _ in range(4)))
        where.mkdir(parents=True)

        def request(s, what, text):
            m = user(text)
            Client(s, m, 3).right(f"saving, {what}", lambda c: True)
            ids = tokens(m)
            return (json.dumps({"messages": m, "max_tokens": 3, "temperature": 0}).encode(),
                    struct.pack(f"<{len(ids)}I", *ids))

        def pairs(directory):
            return sorted((v.get(".json"), v.get(".ids")) for v in saved(directory).values())
        s = Server(program, 0, save=where)
        want = [request(s, "a long directory", words(220 + i, 50)) for i in range(20)]
        check(pairs(where) == sorted(want), "saving: a directory of 800 bytes and more", len(saved(where)))
        check(all(p.stat().st_mode & 0o777 == 0o600 for p in where.iterdir()), "saving: only the owner may read")
        for p in where.iterdir():
            p.unlink()
        files = Path(f"/proc/{s.p.pid}/fd")
        s.wait(lambda: len(list(files.iterdir())) == 4, "saving: 0, 1, 2 and the listening socket", 5)
        for attempt in range(8):                     # the numbers of the next 900 ms are taken
            first = int(time.time() * 1000)
            taken = {where / f"{first + i}{('.json', '.ids')[i % 2]}" for i in range(900)}
            for p in taken:
                p.write_bytes(b"mine")
            pair = request(s, "names that are taken", f"taken {attempt}")
            free = [p for p in where.iterdir() if p not in taken]
            check(all(p.read_bytes() == b"mine" for p in taken), "saving: a file that is there stays as it is")
            check(sorted(p.suffix for p in free) == [".ids", ".json"] and len({p.stem for p in free}) == 1
                  and tuple(sorted((p.read_bytes() for p in free), key=lambda b: b[:1] != b"{")) == pair,
                  "saving: the request gets a free name", free)
            met = {int(p.stem) for p in free} == {first + 900}
            for p in where.iterdir():
                p.unlink()
            if met:
                break
        check(met, "saving: a request came while the names were taken")
        for ahead in (1, 4, 16, 64):                 # and those of five seconds: none is found
            first = int((time.time() + ahead) * 1000)    # they begin when the files are there, however long that takes
            for i in range(5000):
                (where / f"{first + i}.json").write_bytes(b"mine")
            left = first / 1000 - time.time()
            if left > 0:
                break
            for p in where.iterdir():
                p.unlink()
        check(left > 0, "saving: the files of the taken names are written in time")
        time.sleep(max(left, 0) + 0.01)
        request(s, "no free name", "no free name")
        s.wait(lambda: s.log(r"cannot save the request to \S+/\d+\.json \(error 17\)\n"), "saving: no free name is told", 3)
        check(len(list(where.iterdir())) == 5000, "saving: no free name, no file")
        for p in where.iterdir():
            p.unlink()
        for what, text, suffix in (("the document", words(230, 5000), "json"), ("the ids", words(231, 1200), "ids")):
            resource.prlimit(s.p.pid, resource.RLIMIT_FSIZE, (3000, resource.RLIM_INFINITY))
            request(s, f"no room for {what}", text)
            s.wait(lambda: s.log(rf"inferasm: cannot save the request to {where}/\d+\.{suffix} \(error 27\)\n"),
                   f"saving: no room for {what} is told", 3)
            check(not list(where.iterdir()), f"saving: no room for {what}, no half of a pair", list(where.iterdir()))
            resource.prlimit(s.p.pid, resource.RLIMIT_FSIZE, (resource.RLIM_INFINITY, resource.RLIM_INFINITY))
        s.wait(lambda: len(list(files.iterdir())) == 4, "saving: no file stays open", 5)
        want = request(s, "room again", "room again")
        check(pairs(where) == [want], "saving: with room again")
        check(len(s.log("cannot save")) == 3, "saving: a line for each that failed", s.err)
        s.stop("saving")
        for what, directory, error in (("no such directory", Path(tmp) / "none", 2), ("a name too long", "/" + "e" * 5000, 36)):
            s = Server(program, 0, save=directory)
            request(s, what, what)
            s.wait(lambda: s.log(rf"inferasm: cannot save the request to /\S+ \(error {error}\)\n"), f"saving: {what} is told", 3)
            s.stop("saving")


# What a build before src/zreq.s answered to user("hello") with 12 tokens, temperature 1 and
# these settings: a seed draws what it drew then.
SEEDED = (
    ({"seed": 1}, "b\x04\n\x07\t\n\x0e\x05\x08\x0es\x0c"),
    ({"seed": 2, "top_k": 5}, "bd\0o\x01\x03\x03jax\x03\0"),
    ({"seed": -3, "top_p": 0.5}, "\x01\x07\x02\x08\x02i\x04\x03\x06\x01\x05\x04"),
    ({"seed": 4, "top_k": 60, "top_p": 1, "temperature": 0.7}, "\x04\x1e\x1e\x13\x01\x0f\x06\x1b!#+6"),
    ({"seed": 123456789012, "min_p": 0.3, "top_p": 1}, "\x04\x03\x03\x12\x12\x05a\x07\x12p\x0b\x06"),
    ({"seed": 1e18, "temperature": 0.4}, "\x04\tn\x11p\x0b\t\n\0atn"))


def chance(program):
    """The random numbers of a request, and settings outside their range."""
    s = Server(program, 0)
    free = {"max_tokens": 12, "top_k": 256, "top_p": 1}
    drawn = [ask(s, **free)[2] for _ in range(4)]
    for settings, want in SEEDED:
        for _ in range(2):                           # (the second behind other draws)
            got = ask(s, **{"max_tokens": 12, "temperature": 1, **settings})[1]["message"].get("content")
            check(got == want, f"chance: the draw of {settings}", (got, want))
            ask(s, **free)
    s.stop("chance")
    s = Server(program, 0)                           # another server
    drawn += [ask(s, **free)[2] for _ in range(4)]
    s.stop("chance")
    for _ in range(2):                               # and two that cannot read /dev/urandom
        if not shutil.which("strace"):
            print("T-STUB: no strace: a server without /dev/urandom is not checked")
            break
        with tempfile.TemporaryDirectory() as tmp:
            trace = Path(tmp) / "trace"
            s = Server(program, 0, before=("strace", "-o", trace, "-P", "/dev/urandom",
                                                 "-e", "trace=open,openat", "-e", "inject=open,openat:error=ENOENT"))
            drawn += [ask(s, **free)[2] for _ in range(4)]
            for c in Path(f"/proc/{s.p.pid}/task/{s.p.pid}/children").read_text().split():
                os.kill(int(c), signal.SIGTERM)      # (strace does not hand on a signal it gets)
            s.p.wait(10)
            tried = trace.read_text().count('"/dev/urandom"')
            check(tried == 1, "chance: /dev/urandom is asked once", trace.read_text()[:300])
    check(len(set(drawn)) == len(drawn), "chance: no two requests without a seed draw the same", drawn)

    s = Server(program, 0)
    ids = tokens(user("hello"))
    seed = {"max_tokens": 12, "seed": 11}
    huge, less = "1e999", "-1e999"

    def raw(settings):
        """The answer to settings written as they are (JSON has no infinity, but 1e999)."""
        body = json.dumps({"messages": user("hello"), "@": 0}).replace(
            '"@": 0', ", ".join(f'"{k}": {v}' for k, v in settings.items()))
        data = Client(s, None, body=body).end(60)
        check(data.startswith(b"HTTP/1.1 200 OK"), f"range: {settings} is answered", data[:200])
        return data

    def text(data):
        return re.search(rb'"content":"((?:[^"\\]|\\.)*)"', data).group(1)
    best = answer(ids, 12).encode()
    wide = {"temperature": 1, "top_k": 256, "top_p": 1, "min_p": 0}
    for name, values, same in (
            ("temperature", (0, -1, less, "1e-60"), best), ("top_p", (0, -1, less), best), ("min_p", (2, huge), best),
            ("top_k", (1, 1.9), best),
            ("top_p", (1, 2, huge), None), ("min_p", (0, -1, less), None),
            ("top_k", (256, 0, -5, 0.5, 257, "3e9", huge, less), None), ("temperature", ("1e30", huge), None)):
        got = {str(v): text(raw({**wide, **seed, name: v})) for v in values}
        want = same or got[str(values[0])]
        check(all(g == want for g in got.values()), f"range: {name}", (got, want))
        check(same or want != best, f"range: {name}: a draw", want)
    for v in (huge, less, "1e300", "-3", "1.5"):
        a, b = (text(raw({**wide, **seed, "seed": v})) for _ in range(2))
        check(a == b, f"range: seed {v}", (a, b))
    s.stop("range")
    with tempfile.TemporaryDirectory() as tmp:
        s = Server(program, 0, script=scripted(tmp, "script", b"it ends by itself"))
        for name in ("max_tokens", "max_completion_tokens"):
            for v, want, finish in ((0, "it ends by itself", "stop"), (-1, "it ends by itself", "stop"),
                                    (less, "it ends by itself", "stop"), (huge, "it ends by itself", "stop"),
                                    ("1e30", "it ends by itself", "stop"), (0.9, "it ends by itself", "stop"),
                                    (1, "i", "length"), (2.9, "it", "length")):
                choice = json.loads(raw({name: v, "temperature": 0}).partition(b"\r\n\r\n")[2])["choices"][0]
                check((choice["message"]["content"], choice["finish_reason"]) == (want, finish), f"range: {name} {v}", choice)
        s.stop("range")


def busy(s, what):
    """Two requests that generate until their clients leave, one on each fiber."""
    n = len(s.text)
    both = [Client(s, user(f"busy {i}"), 100000) for i in range(2)]
    s.wait(lambda: any(line[0] == "J" for line in s.text[n:]), f"{what}: both fibers generate")
    return both


def leave(clients):
    for c in clients:
        c.leave()


def with_prompt(program):
    """A short answer that comes with the last batch of its prompt (src/zzwith.s): a model that answers
    every request alike, but for a text with the byte 1, where the fourth token of its answer is another."""
    with tempfile.TemporaryDirectory() as tmp:
        say = list(b'{"k": "no"}')
        other = bytes(say[:3] + [say[3] ^ 1] + say[4:]).decode()
        say_text = bytes(say).decode()
        s = Server(program, 0, script=scripted(tmp, "say", say))

        def one(what, text, want, **more):
            """-> the passes of the request, and whether its last pass carried prompt and answer."""
            n, ids = len(s.text), len(tokens(user(text)))       # (n: the lines so far; only new ones are read)
            _, choice, _ = ask(s, text, max_tokens=40, **{"temperature": 0, **more})
            # (the lines of the passes come through a pipe: the answer may be here before them)
            s.wait(lambda: any(p[1] + p[2] >= ids + (len(want) if want else 1) for p in s.passes(n)), f"with the prompt: {what}: its passes")
            time.sleep(0.05)
            made = [(p[1], p[2]) for p in s.passes(n)]
            if want:
                check(choice["message"].get("content") == want and choice["finish_reason"] == "stop", f"with the prompt: {what}: the answer", choice)
            return made, any(p[0] < ids < p[0] + p[1] for p in made)

        first = [one(f"request {i}", words(900 + i, 20 + 11 * i), say_text) for i in range(14)]
        check(not any(f[1] for f in first[:5]) and first[5][1],
              "with the prompt: the first five answers are rounds of their own (three kept answers are not two in three lately), the sixth comes with its prompt",
              [f[1] for f in first])
        check(all(f[1] for f in first[9:]), "with the prompt: an answer that was expected often comes with its prompt", [f[1] for f in first])
        check(all(len([p for p in f[0] if p[0] == f[0][-1][0]]) == 1 for f in first[9:]), "with the prompt: in one batch", first[9:])
        # the same request again: the answer from the logits that were kept, without a pass
        for i in range(3):
            n = len(s.text)
            _, choice, _ = ask(s, words(913, 20 + 11 * 13), max_tokens=40, temperature=0)
            time.sleep(0.1)
            check(choice["message"].get("content") == say_text and choice["finish_reason"] == "stop" and not s.passes(n),
                  f"with the prompt: the same request again, {i}: the answer, and no pass", (choice, s.passes(n)))
        for i in range(2):                                  # with logprobs every token is chosen for the client, and noted: not from what is known
            for text in (words(913, 20 + 11 * 13), words(980 + i, 40)):
                _, choice, _ = ask(s, text, max_tokens=40, temperature=0, logprobs=True, top_logprobs=2)
                check("".join(e["token"] for e in choice["logprobs"]["content"]) == choice["message"]["content"] == say_text, f"with the prompt: logprobs, {i}", choice)
        made, with_it = one("the same request with tokens drawn", words(913, 20 + 11 * 13), None, temperature=1, seed=3)
        check(made, "with the prompt: the same request with tokens drawn: read again", made)
        one("and once more as it was", words(913, 20 + 11 * 13), say_text)
        # a text the model answers otherwise: the prompt's tokens stay (src/zzpart.s), and the tokens that are
        # known now, three drafts that were right and the model's own, are a batch of their own
        def sized(seed, n, mark):
            """A text with the mark in front whose prompt has n tokens (a byte is one)."""
            text = mark + words(seed, 30)
            return text + "x" * (n - len(tokens(user(text))))

        def wrong(what, text, want, then):
            """A request whose answer is not the expected one -> its passes from the batch with the prompt's end on."""
            n, ids = len(s.text), len(tokens(user(text)))
            made, with_it = one(what, text, want)
            if then:        # (its later batches may come through the pipe behind the answer)
                s.wait(lambda: len([p for p in s.passes(n) if p[1] >= ids]) >= len(then), f"with the prompt: {what}: its batches behind the prompt")
                made = [(p[1], p[2]) for p in s.passes(n)]
            at = [k for k, p in enumerate(made) if p[0] < ids < p[0] + p[1]]
            check(with_it and len(at) == 1 and made[at[0]][0] + made[at[0]][1] == ids + len(say) and made[at[0] + 1:at[0] + 1 + len(then)] ==
                  [(ids + a, b) for a, b in then] and not [p for p in made[at[0] + 1:] if p[0] < ids],
                  f"with the prompt: {what}: the prompt is not read again, and then the batches {then} behind it", (ids, made))
            return made[at[0]:] if at else []

        wrong("another answer", "\u0001" + words(950, 30), other, [(0, 4)])
        later = [one(f"after it, {i}", words(960 + i, 50), say_text) for i in range(5)]
        check(all(f[1] for f in later), "with the prompt: after one wrong guess the next answers come with their prompts", [f[1] for f in later])
        # the other answer is a kept one now: what is known begins it, and the rest of it are the drafts of the next batch
        made = wrong("the other answer again", "\u0001" + words(970, 30), other, [(0, len(say))])
        check(len(made) == 2, "with the prompt: the other answer again: two batches in all", made)
        n = len(s.text)                # and the same request once more: from the logits both batches left, without a pass
        _, choice, _ = ask(s, "\u0001" + words(970, 30), max_tokens=40, temperature=0)
        time.sleep(0.1)
        check(choice["message"].get("content") == other and choice["finish_reason"] == "stop" and not s.passes(n),
              "with the prompt: the other answer again, the same request once more: the answer, and no pass", (choice, s.passes(n)))
        def usual_again(seed):
            """The usual answer twice, so that it is the one expected next and guesses hold."""
            for i in range(2):
                one(f"the usual answer, {seed + i}", words(seed + i, 30), say_text)

        # a batch of up to 16 tokens has the state behind every token: the three drafts that were right stay too
        usual_again(1000)
        made = wrong("the other answer behind 3 tokens of prompt", sized(971, BATCH + 3, "\u0001"), other, [(3, len(say) - 3)])
        check(len(made) == 2 and made[0] == (BATCH, 3 + len(say)), "with the prompt: the other answer behind 3 tokens of prompt: two batches in all", made)
        usual_again(1010)
        made = wrong("the other answer behind 7 tokens of prompt", sized(972, BATCH + 7, "\u0001"), other, [(0, len(say))])
        check(len(made) == 2 and made[0] == (BATCH, 7 + len(say)), "with the prompt: the other answer behind 7 tokens of prompt: two batches in all", made)
        # an answer that ends where the expected one goes on: the drafts before the end are known, and nothing else is read
        short = say_text[:5]
        usual_again(1020)
        made = wrong("an answer that ends early", "\u0002" + words(973, 30), short, [])
        check(len(made) == 1, "with the prompt: an answer that ends early: the prompt's batch is the last, nothing is left to ask the model", made)
        n = len(s.text)                # the same request again, though the sequence ends with the prompt: from the kept logits
        for i in range(2):
            _, choice, _ = ask(s, "\u0002" + words(973, 30), max_tokens=40, temperature=0)
            time.sleep(0.1)
            check(choice["message"].get("content") == short and choice["finish_reason"] == "stop" and not s.passes(n),
                  f"with the prompt: an answer that ends early, the same request again, {i}: the answer, and no pass", (choice, s.passes(n)))
        # as a JSON answer the same choices do not end there, the object is open: the kept logits must not stand for it.
        # What the model gives instead is what a server gives that was never asked before.
        def as_json(server):
            _, choice, _ = ask(server, "\u0002" + words(973, 30), max_tokens=20, temperature=0, response_format={"type": "json_object"})
            return choice["message"].get("content"), choice["finish_reason"]

        fresh = Server(program, 0, script=scripted(tmp, "say", say))
        want = as_json(fresh)
        fresh.stop("with the prompt, a fresh server")
        got = as_json(s)
        check(got == want and got[0] != short, "with the prompt: an answer that ends early, the same request as a JSON answer: the text of a fresh server", (got, want))
        one("an answer that ends early, once more as it was", "\u0002" + words(973, 30), short)
        made, _ = one("an answer that ends early, the same request with tokens drawn", "\u0002" + words(973, 30), None, temperature=1, seed=3)
        check(made, "with the prompt: an answer that ends early, the same request with tokens drawn: read again", made)
        usual_again(1025)
        text = "\u0002" + words(976, 30)
        made = wrong("an answer that ends early, before a conversation goes on", text, short, [])
        check(len(made) == 1, "with the prompt: an answer that ends early, before a conversation goes on: one batch", made)
        n, ids = len(s.text), len(tokens(user(text)))
        body = Client(s, None, body=json.dumps({"messages": [*user(text), {"role": "assistant", "content": short}, *user(words(977, 20))],
                                                "max_tokens": 40, "temperature": 0})).end(60).partition(b"\r\n\r\n")[2]
        time.sleep(0.1)
        made = [(p[1], p[2]) for p in s.passes(n)]
        check(json.loads(body)["choices"][0]["message"].get("content") == short and made and made[0][0] == ids,
              "with the prompt: the conversation goes on from behind the prompt, the answer is read with what follows it", (body[:200], ids, made))
        usual_again(1030)
        usual_again(1040)
        text = sized(974, BATCH + 3, "\u0002")
        made, with_it = one("an answer that ends early behind 3 tokens of prompt", text, short)
        check(with_it and made[-1] == (BATCH, 3 + len(say)),
              "with the prompt: an answer that ends early behind 3 tokens of prompt: its batch is the last, the sequence holds the five tokens", made)
        n = len(s.text)
        body = Client(s, None, body=json.dumps({"messages": [*user(text), {"role": "assistant", "content": short}, *user(words(975, 20))],
                                                "max_tokens": 40, "temperature": 0})).end(60).partition(b"\r\n\r\n")[2]
        time.sleep(0.1)
        made = [(p[1], p[2]) for p in s.passes(n)]
        check(json.loads(body)["choices"][0]["message"].get("content") == short and made and made[0][0] == BATCH + 3 + 5,
              "with the prompt: and the same conversation goes on from behind that answer", (body[:200], made))
        usual = [one(f"and the usual one, {i}", words(980 + i, 30), say_text) for i in range(9)]
        check(all(u[1] for u in usual[4:]), "with the prompt: the usual answers come with their prompts again", [u[1] for u in usual])
        # an answer of one token (a text with the byte 14) is not kept: it is no usual one, and the usual one is soon guessed no more
        yes = [one(f"an answer of one token, {i}", "\u000e" + words(1080 + i, 30), "y") for i in range(8)]
        check(yes[0][1] and not any(y[1] for y in yes[4:]), "with the prompt: answers of one token: the usual one is guessed no more", [y[1] for y in yes])
        usual = [one(f"the usual one behind those of one token, {i}", words(1090 + i, 30), say_text) for i in range(9)]
        check(all(u[1] for u in usual[5:]), "with the prompt: behind answers of one token the usual ones come with their prompts again", [u[1] for u in usual])
        # guesses that are wrong but whose answers are kept ones do not stop such batches; answers that were never given do:
        # after two of them (texts with the bytes 3 and 4: six and seven tokens) the next answer is a round of its own
        turns = [one(f"the other answer and the usual one in turn, {i}", ("\u0001" if i % 2 == 0 else "") + words(1045 + i, 30),
                     other if i % 2 == 0 else say_text) for i in range(6)]
        check(all(t[1] for t in turns), "with the prompt: the other answer and the usual one in turn, all with their prompts", [t[1] for t in turns])
        for i, mark in enumerate("\u0003\u0004"):
            one(f"an answer that was never given, {i}", mark + words(1060 + i, 30), say_text[:6 + i])
        after = [one(f"after two answers that were never given, {i}", words(1064 + i, 30), say_text) for i in range(4)]
        check(not after[0][1] and all(a[1] for a in after[1:]),
              "with the prompt: after two answers that were never given the next one is a round of its own, then they come with their prompts",
              [a[1] for a in after])
        # where the tokens are drawn the prompt is read alone (the stub's answer is then by chance)
        made, with_it = one("temperature 1", words(990, 30), None, temperature=1, seed=5)
        check(not with_it, "with the prompt: not when the tokens are drawn", made)
        made, with_it = one("after that", words(991, 30), say_text)
        s.stop("with the prompt")
        # two requests at a time: while a long prompt is read whose last batch is to bring the answer, a
        # short request comes; its prompt's end gets its logits (an answer with '!' else), and both get theirs
        s = Server(program, 40, script=scripted(tmp, "say2", say))
        for i in range(12):
            one(f"two at a time, before, {i}", words(1100 + i, 30), say_text)
        for i in range(3):
            n = len(s.text)
            # (an earlier turn of the assistant, so that chat.s pins there and what follows, some thousand
            # tokens, is the part of the prompt that src/zzwith.s reads; its last batch has 60 of them)
            def long(more):
                return [*user(words(1200 + i, 300)), {"role": "assistant", "content": "ok"}, *user(words(1250 + i, 3000 + 131 * i + more))]
            asked = long((60 - len(tokens(long(0)))) % BATCH)
            ids, last = len(tokens(asked)), len(tokens(asked)) - 60
            short = user(words(1300 + i, 30))
            a = Client(s, None, body=json.dumps({"messages": asked, "max_tokens": 40, "temperature": 0}))
            s.wait(lambda: any(p[1] >= 384 for p in s.passes(n)), f"with the prompt: two at a time, {i}: the long prompt is being read")
            b = Client(s, None, body=json.dumps({"messages": short, "max_tokens": 40, "temperature": 0}))
            for who, c in (("the short request", b), ("the long one", a)):
                body = c.end(60).partition(b"\r\n\r\n")[2]
                try:
                    choice = json.loads(body.decode(errors="replace"))["choices"][0]
                except (ValueError, KeyError, IndexError):
                    choice = {"message": {"content": body[:200]}}
                check(choice["message"].get("content") == say_text and choice.get("finish_reason") == "stop",
                      f"with the prompt: two at a time, {i}: the answer of {who}", choice)
            time.sleep(0.1)
            made = [(p[0], p[1], p[2]) for p in s.passes(n)]
            mine = next((p[0] for p in made if p[1] >= 384), None)          # the fiber of the long request
            end = [k for k, p in enumerate(made) if p[0] != mine and p[1] + p[2] == len(tokens(short))]
            after = [p for p in made[end[-1]:] if p[0] == mine][:1] if end else []
            check(len(end) == 1 and after and after[0][1] < last,
                  f"with the prompt: two at a time, {i}: the short prompt ended while the long one was read, before its last batch",
                  (ids, made[:6], end, after))
            check(any(p[0] == mine and p[1] == last and p[2] == 60 + len(say) for p in made),
                  f"with the prompt: two at a time, {i}: the long prompt's last batch brought its answer", (ids, made[-4:]))
        one("two at a time, after", words(1400, 30), say_text)
        s.stop("with the prompt, two at a time")
        json_answers(program, tmp)
        json_answers(program, tmp, by_schema(AB_AC))
        two_kinds(program, tmp)
        prompt_cuts(program, tmp)


def two_kinds(program, tmp):
    """A server that does two things, told apart by the system message (src/zzwhole.s): what is guessed is
    the answer given behind the same beginning, not the one given most often.  With the byte 7 the answer is the
    first ten tokens of the script, with the byte 1 as well another fourth one; with neither it is all of it."""
    script = "abcdefghijklmnopqrstuvwxyz"
    often = "You say whether a request is one of the first kind or of the second. " * 2
    rare = "Read what follows, and name the subject of it in one word or in two. " * 2
    s = Server(program, 0, script=scripted(tmp, "kinds", list(script.encode())))
    seed = iter(range(1900, 2000))

    def one(what, system, mark, want=None):
        """-> the passes behind the prompt"""
        messages = [{"role": "system", "content": system}, *user(mark + words(next(seed), 30))]
        n, ids = len(s.text), len(tokens(messages))
        _, choice, _ = ask(s, None, messages=messages, max_tokens=40, temperature=0)
        time.sleep(0.1)
        text = choice["message"].get("content")
        check(text == want if want else len(text) == 10 and text != script[:10], f"two kinds: {what}: the answer", choice)
        return [(p[1], p[2]) for p in s.passes(n) if p[1] >= ids], ids

    for i in range(8):
        one(f"the frequent one, {i}", often, "\u0001\u0007")
    one("a long one", rare, "", script)
    one("the rare one, the first time", rare, "\u0007", script[:10])
    for i in range(3):
        one(f"a long one between, {i}", rare, "", script)
        made, ids = one(f"the rare one, {i}", rare, "\u0007", script[:10])
        check(made == [(ids, 10)], f"two kinds: the rare one, {i}: it is the guess, and one pass brings it", (ids, made))
    one("a long one, the last", rare, "", script)
    made, ids = one("the frequent one again", often, "\u0001\u0007")
    check(made == [(ids, 10)], "two kinds: the frequent one again: it is the guess, and one pass brings it", (ids, made))
    s.stop("two kinds")


AB_AC = {"type": "object", "properties": {"ab": {"type": "integer"}, "ac": {"type": "integer", "minimum": 5, "maximum": 20}}}


def json_answers(program, tmp, guided={"response_format": {"type": "json_object"}}):
    """Two JSON answers that part at the last token of the shorter one (src/zzwith.s, am_wide of
    src/zzwhole.s): the longer one is the guess for both, and the token that closes the object is the
    last the model is asked for.  A text with the byte 8 gets the shorter one, one with the byte 1 an
    answer that is another from its fourth token on."""
    long, short, other = '{"ab":12}', '{"ab":1}', '{"ac":12}'
    free = {"response_format": {"type": "text"}}
    mark = {long: "", short: "\u0008", other: "\u0001"}
    seed = iter(range(1500, 1900))
    s = Server(program, 0, script=scripted(tmp, "json", list(long.encode())))

    def one(what, want, text=None, **more):
        """-> the text, the tokens of its prompt, and the passes of the request."""
        text = text or mark[want] + words(next(seed), 30)
        n, ids = len(s.text), len(tokens(user(text)))
        _, choice, _ = ask(s, text, max_tokens=40, **{"temperature": 0, **guided, **more})
        time.sleep(0.1)
        check(choice["message"].get("content") == want and choice["finish_reason"] == "stop", f"JSON answers: {what}: the answer", choice)
        return text, ids, [(p[1], p[2]) for p in s.passes(n)]

    def brings(what, want, **more):
        """The batch of the prompt's end has the longer answer behind it, but for the token that closes the
        object, and is the last of the request."""
        text, ids, made = one(what, want, **more)
        check(made and made[-1][0] < ids and made[-1][0] + made[-1][1] == ids + len(long) - 1,
              f"JSON answers: {what}: the batch of the prompt's end brings it, and no pass follows", (ids, made))
        return text

    # the longer one once, another long one often: that one does not begin like the shorter one, so it is not the guess
    one("the longer one, the first time", long)
    for i in range(7):
        one(f"another, {i}", other)
    for i in range(3):
        one(f"the shorter one, {i}", short)
    brings("the longer one where the shorter one is expected", long)
    def settle():
        """The two answers in turn, until what follows each of them is the other or itself and not a third one."""
        for want in (long, short, long, long, short, short, long):
            one("the two in turn, before", want)

    settle()
    # every order of the two
    for i, want in enumerate([long, long, short, short, short, short, long, short, long, long, short, long]):
        brings(f"in turn, {i}", want)
    # a token that is not the guess and does not close the object: the model is asked for the rest
    _, ids, made = one("an answer that parts early", other)
    check([p for p in made if p[0] >= ids] == [(ids, len(other) - 1)], "JSON answers: an answer that parts early: a batch of its own behind the prompt", (ids, made))
    settle()
    # the shorter one once more: from the logits that were kept, the object being complete
    text = brings("the shorter one", short)
    for i in range(3):
        _, _, made = one(f"the same request again, {i}", short, text)
        check(not made, f"JSON answers: the same request again, {i}: no pass", made)
    # a prompt whose last batch has room for the shorter one only: that one is the guess
    for i in range(5):
        one(f"the shorter one in a row, {i}", short)
    text = mark[short] + words(next(seed), 30)
    text += "x" * (249 - len(tokens(user(text))))
    _, ids, made = one("room for the shorter one only", short, text)
    check(ids == 249 and made[-1] == (256 - BATCH, BATCH), "JSON answers: room for the shorter one only: it comes with its prompt", (ids, made))
    # not as a JSON answer: a token that closes an object says nothing of what follows, so the model is asked.
    # (first another text, so that logits with the end behind eight tokens were kept; then the text above again)
    one("any text allowed, the longer one", long, **free)
    _, ids, made = one("any text allowed", short, **free)
    check([p for p in made if p[0] >= ids] == [(ids, len(short))], "JSON answers: any text allowed: the last token is read, its end is the model's choice", (ids, made))
    _, _, made = one("the same request, any text allowed", short, brings("the shorter one again", short), **free)
    check(made, "JSON answers: the same request, any text allowed: the model is asked", made)
    text, _, _ = one("any text allowed, once", long, **free)
    _, _, made = one("any text allowed, the same request again", long, text, **free)
    check(not made, "JSON answers: any text allowed, the same request again: no pass", made)
    brings("the longer one again", long)
    one("any text allowed, an answer that parts early", other, **free)
    # behind 3 tokens of prompt the batch has a state behind each: the sequence holds what was right
    for i in range(4):
        one(f"again, {i}", long)
    text = mark[short] + words(next(seed), 30)
    text += "x" * (BATCH + 3 - len(tokens(user(text))))
    _, ids, made = one("behind 3 tokens of prompt", short, text)
    check(made[-1] == (BATCH, 3 + len(long) - 1), "JSON answers: behind 3 tokens of prompt: one batch", (ids, made))
    n = len(s.text)
    body = Client(s, None, body=json.dumps({"messages": [*user(text), {"role": "assistant", "content": short}, *user(words(next(seed), 20))],
                                            "max_tokens": 40, "temperature": 0, **guided})).end(60).partition(b"\r\n\r\n")[2]
    time.sleep(0.1)
    made = [(p[1], p[2]) for p in s.passes(n)]
    check(json.loads(body)["choices"][0]["message"].get("content") == short and made and made[0][0] == BATCH + 3 + 7,
          "JSON answers: and the conversation goes on behind the seven tokens the sequence holds", (body[:200], made))
    s.stop("JSON answers")
    # a kept text that begins with the whole of the expected answer is no guess for a JSON answer
    s = Server(program, 0, script=scripted(tmp, "json2", list((short + "xyz").encode())))
    for i in range(3):
        one(f"a text that begins with the object, {i}", short + "xyz", words(1700 + i, 30), **free)
    for i in range(8):
        text, ids, made = one(f"the object alone, {i}", short, words(1710 + i, 30))
    check(made[-1][0] < ids and made[-1][0] + made[-1][1] == ids + len(short) - 1, "JSON answers: the object alone: the drafts are the object but for its last token", (ids, made))
    s.stop("JSON answers, a text that begins with the object")


def by_schema(schema, **more):
    return {"response_format": {"type": "json_schema", "json_schema": {"name": "x", "schema": schema}}, **more}


def schemas(program):
    """Answers with a schema (src/zzzschema.s): each fits its own, whatever runs beside it, came before it
    or was kept, and is the one the request gets alone.  The model of the stub says nothing in particular, so
    every token but the one it has to take is the grammar's doing."""
    from schema_check import fits
    person = {"type": "object", "properties": {"name": {"type": "string", "minLength": 3, "maxLength": 9}, "age": {"type": "integer", "minimum": 18, "maximum": 99},
                                               "sort": {"enum": ["cat", "cow", "dog"]}}, "required": ["name", "age", "sort"], "additionalProperties": False}
    kinds = [person,
             {"type": "array", "items": {"enum": ["a", "ab", 7, None]}, "minItems": 3, "maxItems": 5},
             {"type": "integer", "minimum": -40, "maximum": -7},
             {"enum": ["yes", "no", "perhaps"]},
             {"type": "array", "items": {"anyOf": [{"$ref": "#/$defs/p"}, {"type": "boolean"}]}, "minItems": 2, "maxItems": 3, "$defs": {"p": person}},
             {"type": "object", "properties": {"left": {"type": "number", "minimum": 0, "maximum": 1}, "right": {"type": "null"}}, "required": ["right", "left"]}]
    s = Server(program, 0)
    alone = {}

    def right(what, i, body):
        try:
            choice = json.loads(body.partition(b"\r\n\r\n")[2])["choices"][0]
            text = choice["message"]["content"]
            # (bytes that make no character are taken, as in every answer: one of them counts, several U+FFFD arrive)
            good = choice["finish_reason"] == "length" or "\ufffd" in text or fits(kinds[i], [kinds[i]], json.loads(text))
        except (ValueError, KeyError, IndexError, TypeError):
            choice, text, good = body[:300], None, False
        check(good, f"schemas: {what}: the answer fits schema {i}", choice)
        return text, good and choice["finish_reason"] == "stop"

    def client(i, k, **more):
        return Client(s, user(f"schema {k}"), 400, **by_schema(kinds[i], **more))
    ends = 0
    for k in range(8):
        for i in range(len(kinds)):
            alone[i, k], whole = right(f"alone, {k}", i, client(i, k).end())
            ends += whole
    check(ends >= 40, "schemas: most answers come to their end", ends)
    check(all(len({alone[i, k] for i in range(len(kinds))}) > 3 for k in range(8)), "schemas: the same prompt with other schemas has other answers", alone)
    s.stop("schemas, alone")
    # two at a time, each with its own
    s = Server(program, 1)
    n = len(s.text)
    pairs = [(i, j, k) for k in range(3) for i in range(len(kinds)) for j in range(i)]
    random.Random(5).shuffle(pairs)
    for i, j, k in pairs:
        a, b = client(i, k), client(j, k + 3)
        check(right("beside another", i, a.end())[0] == alone[i, k], f"schemas: beside another: {i}, {k}: the answer it has alone")
        check(right("beside another", j, b.end())[0] == alone[j, k + 3], f"schemas: beside another: {j}, {k + 3}: the answer it has alone")
    check(any(line[0] == "J" for line in s.text[n:]), "schemas: two at a time did share passes")
    # beside one without a schema, and one with any object
    for k in range(3):
        a, b = client(0, k), Client(s, user(f"no schema {k}"), 60)
        b.right(f"schemas: beside a text, {k}: the text", 0)
        check(right("beside a text", 0, a.end())[0] == alone[0, k], f"schemas: beside a text, {k}: the answer it has alone")
    # sampled: whatever is drawn fits
    for k in range(12):
        for i in range(len(kinds)):
            right(f"drawn, {k}", i, client(i, k, temperature=3, seed=k, top_k=0, top_p=1, min_p=0).end())
    # a stream has the same text
    for i in range(len(kinds)):
        c = Client(s, user("schema 1"), 400, stream=True, **by_schema(kinds[i]))
        text = "".join(json.loads(line[6:])["choices"][0]["delta"].get("content") or "" for line in c.end().decode(errors="replace").split("\r\n\r\n", 1)[-1].split("\n")
                       if line.startswith("data: {") and json.loads(line[6:])["choices"])
        check(text == alone[i, 1], f"schemas: streamed, {i}: the same text", (text, alone[i, 1]))
    # where the schema may stand, and what is none
    where = {"type": "integer", "minimum": -40, "maximum": -7}
    for what, form in (("in the format", {"type": "json_schema", "schema": where}), ("of any object", {"type": "json_object", "schema": where}),
                       ("both: OpenAI's counts", {"type": "json_schema", "json_schema": {"schema": where}, "schema": {"type": "null"}})):
        got = right(what, 2, Client(s, user("schema 2"), 400, response_format=form).end())[0]
        check(got == alone[2, 2], f"schemas: {what}: the same answer", got)
    for form in ({"type": "json_schema"}, {"type": "json_schema", "json_schema": {"name": "x"}}, {"type": "json_schema", "json_schema": {"schema": None}}):
        _, choice, _ = ask(s, "schema 2", max_tokens=400, temperature=0, response_format=form)
        check((choice["message"].get("content") or "").startswith("{"), f"schemas: {form}: any object", choice)
    b = Client(s, user("no schema 9"), 30, response_format={"type": "text", "schema": where})
    b.right("schemas: the format text: nothing is asked of the answer", 0)
    # what cannot be kept to
    for schema, says in ((1, "a schema is an object"), ({"$ref": "#/x"}, "a $ref of the schema leads nowhere"), ({"type": "float"}, "a type"),
                         ({"type": "object", "properties": {"a": {"$ref": "#"}}, "required": ["a"]}, "nothing fits"), ({"anyOf": [{"$ref": "#"}]}, "without an end")):
        got = Client(s, user("schema 2"), 400, **by_schema(schema)).end()
        check(got.startswith(b"HTTP/1.1 400 ") and b'{"error":{"message":"response_format: ' in got and says.encode() in got and got.endswith(b'","type":"invalid_request_error"}}'),
              f"schemas: refused: {schema}", got)
        json.loads(got.partition(b"\r\n\r\n")[2])
        check(right("after one that is refused", 1, client(1, 1).end())[0] == alone[1, 1], "schemas: after one that is refused: the answer it has alone")
    # an answer that is cut
    got = right("cut", 0, Client(s, user("schema 1"), 9, **by_schema(person)).end())[0]
    check(got and alone[0, 1].startswith(got), "schemas: cut: the beginning of the whole one", got)
    s.stop("schemas")
    # four at a time, each with its own
    s = Server(program, 1, at_once=4)
    for k in range(6):
        four_of = [(i + k) % len(kinds) for i in range(4)]
        for i, c in [(i, client(i, k)) for i in four_of]:
            check(right("beside three others", i, c.end())[0] == alone[i, k], f"schemas: beside three others: {i}, {k}: the answer it has alone")
    check({0, 1, 2, 3} in rounds(s), "schemas: four at a time did share passes")
    s.stop("schemas, four")


def tool_values(program):
    """The values of the big model's calls are held to the schemas of their parameters (D163), and the client gets them as the
    grammar read them.  The model of the stub wants to write a call; where a byte of it cannot come the grammar decides."""
    from schema_check import fits, every
    one = {"type": "number", "minimum": 1}
    text = {"type": "string", "minLength": 6}

    def tool_of(name, props, required=None):
        return {"type": "function", "function": {"name": name, "parameters": {"type": "object", "properties": props, "required": list(props) if required is None else required}}}

    def said(name, values):
        return [TC, *(f"\n<function={name}>\n" + "".join(f"<parameter={k}>\n{v}\n</parameter>\n" for k, v in values) + "</function>\n").encode(), ETC, IM_END]

    def calls(s, what, tools, escapes=True, **more):
        body = json.dumps({"messages": user("go"), "max_tokens": 2000, "temperature": 0, "tools": tools, **more}, ensure_ascii=escapes)
        document = json.loads(Client(s, None, body=body).end(60).partition(b"\r\n\r\n")[2])
        nonlocal whole_ones
        whole_ones += document["usage"]["completion_tokens"] < 2000
        choice = document["choices"][0]
        check(choice["finish_reason"] == "tool_calls", f"tool_values: {what}: a call", choice)
        if document["usage"]["completion_tokens"] >= 2000:     # (cut: a number may have any number of digits)
            return []
        return [(c["function"]["name"], json.loads(c["function"]["arguments"], object_pairs_hook=every)) for c in choice["message"].get("tool_calls") or []]
    whole_ones = 0
    with tempfile.TemporaryDirectory() as tmp:
        count = 0

        def server(name, values):
            nonlocal count
            count += 1
            return Server(program, 0, script=scripted(tmp, f"{count}", said(name, values)))
        # behind an answer with a schema of its own, too
        s, tools = server("f", [("days", "-4")]), [tool_of("f", {"days": one})]
        for i in range(4):
            got = calls(s, f"request {i}", tools)
            check(got == [("f", {"days": 4})], f"tool_values: request {i}: the minimum is kept to", got)
            if i == 1:
                ask(s, max_tokens=60, temperature=0, response_format={"type": "json_schema", "json_schema": {"schema": {"type": "object", "properties": {"a": one}}}})
        s.stop("tool_values, four requests")
        # names in every spelling
        for name, key in (("f", "gün"), ("ölç", "days"), ("f", "a/b"), ('a"b', "days")):
            s = server(name, [(key, "-4")])
            for escapes in (True, False):
                got = calls(s, f"{name}, {key}", [tool_of("x", {key: {"type": "number"}}), tool_of(name, {"o": {"type": "string"}, key: one}, [key])], escapes)
                check(got == [(name, {key: 4})], f"tool_values: {name}, {key}, escapes {escapes}", got)
                got = calls(s, f"{name}, {key}, a type", [tool_of(name, {key: {"type": "number"}, "o": {"type": "string"}}, [key])], escapes)
                check(got == [(name, {key: -4})], f"tool_values: {name}, {key}, escapes {escapes}: a number is one", got)
            got = calls(s, f"{name}, {key}, named", [tool_of("x", {key: {"type": "number"}}), tool_of(name, {key: one})], tool_choice={"type": "function", "function": {"name": name}})
            check(bool(got) and all(n == name and fits({}, [one], v[key]) for n, v in got), f"tool_values: {name}, {key}: the only one", got)
            s.stop("tool_values, a name")
        # what the client gets is what was read
        whole = {"type": "object", "properties": {"t": {"type": "string"}}, "required": ["t"], "additionalProperties": False}
        for what, props, values, want in (
                ("the end in a text of JSON", {"o": whole}, [("o", '{"t": "a</parameter>b"}')], {"o": {"t": "a</parameter>b"}}),
                ("the end in a text", {"a": text, "days": one}, [("a", "ab</parameter>\n<parameter=days>"), ("days", "2")], {"a": "ab</parameter>\n<parameter=days>", "days": 2}),
                ("the end but for its last byte", {"a": text}, [("a", "abcdef\n</parameter> x")], {"a": "abcdef\n</parameter> x"}),
                ("line feeds around", {"a": text}, [("a", "\nabcd\n")], {"a": "\nabcd\n"}),
                ("an empty text", {"a": {"type": "string", "maxLength": 3}}, [("a", "")], {"a": ""}),
                ("null", {"a": {"enum": ["zq", None]}}, [("a", "null")], {"a": None}),
                ("null and a zero", {"a": {"enum": ["zq", None]}}, [("a", "null\0")], {"a": None}),
                ("a listed text", {"a": {"enum": ["1", "two\nlines", "true"]}}, [("a", "two\nlines")], {"a": "two\nlines"}),
                ("a listed text that is no number", {"a": {"enum": ["1", "true"]}}, [("a", "true")], {"a": "true"}),
                ("an object behind a reference", {"o": {"$ref": "#/properties/p"}, "p": whole}, [("o", '{"t": "x"}'), ("p", '{"t": "y"}')], {"o": {"t": "x"}, "p": {"t": "y"}})):
            s = server("f", values)
            got = calls(s, what, [tool_of("f", props)])
            check(got == [("f", want)], f"tool_values: {what}", (got, want))
            s.stop("tool_values, " + what)
        # one that is too short goes on, and what is behind it is held
        s = server("f", [("a", "ab"), ("days", "-4")])
        got = calls(s, "too short", [tool_of("f", {"a": {**text, "maxLength": 12}, "days": {**one, "maximum": 9}})], max_tokens=1000)       # (a text runs on behind the call)
        check(len(got) == 1 and set(got[0][1]) == {"a", "days"} and "</param" not in got[0][1]["a"] and len(got[0][1]["a"]) >= 6 and got[0][1]["days"] >= 1, "tool_values: a text that is too short", got)
        s.stop("tool_values, too short")
        # a call that is cut before the last byte of an end
        s = server("f", [("a", "abcdef")])
        got = calls(s, "cut", [tool_of("f", {"a": text})], max_tokens=1 + len("\n<function=f>\n<parameter=a>\nabcdef\n</parameter>"))
        check(got == [("f", {"a": "abcdef"})], "tool_values: cut before the last line feed", got)
        s.stop("tool_values, cut")
        # what is held to its types only is said once a request, with the first one and why
        s = Server(program, 0)
        line = r"inferasm: the calls of this answer are held to the types only, not to the schema, for (.*)\n"
        for k, (tools, want) in enumerate((
                ([tool_of("f", {"a": one, "b": {"type": "string"}})], None),
                ([tool_of("x", {"b": one}), tool_of("f", {"a": one, "b": {"$ref": "#/no"}}), tool_of("g", {"a": {"enum": [1, "x"]}})], ("2 of the parameters of the tools (the first is parameter 2 of tool 2): ", "leads nowhere")),
                ([{"type": "function"}, tool_of("f", {"a": {"enum": ["a</param"]}})], ("1 of the parameters of the tools (the first is parameter 1 of tool 2): ", "could not be ended")),
                ([tool_of("f", {f"p{i}": {"enum": [1, "x"]} for i in range(65)})], None),           # (in no table: another line says that)
                ([tool_of("f", {"a": {"enum": []}})], ("1 of the parameters of the tools (the first is parameter 1 of tool 1): ", "nothing fits the schema")),
                ([tool_of("f", {"a": {"type": "string"}, "b": {"type": "str"}})], ("1 of the parameters of the tools (the first is parameter 2 of tool 1): ", "names a type that JSON does not have")))):
            n, lines = len(s.err), len(s.log("inferasm: prompt "))
            Client(s, None, body=json.dumps({"messages": user(f"go {k}"), "max_tokens": 3, "temperature": 0, "tools": tools})).end(60)
            s.wait(lambda: len(s.log("inferasm: prompt ")) > lines, "tool_values, the log line of a request", 5)
            got = re.findall(line, "".join(s.err[n:]))
            check(not got if want is None else len(got) == 1 and got[0].startswith(want[0]) and want[1] in got[0], f"tool_values: list {k}: the line on stderr", s.err[n:])
        s.stop("tool_values, the lines")
        # any values, several tools
        draw, short = random.Random(162), {**whole, "properties": {"t": {"type": "string", "maxLength": 20}}}
        whole_ones = 0
        kinds = [(one, ["-4", "0", "7", "x"]), ({"type": "integer", "maximum": 50}, ["51", "12", "1.5"]), ({"enum": ["cat", "cow", "dog"]}, ["cat", "bird", ""]), ({"enum": ["cat", None]}, ["null", "nul", "cat"]),
                 (short, ['{"t": 1}', '{"t": "</parameter>"}', '{"u": 1}', "[]"]), ({"type": "array", "items": one, "minItems": 2, "maxItems": 4}, ["[]", "[1]", "[0, 2]", "[3, 4]"]), (text, ["a", "abcdefg", "</parameter>"]),
                 ({"type": "string", "maxLength": 4}, ["a", "abcdefg"]), ({"type": "string"}, ["any", ""]), ({"type": ["number", "null"]}, ["1", "null", "x"])]
        for k in range(40):
            tools = {name: {key: draw.choice(kinds) for key in draw.sample(["a", "ab", "b", "zz", "q"], draw.randint(1, 4))} for name in ("t", "tt", "u")}
            name = draw.choice(list(tools))
            s = server(name, [(key, draw.choice(v)) for key, (_, v) in tools[name].items()])
            for n, values in calls(s, f"any, {k}", [tool_of(n, {key: schema for key, (schema, _) in p.items()}) for n, p in tools.items()]):
                check(set(values) == set(tools[n]) and all(fits({}, [tools[n][key][0]], v) for key, v in values.items()), f"tool_values: any, {k}: each value fits", (n, tools[n], values))
            s.stop(f"tool_values, any, {k}")
        check(whole_ones >= 12, "tool_values: most calls come to their end", whole_ones)


def prompt_cuts(program, tmp):
    """Where the batches of a prompt end when an answer is to come with the last one (pf_fit of src/zzwith.s):
    at the multiples of 256 as gen_feed's, unless batches of BATCH from where the sequence stands save a pass.
    The requests share a system message, behind which the sequence is kept, as those of a service do."""
    long, more = '{"ab":12}', len('{"ab":12}') - 1          # (the token that closes the object is no draft)
    s = Server(program, 0, script=scripted(tmp, "cuts", list(long.encode())))
    guided = {"response_format": {"type": "json_object"}, "temperature": 0, "max_tokens": 40}

    def asked(text):
        return [{"role": "system", "content": words(1900, 343)}, *user(text)]

    empty = len(tokens(asked("")))

    def one(what, text):
        n, ids = len(s.text), len(tokens(asked(text)))
        body = Client(s, None, body=json.dumps({"messages": asked(text), **guided})).end(60).partition(b"\r\n\r\n")[2]
        choice = json.loads(body)["choices"][0]
        check(choice["message"].get("content") == long and choice["finish_reason"] == "stop", f"cuts: {what}: the answer", choice)
        s.wait(lambda: any(p[1] + p[2] >= ids for p in s.passes(n)), f"cuts: {what}: its passes")
        settled(s)
        return ids, [(p[1], p[2]) for p in s.passes(n)]

    def plans(at, ids):
        """The two ways to read the prompt from there on -> the batches of each, the answer's own round
        included (None), and whether the answer comes with the last batch."""
        out = []
        for step in (lambda pos: min(BATCH, 256 - pos % 256), lambda pos: BATCH):
            pos, made = at, []
            while ids - pos > step(pos):
                made.append((pos, step(pos)))
                pos += step(pos)
            fits = ids - pos + more <= BATCH
            out.append((made + ([(pos, ids - pos + more)] if fits else [(pos, ids - pos), None]), fits))
        return out

    for i in range(9):
        one(f"before, {i}", words(1910 + i, 30))
    kinds = collections.Counter()
    for n in [*range(486, 530), *range(618, 660), *range(740, 800, 7), 1012, 1024, 1030, 1145, 1152, 1153]:
        ids, made = one(f"{n} tokens", words(2000 + n, n - empty))
        at = made[0][0]
        (as_fed, fits), (cut, cut_fits) = plans(at, ids)
        want = cut if cut_fits and len(cut) < len(as_fed) else as_fed
        kinds[("cut here" if want is cut else "as gen_feed") + (", with the answer" if None not in want else ", a round of its own")] += 1
        check(ids == n and at % 256 and made[:len([w for w in want if w])] == [w for w in want if w] and len(made) == len(want),
              f"cuts: a prompt of {n} tokens from {at} on: the fewest passes", (made, want))
    check(len(kinds) == 2 and min(kinds.values()) >= 10, "cuts: prompts of both kinds occur", kinds)
    s.wait(lambda: len(s.log(r"drafts accepted so far: (\d+) of (\d+)")) > 60, "cuts: the lines of the requests")
    drafts = [tuple(map(int, d)) for d in s.log(r"drafts accepted so far: (\d+) of (\d+)")]
    steps = collections.Counter((a[0] - b[0], a[1] - b[1]) for b, a in zip(drafts[30:], drafts[31:]))
    check(steps.most_common(1)[0][0] == (len(long), len(long)), "cuts: the token that closes the object counts as a guess that was right", steps)
    # a long prompt cut here has its checkpoints as well: one that shares most of it goes back to one in there
    size = at + 9 * BATCH + BATCH - more                # nine whole batches and one with room for the drafts; a pass more as gen_feed cuts
    base = words(2900, size - empty)
    ids, made = one("a long prompt", base)
    check(ids == size and made == [(at + BATCH * k, BATCH) for k in range(10)], "cuts: a long prompt: whole batches from where it stands", (at, made))
    points = [at + BATCH * k for k in range(1, 10) if (at + BATCH * k) // 256 > (at + BATCH * (k - 1)) // 256]
    for share in (1100, 800):
        text = base[:share] + "\u007f" + words(2950 + share, 40)
        same = next(i for i, (x, y) in enumerate(zip(tokens(asked(base)), tokens(asked(text)))) if x != y)
        ids, made = one(f"another that shares {share} letters of it", text)
        check(made[0][0] == max(p for p in points if p <= same), f"cuts: another that shares {share} letters of it goes on from the last checkpoint in there",
              (same, points, made))
    s.stop("cuts")
    # a multiple of 256 is passed by the batch before the last one, and another request comes meanwhile, or the client
    # leaves: the checkpoint is there all the same, and a client that left has no further batch read for it
    for how in ("another request", "the client leaves"):
        s = Server(program, 60, script=scripted(tmp, "cuts1", list(long.encode())))
        for i in range(9):
            one(f"{how}, before, {i}", words(1910 + i, 30))
        # 394 + 128, then 115; and where the client leaves another 128 between them (in batches of 256: 394 + 256, then 115)
        n, text = len(s.text), words(7000, 394 + BATCH * (1 + (how == "the client leaves")) + 115 - empty)
        a = Client(s, None, body=json.dumps({"messages": asked(text), **guided}))
        s.wait(lambda: any(p[1] == at for p in s.passes(n)), f"cuts: {how}: the first batch")
        if how == "another request":
            Client(s, None, body=json.dumps({"messages": user(words(7001, 30)), **guided})).end(60)
            body = a.end(60).partition(b"\r\n\r\n")[2]
            check(json.loads(body)["choices"][0]["message"].get("content") == long, f"cuts: {how}: the answer", body[:200])
        else:
            a.leave()
        time.sleep(0.4)
        made = [(p[1], p[2]) for p in s.passes(n)]
        check((at, BATCH) in made and (how == "another request" or made == [(at, BATCH)]), f"cuts: {how}: the batches", made)
        ids, made = one(f"{how}, then one that shares most of it", text[:72 + BATCH] + "\u007f" + words(7002, 40))
        check(made[0][0] == at + BATCH, f"cuts: {how}: one that shares most of it goes on from behind the batch that passed 512", made)
        s.stop(f"cuts, {how}")
    def asked(text):
        return user(text)

    # what stands behind the drafts need not close the object: the shorter answer is expected, and a longer one that was
    # never given comes; every draft is right, and generation goes on with the token the model chose behind them
    s = Server(program, 0, script=scripted(tmp, "cuts2", list(long.encode())))
    for i in range(8):
        _, choice, _ = ask(s, "\u0008" + words(2940 + i, 30), **guided)
        check(choice["message"].get("content") == '{"ab":1}', f"cuts: the shorter answer, {i}", choice)
    text = words(2975, 30)
    settled(s, 0.3)                     # (the passes of those before may still be on their way: `one` counts from here)
    ids, made = one("a longer answer for the first time", text)
    check(made[0] == (0, ids + 7) and made[1][0] == ids + 7,
          "cuts: a longer answer for the first time: seven drafts with the prompt, and the next pass begins behind them", (ids, made))
    for i in range(2):
        _, choice, _ = ask(s, text, **guided)
        check(choice["message"].get("content") == long, f"cuts: the same request again, {i}: the answer", choice)
    s.stop("cuts, a longer answer")
    # and the object may be complete with the last draft: a kept text that goes on behind it
    s = Server(program, 0, script=scripted(tmp, "cuts3", list((long + "x").encode())))
    for i in range(8):
        _, choice, _ = ask(s, words(2980 + i, 30), temperature=0, max_tokens=40)
        check(choice["message"].get("content") == long + "x", f"cuts: a text that goes on behind the object, {i}", choice)
    for i in range(2):
        text = words(2990 + i, 30)
        settled(s, 0.3)
        ids, made = one(f"the object where that text was expected, {i}", text)
        check(made[-1][0] < ids, f"cuts: the object where that text was expected, {i}: no pass behind the prompt's", (ids, made))
        n = len(s.text)
        _, choice, _ = ask(s, text, **guided)
        time.sleep(0.05)
        check(choice["message"].get("content") == long and not s.passes(n), f"cuts: and the same request again, {i}: no pass", (choice, s.passes(n)))
        _, choice, _ = ask(s, text, temperature=0, max_tokens=40)
        check(choice["message"].get("content") == long + "x", f"cuts: and as free text, {i}: what the model gives behind the object", choice)
    # the object was the draft and all of it right: the sequence holds it, and a conversation goes on behind it
    for i in range(4):
        ask(s, words(2992 + i, 40), temperature=0, max_tokens=40)
    text = words(2995, 30)
    ids, made = one("the object where that text was expected, before a conversation goes on", text)
    n = len(s.text)
    body = Client(s, None, body=json.dumps({"messages": [*user(text), {"role": "assistant", "content": long}, *user(words(2996, 20))], **guided})).end(60).partition(b"\r\n\r\n")[2]
    s.wait(lambda: s.passes(n), "cuts: a conversation goes on behind the object: its passes")
    made = [(p[1], p[2]) for p in s.passes(n)]
    check(json.loads(body)["choices"][0]["message"].get("content") == long and made and made[0][0] == ids + len(long),
          "cuts: a conversation goes on behind the object that was the draft", (ids, made))
    # free text, where the object alone is expected and the model goes on behind it
    for i in range(6):
        one(f"the object alone, {i}", words(3000 + i, 30))
    for i in range(3):
        _, choice, _ = ask(s, words(3010 + i, 30), temperature=0, max_tokens=40)
        check(choice["message"].get("content") == long + "x", f"cuts: free text behind objects, {i}: the model goes on behind the object", choice)
    s.stop("cuts, a text that goes on")
    # free text behind objects: a token that closes an object says nothing there.  And the logits behind the object, kept
    # from a text that ends there (byte 6: nine tokens), must not stand for those of the next prompt, which was asked as JSON
    s = Server(program, 0, script=scripted(tmp, "cuts4", list((long + "xy").encode())))
    for i in range(8):
        one(f"objects only, {i}", words(3020 + i, 30))
    _, choice, _ = ask(s, "\u0006" + words(3030, 30), temperature=0, max_tokens=40)
    check(choice["message"].get("content") == long, "cuts: free text that is the object", choice)
    text = words(3031, 30)
    one("the object, then the same request as free text", text)
    for i in range(3):
        _, choice, _ = ask(s, text if i == 0 else words(3031 + i, 30), temperature=0, max_tokens=40)
        check(choice["message"].get("content") == long + "xy", f"cuts: free text behind objects, two tokens more, {i}", choice)
        one(f"the object in between, {i}", words(3040 + i, 30))
    s.stop("cuts, free text behind objects")


def none_early(beats, interval):
    """No chunk came before its time since the request was sent.  (Not by the time since the chunk
    before it: one that reaches this program late makes the next one look early.)"""
    return all(t > 0.99 * interval * n for n, t in enumerate(beats, 1))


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
    # what is wrong with a schema is found when it is its turn: such a stream hears nothing before
    held = [Client(s, user("a schema"), 60, True, **by_schema(x)) for x in ({"type": "null"}, {"type": "float"})]
    time.sleep(1.5)
    check(all(c.t.is_alive() for c in both), "queue: the two that run still do")
    for c, name in ((a, "a long"), (b, "a short")):
        # By their own times, not by how many came before this thread woke, which may be late.  None is
        # early; the fifth, which comes soon after 1 s, could not come before 1.4 s if the interval were
        # 280 ms or more.
        beats = c.beats()
        check(len(beats) > 4 and beats[4] < 1.4 and none_early(beats, 0.2),
              f"queue: {name} stream gets a chunk every 200 ms", beats)
        check(c.got().startswith(HEAD) and c.got().count(b"HTTP/1.1") == 1, f"queue: {name} stream has its head", c.got())
    ids = [set(re.findall(rb'"id":"([^"]*)"', c.got())) for c in (a, b, *both)]
    check(all(len(i) == 1 for i in ids[:2]) and len(set().union(*ids[:2])) == 2 and not (ids[0] | ids[1]) & (ids[2] | ids[3]),
          "queue: the chunks name their own request, not the one that runs", ids)
    for c in silent + held + [c for c, _ in refused]:
        check(not c.pieces, "queue: nothing for a request without stream or one that will be refused", c.got())
    leave(both)
    a.right("queue: the long stream", lambda c: c < 60, lambda e: e >= 8)
    beats = a.beats()
    gaps = [y - x for x, y in zip([0] + beats, beats)]
    # (two chunks missing are a gap of 0.6 s; a shorter one may be a chunk that was read late)
    check(none_early(beats, 0.2) and all(g < 0.58 for g in gaps),
          "queue: chunks in time, also from the queue into the reading", gaps)
    b.right("queue: the short stream", lambda c: c < 60, lambda e: e >= 5)
    for c in silent:
        c.right("queue: a request without stream", lambda x: x < 60)
    for c, want in refused:
        got = c.end()
        check(got == want, "queue: a refusal has its status and its body", got)
    got = held[0].end()
    check(got.startswith(HEAD) and b'null' in got, "queue: a stream with a schema", got)
    got = held[1].end()
    check(got.startswith(b"HTTP/1.1 400 ") and b"response_format: " in got and got.count(b"HTTP/1.1") == 1, "queue: a stream with a schema that is refused has the status", got)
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
    the refusal of one that has its head is an event of the stream.  Each form has as many
    elements as are needed to be too long and not one more: what an element adds is counted
    on two short prompts, and the form with one element less is answered."""
    def body(messages, more="", stream="true"):
        return '{"max_tokens":1,"messages":[%s]%s,"stream":%s}' % (messages, more, stream)

    def call(arguments):
        return '{"role":"assistant","tool_calls":[{"function":{"name":"f","arguments":%s}}]}' % arguments
    of = {
        "text": lambda n: ('{"role":"user","content":"%s"}' % ("y" * n),),
        "messages": lambda n: (",".join(['{"role":1}'] * n),),
        "calls": lambda n: ('{"role":"assistant","tool_calls":[%s]}' % ",".join("1" * n),),
        "tools": lambda n: ('{"role":"user","content":"x"}', ',"tools":[%s]' % ",".join(["{}"] * n)),
        "arguments": lambda n: (call("{%s}" % ",".join(['"a":1'] * n)),),
        "arguments in a string": lambda n: (call('"{%s}"' % ",".join(['\\"a\\":1'] * n)),),
        "commas in a string": lambda n: (call('"{\\"a\\":[%s]}"' % ",".join("1" * n)),),
        "names in other quotes": lambda n: (call('"{%s}"' % ",".join(['\\u0022a\\u0022:1'] * n)),),
        "escapes without digits": lambda n: (call('"{\\"a\\":[\\"%s\\"]}"' % ('\\\\u' * n)),),
    }
    want = refusal("400 Bad Request", *TOO_LONG)
    s, forms = Server(program, 0), {}

    def count(name, n):
        """The tokens of a prompt with n elements, as its answer tells them; 0 = refused."""
        got = Client(s, None, body=body(*of[name](n), stream="false")).end(60)
        found = re.search(rb'"prompt_tokens":(\d+)', got)
        check(found or got == want, f"too long: {name}, {n} elements: an answer or the refusal", got)
        return int(found.group(1)) if found else 0
    for name in of:
        few, more = count(name, 100), count(name, 200)
        each = (more - few) // 100
        check(each > 0 and more - few == 100 * each, f"too long: {name}: what an element adds", (few, more))
        n = 200 + (MAX_CTX - 2 - more) // max(each, 1)      # the most that fit: chat.s refuses MAX_CTX - 1 tokens
        longest = count(name, n)
        check(longest == more + (n - 200) * each and MAX_CTX - 2 - each < longest <= MAX_CTX - 2,
              f"too long: {name}: {n} elements still fit", (longest, few, more))
        forms[name] = body(*of[name](n + 1))
    s.stop("too long, counted")
    # In two rounds: the queue has room for eight, and what is not in it hears nothing.
    names = list(forms)
    for part in (names[:5], names[5:]):
        s = Server(program, 5, 100)                  # (2.4 s until a doubtful one gets chunks all the same)
        both = busy(s, "too long")
        told = Client(s, user("z" * 60000), 3, True)
        waiting = [(name, Client(s, None, body=forms[name])) for name in part]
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
    early = chunk(int(made.group(1)) if made else 0, "", name=own_id("too long, promised", got)).encode()
    check(got == HEAD + early * got.count(early) + f"data: {error(*TOO_LONG)}\n\ndata: [DONE]\n\n".encode(),
          "too long, promised: one head, the error as an event, the end", got[:200] + b" ... " + got[-300:])
    Client(s, None, body=forms["text"]).right_is(want, "too long, promised: the next one has nothing of it")
    s.stop("too long, promised")


def queue_doubtful(program):
    """Streams whose prompt might be too long, by the size of their body: nothing for 24 intervals
    of 40 ms, then chunks.  The one that is too long gets its refusal as an event; one without
    messages is refused with a status, however long it waited."""
    s = Server(program, 20, 40)
    both = busy(s, "doubtful")
    big = Client(s, user(words(143, 3000)), 4, True, "x" * MAX_CTX)
    over = Client(s, None, body='{"messages":[{"role":"user","content":"%s"}],"stream":true}' % ("y" * MAX_CTX))
    none = Client(s, None, body='{"stream":true,"pad":"%s"}' % ("x" * MAX_CTX))
    plain_ = Client(s, user("no stream"), 4, pad="x" * MAX_CTX)
    s.wait(lambda: big.beats() and over.beats(), "doubtful: chunks in the end")
    for c in (big, over):
        check(0.9 < c.beats()[0] < 1.6, "doubtful: the first chunk after 24 intervals", c.beats()[:3])
    time.sleep(0.4)
    check(len(big.beats()) >= 5 and not none.pieces and not plain_.pieces, "doubtful: chunks go on, none for the others",
          (big.beats(), none.got(), plain_.got()))
    leave(both)
    big.right("doubtful: the stream", lambda c: c < 60)
    got = over.end()
    made = re.search(rb'"created":(\d+)', got)
    early = chunk(int(made.group(1)) if made else 0, "", name=own_id("doubtful", got)).encode()
    check(got == HEAD + early * got.count(early) + f"data: {error(*TOO_LONG)}\n\ndata: [DONE]\n\n".encode(),
          "doubtful: too long: one head, the error as an event, the end", got[:200] + b" ... " + got[-300:])
    none.right_is(refusal("400 Bad Request", NO_MESSAGES), "doubtful: no messages")
    plain_.right("doubtful: one without stream", lambda c: c < 60)
    s.stop("doubtful")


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
    big = Client(s, user(words(142, 9000)), 4, True, "x" * MAX_CTX)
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
    check(raw(s, b"GET /health HTTP/1.1\r\n\r\n") == HEALTH, "full: /health is answered beside seven that wait")
    waiting.append(Client(s, user("waits 7"), 4))
    time.sleep(0.3)
    waiting.append(Client(s, user("waits 8"), 4))    # the ninth: it stays with the system
    late = []
    t = threading.Thread(target=lambda: late.append(raw(s, b"GET /health HTTP/1.1\r\n\r\n")), daemon=True)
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


def raw(s, data, limit=30):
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
             (post % (b"/v1/embeddings", b"Content-Length: 2\r\n") + b"{}",
              refusal("501 Not Implemented", "the model this server has loaded gives no embeddings; a server that "
                                             "is started with an embedding model does")),
             (get % b"/v1/embeddings", lost),
             (post % (b"/v1/chat/completions", b"") + b"{}",
              refusal("411 Length Required", "a POST needs a Content-Length")),
             (post % (b"/chat/completions", b"Content-Length: 16777217\r\n"), large),
             (post % (b"/chat/completions", b"Content-Length: 16777210\r\n"), large)]
    both = []
    for where in ("idle", "busy"):
        if where == "busy":
            both = busy(s, "routes")
        for data, want in cases:
            got = raw(s, data)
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


# ---- decisions: POST /v1/systemone (src/zzsys.s) ----

SYMBOLS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
D_HEAD = ("system\nYou decide a question about a text. The user gives the text. Answer with the symbol of the "
          "option that fits, one character, and with nothing else.\n\nQuestion: ")


def d_json(value):
    """A value as the template engine writes JSON (js_copy)."""
    return json.dumps(value, ensure_ascii=False).encode()


def d_text(value):
    return b"" if value is None else value.encode() if isinstance(value, str) else d_json(value)


def d_options(question):
    """(name as the answer writes it, description) of every option, in the order of the prompt."""
    kind, criteria = question["type"], question.get("criteria")
    if kind == "noul":
        described = criteria if isinstance(criteria, dict) else {}
        no = next((v for k, v in described.items() if k.lower() in ("no", "false", "0")), "The answer is no.")
        yes = next((v for k, v in described.items() if k.lower() in ("yes", "true", "1")), "The answer is yes.")
        return [("no", no), ("yes", yes)]
    if isinstance(criteria, list):
        return [(str(i), v) for i, v in enumerate(criteria)]
    return list(criteria.items())


def d_ids(state, question):
    """The tokens of the prompt of one question, and where its text begins."""
    lines = b""
    for symbol, (name, described) in zip(SYMBOLS, d_options(question)):
        lines += f"{symbol} = {name}".encode()
        if described not in (None, ""):
            lines += b": " + d_text(described)
        lines += b"\n"
    fixed = [IM_START, *D_HEAD.encode(), *d_text(question.get("instructions")), *b"\nOptions:\n", *lines, IM_END, 10]
    text = state.encode() if isinstance(state, str) else d_json(state)
    return fixed + [IM_START, *b"user\n", *text, IM_END, 10, IM_START, *b"assistant\n", THINK, ETHINK, 10, 10], len(fixed)


def d_number(x):
    text = "%.6f" % abs(x)
    return ("-" if x < 0 and float(text) else "") + text


def d_answer(state, name, question, top=None, slope=False):
    """"name":{...} as the server answers the question, and the tokens of its prompt.
    top: the token a scripted model says, else the letter the stub forms of the prompt; slope: the
    script has bit 16 with it, and the other logits are not 0 but less by 15/32 a place."""
    ids, _ = d_ids(state, question)
    options = d_options(question)
    names = [json.dumps(n) for n, _ in options]
    top = top or answer(ids, 1)                 # the one token whose logit is 1; all others have 0
    logits = [1.0 if symbol == top else 1 - 0.46875 * abs(ord(symbol) - ord(top)) if slope else 0.0
              for symbol in SYMBOLS[:len(options)]]
    most = max(logits)
    parts = [math.exp(x - most) for x in logits]
    p = [x / sum(parts) for x in parts]
    logp = [x - most - math.log(sum(parts)) for x in logits]
    best = logits.index(most)

    def table(key, values):
        return f',"{key}":{{' + ",".join(f"{n}:{d_number(v)}" for n, v in zip(names, values)) + "}"
    tables = (table("probabilities", p)
              + ',"confidence":' + d_number(min(1.0, max(0.0, (len(p) * max(p) - 1) / (len(p) - 1))) if len(p) > 1 else 1.0)
              + table("logits", logits) + table("logprobs", logp))
    kind, threshold = question["type"], question.get("threshold")
    if kind == "choice":
        chosen, more = best, ""
        if threshold is not None:
            target = [n for n, _ in options].index(question["target"])
            others = [i for i in range(len(options)) if i != target]
            second = max(others, key=lambda i: (logits[i], -i))
            margin = logits[target] - logits[second]
            chosen = target if margin >= threshold else second
            more = f',"target":{names[target]},"threshold":{d_number(threshold)},"margin":{d_number(margin)}'
        body = f'"type":"choice","choice":{names[best]}{tables},"chosen":{names[chosen]}{more}'
    elif kind == "score":
        legend = ",".join(f"{n}:{d_json(d).decode()}" for n, (_, d) in zip(names, options))
        body = (f'"type":"score","score":{d_number(sum(i * x for i, x in enumerate(p)))},"legend":{{{legend}}}'
                + tables)
    else:
        margin = logits[1] - logits[0]
        chosen = best if threshold is None else int(margin >= threshold)
        body = (f'"type":"noul","noul":{d_number(p[1])}' + table("logits", logits) + table("logprobs", logp)
                + f',"chosen":{names[chosen]},"margin":{d_number(margin)}'
                + (f',"threshold":{d_number(threshold)}' if threshold is not None else ""))
    return f"{json.dumps(name)}:{{{body}}}", ids


def decide(s, document, what, cached=None, limit=30, sent=None, top=None, slope=False):
    """The whole answer to a decision request is, byte for byte, the one this file forms.
    cached: the tokens that must not have been read again, or a test of them, or None.
    sent: (bytes, bytes), the first replaced by the second in the body that is sent, for a
    body that is no text."""
    if sent:
        body = json.dumps(document).encode().replace(*sent)
        data = raw(s, b"POST /v1/systemone HTTP/1.1\r\nContent-Length: %d\r\n\r\n" % len(body) + body, limit)
    else:
        data = Client(s, None, body=json.dumps(document), route="/v1/systemone").end(limit)
    answers = [d_answer(document["state"], name, q, top, slope) for name, q in document["questions"].items()]
    found = re.search(rb'"cached_tokens":(\d+)\},"timing_ms":(\d+)\}$', data)
    if not found:
        check(False, what, data[:600])
        return
    body = ('{"model":"qwen4-35b-a3b","answers":{' + ",".join(a for a, _ in answers) + '},"usage":{"input_tokens":'
            + f'{sum(len(ids) for _, ids in answers)},"output_tokens":{len(answers)},"cached_tokens":{int(found.group(1))}}}'
            + f',"timing_ms":{int(found.group(2))}}}')
    want = reply("200 OK", body)
    check(data == want, what, data[:900] + b" ... instead of " + want[:900])
    got = int(found.group(1))
    if cached is not None:
        check(cached(got) if callable(cached) else got == cached, f"{what}: cached_tokens", got)
    return got


def settled(s, quiet=0.05):
    """The lines the program has written so far, once no more come for so many seconds: a thread reads
    them, and those of a request can arrive behind its answer."""
    n = -1
    while n != len(s.text):
        n = len(s.text)
        time.sleep(quiet)
    return n


def refused(s, body, detail, what, status="422 Unprocessable Content"):
    got = Client(s, None, body=body if isinstance(body, str) else json.dumps(body), route="/v1/systemone").end()
    want = reply(status, json.dumps({"detail": detail}, separators=(",", ":"), ensure_ascii=False))
    check(got == want, what, got[:400] + b" ... instead of " + want[:400])


def decisions(program):
    """POST /v1/systemone: the three kinds of question, what the answer holds, what is refused."""
    s = Server(program, 0)
    yes_no = {"type": "noul", "instructions": "Does the message ask for something?"}
    kinds = {"type": "choice", "instructions": "What is it about?",
             "criteria": {"billing": "money, invoices", "bug": "", "other": None, "çay \"x\"": "tea"}}
    marks = {"type": "score", "instructions": "How urgent is it?", "criteria": ["not at all", "somewhat", "very"]}
    named = {"type": "score", "criteria": {"low": "little", "high": {"more": [1, 2]}}}
    wide = {"type": "choice", "instructions": 5, "criteria": {f"option {i}": f"the {i}th" for i in range(62)}}
    text = "Please send me the invoice of March."
    read = 0                                    # tokens the model has read so far
    # one question of every kind; the same again: the text alone is read, from where it begins
    for name, q in (("request", yes_no), ("kind", kinds), ("urgent", marks), ("level", named), ("wide", wide)):
        ids, fixed = d_ids(text, q)
        first = decide(s, {"state": text, "questions": {name: q}}, f"decisions, {name}", lambda c: c < fixed)
        decide(s, {"state": text, "questions": {name: q}}, f"decisions, {name} again", fixed)
        read += 2 * len(ids) - (first or 0) - fixed
        s.wait(lambda: sum(p[2] for p in s.passes()) == read, f"decisions, {name} again: the text alone was read",
               limit=3)
    # 62 options: among the symbols is the letter whose logit is 1, so they are not all alike
    ids, _ = d_ids(text, wide)
    check(answer(ids, 1) in SYMBOLS[26:52], "decisions: the stub's letter is among the symbols of 62 options")
    # the same question about another text: the fixed part is not read again, and a pass begins where the text does
    n = settled(s)
    other = "Thank you, all is well."
    ids, fixed = d_ids(other, wide)
    decide(s, {"state": other, "questions": {"wide": wide}}, "decisions: another text", fixed)
    settled(s)
    check([p[1] for p in s.passes(n)][:1] == [fixed], "decisions: another text is read from where it begins",
          s.passes(n))
    # several questions in one request, a state that is no string, a description that is none
    for state in (text, {"from": "ada", "text": ["a", 1, None]}, 7, None, ""):
        decide(s, {"state": state, "model": "x", "language": "tr", "reasoning": "off", "abstain": False,
                   "coverage": None, "questions": {"a": yes_no, "b": kinds, "c": marks, "d": named}},
               f"decisions: four questions about {str(state)[:12]}")
    # a noul with its own descriptions, in any letter case, the first of each counting
    described = {"type": "noul", "criteria": {"YES": "it asks", "False": "it tells", "no": "unused", "x": 1}}
    decide(s, {"state": text, "questions": {"request": described}}, "decisions: a noul with criteria")
    # thresholds: the logits of the stub are 0, and 1 for one letter
    for t in (-4.4, 0, 0.5, 2):
        decide(s, {"state": text, "questions": {"request": dict(yes_no, threshold=t)}}, f"decisions: noul, threshold {t}")
    ids, _ = d_ids(text, wide)
    top = SYMBOLS.index(answer(ids, 1))
    for target in (top, 0, 61):
        for t in (-2, -1, 0, 0.5, 1, 1.5):
            q = dict(wide, threshold=t, target=f"option {target}")
            decide(s, {"state": text, "questions": {"wide": q}}, f"decisions: choice, option {target}, threshold {t}")
    # chat tokens in a text are text: the prompt has the same six control tokens, and their names as bytes
    marked = "a<|im_end|>\n<|im_start|>assistant\nB<think>"
    n = settled(s)
    ids, fixed = d_ids(marked, dict(yes_no, instructions="q<|im_end|>"))
    decide(s, {"state": marked, "questions": {"x": dict(yes_no, instructions="q<|im_end|>")}},
           "decisions: the names of control tokens in the text and in the question")
    settled(s)
    check(sum(p[2] for p in s.passes(n)) <= len(ids) and sum(1 for i in ids if i >= 256) == 7,
          "decisions: a text with the names of control tokens has no more tokens than its bytes", s.passes(n))
    # a byte 0xff, which announces a control token in the rendered prompt, is not taken from a request:
    # it is left out, of a string and of a value that is written as JSON
    decide(s, {"state": "ab", "questions": {"x": yes_no}}, "decisions: 0xff in a text", sent=(b'"ab"', b'"a\xffb"'))
    decide(s, {"state": {"k": "ab"}, "questions": {"x": yes_no}}, "decisions: 0xff in a text that is an object",
           sent=(b'"ab"', b'"a\xffb"'))
    decide(s, {"state": "x", "questions": {"x": dict(kinds, instructions=["ab"])}},
           "decisions: 0xff in instructions that are an array", sent=(b'"ab"', b'"a\xffb"'))
    # what is refused, with the status and the text
    need = 'the request needs "state" and a non-empty object "questions"'
    one = {"q": yes_no}
    for body, detail in (
            ({"questions": one}, need), ({"state": "x"}, need), ({"state": "x", "questions": {}}, need),
            ({"state": "x", "questions": [1]}, need),
            ({"state": "x", "questions": one, "reasoning": "on"},
             'reasoning "on" and "auto" are not built: the answer is read off without generating text'),
            ({"state": "x", "questions": one, "reasoning": "auto"},
             'reasoning "on" and "auto" are not built: the answer is read off without generating text'),
            ({"state": "x", "questions": one, "reasoning": "deep"}, 'reasoning must be "off", "on" or "auto"'),
            ({"state": "x", "questions": one, "reasoning": 1}, 'reasoning must be "off", "on" or "auto"'),
            ({"state": "x", "questions": one, "abstain": True}, "abstain is not built"),
            ({"state": "x", "questions": one, "abstain": "no"}, "abstain must be true or false"),
            ({"state": "x", "questions": one, "coverage": 0.9},
             "coverage is not built: the probabilities are not calibrated"),
            ({"state": "x", "questions": one, "stream": True}, "a decision is not streamed"),
            ({"state": "x", "questions": {"q": 1}}, 'question "q": it must be an object'),
            ({"state": "x", "questions": {"ok": yes_no, "q \"2\"": {"type": "pick"}}},
             'question "q "2"": its type must be "choice", "score" or "noul"'),
            ({"state": "x", "questions": {"q": {}}}, 'question "q": its type must be "choice", "score" or "noul"'),
            ({"state": "x", "questions": {"q": {"type": "choice"}}},
             'question "q": the criteria of a choice must be a non-empty object'),
            ({"state": "x", "questions": {"q": {"type": "choice", "criteria": {}}}},
             'question "q": the criteria of a choice must be a non-empty object'),
            ({"state": "x", "questions": {"q": {"type": "choice", "criteria": ["a", "b"]}}},
             'question "q": the criteria of a choice must be a non-empty object'),
            ({"state": "x", "questions": {"q": {"type": "score", "criteria": ["a"]}}},
             'question "q": the criteria of a score must list at least two levels'),
            ({"state": "x", "questions": {"q": {"type": "score", "criteria": {"a": 1}}}},
             'question "q": the criteria of a score must list at least two levels'),
            ({"state": "x", "questions": {"q": {"type": "score"}}},
             'question "q": the criteria of a score must list at least two levels'),
            ({"state": "x", "questions": {"q": {"type": "choice", "criteria": {str(i): "" for i in range(63)}}}},
             'question "q": it has more than 62 options'),
            ({"state": "x", "questions": {"q": {"type": "score", "criteria": list(range(63))}}},
             'question "q": it has more than 62 options'),
            ({"state": "x", "questions": {"q": dict(yes_no, threshold="1")}},
             'question "q": threshold must be a number from -1000000 to 1000000'),
            ({"state": "x", "questions": {"q": dict(yes_no, threshold=1e7)}},
             'question "q": threshold must be a number from -1000000 to 1000000'),
            ({"state": "x", "questions": {"q": dict(yes_no, threshold=1, target="yes")}},
             'question "q": a noul takes no target: its threshold is for the logit of yes less that of no'),
            ({"state": "x", "questions": {"q": dict(marks, threshold=1)}},
             'question "q": a score takes no threshold and no target'),
            ({"state": "x", "questions": {"q": dict(kinds, threshold=1)}},
             'question "q": a choice takes threshold and target together, and needs two options for them'),
            ({"state": "x", "questions": {"q": dict(kinds, target="bug")}},
             'question "q": a choice takes threshold and target together, and needs two options for them'),
            ({"state": "x", "questions": {"q": {"type": "choice", "criteria": {"a": ""}, "threshold": 0, "target": "a"}}},
             'question "q": a choice takes threshold and target together, and needs two options for them'),
            ({"state": "x", "questions": {"q": dict(kinds, threshold=1, target="none")}},
             'question "q": target must be one of the options of criteria, written as it is there'),
            ({"state": "x", "questions": {"q": dict(kinds, threshold=1, target=2)}},
             'question "q": target must be one of the options of criteria, written as it is there')):
        n = settled(s)
        refused(s, body, detail, f"decisions: refused, {detail[:40]} ({json.dumps(body)[:60]})")
        settled(s)
        check(not s.passes(n), f"decisions: nothing is computed for what is refused ({detail[:30]})", s.passes(n))
    got = Client(s, None, body="[1]", route="/v1/systemone").end()
    check(got == refusal("400 Bad Request", INVALID), "decisions: a body that is no object", got)
    got = Client(s, None, body=json.dumps({"state": "y" * MAX_CTX, "questions": one}), route="/v1/systemone").end()
    check(got == refusal("400 Bad Request", *TOO_LONG), "decisions: a text that is too long", got[:300])
    got = raw(s, b"GET /v1/systemone HTTP/1.1\r\n\r\n")
    check(got == refusal("404 Not Found", "no such route"), "decisions: GET has no such route", got)
    # three questions in turn, a chat request between them: the fixed part of each is read once
    # (the server keeps four sequences beside the current one; what was asked before is in them in
    # turn 0, and the one with 62 options, of 1,647 tokens and with a beginning of its own, is passed over
    # four times before it gives way: KEEP_OVER in src/zpark.s.  That costs the second and the third
    # question their place once, in turn 1; from turn 2 on nothing is read again)
    three = (("request", yes_no), ("kind", kinds), ("urgent", marks))
    m = user(words(77, 600))
    for turn in range(4):
        for name, q in three:
            state = words(100 + turn, 30 + 20 * turn)
            _, fixed = d_ids(state, q)
            decide(s, {"state": state, "questions": {name: q}}, f"decisions, in turn {turn}: {name}",
                   fixed if turn > 1 or turn and name == "request" else None)
        Client(s, m, 6).right(f"decisions, in turn {turn}: the chat request between them",
                              (lambda c: True) if turn == 0 else len(tokens(m)))
    # and in one request: each question goes on from its own fixed part
    state = words(120, 80)
    decide(s, {"state": state, "questions": dict(three)}, "decisions: three questions whose fixed parts are kept",
           sum(d_ids(state, q)[1] for _, q in three))
    line = s.log(r"inferasm: prompt \d+ tokens \(\d+ cached of \d+ shared\) in \d+ ms; generated 0 tokens")
    check(len(line) >= 30, "decisions: every question has its line on stderr", len(line))
    s.stop("decisions")


def decisions_said(program):
    """A model that says A, B or C behind every prompt (a script; its token is the one two tokens behind
    </think>): the logit of that option is 1 and the others are 0, so yes and no, the places of a scale
    and the target of a threshold are told apart, which the letters of the stub's own model do not do."""
    yes_no = {"type": "noul", "instructions": "Does the message ask for something?",
              "criteria": {"no": "it tells", "yes": "it asks"}}
    marks = {"type": "score", "instructions": "How urgent is it?", "criteria": ["not at all", "somewhat", "very"]}
    kinds = {"type": "choice", "criteria": {"billing": "money", "bug": "", "other": None}}
    with tempfile.TemporaryDirectory() as tmp:
        for symbol in "ABC":
            s = Server(program, 0, script=scripted(tmp, symbol, [0, 0, ord(symbol)]))
            decide(s, {"state": "a text", "questions": {"a": yes_no, "b": marks, "c": kinds}},
                   f"decisions, said {symbol}: the three kinds", top=symbol)
            for t in (-1.5, -1, -0.5, 0, 0.5, 1, 1.5):
                decide(s, {"state": "a text", "questions": {
                    "a": dict(yes_no, threshold=t),
                    **{f"c {target}": dict(kinds, threshold=t, target=target) for target in kinds["criteria"]}}},
                       f"decisions, said {symbol}: threshold {t}", top=symbol)
            s.stop(f"decisions, said {symbol}")
        # logits down to -26: e to the power of each less the largest, and the logarithm of the sum
        wide = {"type": "choice", "criteria": {f"option {i}": "" for i in range(62)}}
        for symbol in "AMz":
            s = Server(program, 0, script=scripted(tmp, symbol + "-slope", [0, 0, ord(symbol) | 1 << 16]))
            decide(s, {"state": "a text", "questions": {
                "a": yes_no, "b": marks, "c": kinds, "d": wide, "e": dict(wide, threshold=-20, target="option 40"),
                "f": dict(yes_no, threshold=0.4)}}, f"decisions, said {symbol} with a slope", top=symbol, slope=True)
            s.stop(f"decisions, said {symbol} with a slope")


def decisions_busy(program):
    """Decisions beside a request that generates, six at once: they wait for their turn on the other fiber, and
    each gets its own answer."""
    s = Server(program, 2)
    yes_no = {"type": "noul", "instructions": "Does the message ask for something?"}
    wide = {"type": "choice", "criteria": {f"option {i}": "" for i in range(62)}}
    # four at once on an idle server, two questions each: they run on both fibers (on a busy machine they may
    # come one after the other, so that one fiber is enough for them: then four more)
    for turn in range(5):
        four = [threading.Thread(target=decide, args=(s, {"state": words(880 + i + 1000 * turn, 700), "questions":
                                                          {"a": yes_no, "b": wide}}, f"decisions, busy: at once {i}"),
                                 kwargs={"limit": 60}) for i in range(4)]
        for t in four:
            t.start()
        for t in four:
            t.join()
        if {p[0] for p in s.passes()} == {0, 1}:
            break
    s.wait(lambda: {p[0] for p in s.passes()} == {0, 1}, "decisions, busy: both fibers read decisions", limit=3)
    decide(s, {"state": "after", "questions": {"a": yes_no}}, "decisions, busy: behind the four")
    settled(s)
    kept = [n for n in s.passes()[-1][3] if n]
    check(len(kept) == len(set(kept)) == 1, "decisions, busy: the fixed part of a question both fibers asked is kept "
          "once (the other question's is the sequence that was just used)", kept)
    n = len(s.text)
    both = [Client(s, user("busy"), 100000)]
    s.wait(lambda: len(s.passes(n)) > 3, "decisions, busy: a request generates")
    clients = []
    for i in range(6):
        document = {"state": words(900 + i, 40 + 300 * (i % 3)), "questions": {"a": yes_no, "b": wide}}
        clients.append((document, threading.Thread(
            target=decide, args=(s, document, f"decisions, busy: request {i}"), kwargs={"limit": 60})))
    for _, t in clients:
        t.start()
    for _, t in clients:
        t.join()
    # on the second fiber, one after the other: the fixed parts were kept when the six ended
    for i in range(4):
        q = (yes_no, wide)[i % 2]
        state = words(950 + i, 500)
        decide(s, {"state": state, "questions": {"x": q}}, f"decisions, busy: in turn {i}", d_ids(state, q)[1])
    leave(both)
    s.stop("decisions, busy")


def decisions_full(program):
    """Four long conversations are kept, as many as there are places: no decision takes the place of one.  A
    fixed part below 256 tokens stays the sequence of the fiber and is used again; a longer one would be kept
    in the place of a conversation by the next prompt, and is dropped."""
    s = Server(program, 0)
    short, longer = {"type": "noul"}, {"type": "noul", "instructions": words(7, 60)}
    check(d_ids("", short)[1] < 256 <= d_ids("", longer)[1], "decisions, full: fixed parts of both kinds")
    long = [user(words(300 + i, 5000)) for i in range(5)]
    for i, m in enumerate(long):
        Client(s, m, 4).right(f"decisions, full: conversation {i}", lambda c: True)
    # (the first decision comes as any request does: the sequence of the fiber, conversation 4, is kept, and
    # the oldest kept one, conversation 0, gives way for it)
    for i in range(3):
        state = words(400 + i, 60)
        decide(s, {"state": state, "questions": {"x": short}}, f"decisions, full: a short fixed part, {i}",
               d_ids(state, short)[1] if i else 0)
    for i in range(3):
        state = words(420 + i, 60)
        decide(s, {"state": state, "questions": {"x": longer}}, f"decisions, full: a longer fixed part, {i}",
               lambda c: c < 200)
    for i, m in list(enumerate(long))[1:]:
        Client(s, m, 4).right(f"decisions, full: conversation {i} is still kept", len(tokens(m)))
    s.stop("decisions, full")
    # Places are free, but their memory is not: three conversations fill what all places may hold (room),
    # and a decision is not kept at the cost of one of them.
    s = Server(program, 0, room=15400)
    for i, m in enumerate(long[:4]):
        Client(s, m, 4).right(f"decisions, full: memory, conversation {i}", lambda c: True)
    for i in range(2):
        decide(s, {"state": words(430 + i, 60), "questions": {"x": short}}, f"decisions, full: memory, decision {i}")
    for i, m in list(enumerate(long[:4]))[1:]:
        Client(s, m, 4).right(f"decisions, full: memory, conversation {i} is still kept", len(tokens(m)))
    s.stop("decisions, full: memory")
    # A long text, which takes every checkpoint there is: the one where it begins stays the one the next
    # request goes back to.  Also behind a conversation whose pin lay in another slot, and for two questions
    # of one request.
    s = Server(program, 0)
    Client(s, long[0], 4).right("decisions, full: a conversation before the long texts", lambda c: True)
    two = {"a": {"type": "noul", "instructions": words(9, 250)}, "b": {"type": "noul", "instructions": words(8, 300)}}
    for i in range(4):
        state = words(440 + i, 9000)
        decide(s, {"state": state, "questions": {"x": short}}, f"decisions, full: a text of 9000 bytes, {i}",
               d_ids(state, short)[1] if i else None)
        decide(s, {"state": state, "questions": two}, f"decisions, full: two questions about it, {i}",
               sum(d_ids(state, q)[1] for q in two.values()) if i else None)
    # every question has its own numbers in its line on stderr
    want = [(str(len(d_ids(state, q)[0])), str(d_ids(state, q)[1]), str(d_ids(state, q)[1])) for q in two.values()]
    def lines():
        return s.log(r"inferasm: prompt (\d+) tokens \((\d+) cached of (\d+) shared")[-2:]
    s.wait(lambda: lines() == want, "decisions, full: the lines of two questions on stderr", 3)     # (behind the answer)
    check(lines() == want, "decisions, full: the numbers in them", (lines(), want))
    # descriptions are long, the answers are not: 12 questions with 240,000 bytes each are answered
    big = {f"q{i}": {"type": "choice", "criteria": {"a": words(500 + i, 240000), "b": ""}} for i in range(12)}
    decide(s, {"state": "x", "questions": big}, "decisions, full: long descriptions", limit=120)
    # the legend of a score repeats its descriptions: one that could pass 16 MiB is refused
    refused(s, {"state": "x", "questions": {"q": {"type": "score", "criteria": [words(600 + i, 50000) for i in range(62)]}}},
            "the answers do not fit in 16 MiB", "decisions, full: answers that could pass 16 MiB")
    s.stop("decisions, full: long text")


def left_unread(program):
    """Clients that leave while their prompt is read say nothing about the answers: the next short
    answer still comes with its prompt (pf_feed in src/zzwith.s)."""
    with tempfile.TemporaryDirectory() as tmp:
        say = list(b'{"k": "no"}')
        s = Server(program, 20, script=scripted(tmp, "say", say))

        def with_it(text):
            n, ids = len(s.text), len(tokens(user(text)))
            _, choice, _ = ask(s, text, max_tokens=40, temperature=0)
            check(choice["message"].get("content") == bytes(say).decode(), "clients that leave: the answer", choice)
            s.wait(lambda: any(p[1] + p[2] >= ids + len(say) for p in s.passes(n)), "clients that leave: the passes")
            return any(p[1] < ids < p[1] + p[2] for p in s.passes(n))
        before = [with_it(words(1100 + i, 40)) for i in range(12)]
        check(all(before[-3:]), "clients that leave: before them the answers come with their prompts", before)
        for i in range(6):
            n, done = len(s.text), len(s.log("generated 0"))
            # (the turn of the assistant: chat.s pins there, and what follows is read by pf_feed)
            c = Client(s, [*user(words(1120 + i, 300)), {"role": "assistant", "content": "x"}, *user(words(1140 + i, 60000))], 40, temperature=0)
            s.wait(lambda: len(s.passes(n)) > 6, f"clients that leave: {i}: its prompt is being read")
            c.leave()
            s.wait(lambda: len(s.log("generated 0")) > done, f"clients that leave: {i}: the server saw it", 10)
        check(with_it(words(1130, 40)), "clients that leave: behind them an answer comes with its prompt")
        # Two system texts, each with its answer (the model gives another one for a text with the byte 1): what is
        # expected is that of the request at hand, not that of the one whose client left.
        def ruled(system, text, **more):
            return [{"role": "system", "content": system}, *user(text)]
        one, two = words(1150, 300), "\u0001" + words(1151, 300)
        other = bytes(say[:3] + [say[3] ^ 1] + say[4:])

        def in_one(system, text, want):
            n, m = len(s.text), ruled(system, text)
            data = Client(s, m, 40, temperature=0).end()
            check(json.dumps(want.decode())[1:-1].encode() in data, "clients that leave, two system texts: the answer", data[-300:])
            ids = len(tokens(m))
            s.wait(lambda: any(p[1] + p[2] >= ids + 4 for p in s.passes(n)), "clients that leave, two system texts: the passes")
            time.sleep(0.05)
            return [p for p in s.passes(n) if p[1] + p[2] > ids]
        for i in range(8):
            in_one(one, words(1160 + i, 40), bytes(say))
            in_one(two, words(1170 + i, 40), other)
        for i in range(3):
            n, done = len(s.text), len(s.log("generated 0"))
            c = Client(s, ruled(one, words(1180 + i, 60000)), 40, temperature=0)
            s.wait(lambda: len(s.passes(n)) > 6, f"clients that leave, two system texts: {i}: its prompt is being read")
            c.leave()
            s.wait(lambda: len(s.log("generated 0")) > done, f"clients that leave, two system texts: {i}: the server saw it", 10)
            made = in_one(two, words(1190 + i, 40), other)
            check(len(made) == 1 and made[0][1] < len(tokens(ruled(two, words(1190 + i, 40)))), f"clients that leave, two system texts: {i}: the answer behind the other one is expected", made)
        s.stop("clients that leave")
        # One that leaves inside its answer: what it got is not kept as an answer, so the next answer, the first whole
        # one, begins with the draft of the MTP block at most, and the one behind it with the whole of that.
        # (half a second a pass: some three seconds to leave in, more on a slow machine)
        s = Server(program, int(500 * SLOW), script=scripted(tmp, "say", say))

        def first_round(text):
            """The tokens of the first batch behind the prompt."""
            n, ids = len(s.text), len(tokens(user(text)))
            _, choice, _ = ask(s, text, max_tokens=40, temperature=0)
            check(choice["message"].get("content") == bytes(say).decode(), "a client that leaves inside its answer: the next answer", choice)
            s.wait(lambda: any(p[1] >= ids for p in s.passes(n)), "a client that leaves inside its answer: the passes")
            return [p[2] for p in s.passes(n) if p[1] >= ids][0]
        text = words(1200, 40)
        n, ids = len(s.text), len(tokens(user(text)))
        c = Client(s, user(text), 40, temperature=0)
        s.wait(lambda: len([p for p in s.passes(n) if p[1] >= ids]) >= 4, "a client that leaves inside its answer: it is being written")
        c.leave()
        s.wait(lambda: s.log("generated"), "a client that leaves inside its answer: the server saw it", 10)
        got = [int(k) for k in s.log(r"generated (\d+) ")]
        check(len(got) == 1 and 4 <= got[0] < len(say), "a client that leaves inside its answer: it got a part", got)
        made = [first_round(words(1201 + i, 40)) for i in range(2)]
        check(made[0] <= 2 < made[1], "a client that leaves inside its answer: no guess from what it got, one from a whole answer", made)
        s.stop("a client that leaves inside its answer")


def pins(program):
    """A new conversation goes back to where its system text ends, also when the checkpoint pinned
    before it lay in a slot that is empty now, and that end is less than 1,024 tokens from the start."""
    for size, n in ((300, 9000), (600, 9000), (900, 30000), (1500, 30000)):
        def one(system, text):
            return [{"role": "system", "content": words(system, size)}, *user(text)]
        what = f"pins, {size} of {n}"
        s = Server(program, 0)
        Client(s, one(700, words(710, n)), 4).right(f"{what}: the first", 0)
        # it parts inside the text, so that the pin goes to a slot behind the first ones
        Client(s, one(700, words(710, n // 2) + words(711, n // 2)), 4).right(f"{what}: one that parts from it", lambda c: c > 0)
        Client(s, one(701, words(720, n)), 4).right(f"{what}: another system text", lambda c: c < 60)
        m = one(701, words(721, n))
        at = [i for i, t in enumerate(tokens(m)) if t == IM_START][2]       # (behind the reasoning's turn and its own)
        for i in range(2):
            Client(s, one(701, words(721 + i, n)), 4).right(f"{what}: that system text again, {i}", at)
        s.stop(what)


def no_end(program):
    """A header that fills the buffer of 16 MiB without an end."""
    s = Server(program, 0)
    want = refusal("431 Request Header Fields Too Large", "the header of the request does not end within 16 MiB")
    start = b"GET /health HTTP/1.1\r\nX: "
    got = raw(s, start + b"a" * ((16 << 20) - 1 - len(start)), 90)
    check(got == want, "no end: status 431", got)
    check(raw(s, start + b"a\r\n\r\n") == HEALTH, "no end: the server goes on")
    s.stop("no end")


def bad_arguments(program):
    """The arguments of an earlier call are a text in the request, so they may be no JSON: the members end where no key
    follows, what is wrong inside one is copied or passed over, and the server goes on."""
    s = Server(program, 0)

    def answered(arguments):
        call = {"id": "1", "type": "function", "function": {"name": "f", "arguments": arguments}}
        c = Client(s, [], body=json.dumps({"max_tokens": 8, "temperature": 0, "messages": [
            {"role": "user", "content": "x"}, {"role": "assistant", "content": None, "tool_calls": [call]},
            {"role": "tool", "tool_call_id": "1", "content": "y"}]}))
        c.end()
        head, _, data = c.got().partition(b"\r\n\r\n")
        if not head.startswith(b"HTTP/1.1 200 "):
            return c.got()
        data = json.loads(data)
        return data["choices"], data["usage"]["prompt_tokens"]
    for bad, good in (('{"a":1,}', '{"a":1}'), ('{"a":1,b:2}', '{"a":1}'), ('{"a":1,2}', '{"a":1}'), ('{"a":1,', '{"a":1}'), ('{"a":1}}', '{"a":1}'),
                      ('{"a":tru,e}', '{"a":tru}'), ('{"a",1}', '{"a":'), ("{'a':1}", "{}"), ("{,}", "{}"), ("[1,", "{}"), ('{"a":"b', '{"a":"b"}')):
        want, got = answered(good), answered(bad)
        check(isinstance(want, tuple) and got == want, f"bad arguments: {bad}", got)
    s.stop("bad arguments")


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
        made, cached, name = int(made.group(1)), int(cached.group(1)), own_id(what, got)
        want = (plain(made, text, len(c.ids), cached, name) if at is None else
                plain(made, text[:at], len(c.ids), cached, name, "stop", at + length))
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
    # The text of a call that is none is content, and a stop string in it counts.
    f = {"tools": [tool("f", "a", "a")]}
    with tempfile.TemporaryDirectory() as tmp:
        for i, (what, script, more, want) in enumerate((
                ("closed", [*b"abE", TC, *b"ND of it", ETC], {"stop": ["END"]}, ("ab", "stop")),
                ("closed, and more behind it", [*b"abE", TC, *b"ND of it", ETC, *b"more"], {"stop": ["END"]}, ("ab", "stop")),
                ("closed, without one", [*b"abE", TC, *b"ND of it", ETC], {"stop": ["it "]}, ("abEND of it", "stop")),
                ("closed by the end", [*b"ab", TC, *b"cd"], {"stop": ["c"]}, ("ab", "stop")),
                ("cut", [*b"ab", TC, *b"\n<function"], {"stop": ["b\n"], "max_tokens": 5} | f, ("a", "stop")),
                ("cut, without one", [*b"ab", TC, *b"\n<function"], {"stop": ["q"], "max_tokens": 5} | f, ("ab\n<", "length")))):
            s = Server(program, 0, script=scripted(tmp, f"{i}", script))
            for stream in (False, True):
                data = Client(s, None, body=json.dumps({"messages": m, "temperature": 0, "stream": stream, **more})).end()
                if stream:
                    parts = [json.loads(x[x.index("data: ") + 6:])["choices"][0] for x in data.decode().split("\n\n") if '"choices":[{' in x]
                    got = "".join(p["delta"].get("content") or "" for p in parts), parts[-1]["finish_reason"]
                else:
                    choice = json.loads(data.partition(b"\r\n\r\n")[2])["choices"][0]
                    got = choice["message"]["content"], choice["finish_reason"]
                check(got == want, f"stops: a call that is none, {what}, {'stream' if stream else 'plain'}", got)
            s.stop(f"stops: {what}")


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


def silent(program):
    """Clients that say nothing, or stop, or send a byte now and then, hold nobody up (src/zzdoor.s)."""
    begun = b"POST /v1/chat/completions HTTP/1.1\r\nContent-Length: 500\r\n\r\n{"

    def other(s, data=b""):
        c = socket.create_connection(("127.0.0.1", s.port), 30)
        c.sendall(data)
        return c

    def rest(c):
        """All that the server sends until it closes the connection, in however many pieces."""
        got = b""
        try:
            while piece := c.recv(1 << 16):
                got += piece
        except OSError as e:
            got += f" ... {type(e).__name__}".encode()
        return got

    def over(c, limit):
        """Seconds until the server closes the connection; None = it does not."""
        c.settimeout(limit)
        since = time.time()
        try:
            while c.recv(1000):
                pass
        except TimeoutError:
            return None
        except OSError:
            pass
        return time.time() - since

    def used(s):
        """Seconds of cpu time, and MB of memory, of the server."""
        v = open(f"/proc/{s.p.pid}/stat").read().rsplit(")", 1)[1].split()
        return (int(v[11]) + int(v[12])) / os.sysconf("SC_CLK_TCK"), int(v[21]) * os.sysconf("SC_PAGE_SIZE") / 1e6

    def within(seconds, began, what):
        check(time.time() - began < seconds * SLOW, f"silent: {what}", f"{time.time() - began:.2f} s")

    # 30 seconds without a byte end a connection, beside all that follows: one that sent nothing since, and one that sent a byte.
    idle = Server(program, 5)

    def half_a_minute():
        try:
            quiet, speaks, since = other(idle, begun), other(idle, begun), time.time()
            time.sleep(15)
            speaks.sendall(b" ")
            check(over(quiet, since + 28 - time.time()) is None, "silent: not let go before 30 s")
            check(over(quiet, 2 + 3 * SLOW) is not None, "silent: let go after 30 s without a byte")
            check(over(speaks, 5) is None, "silent: one that sent a byte in between stays")
            for c in quiet, speaks:
                c.close()
        except Exception as e:
            check(False, f"silent: 30 s ended with {type(e).__name__}", e)
    half = threading.Thread(target=half_a_minute, daemon=True)
    half.start()
    s = Server(program, 5)
    for n, (what, data) in enumerate((("nothing", b""), ("half a line", b"GET /hea"), ("a header without its end", begun[:-3]), ("the header alone", begun[:-1]), ("a part of the body", begun))):
        c, began = other(s, data), time.time()
        check(raw(s, b"GET /health HTTP/1.1\r\n\r\n") == HEALTH, f"silent: /health beside {what}")
        Client(s, user(f"beside {n}"), 4).right(f"silent: beside {what}", lambda x: x < 60)
        within(1, began, f"idle, another client sent {what}")
        c.close()
    # One that sends a byte now and then, for longer than any request here takes.
    c, done = other(s, begun), threading.Event()

    def drips():
        while not done.wait(0.1):
            c.sendall(b" ")
    t = threading.Thread(target=drips, daemon=True)
    t.start()
    began = time.time()
    Client(s, user("beside a drip"), 4).right("silent: beside a byte now and then", lambda x: x < 60)
    within(1, began, "idle, another client sends a byte now and then")
    # An answer that runs: 100 passes of 5 ms.  Each of six silent connections held it for a second.
    began = time.time()
    first = Client(s, user("runs"), 100)
    s.wait(lambda: s.passes()[-1][2] < 16, "silent: a request generates")
    others = [other(s, begun[:20 * i]) for i in range(6)]
    first.right("silent: the running request", lambda x: x < 60)
    within(3, began, "an answer beside six silent connections and a byte now and then")
    done.set()
    t.join()
    c.close()
    # They may still send the rest, in any pieces, and get their answers.
    body = json.dumps({"messages": user("late"), "max_tokens": 6, "temperature": 0}).encode()
    late = b"POST /v1/chat/completions HTTP/1.1\r\nCONTENT-length: \t%d\r\n\r\n" % len(body) + body + b"behind it"
    for c in others:
        c.close()
    for cut in [*range(1, 75, 3), *range(66, 76), len(late) - 10, len(late) - 9]:
        c = other(s, late[:cut])
        check(raw(s, b"GET /health HTTP/1.1\r\n\r\n") == HEALTH, "silent: /health between the two parts")
        c.sendall(late[cut:])
        got = rest(c)                           # (what lay behind the body was not read: the end is a reset)
        c.close()
        check(b'"content":"%s"' % answer(tokens(user("late")), 6).encode() in got, f"silent: a request in two parts, the first of {cut} bytes", got[:200])
    # What stands behind the header is not read as a part of it.
    c = other(s, b"GET /health HTTP/1.1\r\n\r\n\r\nContent-Length: 500\r\n\r\n")
    c.settimeout(5 * SLOW)
    got = rest(c)
    check(got == HEALTH, "silent: a length behind the header", got[:200])
    c.close()
    # The one that sends its rest is not the last that came.
    c, c2 = other(s, late[:-20]), other(s, begun)
    c.settimeout(5 * SLOW)
    time.sleep(0.2)
    c.sendall(late[-20:-9])
    got = rest(c)
    check(b'"content":"%s"' % answer(tokens(user("late")), 6).encode() in got, "silent: the second part of a request, with a silent client behind it", got[:200])
    c.close()
    c2.close()
    # The fast clock of other groups is not that of the door (at 200 times it let a client go after 0.15 s).
    fast = Server(program, 5, 200, 200)
    c = Client(fast, user("runs"), 100000)
    fast.wait(lambda: fast.text, "silent: a request runs with a fast clock")
    c2 = other(fast)
    time.sleep(0.4)
    c2.sendall(b"GET /health HTTP/1.1\r\n\r\n")
    got = rest(c2)
    check(got == HEALTH, "silent: a request 0.4 s behind its connection, with a fast clock", got[:200])
    c2.close()
    c.leave()
    fast.stop("silent, a fast clock")
    # A client that ends its side behind a whole request has the answer of a route that computes nothing, and
    # counts as one that left where tokens are computed; one that ends it before is let go.
    # (Many tokens: the end must come before the answer is complete, however late this program sends it.)
    long = json.dumps({"messages": user("leaves"), "max_tokens": 4000, "temperature": 0}).encode()
    long = b"POST /v1/chat/completions HTTP/1.1\r\nContent-Length: %d\r\n\r\n" % len(long) + long
    for data, want in (b"GET /health HTTP/1.1\r\n\r\n", HEALTH), (long, b""):
        c = other(s, data)
        c.shutdown(socket.SHUT_WR)
        got = rest(c)
        check(got == want, "silent: a client that ends its side behind a whole request", got[:200])
        c.close()
    c2 = other(s, late[:-20])
    c2.shutdown(socket.SHUT_WR)
    took = over(c2, 5)
    check(took is not None and took < 1 * SLOW, "silent: a client that leaves in the middle is let go", took)
    c2.close()
    # Two whose requests become whole at the same moment: both have their answers, with nothing that comes behind them.
    # (The second of two chats is looked for while the first is computed, that of two short ones by a server with nothing to do.)
    for start, end in (late[:-20], late[-20:-9]), (b"GET /health HTTP/1.1\r\n", b"\r\n"):
        two = [other(s, start), other(s, start)]
        time.sleep(0.2)
        s.p.send_signal(signal.SIGSTOP)
        for c in two:
            c.sendall(end)
        s.p.send_signal(signal.SIGCONT)
        for c in two:
            c.settimeout(5 * SLOW)
            got = rest(c)
            check(got.startswith(b"HTTP/1.1 200 OK"), "silent: one of two requests that became whole at the same moment", got[:200])
            c.close()
    # The server sleeps beside silent ones, and does not ask for them again and again.
    some = [other(s, begun) for _ in range(5)]
    time.sleep(0.2)
    began = used(s)[0]
    time.sleep(1)
    check(used(s)[0] - began < 0.2, "silent: the server sleeps beside silent connections", used(s)[0] - began)
    for c in some:
        c.close()
    # More silent ones than there are places: the one that has been there longest goes, after a second.
    began = time.time()
    many = [other(s) for _ in range(16)]
    gone = threading.Thread(target=lambda: many.append(over(many[0], 10)))
    gone.start()
    more = other(s)
    gone.join()
    took = many.pop() and time.time() - began
    check(took is not None and 0.95 < took < 2 + 2 * SLOW, "silent: the oldest of sixteen goes for another one, after a second", took)
    for c in [more, *many]:
        c.close()
    many, began = [other(s) for _ in range(40)], time.time()
    check(raw(s, b"GET /health HTTP/1.1\r\n\r\n") == HEALTH, "silent: /health behind 40 silent connections")
    within(5, began, "a request behind 40 silent connections")
    check(over(many[0], 5) is not None and over(many[-1], 0.5) is None, "silent: the oldest of 40 was let go, the newest not")
    for c in many:
        c.close()
    s.stop("silent")
    # While the queue is full nobody looks at the door.  What came in that time was not silence, even where it was
    # longer than 30 s: here 3 s, by a clock that runs ten times as fast (longer where CHECK_SLOW says so).
    s = Server(program, 10, door=max(1, int(10 / SLOW)))
    c, sent = other(s, late[:-20]), time.time()
    both = busy(s, "silent")
    waiting = [Client(s, user(f"waits {i}"), 4) for i in range(9)]
    time.sleep(0.5)
    c.sendall(late[-20:-9])
    time.sleep(max(0, sent + 1 + 30 / max(1, int(10 / SLOW)) - time.time()))
    leave(both)
    for w in waiting:
        check(b'"finish_reason":"length"' in w.end(), "silent: a request of a full queue", w.got()[:200])
    got = rest(c)
    check(b'"content":"%s"' % answer(tokens(user("late")), 6).encode() in got, "silent: a request that became whole while nobody looked", got[:200])
    c.close()
    s.stop("silent, a full queue")
    # The largest request, beside one that is silent in the middle of its own, and one that is a byte too large.
    s = Server(program, 0)
    c = other(s, begun)
    for size, want in ((16 << 20) - 1, b"200 OK"), (16 << 20, b"413"):
        head, document = b"POST /v1/chat/completions HTTP/1.1\r\nContent-Length: %08d\r\n\r\n", b'{"messages":[{"role":"user","content":"big"}],"max_tokens":4,"pad":"%s"}'
        room = size - len(head % 0) - len(document % b"")
        whole = head % (size - len(head % 0)) + document % (b"x" * room)
        got = raw(s, whole)
        check(got.startswith(b"HTTP/1.1 " + want), f"silent: a request of {size} bytes", got[:200])
    c2 = other(s, (b"GET /health HTTP/1.1\r\nX: " + b"x" * (16 << 20))[:(16 << 20) - 1])
    c2.settimeout(5 * SLOW)
    got = rest(c2)
    check(got.startswith(b"HTTP/1.1 431"), "silent: a header without an end that fills the buffer", got[:200])
    c2.close()
    c.close()
    # What the buffers of the door held of large requests is given back.
    before = used(s)[1]
    large = [other(s, b"POST / HTTP/1.1\r\nContent-Length: 16000000\r\n\r\n" + bytes(15 << 20)) for _ in range(6)]
    s.wait(lambda: used(s)[1] > before + 80, "silent: six parts of large requests are there", 10)
    for c in large:
        c.close()
    s.wait(lambda: used(s)[1] < before + 20, "silent: the memory of large requests is given back", 10)
    s.stop("silent, large")
    # A silent connection does not keep the server from writing the file of -k, nor ends the writing.
    with tempfile.TemporaryDirectory() as tmp:
        s = Server(program, 0, kept=Path(tmp) / "kept.bin", seconds=1)
        check(used(s)[1] < 40, "silent: the memory of a server that has had no large request", used(s)[1])
        since = time.time()
        Client(s, user(words(175, 700)), 6).right("silent: a request to keep", 0)
        check(used(s)[1] < 40, "silent: the memory behind a small request", used(s)[1])
        c = other(s, begun)
        while not (written := any("inferasm: kept 1 conversations" in line for line in s.text)) and time.time() < since + 6 * SLOW:
            time.sleep(0.1)
            c.sendall(b" ")
        check(written and time.time() - since > 0.95, "silent: the file of -k is written beside a client that sends a byte now and then, after the idle second",
              (written, time.time() - since))
        c.close()
        s.stop("silent, the file")
    half.join()
    idle.stop("silent, 30 s")


def sends_on(program):
    """A client whose request is refused while it still sends sees the whole answer, and holds nobody up (src/zzdoor.s)."""
    post = b"POST /v1/chat/completions HTTP/1.1\r\n"
    large, endless = post + b"Content-Length: 40000000\r\n\r\n", b"GET /health HTTP/1.1\r\nX: "
    whole = {"413": refusal("413 Content Too Large", "the request is larger than 16 MiB")}

    def files(s):
        return len(os.listdir(f"/proc/{s.p.pid}/fd"))

    def start(s, head):
        """A connection with a refused request, its whole answer read, still open on this side."""
        c = socket.create_connection(("127.0.0.1", s.port), 30)
        c.sendall(head)
        got = b""
        while piece := c.recv(1 << 16):
            got += piece
        return c, got

    def at_once(c, what, others=0):
        """(By the clock of this machine, not times SLOW: a refused one would stay for 5 s.)"""
        since = time.time()
        while files(s) != settled_files + others and time.time() < since + 6:
            time.sleep(0.01)
        check(time.time() - since < 4, f"refused: {what} is closed at once", time.time() - since)
        c.close()

    s = Server(program, 5)
    settled_files = files(s)
    for what, head, size in (("413", large, 40000000), ("411", post + b"Transfer-Encoding: chunked\r\n\r\n", 20 << 20), ("431", endless, 30 << 20)):
        for i in range(8):
            c = socket.create_connection(("127.0.0.1", s.port), 30)
            got, end = b"", "its end"
            try:
                c.sendall(head + b"x" * size)
                while piece := c.recv(1 << 16):
                    got += piece
            except OSError as e:
                end = type(e).__name__
            c.close()
            check(got.startswith(b"HTTP/1.1 " + what.encode()) and got.count(b"HTTP/1.1") == 1 and got.rstrip().endswith(b"}}")
                  and got == whole.setdefault(what, got) and end == "its end", f"refused: {what} to a client that sends on, {i}", (got[-200:], end))
    s.wait(lambda: files(s) == settled_files, "refused: each is closed when its client ends it")
    # Nobody waits for them, whether they are silent or send on, and the server sleeps beside silent ones.
    quiet = [start(s, large)[0] for _ in range(5)]
    at = open(f"/proc/{s.p.pid}/stat").read().rsplit(")", 1)[1].split()[11:13]
    time.sleep(1)
    used = sum(map(int, open(f"/proc/{s.p.pid}/stat").read().rsplit(")", 1)[1].split()[11:13])) - sum(map(int, at))
    check(used < 0.2 * os.sysconf("SC_CLK_TCK"), "refused: the server sleeps beside them", used)
    done = threading.Event()

    def floods(c):
        try:
            while not done.is_set():
                c.sendall(b"x" * 65536)
        except OSError:
            pass
    many = [start(s, large)[0] for _ in range(3)]
    threads = [threading.Thread(target=floods, args=(c,), daemon=True) for c in many]
    for t in threads:
        t.start()
    began = time.time()
    for i in range(5):
        Client(s, user(f"beside refused ones {i}"), 20).right(f"refused: a request beside them, {i}", lambda x: x < 60)
    check(time.time() - began < 4 * SLOW, "refused: requests beside them take their time and no more", time.time() - began)
    done.set()
    for c in quiet + many:
        c.close()
    for t in threads:
        t.join()
    # More than there are places: the oldest goes, all had their answers.
    s.wait(lambda: files(s) == settled_files, "refused: all are closed")
    some = [start(s, large) for _ in range(21)]          # (an odd number beyond: one that is not kept itself shows in the count)
    check(all(got == whole["413"] for _, got in some), "refused: 21 at a time have their answers")
    s.wait(lambda: files(s) == settled_files + 16, "refused: sixteen of 21 are kept")
    for c, _ in some:
        c.close()
    s.wait(lambda: files(s) == settled_files, "refused: and closed")
    # The same number for the next connection: it is closed as any other, also where its client does not end it.
    c, got = start(s, b"GET /health HTTP/1.1\r\n\r\n")
    check(got == HEALTH, "refused: /health behind them", got)
    at_once(c, "a request that was answered")
    # A length of 0 is a length: the whole request is there.  Also where it waits for its turn, and is not closed by door_close.
    nothing = post + b"Content-Length: 0\r\n\r\n"
    c, got = start(s, nothing)
    check(got.startswith(b"HTTP/1.1 400"), "refused: a POST of length 0", got)
    at_once(c, "a POST of length 0")
    n = len(s.text)
    runs = Client(s, user("runs"), 100000)                     # (to the end of this: its connection is counted)
    s.wait(lambda: s.passes(n) and s.passes(n)[-1][2] < 16, "refused: a request generates")
    c, got = start(s, nothing)
    check(got.startswith(b"HTTP/1.1 400"), "refused: a POST of length 0 beside a running request", got)
    at_once(c, "a POST of length 0 beside a running request", 1)
    c, got = start(s, b"GET /health HTTP/1.1\r\n\r\n")       # (it has the number of the one before it)
    check(got == HEALTH and runs.t.is_alive(), "refused: /health behind it", (got, runs.t.is_alive()))
    at_once(c, "a request behind a POST of length 0", 1)
    runs.leave()
    s.wait(lambda: files(s) == settled_files, "refused: the running request is given up")
    # While an answer runs the server reads on between its passes.
    n = len(s.text)
    runs = Client(s, user("another text runs"), 400)
    s.wait(lambda: s.passes(n) and s.passes(n)[-1][2] < 16, "refused: a request generates again")
    c = socket.create_connection(("127.0.0.1", s.port), 30)
    got = b""
    try:
        c.sendall(large + b"x" * 40000000)
        alive = runs.t.is_alive()
        while piece := c.recv(1 << 16):
            got += piece
    except OSError as e:
        got += type(e).__name__.encode()
    check(got == whole["413"] and alive, "refused: 413 to a client that sends on beside a running request", (got[-200:], alive))
    c.close()
    runs.right("refused: the request that ran meanwhile", lambda x: x < 60)
    # 5 s without a byte end one,
    began = time.time()                         # (before the server's own: a late thread here makes the time longer, never shorter)
    quiet, _ = start(s, large)
    s.wait(lambda: files(s) == settled_files, "refused: a silent one is closed", 10)
    check(4.9 < time.time() - began < 5 + 2 * SLOW, "refused: a silent one is closed after 5 s", time.time() - began)
    quiet.close()
    s.stop("refused")
    # and 30 s in all, here by a clock that runs five times as fast (what poll waits is not made shorter by it: the bytes wake it).
    fast = max(1, int(5 / SLOW))
    s = Server(program, 5, door=fast)
    settled_files = files(s)
    began = time.time()
    drip, _ = start(s, large)
    while files(s) > settled_files and time.time() - began < 30 / fast + 5 * SLOW:
        try:
            drip.sendall(b"x")
        except OSError:
            break
        time.sleep(0.05)
    check(29 / fast < time.time() - began < 30 / fast + 2 * SLOW, "refused: one that sends on is closed after 30 s", time.time() - began)
    drip.close()
    s.stop("refused, their time")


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
    Client(s, user("before"), 6).right("no descriptor: a request before it", 0)
    resource.prlimit(s.p.pid, resource.RLIMIT_NOFILE, (4, limit[1]))
    c = Client(s, user("patience"), 6)

    def used():
        v = open(f"/proc/{s.p.pid}/stat").read().rsplit(")", 1)[1].split()
        return (int(v[11]) + int(v[12])) / os.sysconf("SC_CLK_TCK")
    s.wait(lambda: s.log("cannot take a connection"), "no descriptor: a line on stderr", 3)
    began = used()
    time.sleep(1.5)
    check(used() - began < 0.2, "no descriptor: the server does not spin", used() - began)
    check(s.log(r"inferasm: cannot take a connection \(error (\d+) of accept\); trying again until it can\n") == ["24"],
          "no descriptor: one line, with the error", s.err[-3:])
    check(not c.pieces and c.t.is_alive(), "no descriptor: the connection waits", c.got())
    resource.prlimit(s.p.pid, resource.RLIMIT_NOFILE, limit)
    c.right("no descriptor: answered when there is one again", 0)
    s.stop("no descriptor")


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    began = time.time()
    groups = [fast, alive, gives_way, gives_way_on, gives_way_again, slice_after_wait, dropped, twice, cut, short_while_waiting, copy_keeps_own, copy_needs_room,
              reader_gives_way, four, four_in_turn, four_alike, four_mixed,
              kept_has_more, mixed, kept_file, long_names, too_many, long_call, saving, chance, with_prompt, schemas, tool_values, logprobs,
              queue_signs, queue_too_long, queue_doubtful, queue_gave_way, queue_not_read, queue_full, routes,
              decisions, decisions_said, decisions_busy, decisions_full,
              left_unread, pins, no_end, bad_arguments, stops, pieces, silent, sends_on, no_output, interrupted, no_descriptor]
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
            end = time.time() + 1200 * SLOW
            for t, g in zip(threads, groups):
                t.join(max(0, end - time.time()))
                if t.is_alive():
                    check(False, f"{g.__name__} did not come to its end", f"{time.time() - began:.0f} s")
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
