#!/usr/bin/env python3
"""T-ACT: activations as bytes (act_q8, act_q8k and act_q8kp of src/qdot.s), without a model.

Every product with a quantized matrix begins with them: the largest magnitude of a block of 32 or 256 values, divided by
127, is the block's scale; the values divided by it and rounded (to even) are its bytes; and the sums of 32 or 16 bytes are
kept.  The other checks give them ordinary numbers only.  Here a program of its own (tests/act_driver.s with build/qdot.o)
gets blocks of zeros, of equal values, with NaN and infinities in every place, subnormal numbers, those whose 127 / max
overflows, the largest finite ones, values that lie between two bytes, and random bit patterns.

The reference is the same arithmetic in NumPy, in single precision, with three rules of the processor that the AArch64 port
has to follow too: a maximum of two is the second one unless the first is larger (so a NaN in the first is lost, and one in
the second stays), taken in the order written below; a block whose maximum is a NaN is multiplied with 0 like one of zeros,
since the comparison with 0 calls a NaN equal; and what does not fit into 32 bits, or is a NaN, becomes the byte -128.

No model needed.  Usage: act_check.py <directory with the objects> [<seed>]
"""
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

import objtools

N, ROOM = 1 << 16, 1 << 20
F = np.float32
NAMES = "act_q8", "act_q8k", "act_q8kp for Q4_K and Q5_K", "act_q8kp for Q6_K"


def second(a, b):
    """The larger of two as the processor takes it: b unless a > b."""
    return np.where(a > b, a, b)


def largest(x):
    """The largest magnitude of each block (rows of 32 or 256 values), in the order of the routines."""
    v = np.abs(x).reshape(len(x), -1, 8)            # eights
    m = v[:, 0] if x.shape[1] == 32 else np.zeros_like(v[:, 0])
    for i in range(1 if x.shape[1] == 32 else 0, v.shape[1]):
        m = second(m, v[:, i])
    m = second(m[:, :4], m[:, 4:])                  # its halves, their halves, the last two
    m = second(m[:, :2], m[:, 2:])
    return second(m[:, 0], m[:, 1])


def quantized(x, block):
    """-> the bytes and the scale of each block."""
    x = x.reshape(-1, block)
    top = largest(x)
    with np.errstate(all="ignore"):
        scale = top / F(127)
        by = np.where((top == 0) | np.isnan(top), F(0), F(127) / top)
        v = np.rint(x * by[:, None])
        fits = np.abs(v) < F(2 ** 31)
        q = np.where(fits, np.clip(np.where(fits, v, 0), -128, 127), -128).astype(np.int8)
    return q, scale


def woven(q, group):
    """The order of the weights in the private K blocks: the bytes of `group` in two halves, two of each in turn."""
    q = q.reshape(-1, 2, group // 2)
    if group == 32:                                 # sub-blocks of 16, taken in pairs that stand side by side
        a, b = q[:, 0].reshape(-1, 4, 4), q[:, 1].reshape(-1, 4, 4)
        return np.concatenate([np.concatenate([a[:, :, :2], b[:, :, :2]], 2).reshape(-1, 16), np.concatenate([a[:, :, 2:], b[:, :, 2:]], 2).reshape(-1, 16)], 1)
    halves = [np.concatenate([q[:, 0, 16 * i:16 * i + 16], q[:, 1, 16 * i:16 * i + 16]], 1) for i in (0, 1)]      # sub-blocks of 32
    return np.concatenate([woven(h, 32) for h in halves], 1)


def expected(which, x, port):
    q, scale = quantized(x, 256 if which else 32)
    each = 16 if which else 32
    sums = q.reshape(-1, each).astype(np.int16).sum(1, dtype=np.int16)
    if which == 2 and not port:                     # sums of 32 in place of the first eight of each block; the others stay
        s = sums.reshape(-1, 16).copy()
        s[:, :8] = s.reshape(-1, 8, 2).sum(2, dtype=np.int16)
        sums = s.reshape(-1)
        q = woven(q, 64)
    if which == 3 and not port:
        q = woven(q, 32)
    return q.reshape(-1), scale, sums


def inputs(r):
    """N values at a time, each with a name."""
    def filled(make):
        return np.concatenate([make(i) for i in range(N // 256)]).astype(F)
    bits = r.integers(0, 1 << 32, N, dtype=np.uint32)
    yield "ordinary numbers", r.normal(0, 1, N).astype(F) * np.repeat(F(10) ** r.integers(-6, 6, N // 32), 32).astype(F)
    yield "zeros", np.zeros(N, F)
    yield "zeros of both signs and one value", filled(lambda i: np.where(np.arange(256) == i, F(-3), F(-0.0)))
    yield "equal ones", np.repeat(r.normal(0, 5, N // 256).astype(F), 256)
    for name, value in ("NaN", np.nan), ("infinity", np.inf), ("minus infinity", -np.inf):
        yield f"one {name} in every place", filled(lambda i: np.where(np.arange(256) == i, F(value), r.normal(0, 1, 256).astype(F)))
        yield f"many {name}", np.where(r.random(N) < .1, F(value), r.normal(0, 1, N).astype(F))
        yield f"nothing but {name}", np.full(N, value, F)
    yield "NaN and infinities", np.where(r.random(N) < .05, r.choice([np.nan, np.inf, -np.inf], N), r.normal(0, 1, N)).astype(F)
    yield "subnormal numbers", (bits & 0x807FFFFF).view(F)
    edge = F(127) / np.finfo(F).max
    yield "around 127 / FLT_MAX", filled(lambda i: r.uniform(-1, 1, 256) * float(edge) * (0.97 + i * 0.06 / 256))
    yield "the largest finite ones", np.where(r.random(N) < .5, np.finfo(F).max, -np.finfo(F).max).astype(F) * np.repeat(r.random(N // 32), 32).astype(F)
    yield "between two bytes", filled(lambda i: np.concatenate([[127, -127], np.arange(-127, 127) + .5]) * 2.0 ** (i % 60 - 30))
    yield "any bits", bits.view(F)
    yield "any bits of one size", (bits & 0x807FFFFF | np.repeat(r.integers(0, 256, N // 32, dtype=np.uint32), 32) << 23).view(F)


def main():
    objects = Path(sys.argv[1])
    r = np.random.default_rng(int(sys.argv[2]) if sys.argv[2:] else 1)
    port = objtools.machine(objects) == objtools.AARCH64
    failed = seen = kinds = 0
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        sh = objtools.tools(objects)
        sh("as", "--64", "-I", "src", "--defsym", f"N={N}", "-o", tmp / "driver.o", "tests/act_driver.s")
        sh("ld", "-static", "-e", "_start", "--unresolved-symbols=ignore-all", "-o", tmp / "act", tmp / "driver.o", objects / "qdot.o", *objects.glob("page.o"))
        for name, x in inputs(r):
            kinds += 1
            for which in range(4):
                p = subprocess.run([tmp / "act"], input=struct.pack("<I", which) + x.tobytes(), capture_output=True, timeout=120)
                if p.returncode or len(p.stdout) != 3 * ROOM:
                    sys.exit(f"T-ACT: the driver ended with status {p.returncode}")
                q, scale, sums = expected(which, x, port)
                for what, got, want in (("bytes", p.stdout[:ROOM], q), ("scales", p.stdout[ROOM:2 * ROOM], scale), ("sums", p.stdout[2 * ROOM:], sums)):
                    have = np.frombuffer(got[:want.nbytes], want.dtype)
                    same = have == want
                    if want.dtype == F:             # (every NaN is one; of the others the bits)
                        same = np.where(np.isnan(want), np.isnan(have), have.view(np.uint32) == want.view(np.uint32))
                    if not same.all():
                        failed += 1
                        i = int(np.nonzero(~same)[0][0])
                        print(f"FAIL {NAMES[which]}, {name}: {what}: {int((~same).sum())} of {len(want)}, the first at {i}: {have[i]}, not {want[i]}")
                    if got[want.nbytes:].strip(b"\x5a"):
                        failed += 1
                        print(f"FAIL {NAMES[which]}, {name}: {what}: written behind their end")
                    seen += len(want)
    if failed:
        sys.exit(f"T-ACT: {failed} faults")
    print(f"T-ACT: four routines on {kinds} kinds of values, {seen:,} bytes, scales and sums as the arithmetic gives them")


if __name__ == "__main__":
    main()
