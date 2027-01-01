#!/usr/bin/env python3
"""T-EMBED: embeddings (src/zzdense.s: `inferasm embed`, and `inferasm serve` with a model for
them) on small models the test writes.

A model is one of T-DENSE's (tests/dense_check.py) with what makes it a model for
embeddings: <architecture>.pooling_type = 3, a vocabulary of the 256 bytes, one merge and
an end token, the tokenizer "qwen2", tokenizer.ggml.add_eos_token.  The vector of a text
must be the output norm at its last token, the end token, scaled to the length 1, as the
pass written in NumPy in T-DENSE computes it for the tokens `tokenize` gives (T-TOKFILE
compares those with the tokenizer written in Python).  It must be the same bytes with
every number of tokens per batch, of threads and every level of kernels.  A server of the
model answers GET /health, GET /v1/models and POST /v1/embeddings: one text and a list,
the vectors of the command, the tokens counted; the texts as lists of token ids; shorter
vectors (dimensions), which are a beginning of the whole one, scaled again; the beginning
a text shares with the one before is not read again and changes no bit.  What is wrong is
refused with status 400 and a message.  Then files and command lines that the command
must refuse.  No model needed.

Usage: embed_check.py <inferasm>
"""
import base64
import json
import os
import re
import socket
import struct
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import dense_check as dc
from spm_check import BYTE, CONTROL, NORMAL, Vocabulary
from tokfile_check import mapped

SLOW = float(os.environ.get("CHECK_SLOW", 1))     # limits of time, times this: a slow machine or an emulator
BOOL = 7
bad = checks = 0


def value(kind, v, plain=dc.value):
    """dense_check's values, a bool, and arrays of strings, i32 and f32."""
    if kind == dc.ARR and isinstance(v, np.ndarray):
        return struct.pack("<IQ", {"int32": dc.I32, "float32": dc.F32}[v.dtype.name], len(v)) + v.tobytes()
    if kind == BOOL:
        return struct.pack("<B", v)
    if kind == dc.ARR and v and isinstance(v[0], bytes):
        return struct.pack("<IQ", dc.STR, len(v)) + b"".join(struct.pack("<Q", len(x)) + x for x in v)
    return plain(kind, v)


dc.value = value


def check(ok, what, note=""):
    global bad, checks
    checks += 1
    if not ok:
        bad += 1
        print(f"T-EMBED: {what}: {str(note)[:400]}", flush=True)


VOCAB = [bytes([b]) for b in range(256)] + [b"th", b"<|endoftext|>"]
END = 257


def model(pool=3, add=True, end=END, bos=False, rows=len(VOCAB), hybrid=False, **more):
    more |= {"KL": 32, "own_output": False, "vocab": rows, "spare": False}
    m = dc.Hybrid(**more) if hybrid else dc.Model("qwen3", qknorm=True, **more)
    a = m.arch + "."
    m.keys |= {"general.name": (dc.STR, 'A "small" model'), "tokenizer.ggml.add_bos_token": (BOOL, bos),
               "tokenizer.ggml.model": (dc.STR, "gpt2"), "tokenizer.ggml.pre": (dc.STR, "qwen2"),
               "tokenizer.ggml.tokens": (dc.ARR, [mapped(t) for t in VOCAB[:257]] + [VOCAB[257]]),
               "tokenizer.ggml.merges": (dc.ARR, [b"t h"])}
    if pool is not None:
        m.keys[a + "pooling_type"] = (dc.U32, pool)
    if add is not None:
        m.keys["tokenizer.ggml.add_eos_token"] = (BOOL, add)
    if end is not None:
        m.keys["tokenizer.ggml.eos_token_id"] = (dc.U32, end)
    return m


def spm(m):
    """The model with the tokenizer SPM (T-SPM has its definition): the same texts of tokens, and a blank."""
    m.spm = Vocabulary([(b"<0x%02X>" % b, BYTE, 0.0) for b in range(256)] + [(b"th", NORMAL, -1.0), (VOCAB[257], CONTROL, 0.0), ("\u2581".encode(), NORMAL, -2.0)])
    for k in ("pre", "merges"):
        del m.keys["tokenizer.ggml." + k]
    m.keys |= m.spm.keys()
    return m


TEXTS = ["the cat sat on the mat", "Merhaba dünya, bugün hava çok güzel.", "a", "then there were none: 12345",
         "x" * 300 + " the end"]
MODELS = {"f32": model(), "q8": model(kinds={"": "q8"}, FF=160), "f16": model(kinds={"": "f16"}, blocks=3, context=400),
          "hybrid": model(hybrid=True, blocks=3, full=(1,), rot=16), "SPM": spm(model(rows=len(VOCAB) + 1))}


def run(binary, words, env=None):
    return subprocess.run([binary, *words], capture_output=True, env=env, timeout=600 * SLOW, stdin=subprocess.DEVNULL)


def near(m, ids, got):
    """How far the vector `got` is from the one of the definition for `ids`, and how far it may be."""
    m.run(ids)
    want = m.last[-1] / np.linalg.norm(m.last[-1])
    off, bound = np.linalg.norm(got - want), dc.BOUND + 1e-8
    if off > bound:
        # a value of the caches or an activation at a half goes to either side, as in T-DENSE: twice
        # what such choices move the vector, the largest of eight trials
        sides = []
        for trial in range(8):
            m.run(ids, np.random.default_rng(trial))
            sides.append(np.linalg.norm(m.last[-1] / np.linalg.norm(m.last[-1]) - want))
        bound = max(bound, 2 * max(sides))
    return off, bound


def vector(out):
    return np.array(json.loads(out), dtype=np.float64)


def post(port, route, body, raw=False):
    data = body if raw else json.dumps(body).encode()
    request = urllib.request.Request(f"http://127.0.0.1:{port}{route}", data, {"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=60 * SLOW) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def get(port, route):
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{port}{route}", timeout=30 * SLOW) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    binary = sys.argv[1]
    with tempfile.TemporaryDirectory() as folder:
        folder = Path(folder)
        firsts, counts = {}, {}
        for name, m in MODELS.items():
            path = folder / f"{name}.gguf"
            m.write(path)
            for n, text in enumerate(TEXTS):
                what = f"{name}, text {n}"
                r = run(binary, ["-t", "1", "tokenize", text, str(path)])
                ids = [int(x) for x in r.stdout.split()]
                check(r.returncode == 0 and ids and END not in ids, f"{what}: tokenize", r.stderr[-200:])
                if hasattr(m, "spm"):
                    check(ids == m.spm.encode(text), f"{what}: the tokens of the definition of SPM", ids)
                elif n == 0:
                    check(ids == [256, 101, 32, 99, 97, 116, 32, 115, 97, 116, 32, 111, 110, 32, 256, 101, 32, 109, 97, 116],
                          f"{what}: the bytes of the text, th merged", ids)
                counts[name, n] = len(ids) + 1
                first = None
                for level, env in dc.levels(binary):
                    for batch, threads in ((None, 1), (1, 4), (3, 2), (128, 4)):
                        words = ["-t", str(threads)] + (["-b", str(batch)] if batch else []) + ["embed", text, str(path)]
                        r = run(binary, words, env)
                        if r.returncode:
                            check(False, f"{what}, {level}, -b {batch} -t {threads}: status {r.returncode}", r.stderr[-300:])
                            continue
                        if first is None:
                            first = r.stdout
                            got = vector(r.stdout)
                            off, bound = near(m, ids + [END], got)
                            check(got.shape == (m.D,) and off <= bound,
                                  f"{what}: the vector of the definition", f"{off:.3g} off, bound {bound:.3g}")
                            check(abs(np.linalg.norm(got) - 1) <= 1e-6, f"{what}: of the length 1", np.linalg.norm(got))
                        else:
                            check(r.stdout == first, f"{what}, {level}, -b {batch} -t {threads}: the same bytes")
                firsts[name, n] = first
        check(firsts["f32", 0] != firsts["f32", 1] != firsts["q8", 1], "other texts and other weights give other vectors")

        # A server with linear attention: a text that shares its beginning with the one before is read anew.
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            port = s.getsockname()[1]
        server = subprocess.Popen([binary, "-t", "2", "serve", str(port), str(folder / "hybrid.gguf")], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        try:
            server.stdout.readline()
            for texts in ([TEXTS[0], TEXTS[0] + " again", TEXTS[0]], [TEXTS[4], TEXTS[4][:200], TEXTS[4]]):
                status, got = post(port, "/v1/embeddings", {"input": texts})
                for n, text in enumerate(texts):
                    alone = vector(run(binary, ["embed", text, str(folder / "hybrid.gguf")]).stdout)
                    check(status == 200 and got["data"][n]["embedding"] == alone.tolist(), f"linear attention: text {n} behind others", str(got)[:200])
        finally:
            server.kill()
            server.wait()
            server.stdout.close()

        # The server.
        path = folder / "f16.gguf"
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            port = s.getsockname()[1]
        log = open(folder / "server.log", "w+b")
        server = subprocess.Popen([binary, "-t", "2", "serve", str(port), str(path)], stdout=subprocess.PIPE, stderr=log)
        try:
            line = server.stdout.readline()
            check(line == f"inferasm: listening on 127.0.0.1 port {port}\n".encode(), "the server says where it listens", line)
            server.stdout.readline()
            check(get(port, "/health") == (200, {"status": "ok"}), "GET /health")
            status, models = get(port, "/v1/models")
            check(status == 200 and models["data"][0]["object"] == "model" and models["data"][0]["id"] == 'A "small" model',
                  "GET /v1/models: the name of the file", models)
            status, lost = get(port, "/v1/chat/completions")
            check(status == 404 and "error" in lost, "another route: 404", (status, lost))
            status, one = post(port, "/v1/embeddings", {"input": TEXTS[0], "model": "x", "encoding_format": "float"})
            mine = lambda n: json.loads(firsts["f16", n])
            check(status == 200 and one["object"] == "list" and len(one["data"]) == 1 and one["data"][0]["index"] == 0
                  and one["data"][0]["object"] == "embedding" and one["data"][0]["embedding"] == mine(0)
                  and one["usage"] == {"prompt_tokens": 21, "total_tokens": 21} and one["model"] == 'A "small" model',
                  "one text: the vector of the command", str(one)[:300])
            status, packed = post(port, "/v1/embeddings", {"input": TEXTS[:2], "encoding_format": "base64"})
            floats = lambda n: np.array(mine(n), dtype=np.float32)
            check(status == 200 and all(np.abs(np.frombuffer(base64.b64decode(d["embedding"]), dtype="<f4") - floats(n)).max()
                                        < 1e-9 for n, d in enumerate(packed["data"])),
                  "base64: the floats of the same vectors", str(packed)[:200])
            # the decimals are the floats rounded to nine places, not cut, each written as 0.ddddddddd
            exact = np.concatenate([np.frombuffer(base64.b64decode(d["embedding"]), dtype="<f4").astype(np.float64)
                                    for d in packed["data"]])
            written = np.array(mine(0) + mine(1))
            check(np.abs(written - exact).max() <= 0.5e-9 + 1e-13, "the decimals are the floats, rounded to nine places",
                  np.abs(written - exact).max())
            texts = [t for n in (0, 1) for t in firsts["f16", n].decode().strip()[1:-1].split(",")]
            check(all(re.fullmatch(r"-?[01]\.[0-9]{9}", t) for t in texts) and "-0.000000000" not in texts,
                  "every number has nine places, and 0 has no sign", [t for t in texts if not re.fullmatch(r"-?[01]\.[0-9]{9}", t)][:3])
            # the most a text may have, and one token more (the context of this model has 400)
            status, got = post(port, "/v1/embeddings", {"input": "y" * 399})
            check(status == 200 and got["usage"]["prompt_tokens"] == 400, "a text of as many tokens as the context has", (status, str(got)[:100]))
            status, got = post(port, "/v1/embeddings", {"input": "y" * 400})
            check(status == 400 and "more tokens than" in got["error"]["message"], "one token more is refused", (status, got))
            # requests that are no requests: the answers of the main server, and the server goes on
            for data, status in ((b"POST /v1/embeddings HTTP/1.1\r\n\r\n{}", b"411 Length Required"),
                                 (b"POST /v1/embeddings HTTP/1.1\r\nContent-Length: x\r\n\r\n{}", b"411 Length Required"),
                                 (b"POST /v1/embeddings HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n", b"413 Content Too Large"),
                                 (b"POST /v1/embeddings HTTP/1.1\r\nContent-Length:\t2\r\n\r\n{}", b"400 Bad Request"),
                                 (b"GET /health HTTP/1.1\r\n", b""), (b"", b"")):
                with socket.create_connection(("127.0.0.1", port), 10) as c:
                    c.sendall(data)
                    c.shutdown(socket.SHUT_WR)
                    got = b""
                    while piece := c.recv(65536):
                        got += piece
                check(got.startswith(b"HTTP/1.1 " + status) if status else got == b"", f"{data[:50]!r}: {status.decode() or 'no answer'}", got[:120])
            # one that goes on sending what is refused sees the whole answer (src/zzdoor.s)
            for i in range(4):
                with socket.create_connection(("127.0.0.1", port), 30) as c:
                    got = b""
                    try:
                        c.sendall(b"POST /v1/embeddings HTTP/1.1\r\nContent-Length: 40000000\r\n\r\n" + bytes(40000000))
                        while piece := c.recv(65536):
                            got += piece
                    except OSError as e:
                        got += type(e).__name__.encode()
                check(got.startswith(b"HTTP/1.1 413") and got.endswith(b"}}"), f"413 to a client that sends on, {i}", got[-200:])
            # clients that send nothing, or stop, hold nobody up (src/zzdoor.s), also where there are more than places
            others, began = [socket.create_connection(("127.0.0.1", port), 10) for _ in range(20)], time.monotonic()
            others[-1].sendall(b"POST /v1/embeddings HTTP/1.1\r\nContent-Length: 19\r\n\r\n{\"input\"")
            status, got = post(port, "/v1/embeddings", {"input": TEXTS[0]})
            check(status == 200 and got["data"][0]["embedding"] == mine(0) and time.monotonic() - began < 5 * SLOW,
                  "a request beside 20 clients that say nothing", (time.monotonic() - began, str(got)[:100]))
            others[-1].sendall(b": \"again\"} ")
            check(others[-1].recv(65536).startswith(b"HTTP/1.1 200 OK"), "and the rest of a request that came in two parts")
            for c in others:
                c.close()
            status, many = post(port, "/v1/embeddings", {"input": TEXTS, "dimensions": MODELS["f16"].D})
            check(status == 200 and [d["index"] for d in many["data"]] == list(range(len(TEXTS)))
                  and all(d["embedding"] == mine(n) for n, d in enumerate(many["data"])),
                  "a list: the vectors of the command, in their order", str(many)[:200])
            total = sum(counts["f16", n] for n in range(len(TEXTS)))
            check(many["usage"] == {"prompt_tokens": total, "total_tokens": total}, "a list: the tokens of all its texts",
                  many["usage"])
            status, again = post(port, "/v1/embeddings", {"input": [TEXTS[1]]})
            check(status == 200 and again["data"][0]["embedding"] == mine(1), "behind a long text a short one is as alone")
            # what a text shares with the one before it is not read again, and its vector has the same bits
            def ran(count):
                """The last line about texts, once the server has written `count` of them (it does so behind the answer)."""
                for _ in range(500):
                    lines = re.findall(rb"embeddings: (\d+) texts, (\d+) tokens \((\d+) not read again\)", (folder / "server.log").read_bytes())
                    if len(lines) >= count:
                        break
                    time.sleep(0.01)
                return len(lines), tuple(map(int, lines[-1])) if lines else (0, 0, 0)

            time.sleep(0.2)
            seen, _ = ran(1)
            whole = lambda text: json.loads(run(binary, ["-t", "1", "embed", text, str(path)]).stdout)
            head = "Instruct: find the text\nQuery:"
            for text, kept in ((head + "a", None), (head + "b", len(head)), (head + "bc", len(head) + 1), (head + "bc", len(head) + 2),
                               (head, len(head)), ("z", 0), (head + "a", 0), (head + "a long one " * 20, len(head) + 1)):
                status, got = post(port, "/v1/embeddings", {"input": text})
                seen, last = ran(seen + 1)
                check(status == 200 and got["data"][0]["embedding"] == whole(text) and last[1] == len(text) + 1 - text.count("th"),
                      f"{text[-12:]!r} behind another text: the vector it has alone", (status, last))
                check(kept is None or last[2] == kept - head.count("th") * (kept >= len(head)), f"{text[-12:]!r}: tokens not read again", (last, kept))
            # a text as its tokens: taken as they are, without the end token
            ids = lambda text: [int(x) for x in run(binary, ["tokenize", text, str(path)]).stdout.split()]
            status, got = post(port, "/v1/embeddings", {"input": ids(TEXTS[0]) + [END]})
            check(status == 200 and got["data"][0]["embedding"] == mine(0) and got["usage"]["prompt_tokens"] == 21 and len(got["data"]) == 1,
                  "a list of token ids is one text", (status, str(got)[:200]))
            status, got = post(port, "/v1/embeddings", {"input": [ids(t) + [END] for t in TEXTS]})
            check(status == 200 and [d["embedding"] for d in got["data"]] == [mine(n) for n in range(len(TEXTS))],
                  "a list of such lists", (status, str(got)[:200]))
            status, got = post(port, "/v1/embeddings", {"input": [TEXTS[0], ids(TEXTS[1]) + [END]]})
            check(status == 200 and [d["embedding"] for d in got["data"]] == [mine(0), mine(1)], "a text and a list of ids", (status, str(got)[:200]))
            m = MODELS["f16"]
            status, got = post(port, "/v1/embeddings", {"input": ids(TEXTS[0])})
            off, bound = near(m, ids(TEXTS[0]), np.array(got["data"][0]["embedding"])) if status == 200 else (1, 0)
            check(off <= bound, "ids without the end token: the vector of the last of them", (status, off, bound))
            status, got = post(port, "/v1/embeddings", {"input": [5] * 400})
            check(status == 200 and got["usage"]["prompt_tokens"] == 400, "as many ids as the context has", (status, str(got)[:100]))
            # shorter vectors
            for n in (1, 2, 7, 32, m.D - 1, m.D):
                for form in ("float", "base64"):
                    status, got = post(port, "/v1/embeddings", {"input": TEXTS[:2], "dimensions": n, "encoding_format": form})
                    have = [np.frombuffer(base64.b64decode(d["embedding"]), "<f4").astype(float) if form == "base64" else np.array(d["embedding"])
                            for d in got.get("data", [])]
                    want = [np.array(mine(k))[:n] / np.linalg.norm(np.array(mine(k))[:n]) for k in (0, 1)]
                    check(status == 200 and len(have) == 2 and all(a.shape == b.shape and np.abs(a - b).max() < 1e-7 / np.linalg.norm(np.array(mine(k))[:n])
                                                                  for k, (a, b) in enumerate(zip(have, want))),
                          f"dimensions {n}, {form}: a beginning of the vector, scaled again", (status, str(got)[:200]))
            status, got = post(port, "/v1/embeddings", {"input": TEXTS[0]})
            check(status == 200 and got["data"][0]["embedding"] == mine(0), "behind it a whole vector again", (status, str(got)[:100]))
            for body, said in (({}, "input must be"), ({"input": 5}, "input must be"), ({"input": []}, "input must be"),
                               ({"input": ["a", 5]}, "input must be"), ({"input": [5, "a"]}, "input must be"),
                               ({"input": [[]]}, "input must be"), ({"input": [[1], 2]}, "input must be"), ({"input": [[[1]]]}, "input must be"),
                               ({"input": [-1]}, "input must be"), ({"input": [1.5]}, "token id must be"), ({"input": [1, len(VOCAB)]}, "token id must be"),
                               ({"input": [1e300]}, "token id must be"), ({"input": [5] * 401}, "more tokens than"),
                               ({"input": "a", "dimensions": 0}, "dimensions must be"), ({"input": "a", "dimensions": -1}, "dimensions must be"),
                               ({"input": "a", "dimensions": 8.5}, "dimensions must be"), ({"input": "a", "dimensions": MODELS["f16"].D + 1}, "dimensions must be"),
                               ({"input": "a", "dimensions": 1e30}, "dimensions must be"),
                               ({"input": "a", "encoding_format": "int8"}, "encoding_format must be float or base64"),
                               ({"input": "a", "encoding_format": 1}, "encoding_format must be float or base64"),
                               ({"input": "a", "dimensions": "64"}, "dimensions must be"),
                               ({"input": "y" * 500}, "more tokens than"),
                               ({"input": ["a", "y" * 500]}, "more tokens than")):
                status, got = post(port, "/v1/embeddings", body)
                check(status == 400 and said in got.get("error", {}).get("message", ""), f"refused: {str(body)[:40]}",
                      (status, got))
            # what a refused list has left in the caches belongs to the tokens that are remembered
            for list_, text in ((["the cat sat", "y" * 500], "the cat sat on it"), (["my dog ran", 5], "my dog ran off"),
                                (["a horse", [1, len(VOCAB)]], "a horse ran")):
                status, _ = post(port, "/v1/embeddings", {"input": list_})
                seen, _ = ran(0)
                then, got = post(port, "/v1/embeddings", {"input": text})
                seen, last = ran(seen + 1)
                check(status == 400 and then == 200 and got["data"][0]["embedding"] == whole(text) and last[2] >= 6,
                      f"behind a list that was refused at its second text: {text}", (status, then, last))
            # and so when the client has left in the middle of a list
            sides = ["one side " * 40, "two sides " * 38]
            body = json.dumps({"input": sides * 1000}).encode()
            with socket.create_connection(("127.0.0.1", port)) as c:
                c.sendall(b"POST /v1/embeddings HTTP/1.1\r\nContent-Length: %d\r\n\r\n" % len(body) + body)
                time.sleep(0.1)
            for text in (sides[0] + "end", sides[1] + "end"):
                status, got = post(port, "/v1/embeddings", {"input": text})
                check(status == 200 and got["data"][0]["embedding"] == whole(text), "behind a list whose client has left", status)
            check(b"2000 texts" not in (folder / "server.log").read_bytes(), "the rest of a list whose client has left is not computed")
            status, got = post(port, "/v1/embeddings", b"[1", raw=True)
            check(status == 400 and "error" in got, "a body that is no JSON object", (status, got))
            status, got = post(port, "/v1/embeddings", {"input": TEXTS[2]})
            check(status == 200 and got["data"][0]["embedding"] == mine(2), "the server goes on behind what it refused")
        finally:
            server.terminate()
            try:
                server.wait(20)
            except subprocess.TimeoutExpired:
                server.kill()

        # A long name of the file is written whole up to 65,536 bytes; a longer one counts as none.
        for n in (65536, 65537):
            m = model()
            m.keys["general.name"] = (dc.STR, "\x01" * n)
            path = folder / "name.gguf"
            m.write(path)
            with socket.socket() as s:
                s.bind(("127.0.0.1", 0))
                port = s.getsockname()[1]
            server = subprocess.Popen([binary, "-t", "1", "serve", str(port), str(path)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
            try:
                server.stdout.readline()
                name = "\x01" * n if n == 65536 else "embedding"
                status, got = get(port, "/v1/models")
                check(status == 200 and got["data"][0]["id"] == name, f"a name of {n} bytes: /v1/models", (status, str(got)[:80]))
                status, got = post(port, "/v1/embeddings", {"input": "a"})
                check(status == 200 and got["model"] == name, f"a name of {n} bytes: /v1/embeddings", (status, str(got)[:80]))
            finally:
                server.kill()
                server.wait()

        # What the command refuses.
        cases = [("no pooling_type", model(pool=None), b"pooling_type 3"), ("the mean of the tokens", model(pool=1), b"pooling_type 3"),
                 ("a token before every text", model(bos=True), b"add_bos_token"),
                 ("a tokenizer with more tokens than the model has rows", model(rows=200, end=100), b"more tokens than the model has rows"),
                 ("an end token that is not named", model(end=None), b"names none of its vocabulary"),
                 ("an end token beyond the vocabulary", model(end=300), b"names none of its vocabulary"),
                 ("a context of 8 tokens", model(context=8), b"more tokens than the context_length")]
        cases.append(("the tokenizer SPM, with a token before every text unless the file says no", spm(model(rows=len(VOCAB) + 1)), b"add_bos_token"))
        del cases[-1][1].keys["tokenizer.ggml.add_bos_token"]
        cases.append(cases.pop(-2))
        for value, what in ((np.nan, "values that are no numbers"), (0.0, "values that are all 0")):
            m = model()
            kind, shape = m.tensors["output_norm.weight"][:2]
            m.tensors["output_norm.weight"] = (kind, shape, 0.0, value)     # every value of the tensor
            cases.insert(0, (what, m, b"gives no vector for the text"))     # (the last case is used below)
        # a server with the model of values that are no numbers: status 400, and it goes on
        path = folder / "nan.gguf"
        cases[1][1].write(path)
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            port = s.getsockname()[1]
        server = subprocess.Popen([binary, "-t", "1", "serve", str(port), str(path)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        try:
            server.stdout.readline()
            status, got = post(port, "/v1/embeddings", {"input": ["a", "b"]})
            check(status == 400 and "gives no vector" in got.get("error", {}).get("message", "") and get(port, "/health")[0] == 200,
                  "the server refuses a text without a vector, and goes on", (status, got))
        finally:
            server.terminate()
            try:
                server.wait(20)
            except subprocess.TimeoutExpired:
                server.kill()
        for what, m, said in cases:
            path = folder / "no.gguf"
            m.write(path)
            r = run(binary, ["-t", "1", "embed", "a text of some length", str(path)])
            check(r.returncode == 1 and said in r.stderr and not r.stdout, f"refused: {what}", r.stderr[-200:])
        # the command writes to its output alone: a file given as its input stays empty
        with open(folder / "input", "w+b") as f:
            r = subprocess.run([binary, "-t", "1", "embed", TEXTS[0], str(folder / "f32.gguf")], capture_output=True, stdin=f, timeout=600 * SLOW)
            check(r.returncode == 0 and r.stdout == firsts["f32", 0] and os.path.getsize(folder / "input") == 0,
                  "nothing is written but the vector", (r.returncode, os.path.getsize(folder / "input")))
        # the context of 8 tokens holds seven and the end token, not eight
        r = run(binary, ["-t", "1", "embed", "seven t", str(path)])
        check(r.returncode == 0 and len(json.loads(r.stdout)) == 64, "a text that fills the context", r.stderr[-200:])
        r = run(binary, ["-t", "1", "embed", "eight to", str(path)])
        check(r.returncode == 1 and b"more tokens than the context_length" in r.stderr, "refused: one token more", r.stderr[-200:])
        m = model(add=False)
        path = folder / "bare.gguf"
        m.write(path)
        r = run(binary, ["-t", "1", "embed", "", str(path)])
        check(r.returncode == 1 and b"has no token" in r.stderr, "refused: no text and no end token", r.stderr[-200:])
        r = run(binary, ["-t", "1", "embed", "the", str(path)])
        m.run([256, 101])
        want = m.last[-1] / np.linalg.norm(m.last[-1])
        check(r.returncode == 0 and np.linalg.norm(vector(r.stdout) - want) <= dc.BOUND + 1e-8,
              "a file that adds no end token: the vector of the last token of the text", r.stderr[-200:])
        path = folder / "nopool.gguf"
        model(pool=None).write(path)
        r = run(binary, ["-t", "1", "serve", "8197", str(path)])
        check(r.returncode == 1 and b"no chat template" in r.stderr, "serve with a model without pooling_type is a chat server, which needs a template",
              r.stderr[-200:])
    if bad:
        sys.exit(f"T-EMBED: {bad} of {checks} checks failed")
    print(f"T-EMBED: {checks} checks passed: the vectors of {len(MODELS)} models for {len(TEXTS)} texts as the definition gives "
          "them, the same bytes with every batch, thread count and level of kernels; a server of one; what is refused")


if __name__ == "__main__":
    main()
