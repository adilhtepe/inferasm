#!/usr/bin/env python3
"""T-TOOLS: the small tools of tools/ that had no check.  ids_text.py: the program makes tokens of a
text with a vocabulary of bytes and merges and with one of SentencePiece's kind, both written here,
and the tool has to give the text back.  draft_ids.py: the tokens it counts in texts that are longer
than an argument of Linux may be are those of their lines, the most frequent first.  replay.py: a
server of this check gets the requests, from a directory written here, and sees which conversations
are chosen and what is asked of them.  figures.py: the figures of docs/img/ are what it draws now.

usage: tools_check.py <inferasm>
"""
import collections
import http.server
import importlib.util
import json
import os
import re
import struct
import subprocess
import sys
import tempfile
import threading
from pathlib import Path

import spm_check
from tokfile_check import CORPUS, learn, mapped, string, strings

ROOT = Path(__file__).resolve().parent.parent
TOOLS = ROOT / "tools"
bad, checks = [], 0


def check(ok, what, note=""):
    global checks
    checks += 1
    if not ok:
        bad.append(f"{what}  {str(note)[:300]}")


def tool(name, *args, cwd=None, **more):
    try:
        r = subprocess.run([sys.executable, str(TOOLS / name), *map(str, args)], capture_output=True, cwd=cwd, timeout=60,
                           env={**os.environ, "PYTHONUTF8": "1", "http_proxy": "http://127.0.0.1:9", "no_proxy": "", **more})
    except subprocess.TimeoutExpired:
        return None, "", "no end after 60 s"
    return r.returncode, r.stdout.decode(), r.stderr.decode()


def refused(what, sentence, name, *args):
    code, out, err = tool(name, *args)
    check(code == 1 and sentence in err and "Traceback" not in err, f"{name}: {what}", (code, err[-200:]))


def byte_model(path):
    """Bytes and merges, with four special tokens (one of letters the bytes are not written with, one of letters they are) and one that is no UTF-8."""
    made = list(dict.fromkeys(a + b for a, b in learn(CORPUS, 300)))
    names = [mapped(bytes([b])) for b in range(256)] + [mapped(t) for t in made] + [b"<|im_end|>", "<\uff5cend\u2581of\uff5c>".encode(), b"<think>", "<|d\u00e9but|>".encode(), b"\xff\xfe"]
    body = struct.pack("<4sIQQ", b"GGUF", 3, 0, 6) + string(b"tokenizer.ggml.model") + struct.pack("<I", 8) + string(b"gpt2")
    body += string(b"a") + struct.pack("<IIQ3H", 9, 2, 3, 1, 2, 3) + string(b"b") + struct.pack("<IIQ", 9, 8, 2) + string(b"x") * 2 + string(b"c") + struct.pack("<Id", 12, 0.5)
    body += strings("tokenizer.ggml.tokens", names) + strings("tokenizer.ggml.merges", [mapped(a) + b" " + mapped(b) for a, b in learn(CORPUS, 300)])
    path.write_bytes(body + bytes(-len(body) % 32))
    return names


def tokens(program, text, path):
    r = subprocess.run([program, "-t", "1", "tokenize", text.encode(), str(path)], capture_output=True, timeout=60)
    if r.returncode:
        sys.exit(f"T-TOOLS: {program} tokenize: {r.stderr.decode()}")
    return [int(x) for x in r.stdout.split()]


def ids_text(program, tmp):
    byte, sentence, ids, other = tmp / "byte.gguf", tmp / "sentence.gguf", tmp / "a.ids", tmp / "b.ids"
    names = byte_model(byte)
    spm_check.write(sentence, spm_check.VOCABULARIES["by rank"])
    texts = [CORPUS, "  two  blanks\n\n\ttab \u00e7\u011f\u0131\u015f \u4f60\u597d \U0001f680 \u00ab\u00bb ~!", "x", "<0x41> ? <think>"]
    save = lambda path, v: path.write_bytes(struct.pack(f"<{len(v)}I", *v))  # noqa: E731
    for what, model in (("bytes", byte), ("SentencePiece", sentence)):
        for n, text in enumerate(texts):
            save(ids, tokens(program, text, model))
            code, out, err = tool("ids_text.py", model, ids)
            check(code == 0 and out in ((text + "\n",) if model is byte else (text + "\n", " " + text + "\n")), f"ids_text.py: {what}, text {n}", (out[:100], err[-200:]))
    special = [len(names) - 5, ord("a"), *range(len(names) - 4, len(names))]
    save(ids, special)
    check(tool("ids_text.py", byte, ids)[1] == "<|im_end|>a<\uff5cend\u2581of\uff5c><think><|d\u00e9but|>\ufffd\ufffd\n", "ids_text.py: special tokens", tool("ids_text.py", byte, ids))
    # the kind of the vocabulary behind its tokens
    voc = spm_check.VOCABULARIES["by rank"]
    spm_check.write(sentence, voc, drop=("tokenizer.ggml.model",), change={"z": struct.pack("<I", 8) + string(b"?"), "tokenizer.ggml.model ": b""})
    raw = sentence.read_bytes().replace(string(b"tokenizer.ggml.model "), string(b"tokenizer.ggml.model") + struct.pack("<I", 8) + string(b"llama"))
    sentence.write_bytes(raw + bytes(-len(raw) % 32))
    save(ids, tokens(program, texts[1], sentence))
    check(tool("ids_text.py", sentence, ids)[1].strip() == texts[1].strip(), "ids_text.py: the kind behind the tokens", tool("ids_text.py", sentence, ids))
    a = [ord(c) for c in "0123456789" * 9]
    save(ids, a)
    save(other, a[:70] + [ord("x")] * 50)
    line = "".join(map(chr, a))
    check(tool("ids_text.py", byte, ids, 3)[1] == line[3:] + "\n" and tool("ids_text.py", byte, ids, 3, 7)[1] == "3456\n", "ids_text.py: a range")
    want = f"90 and 120 tokens, 70 shared\n--- shared, last 40 tokens:\n{line[30:70]}\n--- first, next 40:\n{line[70:]}\n--- second, next 40:\n{'x' * 40}\n"
    check(tool("ids_text.py", byte, ids, other)[1] == want, "ids_text.py: two prompts", tool("ids_text.py", byte, ids, other))
    save(ids, [5, len(names)])
    refused("an id behind the last", f"token {len(names)} is not among the {len(names)}", "ids_text.py", byte, ids)
    refused("no GGUF file", "not a GGUF file", "ids_text.py", ids, ids)
    refused("no arguments", "ids_text.py <model.gguf>", "ids_text.py")
    return byte


def draft_ids(program, model, tmp):
    lines = {"latin": "the capital of France is Paris\n", "cjk": "\u4f60\u597d\u4e16\u754c" * 9 + "\n", "options": "-t 4 --help\n"}
    texts, want = [], collections.Counter()
    for name, line in lines.items():
        times = 330000 // len(line.encode())                # longer than two arguments may be
        (tmp / name).write_bytes((line * times).encode())
        texts.append(tmp / name)
        for i in tokens(program, line, model):
            want[i] += times
    # no place to cut at: a character may not be torn (two bytes that are one token, one byte off), and a part may not be as long as an argument
    (tmp / "solid").write_bytes(b"x" + ("\u00fc" * 150000).encode() + b"\0\r\n")
    (tmp / "digits").write_text("7" * 400001)
    letter = tokens(program, "\u00fc", model)
    check(len(letter) == 1, "the vocabulary of this check has no token for a letter of two bytes", letter)
    for i in tokens(program, "x", model) + letter * 150000 + tokens(program, "7", model) * 400001:
        want[i] += 1
    for i in tokens(program, " \n", model):
        want[i] += 1
    code, out, err = tool("draft_ids.py", program, model, "--", *texts, tmp / "solid", tmp / "digits")
    rows = [[int(x) for x in row.split()] for row in out.splitlines()]
    got = [i for row in rows for i in row]
    check(code == 0 and got == sorted(want, key=lambda i: (-want[i], i)), "draft_ids.py: the order", (got[:12], err[-300:]))
    check(all(len(r) == 16 for r in rows[:-1]) and err == f"{len(want)} ids from {sum(want.values())} tokens\n", "draft_ids.py: the count", (err, sum(want.values())))
    spec = importlib.util.spec_from_file_location("draft_ids", TOOLS / "draft_ids.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    try:
        parts = [len(p) for p in module.chunks(b"a\n" + b"b " * 100000)]
    except TypeError as e:                                  # (parts of characters, not of bytes)
        parts = [0, e]
    check(len(parts) == 2 and parts[0] > 0 and sum(parts) == 200002, "draft_ids.py: a line feed far before the end of a part is no place to cut", parts)
    refused("a model that is not there", "tokenize ended with 1: inferasm: cannot open or map the model file", "draft_ids.py", program, tmp / "none.gguf", "--", texts[0])
    refused("no texts", "usage:", "draft_ids.py", program, model, "--")


class Server(http.server.BaseHTTPRequestHandler):
    asked, answer = [], None

    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        Server.asked.append((self.path, req))
        doc = {"choices": [Server.answer or {"message": {"content": f"{req['messages'][0]['content']} {req.get('seed')}"}, "finish_reason": "stop"}],
               "usage": {"prompt_tokens": 11, "completion_tokens": 7, "prompt_tokens_details": {"cached_tokens": 5}}}
        body = json.dumps(doc).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def replay(tmp):
    where = tmp / "requests"
    where.mkdir()
    long, short, middle = list(range(100, 400)), list(range(1000, 1050)), list(range(2000, 2100))
    # two conversations that go on (the last 8 tokens of a prompt are those that open the answer), one that does not, and a longer one
    saved = {"1": long[:92] + [7] * 8, "2": short, "3": long[:192] + [8] * 8, "4": middle[:52] + [9] * 8, "5": long, "6": middle, "7": list(range(5000, 5500))}
    own = {"top_p": 0.85, "top_k": 5, "seed": 77}
    request = lambda name, *more: {"messages": [{"role": "user", "content": name}, *more], "tools": [], "logit_bias": {"5": 1}}  # noqa: E731
    for name, ids in saved.items():
        (where / f"{name}.ids").write_bytes(struct.pack(f"<{len(ids)}I", *ids))
        (where / f"{name}.json").write_text(json.dumps({**request(name), "stream": True, "stream_options": {"include_usage": True},
                                                        "max_completion_tokens": 9, "max_tokens": 9, "temperature": 0.7, **own}))
    plain = lambda name, most, *more: {**request(name, *more), "stream": False, "max_tokens": most, "temperature": 0}  # noqa: E731
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Server)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    port, chosen = server.server_address[1], tmp / "chosen"

    def asked(*args):
        Server.asked.clear()
        code, out, err = tool("replay.py", *args)
        check(code == 0 and all(p == "/v1/chat/completions" for p, _ in Server.asked), f"replay.py {args[0]}", err[-300:])
        return [r for _, r in Server.asked], out.splitlines()
    reqs, lines = asked("prep", port, where)
    check(reqs == [plain(n, 1) for n in "265"], "replay.py prep: the three shortest ends, and every field", reqs)
    check(len(lines) == 3 and all(re.fullmatch(r"request \d+: prompt 11 tokens, 5 from the cache, 7 new, \d+\.\d s", x) for x in lines), "replay.py prep: the lines", lines)
    asked("prep", port, where, 2, chosen)
    check(chosen.read_text() == "2.ids\n6.ids\n", "replay.py: the list is written", chosen.read_text())
    chosen.write_text("4.ids\n2.ids\n")
    reqs, _ = asked("run", port, where, 1, chosen)
    check(reqs == [plain(n, 200) for n in "42"] and chosen.read_text() == "4.ids\n2.ids\n", "replay.py run: by the list, and every field", reqs)
    prints = lambda lines: [x.split("answer ")[1].split(",")[0] for x in lines]  # noqa: E731
    reqs, lines = asked("sample", port, where, 2)
    check(reqs == [{**plain(n, 200), **own, "temperature": 0.7, "seed": s} for s in (1, 2, 3, 4) for n in "26"], "replay.py sample: every field", reqs)
    check(len(set(prints(lines))) == 8 and prints(lines) == prints(asked("sample", port, where, 2)[1]), "replay.py sample: the hashes", lines)
    call = lambda name, args: {"tool_calls": [{"id": "x", "function": {"name": name, "arguments": args}}]}  # noqa: E731
    hashes = []
    for message, reason in (({"content": "a"}, "stop"), ({"content": "b"}, "stop"), ({"content": "a"}, "length"), ({"content": "a", "reasoning_content": "r"}, "stop"),
                            ({"content": "a", **call("f", "{}")}, "stop"), ({"content": "a", **call("g", "{}")}, "stop"), ({"content": "a", **call("f", "[]")}, "stop")):
        Server.answer = {"message": message, "finish_reason": reason}
        hashes.append(prints(asked("sample", port, where, 1)[1]))
    Server.answer = None
    check(all(len(set(h)) == 1 for h in hashes) and len({h[0] for h in hashes}) == len(hashes), "replay.py sample: what the hash covers", hashes)
    reqs, _ = asked("prompt", port, where, 2)
    source = (ROOT / "docs" / "architecture.md").read_text(encoding="utf-8")
    check(reqs == [plain(c, 1, {"role": "user", "content": "Read this and say OK.\n\n" + source[3000 * n:3000 * n + 5000]}) for n, c in enumerate("26")], "replay.py prompt: every field")
    refused("another mode", "replay.py prep", "replay.py", "runs", port, where)
    refused("an empty directory", "no saved requests", "replay.py", "run", port, tmp / "nothing")
    chosen.write_text("2.ids\n99.ids\n")
    refused("a request that is gone", "99.ids", "replay.py", "run", port, where, 1, chosen)
    server.shutdown()
    server.server_close()


def figures(tmp):
    there = ROOT / "docs" / "img"
    code, out, err = tool("figures.py", cwd=tmp)
    new = {p.relative_to(tmp / "docs" / "img"): p.read_bytes() for p in (tmp / "docs" / "img").rglob("*.svg")}
    old = {p.relative_to(there): p.read_bytes() for p in there.rglob("*.svg") if "logo" not in p.parts}
    check(code == 0 and new and all(old.get(k) == v for k, v in new.items()), "docs/img: not what tools/figures.py draws (run it and commit)", err[-200:] or sorted(str(k) for k in new if new[k] != old.get(k)))
    check(not set(old) - set(new), "docs/img: figures that tools/figures.py does not draw", sorted(map(str, set(old) - set(new))))
    return len(new)


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    program = str(Path(sys.argv[1]).resolve())
    with tempfile.TemporaryDirectory() as t:
        tmp = Path(t)
        model = ids_text(program, tmp)
        draft_ids(program, model, tmp)
        replay(tmp)
        drawn = figures(tmp)
    if bad:
        sys.exit("T-TOOLS: " + "\n  ".join(bad))
    print(f"T-TOOLS: ids_text.py gives back what the program made tokens of, with both kinds of vocabulary; draft_ids.py counts texts longer than an argument; "
          f"replay.py asks for the ends of conversations as it says; the {drawn} figures are those figures.py draws; {checks} comparisons")


if __name__ == "__main__":
    main()
