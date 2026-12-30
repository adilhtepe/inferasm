#!/usr/bin/env python3
"""T-DNGEN: `inferasm gen` with the dense decoders (src/zzdense.s) on small
models the test writes.

A model is one of T-DENSE's (tests/dense_check.py) with a tokenizer: the 256 bytes, a few
merges, special tokens. The tokens `gen` prints must be the most likely ones by the pass
written in NumPy in T-DENSE, one after the other, for the tokens `tokenize` gives for the
text (T-TOKFILE compares those with a tokenizer in Python), with the token before every
text where the file has one: its key says so, and without that key the tokenizer
"llama-bpe" does, and "tekken" and SPM. Behind an end token nothing more comes: one the file names by its number
or one with a name that llama.cpp knows. The text behind the numbers is that of the
tokens, without the end token and without numbers the tokenizer has no token for. All of
it is the same with every number of tokens per batch, of threads, every level of kernels
and in every binary given (the AArch64 port beside the x86 engine). The ids come one by
one, thousands of them have room, and of two tokens as likely as each other it is the
first. Then what must be refused: without room for the tokens, without a token to begin
with. No model needed.

Usage: dngen_check.py <inferasm> [<inferasm> ...]
"""
import os
import select
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import dense_check as dc
from embed_check import BOOL, SLOW            # (and its form of dc.value, for a bool and texts)
from spm_check import BYTE, CONTROL, NORMAL, Vocabulary
from tokfile_check import mapped

ROWS = 420                              # more than there are tokens
NAMES = {300: b"<|end_of_text|>", 301: b"<|begin_of_text|>", 302: b"<|eot_id|>"}
MERGES = [b"t h", b"th e", b"1 2", b"12 3"]
NEW = 14
LONG = 9000                             # tokens of one long run: far more than a page of ids
TEXTS = ["the cat sat on 1234567 mats", "Merhaba dünya", "a", "x" * 300 + " the end"]
bad = checks = 0


def check(ok, what, note=""):
    global bad, checks
    checks += 1
    if not ok:
        bad += 1
        print(f"T-DNGEN: {what}: {str(note)[:400]}", flush=True)


def vocabulary(names):
    v = [bytes([b]) for b in range(256)] + [m.replace(b" ", b"") for m in MERGES]
    v += [f"w{n}".encode() for n in range(len(v), 400)]
    for n, name in names.items():
        v[n] = name
    return v


def model(arch, pre, names=NAMES, keys=None, **more):
    m = dc.Model(arch, vocab=ROWS, spare=False, **more)
    m.names = vocabulary(names)
    m.keys |= {"tokenizer.ggml.model": (dc.STR, "gpt2"), "tokenizer.ggml.pre": (dc.STR, pre),
               "tokenizer.ggml.tokens": (dc.ARR, [mapped(t) for t in m.names]),
               "tokenizer.ggml.merges": (dc.ARR, MERGES), "tokenizer.ggml.bos_token_id": (dc.U32, 301)}
    m.keys |= {"tokenizer.ggml." + k: v for k, v in (keys or {}).items()}
    return m


def spm(m, *drop):
    """The model with the tokenizer SPM (T-SPM): the same texts of tokens, and one with a blank."""
    m.names[298], m.names[299] = b" ", b" the"
    voc = Vocabulary([(b"<0x%02X>" % b, BYTE, 0.0) for b in range(256)] + [(t.replace(b" ", "\u2581".encode()), CONTROL if n in NAMES else NORMAL, -float(n))
                                                                          for n, t in enumerate(m.names[256:], 256)])
    for k in ("pre", "merges", "token_type", *drop):
        m.keys.pop("tokenizer.ggml." + k, None)
    m.keys |= voc.keys()
    m.spm = voc
    return m


def run(binary, words, env=None):
    return subprocess.run([binary, *map(str, words)], capture_output=True, env=env, timeout=600 * SLOW, stdin=subprocess.DEVNULL)


def greedy(m, ids, n):
    """n most likely tokens after ids, by the pass in double precision."""
    ids, new = list(ids), []
    for _ in range(n):
        logits = m.run(ids)["logits", -1][-1]
        second, first = np.argsort(logits)[-2:]
        assert logits[first] - logits[second] > 1e-5 * np.abs(logits).max(), "two tokens as likely as each other: take another seed"
        new.append(int(first))
        ids.append(int(first))
    return new


def expected(m, new, ends):
    at = next((i for i, t in enumerate(new) if t in ends), len(new))
    text = b"".join(m.names[t] for t in new[:at] if t < len(m.names))
    return "".join(f"{t} " for t in new[:at + 1]).encode() + b"\n" + text + b"\n"


def main():
    binaries = sys.argv[1:]
    if not binaries:
        sys.exit(__doc__)
    MODELS = {                          # the model, the token before every text
        "qwen3": (model("qwen3", "qwen2", KL=32, qknorm=True), None),
        "llama, no key": (model("llama", "llama-bpe", freqs=True, base=500000.0), 301),
        "llama, falcon3, no key": (model("llama", "falcon3", freqs=True), 301),
        "llama, seed-coder, no key": (model("llama", "seed-coder", freqs=True), None),
        "llama, smollm, no key": (model("llama", "smollm", freqs=True), None),
        "llama, trillion, no key": (model("llama", "trillion", freqs=True), None),
        "llama, minicpm5, no key": (model("llama", "minicpm5", freqs=True), None),
        "llama, not before": (model("llama", "llama-bpe", keys={"add_bos_token": (BOOL, False)}, kinds={"": "q8"}, FF=160), None),
        "llama, tekken, no key": (model("llama", "tekken", freqs=True), 301),
        "mistral3": (model("mistral3", "tekken", keys={"add_bos_token": (BOOL, True)}, KL=32, own_output=False, base=1e6,
                           yarn={**dc.PUBLISHED, "original_context_length": 6}), 301),
        "llama, SPM, no key": (spm(model("llama", "")), 301),
        "llama, SPM, no names": (spm(model("llama", ""), "bos_token_id"), 1),     # (1 and 2 are the tokens before and behind a text then)
        "mistral3, SPM, not before": (spm(model("mistral3", "", keys={"add_bos_token": (BOOL, False)}, KL=32, own_output=False, base=1e6)), None),
        "qwen2, before": (model("qwen2", "qwen2", keys={"add_bos_token": (BOOL, True), "bos_token_id": (dc.I32, 7)}, bias="qkv", D=96, FF=288, H=2,
                                KV=1, kinds={"": "q50", "down": "q51"}, own_output=False), 7),
    }
    tokens = 0
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "m.gguf"
        for name, (m, before) in MODELS.items():
            m.write(path)
            for n, text in enumerate(TEXTS):
                what = f"{name}, text {n}"
                r = run(binaries[0], ["tokenize", text, path])
                ids = ([] if before is None else [before]) + [int(x) for x in r.stdout.split()]
                check(r.returncode == 0 and len(ids) > (before is not None), f"{what}: tokenize", r.stderr[-200:])
                if n == 0:
                    check(hasattr(m, "spm") or (259 in ids) == (m.keys["tokenizer.ggml.pre"][1] in ("llama-bpe", "falcon3", "minicpm5", "trillion")),
                          f"{what}: 123 is one token where the expression takes digits together", ids)
                if hasattr(m, "spm"):
                    check(ids[before is not None:] == m.spm.encode(text), f"{what}: the tokens of the definition of SPM", ids)
                new = greedy(m, ids, NEW)
                tokens += len(new)
                want = expected(m, new, set(NAMES) - {301} | ({2} if hasattr(m, "spm") else set()))
                for binary in binaries:
                    for level, env in dc.levels(binary):
                        for batch, threads in ((None, 1), (1, 4), (3, 2), (128, 4)):
                            words = ["-t", threads] + (["-b", batch] if batch else []) + ["gen", NEW, text, path]
                            r = run(binary, words, env)
                            check(r.returncode == 0 and r.stdout == want and not r.stderr,
                                  f"{what}, {os.path.basename(binary)} {level} -b {batch} -t {threads}", (r.returncode, r.stderr, r.stdout, want))
            if name == "qwen3":
                first, plain = greedy(m, [97], NEW), m

        # The end of a text.  `first` = what the first model gives after "a"; the third of them that
        # is a token of its own kind ends the text, by its number or by its name.
        end = next(t for i, t in enumerate(first) if 260 <= t < 400 and t not in NAMES and i >= 1 and t not in first[:i])
        cases = [(f"{k}_token_id", dict(keys={f"{k}_token_id": (kind, end)})) for k, kind in (("eos", dc.U32), ("eot", dc.I32), ("eom", dc.U32))]
        cases += [(s.decode(), dict(names=NAMES | {end: s}))
                  for s in (b"<|eot_id|>", b"<|eom_id|>", b"<|end_of_text|>", b"<|im_end|>", b"<|endoftext|>",
                            b"</s>", b"<|fim_pad|>", b"<|repo_name|>", b"<|file_sep|>")]
        cases += [("the first new token ends the text", dict(keys={"eos_token_id": (dc.U32, first[0])}))]
        for what, more in cases + [("no end", {}), ("a name like one", dict(names=NAMES | {end: b"<|im_end|"})),
                                   ("an end past the vocabulary", dict(keys={"eos_token_id": (dc.U32, 410)}))]:
            m = model("qwen3", "qwen2", KL=32, qknorm=True, **({"names": {301: NAMES[301]}} | more))
            m.write(path)
            ends = {first[0] if "first new" in what else end} if (what, more) in cases else set()
            want = expected(m, first, ends)
            check(len(want.split(b"\n")[0].split()) == (first.index(*ends) + 1 if ends else NEW), f"{what}: the case is one", want)
            for binary in binaries:
                r = run(binary, ["gen", NEW, "a", path])
                check(r.returncode == 0 and r.stdout == want, f"{what}, {os.path.basename(binary)}", (r.returncode, r.stderr, r.stdout, want))

        # The end of a text of the tokenizer SPM where the file names none: 2.  All rows of the output matrix but its and that of 97 are 0,
        # and which of the two is greater is a matter of their signs, so one of the two models ends at once.
        # And where it names another one, 2 is a token as any.
        ended = []
        for sign, named in ((1, None), (-1, None), (1, 5), (-1, 5)):
            m = spm(model("llama", "", names={301: NAMES[301]}, keys={"eos_token_id": (dc.U32, named)} if named else {}))
            out = m.tensors["output.weight"]
            rows = np.zeros(tuple(reversed(out[1])), np.float32)
            rows[2], rows[97] = sign, -sign
            m.tensors["output.weight"] = (rows, out[1])
            m.write(path)
            new = greedy(m, [301, *m.spm.encode(b"a")], 1)[0]
            assert new in (2, 97)
            ended.append(new)
            for binary in binaries:
                r = run(binary, ["gen", 1, "a", path])
                check(r.returncode == 0 and r.stdout == (b"97 \na\n" if new == 97 else b"2 \n\x02\n" if named else b"2 \n\n"), f"SPM, the end that {'a' if named else 'no'} key names, {os.path.basename(binary)}", (r.returncode, r.stderr, r.stdout, new))
        assert sorted(ended) == [2, 2, 97, 97]

        # A key of the token before a text that is no bool counts as none: llama-bpe has the token.
        m = model("llama", "llama-bpe", keys={"add_bos_token": (dc.STR, "")})
        m.write(path)
        want = expected(m, greedy(m, [301, 97], NEW), set(NAMES) - {301})
        other = expected(m, greedy(m, [97], NEW), set(NAMES) - {301})
        check(want != other, "add_bos_token as a text: the case is one")
        for binary in binaries:
            r = run(binary, ["gen", NEW, "a", path])
            check(r.returncode == 0 and r.stdout == want, f"add_bos_token as a text, {os.path.basename(binary)}", (r.returncode, r.stderr, r.stdout, want))

        # Rows of the output matrix that are all 0: every token is as likely, and the first is taken.
        m = model("qwen3", "qwen2", KL=32, qknorm=True, names={})
        m.tensors["output.weight"] = ("f32", m.tensors["output.weight"][1], 0.0)
        m.write(path)
        assert not m.w["output.weight"][0].any()
        for binary in binaries:
            r = run(binary, ["gen", 3, "a", path])
            check(r.returncode == 0 and r.stdout == b"0 0 0 \n\0\0\0\n", f"tokens as likely as each other, {os.path.basename(binary)}", (r.returncode, r.stderr, r.stdout))

        # Many tokens: the ids and the text have room, in every build the same ones.  And each id
        # is there before the next is computed: the first that a reader gets is far from all of them.
        m = model("qwen3", "qwen2", KL=32, qknorm=True, KV=1, H=2, FF=32, blocks=1, context=None, names={})
        m.write(path)
        long = None
        for binary in binaries:
            r = run(binary, ["-t", 4, "gen", LONG, "x", path])
            long = long or r.stdout
            check(r.returncode == 0 and len(r.stdout.split(b"\n")[0].split()) == LONG and r.stdout == long,
                  f"{LONG} tokens, {os.path.basename(binary)}", (r.returncode, r.stderr, len(r.stdout)))
            with subprocess.Popen([binary, "-t", "1", "gen", str(LONG), "x", str(path)], stdout=subprocess.PIPE, bufsize=0) as p:
                ready = select.select([p.stdout], [], [], 600)[0]
                piece = os.read(p.stdout.fileno(), 1 << 16) if ready else b""
                p.kill()
            check(0 < len(piece.split()) < LONG / 2 and b"\n" not in piece, f"the ids one by one, {os.path.basename(binary)}",
                  (len(piece), piece[:40]))

        # Room, and what is refused.
        def file(**more):
            context = more.pop("context", 2048)
            m = model("qwen3", "qwen2", KL=32, qknorm=True, context=context, **more)
            m.write(path)
        adapter = Path(folder) / "adapter.gguf"
        dc.lora_file(adapter, [("blk.0.attn_q.weight.lora_b", np.ones((128, 1), np.float32)), ("blk.0.attn_q.weight.lora_a", np.ones((1, 64), np.float32))],
                     (("general.architecture", 8, "qwen4exp"), ("adapter.type", 8, "lora"), ("adapter.lora.alpha", 6, 1.0)))
        bos = lambda **k: dict(keys={"add_bos_token": (BOOL, True)} | k)
        NONE, CTX, BOS = "the text has no token", "context_length", "puts a token before every text"
        refused = [
            ("just the context", dict(context=3 + 5), ["gen", 5, "abc"], None),
            ("one more than the context", dict(context=3 + 4), ["gen", 5, "abc"], CTX),
            ("the token before counts", dict(context=3 + 5, **bos()), ["gen", 5, "abc"], CTX),
            ("no tokens to generate", {}, ["gen", 0, "abc"], b"\n\n"),
            ("no text", {}, ["gen", 5, ""], NONE),
            ("no text, but a token before it", bos(), ["gen", 5, ""], None),
            ("2^20 tokens", dict(context=None), ["gen", 2 ** 20, "a"], CTX),
            ("2^63 tokens", dict(context=None), ["gen", 2 ** 63, "a"], CTX),
            ("2^64 - 1 tokens, 0 with the text", dict(context=None), ["gen", 2 ** 64 - 1, "a"], CTX),
            ("2^64 + 1 tokens", {}, ["gen", 2 ** 64 + 1, "a"], "usage: "),
            ("ten times 2^63", {}, ["gen", 10 * 2 ** 63, "a"], "usage: "),
            ("zeros before the number", {}, ["gen", "0" * 30 + "5", "abc"], None),
            ("no number", {}, ["gen", "five", "a"], "usage: "),
            ("a number and more", {}, ["gen", "5x", "a"], "usage: "),
            ("an empty number", {}, ["gen", "", "a"], "usage: "),
            ("a token before that is none", bos(bos_token_id=(dc.U32, 400)), ["gen", 5, "a"], BOS),
            ("a token before of another type", bos(bos_token_id=(dc.STR, "a")), ["gen", 5, "a"], BOS),
            ("an adapter", {}, ["--lora", adapter, "gen", 5, "a"], "adapters are not applied"),
        ]
        for what, more, words, word in refused:
            file(**more)
            for binary in binaries:
                r = run(binary, [*words, path])
                err = r.stderr.decode(errors="replace")
                if word is None or isinstance(word, bytes):
                    ok = r.returncode == 0 and (len(r.stdout.split(b"\n")[0].split()) == 5 if word is None else r.stdout == word)
                else:
                    ok = r.returncode == 1 and not r.stdout and word in err
                check(ok, f"{what}, {os.path.basename(binary)}", (r.returncode, err, r.stdout, word))
    print(f"T-DNGEN: {len(MODELS)} models, {tokens} tokens as the pass in NumPy gives them, {len(cases)} ends of a text, "
          f"{len(refused)} command lines, {len(binaries)} binaries; {checks} checks, failures: {bad}")
    sys.exit(bad > 0)


if __name__ == "__main__":
    main()
