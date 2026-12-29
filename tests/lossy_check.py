#!/usr/bin/env python3
"""T-LOSSY: the rows of option -q (GT_N6, GT_N5, GT_N4: a Q8_0 matrix stored with 6, 5 or 4 bits
a value, src/model.s and kern_n* in src/qdot.s).

Writes a small file with one Q8_0 matrix, every byte random and every block with a scale of its
own, and asks `inferasm test-linear` for its product with 1 to 33 activations, placed as a model run
places it (INFERASM_TEST=localize), with every level of kernels the processor has and with 1 and 3
threads.  The stored form is computed here a second time: a value q is q * (L - 1) / 127 to the
nearest integer, L = 2^(bits - 1), and the scale of its block is multiplied by 127 / (L - 1) and
rounded to f16.  Every result must be the product of that form (to a millionth of the sum of
magnitudes; without the option it is a thousand times as far), and all levels, thread counts and
binaries must write the same bytes.

These rows have no kernel for several activations: a batch is computed one by one, and what
the batch shows is that every activation gets its own result.

`--bits <sha256>` asks for the outputs with that checksum, the ones the x86 engine writes, where that
engine does not run (the random numbers are computed here, so it holds on every machine);
LOSSY_BITS=1 prints it.  No model needed.

usage: lossy_check.py [--bits <sha256>] <inferasm> [<inferasm> ...]
"""
import hashlib
import os
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).parent))
from isa_check import Q8_0, activation, clean, gguf, levels, quantized  # noqa: E402
from kfile_check import integers  # noqa: E402

ROWS, N = 70, 1024
NEAR = 1e-6
BATCHES = (1, 3, 4, 8, 33)


def activations(count):
    """Those of test-linear with -b count (src/main.s)."""
    if count == 1:
        return activation(N)[None]
    k, i = np.arange(count)[:, None], np.arange(N)[None]
    return (((37 * i + 11 * k) % 101 - 50).astype(np.float32) / (50 + 10 * ((i // 256 + 3 * k) % 7)).astype(np.float32))


def stored(d, q, bits):
    """The weights as -q bits keeps them, from the scales and values of the blocks, in f64."""
    top = (1 << (bits - 1)) - 1
    part = np.float32(top) / np.float32(127)
    less = np.rint(q.astype(np.float32) * part).clip(-top, None)
    scale = (d.astype(np.float32) * (np.float32(1) / part)).astype(np.float16)
    return (scale.astype(np.float64)[:, None] * less).reshape(ROWS, N)


def main():
    args, record = sys.argv[1:], None
    if args[:1] == ["--bits"]:
        record, args = args[1], args[2:]
    if not args:
        sys.exit(__doc__)
    count = ROWS * N // 32
    q = (integers(count * 32, 20261228) >> np.uint64(56)).astype(np.uint8).view(np.int8).reshape(count, 32)
    r = integers(count, 5)
    d = ((0.002 + 0.02 * ((r >> np.uint64(40)).astype(np.float64) / (1 << 24))) * np.where(r & np.uint64(1), 1, -1)).astype(np.float16)
    raw = np.concatenate([d[:, None].view(np.uint8), q.view(np.uint8)], axis=1)
    plain = (d.astype(np.float64)[:, None] * q).reshape(ROWS, N)
    runs, worst, total = 0, 0.0, hashlib.sha256()
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "lossy.gguf"
        gguf(path, [("blk.0.q.weight", Q8_0, (N, ROWS), raw.tobytes())])
        for bits in (6, 5, 4):
            w = stored(d, q, bits)
            for batch in BATCHES:
                x = np.stack([quantized(a.astype(np.float32), 32) for a in activations(batch)])
                want, size = x @ w.T, np.abs(x) @ np.abs(w).T
                far = (np.abs(x @ plain.T - want) / size).max()
                if far < 1000 * NEAR:
                    sys.exit(f"T-LOSSY: {bits} bits: the product without the option is as near ({far:.2g})")
                first = None
                for binary in args:
                    for level in levels(binary):
                        for threads in (1, 3):
                            what = f"T-LOSSY: {binary} {level} -q {bits} -b {batch} -t {threads}"
                            done = subprocess.run([binary, "-t", str(threads), "-b", str(batch), "-q", str(bits),
                                                   "test-linear", "blk.0.q.weight", path], capture_output=True,
                                                  env={**clean(), "INFERASM_ISA": level, "INFERASM_TEST": "localize"})
                            if done.returncode:
                                sys.exit(f"{what}: status {done.returncode}: {done.stderr.decode()[-300:]}")
                            got = np.frombuffer(done.stdout, "<f4").reshape(-1, batch, ROWS)
                            if len(got) != (1 if batch == 1 else 2):    # the batch, then one by one
                                sys.exit(f"{what}: {len(got)} times the results")
                            off = (np.abs(got - want) / size).max()
                            worst = max(worst, off)
                            if not off < NEAR:
                                sys.exit(f"{what}: {off:.2g} of the sum of magnitudes from the product of the stored form")
                            first = first or done.stdout
                            if first != done.stdout:
                                sys.exit(f"{what}: other bytes than the runs before it")
                            runs += 1
                total.update(first)
    print(f"T-LOSSY: {runs} runs with 6, 5 and 4 bits a value: the product of the stored form ({worst:.1g} of the sum "
          "of magnitudes at most), the same bytes with every level, thread count and binary")
    if record and total.hexdigest() != record:
        sys.exit(f"T-LOSSY: not the bits of the x86 engine (sha256 {total.hexdigest()})")
    if record:
        print("T-LOSSY: the bits of the x86 engine as recorded")
    elif os.environ.get("LOSSY_BITS"):
        print("LOSSYBITS", total.hexdigest())


if __name__ == "__main__":
    main()
