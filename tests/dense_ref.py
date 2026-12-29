#!/usr/bin/env python3
"""The dense decoders (llama, qwen2, qwen3, qwen35) against llama.cpp on a real model, by hand (no
part of `make check`: it needs the model file and the reference tool of a llama.cpp tree,
`make build/ref W=<tree>`):

    dense_ref.py <inferasm> <build/ref> <model.gguf> float
    dense_ref.py <inferasm> <build/ref> <model.gguf> <the same weights as floats.gguf>

  - the tokens of the texts of embed_ref.py and of more with numbers, special names and
    marks: `inferasm tokenize` against llama_tokenize, id for id.  The token that
    llama.cpp puts before every text is taken from its output: `tokenize` does not print
    the engine's, which shows in the third comparison only;
  - the logits of every token of three texts: `inferasm -l fwd` against llama_decode, by
    the cosine of the two vectors, each less its mean, and by the most likely token;
  - 48 tokens after each of five beginnings, the most likely every time: `inferasm gen`
    against the same loop with llama.cpp.

What passes is in docs/decisions.md, D110, with what was changed and when.
`float`, for a file whose matrices are floats: both programs compute the same products, so
every cosine is 0.9999 or more, and where the most likely token is another, the two
largest logits of llama.cpp lie less than 0.05 apart.  For a quantized file both quantize
the activations of a product, and not alike (inferasm not at all for Q5_0 and Q5_1), so
neither is the measure of the other.  Then the third file has the same weights as floats, rounded to half precision
(`llama-quantize --allow-requantize <model> <file> F16`), its logits by llama.cpp are what
both should give, and inferasm may be 1.25 times as far from them as llama.cpp is, by the
mean of 1 - cosine, and 19 of 20 most likely tokens are those of llama.cpp; a generation
may leave that of llama.cpp where its two largest logits lie less than 1 apart, and is
compared as far as that.
"""
import os
import re
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np

MORE = [
    "12345 123 12 1 1234567890 3.14159 1,000,000 2026-12-28T10:05:00Z 0x1F600",
    "x²³¹ ½¾ ⅧⅨ ٣٤٥٦ 一二三 １２３４５",
    "<|im_start|>user\nmerhaba<|im_end|> <|eot_id|> <|begin_of_text|> </s>",
    "a\u0301b\u0327c\u0331 \u0301 #\u0301 1\u03012 क्षि ที่ את",
    " ", "\n\n\n", "a", "   indented\n\tcode  \n", "'s 'LL 'x I'Ve DON'T",
    "SELECT COUNT(*) FROM users WHERE id >= 1000 AND name LIKE '%çğ%';",
    "🙂🙂🏽👩‍👩‍👧 ✓✓✓ →→ …",
]
PASSAGES = [
    "The city of Istanbul lies on both sides of the Bosphorus, the strait that connects the Black Sea with the Sea of "
    "Marmara. Its history goes back about 2,700 years; it was the capital of three empires and has about 15 million people.",
    "Ankara, Türkiye'nin başkenti ve en kalabalık ikinci şehridir. İlk yerleşim izleri taş devrine kadar uzanır; bugün "
    "nüfusu 5,8 milyonu aşmıştır ve ülkenin birçok kurumunun merkezi buradadır.",
    "def primes(n):\n    \"\"\"All primes below n.\"\"\"\n    sieve = [True] * n\n    for i in range(2, int(n ** 0.5) + 1):\n"
    "        if sieve[i]:\n            sieve[i * i::i] = [False] * len(sieve[i * i::i])\n    return [i for i in range(2, n) if sieve[i]]\n",
]
STARTS = ["The capital of France is", "Once upon a time, there was a", "Bir varmış bir yokmuş,", "1, 2, 3, 4, 5, 6,",
          "def fibonacci(n):\n    "]
NEW = 48


def main():
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    exe, ref, model, kind = sys.argv[1:]
    exact = kind == "float"
    threads = os.environ.get("REF_THREADS", "24")
    source = (Path(__file__).resolve().parent / "embed_ref.py").read_text()
    texts = eval(re.search(r"^TEXTS = (\[.*?^\])", source, re.S | re.M).group(1)) + MORE + PASSAGES
    bad = 0

    def run(*words):
        r = subprocess.run([str(w) for w in words], capture_output=True, timeout=600)
        if r.returncode:
            sys.exit(f"{' '.join(str(w)[:60] for w in words[:6])}: status {r.returncode}, {r.stderr.decode(errors='replace')[-300:]}")
        return r.stdout.decode(errors="replace")

    def theirs(*texts):
        return [[int(x) for x in line.split()] for line in run(ref, model, "special", *texts).splitlines()]

    def mine(text):
        return [int(x) for x in run(exe, "-t", 1, "tokenize", text, model).split()]

    wanted = theirs("a", *texts)
    first = wanted.pop(0)[:-1]                  # the token before every text, if there is one
    assert len(first) < 2
    assert len(wanted) == len(texts)
    same = 0
    with ThreadPoolExecutor(4) as pool:
        got = list(pool.map(mine, texts))
    for n, text in enumerate(texts):
        a, b = first + got[n], wanted[n]
        same += a == b
        if a != b:
            at = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
            print(f"text {n}: {len(a)} tokens for {len(b)}, the first other one at {at}: {a[at:at + 6]} for {b[at:at + 6]}  {text[:50]!r}")
    bad += same != len(texts)
    print(f"tokens: {same} of {len(texts)} texts as llama.cpp has them" + (f"; llama.cpp puts {first[0]} before each" if first else ""))

    def logits(words, count, head):             # head: the bytes before those of a token
        run(*words)
        raw = np.fromfile(f"{folder}/logits", np.uint8).reshape(count, -1)
        x = raw[:, head:].copy().view(np.float32).astype(np.float64)
        return x, (x - x.mean(axis=1, keepdims=True)) / x.std(axis=1, keepdims=True) / x.shape[1] ** 0.5

    cosines, agree, far, off = [], [], 0.0, []
    with tempfile.TemporaryDirectory() as folder:
        for ids in wanted[-len(PASSAGES):]:
            out = f"{folder}/logits"
            have, x = logits((exe, "-t", threads, "-b", 128, "-l", "fwd", out, ",".join(map(str, ids)), model), len(ids), 40)
            want, y = logits((ref, model, "logits", out, *ids), len(ids), 0)
            assert have.shape == want.shape, (have.shape, want.shape)
            cosines += (x * y).sum(axis=1).tolist()
            if not exact:
                _, z = logits((ref, kind, "logits", out, *ids), len(ids), 0)
                off += list(zip(1 - (x * z).sum(axis=1), 1 - (y * z).sum(axis=1)))
            for h, w in zip(have, want):
                top = np.sort(w)[-2:]
                agree.append(h.argmax() == w.argmax())
                if not agree[-1]:
                    far = max(far, top[1] - top[0])
    least, mean, share = min(cosines), float(np.mean(cosines)), float(np.mean(agree))
    ok = least >= 0.9999 and far < 0.05
    if not exact:
        a, b = np.mean(off, axis=0)
        ok = a <= 1.25 * b and share >= 0.95
        print(f"from the logits of the weights as floats, by the mean of 1 - cosine: inferasm {a:.6f}, llama.cpp {b:.6f}")
    bad += not ok
    print(f"logits: {len(cosines)} tokens, cosine at least {least:.7f}, mean {mean:.7f}; the same most likely token {sum(agree)} times"
          + (f", else its logit {far:.4f} above the second at most" if sum(agree) < len(agree) else "") + ("" if ok else "  FAIL"))

    limit = 0.05 if exact else 1.0
    for start in STARTS:
        want = [line.split() for line in run(ref, model, "greedy", NEW, *theirs(start)[0]).splitlines()]
        lines = run(exe, "-t", threads, "gen", NEW, start, model).split("\n", 1)
        have = [int(x) for x in lines[0].split()]
        ids = [int(w[0]) for w in want]
        at = next((i for i, (x, y) in enumerate(zip(have, ids)) if x != y), None)
        if at is None:
            ok = len(have) == len(ids)
            note = f"{len(have)} tokens alike"
        else:
            gap = float(want[at][1])
            ok = gap < limit
            note = f"{at} tokens alike, then another where the two largest logits lie {gap:.4f} apart"
        bad += not ok
        print(f"gen {start!r}: {note}{'' if ok else '  FAIL'}; {lines[1][:60]!r}")
    print("as written down" if not bad else f"{bad} of the comparisons fail")
    sys.exit(bad > 0)


main()
