#!/usr/bin/env python3
"""T-LOGP: `logprobs` and `top_logprobs` of a chat completion (src/zzlogp.s), with small models written here.

    logprobs_check.py <inferasm>

What each answer must say is computed here, in double precision, from the logits that `inferasm -l fwd` gives for the same tokens:
the log-probability of each token of the content among the whole vocabulary, and the most probable ones.  The tokens are found in
the list itself, by their bytes, and must be the content.  The way through drafts is asked in T-STUB (group logprobs).

A text that may be a mark or a call is held back and is content later, or never, in many ways.  So groups of T-DNCHAT, T-DNTOOL and
T-JSERVE are asked again with the wish in every request (everywhere): each token has to be in the content, in order, and what no
token has must be text that the server writes itself, and a stream has the entries of the document.  Random answers with marks
and calls in pieces (by_chance) have an oracle of their own: the same seed in a request that holds nothing back gives every token
with its numbers."""
import json
import os
import random
import re
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import dnchat_check as D
import dntool_check as T
from dnchat_check import Server, check, user

BEGINS = (b"\n", b"\n\n", b"</think>")
SHOWN = 6e-6                            # six digits are written, and the logits are floats


def logits(binary, path, ids, tokens):
    """The logarithms of the probabilities behind each of these ids, among the tokens there are: a matrix may have more rows."""
    with tempfile.TemporaryDirectory() as folder:
        out = Path(folder) / "logits"
        subprocess.run([binary, "-t", "2", "-l", "fwd", out, ",".join(map(str, ids)), path], check=True, capture_output=True)
        raw = np.fromfile(out, np.uint8).reshape(len(ids), -1)
        x = raw[:, 40:].copy().view(np.float32).astype(np.float64)[:, :tokens]
    top = x.max(axis=1, keepdims=True)
    return x - top - np.log(np.exp(x - top).sum(axis=1, keepdims=True))


def follows(binary, path, names, prompt, entries, top, what):
    """Are these entries right behind the tokens of the prompt?"""
    where, tokens = {}, []
    for k, n in enumerate(names):
        where.setdefault(n, []).append(k)
    told = [bytes(e["bytes"]) for e in entries]
    tokens = [where[b][0] if len(where.get(b, [])) == 1 else None for b in told]
    check(None not in tokens, f"{what}: tokens of the vocabulary", told)
    if None in tokens or not tokens:
        return
    p = logits(binary, path, [*prompt, *tokens], len(names))[len(prompt) - 1:-1]
    for k, (e, row, t) in enumerate(zip(entries, p, tokens)):
        check(set(e) == {"token", "logprob", "bytes", "top_logprobs"} and e["token"] == told[k].decode("utf-8", "replace"), f"{what}: entry {k}", e)
        check(abs(e["logprob"] - max(row[t], -9999)) < SHOWN * max(1, abs(row[t])), f"{what}: the log-probability of token {k}", (e["logprob"], row[t]))
        best = np.argsort(-row, kind="stable")[:top]
        have = e["top_logprobs"]
        check(len(have) == top and all(set(h) == {"token", "logprob", "bytes"} for h in have), f"{what}: {top} at token {k}", have)
        check([bytes(h["bytes"]) for h in have] == [names[b] for b in best] and all(abs(h["logprob"] - max(row[b], -9999)) < SHOWN * max(1, abs(row[b])) for h, b in zip(have, best)),
              f"{what}: the most probable at token {k}", (have, [(names[b], row[b]) for b in best]))


# What the server puts into a content: between the parts of an answer, and where it writes down a call that is none.
OWN = re.compile(rb"(\s|to=functions\.[\w-]*|<\|message\|>|\[TOOL_CALLS\]|\[ARGS\]|</?tool_call>|<\|python_tag\|>)*")
SHORT = b"[TOOL_CALLS]7]"                 # two bytes of a longer token: too few to say whose they are


def left_over(content, tokens):
    """-> the pieces of the content that no token has, or None when one of the tokens is not there in its order."""
    at, left = 0, []
    for i, t in enumerate(tokens):
        found = []
        if i == len(tokens) - 1 and content[at:].strip() and content[at:].strip() in t:
            return [*left, b"", b""]            # (the last may have more in front and behind)
        for a in range(len(t)):                 # all of it, or an end of it: what stood before was a call, or white space left out
            k = content.find(t[a:], at)
            if k >= 0:
                found.append((k - at, a, k + len(t) - a))
            if found and t[:a + 1].strip():
                break
        if not found and i == len(tokens) - 1:  # the last may be cut by a stop string
            found = [(content.find(t[:n], at) - at, 0, len(content)) for n in range(1, len(t)) if at <= len(content) - n and content.endswith(t[:n])]
        if not found:
            return None
        gap, _, end = min(found)
        left.append(content[at:at + gap])
        at = end
    return [*left, content[at:]]


def everywhere(binary, folder):
    def judge(content, entries, wish):
        if "\ufffd" in (content or ""):          # bytes that are no text
            return
        content = (content or "").encode()
        tokens = [bytes(e["bytes"]) for e in entries]
        left = left_over(content, tokens)
        if wish.get("tool_choice") not in (None, "auto", "none"):       # the begin of a call that is asked for comes from the server
            whole = b"".join(tokens)
            left = [] if tokens and content.endswith((whole, whole.lstrip())) else left and [b"" if tokens or len(content) < 24 else left[0], *left[1:]]
        check(left is not None and (content == SHORT or all(OWN.fullmatch(x) for x in left)), "every token of the content, and no other", (content, tokens, left, wish))

    chat, stream = Server.chat, Server.stream

    def chat_too(self, messages, route="/v1/chat/completions", **wish):
        if "chat" not in route:
            return chat(self, messages, route, **wish)
        status, r = chat(self, messages, route, **wish, logprobs=True, top_logprobs=1)
        for c in r["choices"] if status == 200 else ():
            entries = c.pop("logprobs")["content"]
            judge(c["message"]["content"], entries, wish)
            vars(self).setdefault("told", {})[json.dumps([messages, wish])] = c["message"]["content"], entries
        return status, r

    def stream_too(self, messages, **wish):
        chunks, entries, text = stream(self, messages, **wish, logprobs=True, top_logprobs=1), [], ""
        for c in (c for x in chunks for c in x["choices"]):
            check(("logprobs" in c) == bool(c["delta"].get("content")), "a stream: only with content", c)
            entries += c.pop("logprobs", {"content": []})["content"]
            text += c["delta"].get("content") or ""
        judge(text, entries, wish)
        said, told = vars(self).get("told", {}).get(json.dumps([messages, wish]), (None, []))
        check(said != text or len(told) == len(entries) and all(a["bytes"] == b["bytes"] and abs(a["logprob"] - b["logprob"]) < SHOWN * max(1, abs(a["logprob"])) for a, b in zip(told, entries)),
              "a stream has the entries of the document", (text, wish, told, entries))
        return chunks

    Server.chat, Server.stream = chat_too, stream_too
    try:
        def run(group, *more):
            with tempfile.TemporaryDirectory(dir=folder) as own:
                group(binary, Path(own), *more)

        for group, *more in ((D.ends,), (D.leading,), (D.behaviour,), (D.in_letters,), (T.answers,), (T.unmarked,), (T.held, "Qwen3"), (T.unmarked_held,), (T.mistral_answers, "Nemo"), (T.plain_calls,)):
            run(group, *more)
        import jinja_serve_check as J           # (from here on every template that is written is one the server does not know)
        run(J.channels, None)
        for part in ("answers", "held"):
            run(J.channel_calls, part)
    finally:
        Server.chat, Server.stream = chat, stream


def again(binary, path, dice):
    """Tokens that were held come again: each has its own number.  Marks of Granite 3.2 are text, so the begin of an answer is held."""
    said = [b"Here", b" is", b" mine"]
    m = D.saying(said, D.granite(5, thinks=2))
    first, names = len(D.TOKENS), m.keys["tokenizer.ggml.tokens"][1]
    then = np.array(m.tensors["output.weight"][0])
    then[:, first + 2] = 0
    then[first, first + 2] = 1                  # behind the last the first comes again
    then += np.where(then == 1, 0, dice.random(then.shape) * 0.9).astype(np.float32)
    m.tensors["output.weight"] = (then, m.tensors["output.weight"][1])
    m.write(path)
    with Server(binary, path) as s:
        for thinks in (True, False):
            status, r = s.chat([user("go")], max_tokens=7, logprobs=True, enable_thinking=thinks)
            c, tokens = r["choices"][0], [first + i % 3 for i in range(7)]
            row = logits(binary, path, [*s.ids(), *tokens], len(names))[-8:-1]
            have = c["logprobs"]["content"]
            check(status == 200 and [e["token"].encode() for e in have] == [said[i % 3] for i in range(7)] and "".join(e["token"] for e in have) == c["message"]["content"], f"held and again, {thinks}", r)
            check(len(have) == 7 and all(abs(e["logprob"] - p[t]) < SHOWN * max(1, abs(p[t])) for e, p, t in zip(have, row, tokens)), f"held and again, {thinks}: each its own number", (have, [p[t] for p, t in zip(row, tokens)]))


OPEN, SHUT = b"<tool_call>", b"</tool_call>"


def opened_last(binary, path):
    """A mark that opens a call ends the call before it, and is the last token: it is content, with its own number and not that of the first mark."""
    call = b'{"name": "f", "arguments": {}}'
    first, then = len(D.TOKENS), np.zeros((512, 512), np.float32)
    for a, b, much in (*((T.ID[t], first, 1) for t in BEGINS), (first, T.ID[OPEN], 1), (T.ID[OPEN], first + 1, 1), (first + 1, T.ID[OPEN], 0.8)):
        then[b, a] = much
    T.write(path, T.TOOLED["Qwen3"].template, [b"so", call], starts=BEGINS, end=b"<|im_end|>", matrix=then)
    with Server(binary, path) as s:
        wish = dict(max_tokens=4, logprobs=True, top_logprobs=2)
        every = s.chat([user("go")], **wish)[1]["choices"][0]["logprobs"]["content"]
        check([bytes(e["bytes"]) for e in every] == [b"so", OPEN, call, OPEN] and every[1]["logprob"] != every[3]["logprob"], "a mark at the end: the tokens", every)
        r = s.chat([user("go")], tools=[T.FREE], **wish)[1]["choices"][0]
        check(r["message"]["content"] == "so" + OPEN.decode() and len(r["message"].get("tool_calls") or []) == 1, "a mark at the end: a call and the mark", r)
        check(r["logprobs"]["content"] == [every[0], every[3]], "a mark at the end: its own number", (r["logprobs"], every))
        have = [e for c in s.stream([user("go")], tools=[T.FREE], **wish) for e in (c["choices"][0].get("logprobs") or {"content": []})["content"]]
        check(have == r["logprobs"]["content"], "a mark at the end: a stream has the same", (have, every))


def behind_a_call(binary, path):
    """White space behind a call is left out.  A stop string leaves one space of the token behind it: that has the number of its own token."""
    said = [b'{"name": "f", "arguments": {}}', b"so", b" ", b"  a"]
    first, then = len(D.TOKENS), np.zeros((512, 512), np.float32)
    chain = [T.ID[OPEN], first, T.ID[SHUT], first + 1, first + 2, first + 3]
    for a, b, much in (*((T.ID[t], chain[0], 1) for t in BEGINS), *zip(chain, chain[1:], (1, 1, 1, 0.9, 0.8))):
        then[b, a] = much
    T.write(path, T.TOOLED["Qwen3"].template, said, starts=BEGINS, end=b"<|im_end|>", matrix=then)
    with Server(binary, path) as s:
        wish = dict(max_tokens=6, logprobs=True, top_logprobs=2)
        every = s.chat([user("go")], **wish)[1]["choices"][0]["logprobs"]["content"]
        check([bytes(e["bytes"]) for e in every] == [OPEN, said[0], SHUT, *said[1:]] and every[4]["logprob"] != every[5]["logprob"], "white space behind a call: the tokens", every)
        r = s.chat([user("go")], tools=[T.FREE], stop=" a", **wish)[1]["choices"][0]
        check(r["message"]["content"] == "so " and len(r["message"].get("tool_calls") or []) == 1, "white space behind a call: the content", r)
        check(r["logprobs"]["content"] == [every[3], every[5]], "white space behind a call: its own number", (r["logprobs"], every))
        have = [e for c in s.stream([user("go")], tools=[T.FREE], stop=" a", **wish) for e in (c["choices"][0].get("logprobs") or {"content": []})["content"]]
        check(have == r["logprobs"]["content"], "white space behind a call: a stream has the same", (have, every))


PIECES = {
    "Qwen3": [b"a", b"b", b" ", b"  a", b"ab", b"{", b"}", b'{"name": "a \\"b\\"", "arguments": {}}', b"\n", b"\n\n", b"xx", b"aa", b"x", b"<tool", b"_call>", b" a"],
    "Llama 3.1": [b"{", b"}", b' "name"', b'"name"', b": ", b'"a"', b"a", b" ", b"  {", b"aa", b"b", b'{"name": "', b"\n", b"3", b"{ ", b",", b" a", b'"type"'],
    1: [b"<think>", b"</think>", b"<response>", b"</response>", b"<", b"think>", b"a", b" ", b"aa", b"b", b" a", b"\n", b"</", b"response>", b"xx", b"re", b"<<", b"a<", b"</think> <", b"</response> b"],
    2: [b"Here", b" is", b" my", b" thought process:", b" response:", b"Here is my thought process:", b"Here is my response:", b"a", b" ", b"\n", b"b", b"aa", b" a", b"He", b"re", b"  ", b"'s", b"xa"]}


def content_of(kind, raw, content):
    """-> which of all tokens of an answer have to have an entry (their places in raw), the content, and how many bytes of the first of them stand in front of it."""
    text = b"".join(raw)
    if kind == "Llama 3.1":                     # (what is no call is content from the first byte on)
        return range(len(raw)), text, 0
    if kind == "Qwen3":                         # what stands in marks is left out when it is a call, and white space behind one
        out, begin, made = [], None, False
        for i, t in enumerate([*raw, None]):
            if begin is not None and t in (OPEN, SHUT, None):
                inner = range(begin, min(i + (t == SHUT), len(raw)))
                try:
                    call = json.loads(b"".join(raw[k] for k in inner if k > begin and raw[k] != SHUT))
                    good = isinstance(call, dict) and isinstance(call.get("name"), str) and isinstance(call.get("arguments"), dict)
                except ValueError:
                    good = False
                made |= good
                out += [] if good else inner
                begin = None
            elif t not in (OPEN, SHUT, None) and begin is None and not (made and not t.strip()):
                out.append(i)
            if t == OPEN:
                begin = i
        return out, b"".join(raw[i] for i in out), 0
    said = D.parted(kind, text)[0]              # Granite: the marks are text in any pieces
    if not said:
        return [], b"", 0
    k = len(text) - len(said)
    if kind == 1 and text.lstrip().startswith(b"<think>"):      # (a mark may end it: it is where the parts in front of it end)
        k = text.index(b"</think>") + 8
        k += len(text[k:]) - len(text[k:].lstrip())
        if text.startswith(b"<response>", k):
            k += 10
            k += len(text[k:]) - len(text[k:].lstrip())
    assert text.startswith(said, k), (kind, text, said)
    ends = np.cumsum([len(t) for t in raw])
    want = [i for i, t in enumerate(raw) if ends[i] > k and ends[i] - len(t) < k + len(said)]
    return want, said, k - int(ends[want[0]] - len(raw[want[0]]))


def by_chance(binary, path, models, asked):
    """Random answers of random models: every entry, with its numbers, is the one the same token has where nothing is held back."""
    dice, noise = random.Random(165), np.random.default_rng(166)
    alike = lambda entries: [(bytes(e["bytes"]), e["logprob"], json.dumps(e["top_logprobs"])) for e in entries]
    for kind, pieces in PIECES.items():
        tools, seen = isinstance(kind, str), 0
        for _ in range(models):
            if tools:
                end = b"<|eot_id|>" if kind == "Llama 3.1" else b"<|im_end|>"
                ids = [len(D.TOKENS) + k for k in range(len(pieces))] + ([T.ID[OPEN], T.ID[SHUT]] if kind == "Qwen3" else [])
                begins = [T.ID[b] for b in BEGINS]
            else:
                end, m = b"<|end_of_text|>", D.saying(pieces, D.granite(3, thinks=1) if kind == 1 else D.granite(5, thinks=2))
                ids, begins = [len(D.TOKENS) + k for k in range(len(pieces))], [D.ID[b"<|end_of_role|>"]]
            then = np.zeros((512, 512), np.float32)
            for a in [*begins, *ids]:
                for b in dice.sample(ids, dice.randint(3, 9)):
                    then[b, a] = 0.86 + noise.random() * 0.14
                if dice.random() < 0.5:         # (the same once more: what is held and what came look alike)
                    then[a, a] = 1.0
                if a not in begins and dice.random() < 0.6:
                    then[D.ID[end], a] = 0.8 + noise.random() * 0.1
            if dice.random() < 0.7:
                for a in begins:                # (often with the begin of what is held)
                    then[ids[0] if kind != 2 else dice.choice(ids[:6]), a] = 1.05 + noise.random() * 0.05
            if kind == 1 and dice.random() < 0.6:                       # (through the reasoning into the answer, where "</" waits)
                shut = dice.choice((1, 18))     # (</think>, or with a "<" behind it)
                for a, b in (*((a, 0) for a in begins), (0, shut), (1, 2)):
                    then[ids[b], ids[a] if a in range(3) else a] = 1.3
                for b in (4, 12, 16, *[19] * (shut == 18)):     # "<", "</" and "<<", and "</response> b"
                    then[ids[b], ids[2]] = then[ids[b], ids[4]] = then[ids[b], ids[16]] = then[ids[b], ids[18]] = 1.0
            then[D.ID[end], ~then.any(axis=0)] = 0.5
            if tools:
                T.write(path, T.TOOLED[kind].template, pieces, starts=BEGINS, end=end, matrix=then)
            else:
                m.tensors["output.weight"] = (then, (512, 512))
                m.write(path)
            with Server(binary, path) as s:
                for _ in range(asked):
                    wish = dict(max_tokens=dice.choice((5, 9, 14, 25, 40)), temperature=1.0, top_k=0, top_p=1, min_p=0, seed=dice.randrange(1 << 30), logprobs=True, top_logprobs=2)
                    status, r = s.chat([user("go")], **wish)
                    every = r["choices"][0]["logprobs"]["content"]
                    raw = [bytes(e["bytes"]) for e in every]
                    check(status == 200 and b"".join(raw).decode() == r["choices"][0]["message"]["content"], f"by chance, {kind}: nothing is held", r)
                    wish |= {"tools": [T.FREE]} if tools else {"enable_thinking": True}
                    if dice.random() < 0.3:
                        wish["stop"] = dice.sample(["a", "aa", "b", " a", "<", "</", "x", "\n", "e:", "H", " "], dice.randint(1, 2))
                    status, r = s.chat([user("go")], **wish)
                    c = r["choices"][0]
                    content = (c["message"]["content"] or "").encode()
                    chunks = [x["choices"][0] for x in s.stream([user("go")], **wish)]
                    if kind == "Llama 3.1" and c["message"].get("tool_calls"):
                        continue
                    want, text, before = content_of(kind, raw, content)
                    if not (text.startswith(content) if "stop" in wish else text == content):       # (what of the calls is one is T-DNTOOL's)
                        continue
                    if "stop" in wish:          # (those of which a byte came)
                        starts = np.cumsum([-before, *(len(raw[i]) for i in want)])
                        want = [i for i, k in zip(want, starts) if k < len(content)] if content else []
                    seen += 1
                    have = alike(c["logprobs"]["content"])
                    check(have == [alike(every)[i] for i in want], f"by chance, {kind}: each token of the content with its own numbers", (wish, "raw", raw, "content", content, "want", [e[:2] for e in (alike(every)[i] for i in want)], "have", [e[:2] for e in have], c["finish_reason"], len(c["message"].get("tool_calls") or [])))
                    check(have == [e for x in chunks for e in alike(x.get("logprobs", {"content": []})["content"])] and content.decode() == "".join(x["delta"].get("content") or "" for x in chunks),
                          f"by chance, {kind}: a stream has the same", (raw, content, chunks))
        check(seen > models * asked * 0.8, f"by chance, {kind}: enough of them can be judged", seen)


def main():
    binary, dice = os.path.abspath(sys.argv[1]), np.random.default_rng(165)
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "m.gguf"
        # (no single byte: the vocabulary has those already)
        said = [b"so", b" it", b" is\"", b" \xc5", b"\x9f.", b"\n-", b" end", b" of", b" all"]
        text = b"".join(said).decode()
        template = T.TOOLED["Qwen3"].template
        q = [user("go")]
        T.write(path, template, said, starts=BEGINS, noise=(0.9, dice))
        names = [t if isinstance(t, bytes) else t.encode() for t in T.saying(said)[0]]
        with Server(binary, path) as s:
            def ask(**more):
                status, r = s.chat(q, **{"max_tokens": 30, **more})
                assert status == 200, r
                return r["choices"][0]
            bare = ask()
            check(bare["message"]["content"] == text and "logprobs" not in bare and "logprobs" not in ask(logprobs=False) and "logprobs" not in ask(logprobs=None, top_logprobs=None), "none without the wish", bare)
            for top in (0, 1, 5, 20):
                r = ask(logprobs=True, top_logprobs=top)
                prompt = s.ids()
                entries = r["logprobs"]["content"]
                check(b"".join(bytes(e["bytes"]) for e in entries).decode() == r["message"]["content"] == text and r["finish_reason"] == "stop", f"top {top}: the content", r)
                follows(binary, path, names, prompt, entries, top, f"top {top}")
                chunks = s.stream(q, max_tokens=30, logprobs=True, top_logprobs=top)
                got = [e for c in chunks for e in (c["choices"][0].get("logprobs") or {"content": []})["content"]]
                check(got == entries, f"top {top}: a stream has the same", (got, entries))
                at = 0
                for c in chunks:                # each entry comes with the first byte of its token
                    piece = c["choices"][0]["delta"].get("content", "").encode()
                    begun = sum(len(e["bytes"]) for e in entries[:at])
                    upto = sum(len(x["choices"][0]["delta"].get("content", "").encode()) for x in chunks[:chunks.index(c) + 1])
                    here = (c["choices"][0].get("logprobs") or {"content": []})["content"]
                    at += len(here)
                    check(all(sum(len(e["bytes"]) for e in entries[:k]) < upto for k in range(at)) and (at == len(entries) or begun + sum(len(e["bytes"]) for e in here) >= upto), f"top {top}: with its text", c)
                    check(("logprobs" in c["choices"][0]) == bool(piece), f"top {top}: only with content", c)
            check(ask(logprobs=True)["logprobs"]["content"][0]["top_logprobs"] == [], "top_logprobs is 0 without a word")
            for seed in range(6):               # drawn: another token than the most probable, and other settings change nothing in the numbers
                r = ask(logprobs=True, top_logprobs=3, temperature=2.5, top_k=0, top_p=1, seed=seed, max_tokens=12)
                follows(binary, path, names, s.ids(), r["logprobs"]["content"], 3, f"drawn, seed {seed}")
            r = ask(logprobs=True, top_logprobs=2, stop=[" end"])
            check(b"".join(bytes(e["bytes"]) for e in r["logprobs"]["content"]).decode() == r["message"]["content"] == text[:text.index(" end")], "a stop string: only the content", r)
            for end in ("\n- end", " it is"):            # it begins with a token: that one is content no more
                r = ask(logprobs=True, stop=[end])
                check(b"".join(bytes(e["bytes"]) for e in r["logprobs"]["content"]).decode() == r["message"]["content"] == text[:text.index(end)], f"a stop string of two tokens: {end!r}", r)
            for k in range(3):                  # a call is forbidden: the numbers are those of the model all the same, and later, too
                r = ask(logprobs=True, top_logprobs=20, **({"tools": [T.function("now")], "tool_choice": "none"} if k < 2 else {}))
                follows(binary, path, names, s.ids(), r["logprobs"]["content"], 20, f"no call may come, {k}")
            r = ask(logprobs=True, top_logprobs=2, max_tokens=4)
            check(len(r["logprobs"]["content"]) >= 3 and r["finish_reason"] == "length", "cut inside a character", r)
            r = ask(logprobs=True, top_logprobs=4, response_format={"type": "json_object"}, max_tokens=8)
            follows(binary, path, names, s.ids(), r["logprobs"]["content"], 4, "held to JSON: the numbers of the model")
            for bad, word in (({"logprobs": 1}, "logprobs must be"), ({"logprobs": "yes"}, "logprobs must be"), ({"top_logprobs": 2}, "needs logprobs"), ({"logprobs": True, "top_logprobs": 21}, "from 0 to 20"),
                              ({"logprobs": True, "top_logprobs": -1}, "from 0 to 20"), ({"logprobs": True, "top_logprobs": 1.5}, "from 0 to 20"), ({"logprobs": True, "top_logprobs": "3"}, "from 0 to 20"),
                              ({"logprobs": True, "top_logprobs": 1e30}, "from 0 to 20")):
                status, r = s.chat(q, max_tokens=5, **bad)
                check(status == 400 and word in r["error"]["message"] and "response_format" not in r["error"]["message"], f"refused: {bad}", r)
            check(ask() | {"index": 0} == bare, "and nothing of it is left for the next")
        # A call: none of its tokens is content.  Text before it is.
        call = [b"well", b" now", b"<tool_call>", b'\n{"name": "now", "arguments": {}}\n', b"</tool_call>"]
        T.write(path, template, call, starts=BEGINS, noise=(0.3, dice))
        with Server(binary, path) as s:
            for wish in ({}, {"tool_choice": "required"}):
                status, r = s.chat(q, max_tokens=60, tools=[T.function("now")], logprobs=True, top_logprobs=1, **wish)
                c = r["choices"][0]
                check(status == 200 and b"".join(bytes(e["bytes"]) for e in c["logprobs"]["content"]).decode() == (c["message"]["content"] or "") and c["message"].get("tool_calls"), f"a call, {wish}", r)
        # Reasoning has none.
        T.write(path, template, [b"<think>", b"hm", b" yes", b"</think>", b"\n\n-", b"It", b" is"], starts=BEGINS[:2], noise=(0.3, dice))
        with Server(binary, path) as s:
            status, r = s.chat(q, max_tokens=60, logprobs=True, enable_thinking=True)
            c = r["choices"][0]
            told = b"".join(bytes(e["bytes"]) for e in c["logprobs"]["content"]).decode()
            check(status == 200 and told.strip() == c["message"]["content"] and c["message"].get("reasoning_content") == "hm yes", "reasoning", r)
            chunks = s.stream(q, max_tokens=60, logprobs=True, enable_thinking=True)
            check([e for x in chunks for e in x["choices"][0].get("logprobs", {"content": []})["content"]] == c["logprobs"]["content"] and
                  not any("logprobs" in x["choices"][0] for x in chunks if "reasoning_content" in x["choices"][0]["delta"]), "reasoning in a stream has none", chunks)
        again(binary, path, dice)
        opened_last(binary, path)
        behind_a_call(binary, path)
        by_chance(binary, path, 14, 12)
        everywhere(binary, folder)
    if D.bad:
        sys.exit(f"T-LOGP: {D.bad} of {D.checks} checks failed")
    print(f"T-LOGP: {D.checks} checks passed: logprobs and top_logprobs as computed here from the logits, answers and streams, drawn tokens, stops, JSON, calls, reasoning, text that was held, answers by chance, what is refused")


if __name__ == "__main__":
    main()
