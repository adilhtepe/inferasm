#!/usr/bin/env python3
"""T-MATH: the functions of math2.s and vec.s against NumPy.

`inferasm test-math <file>` applies sigmoidf, siluf, softplusf, sincos, vec_silu, vec_sigmoid,
swiglu, vec_mul, vec_scale, rms_norm (without and with weights), rms_norm4 and f16_round
to the floats of a file and writes the results. Five files are written here: 805 values
between -30 and 30, so that softplusf passes its switch at 20 and sincos sees every
quadrant; 85 values up to 1e-3, where the eps of the norm decides its scale; 85 values
up to +-100, beyond the two bounds that expf and vexp8 hold their argument to; 85 with
every kind of NaN, infinities, the largest numbers, zeros of both signs and subnormal
numbers, in every lane and in the tails; and the angles the rotation of the positions takes the sine and cosine of (SPEC.md 10), 32 for each
of a sample of positions up to the last of the context, MAX_CTX - 1. Each result
must be within a bound, about twice the error found (1.2e-7 to 3.5e-7 of the value, 6e-8
for sincos, none for f16_round), of the function as NumPy computes it in double
precision. For the values that are no numbers the reference has the rule of the engine:
expf and vexp8 take a NaN as their upper bound, and everything else passes one on; the sine and
cosine of an infinity are no finite number. With several binaries, their outputs must also
be the same bit for bit (the AArch64 port against the x86 engine), but for the bits of a
NaN, whose sign the processors make differently; `--bits <sha256>` asks
every binary for the output with that checksum, the one of the x86 engine, where that
engine cannot be built. Without `--bits`, MATH_BITS=1 prints the checksum of the output
(of the first binary; the others wrote the same): run on the x86 engine, that is how the
recorded one is renewed. No model needed.

Usage: math_check.py [--bits <sha256>] <inferasm> [<second inferasm> ...]
"""
import hashlib
import os
import re
import subprocess
import sys
import tempfile

import numpy as np

binaries, bits = sys.argv[1:], None
if binaries[:1] == ["--bits"]:
    bits, binaries = binaries[1], binaries[2:]
if not binaries:
    sys.exit(__doc__)
LO, HI = float(np.float32(-87.3365478515625)), float(np.float32(88.3762626647949))
EPS = float(np.float32(1e-6))


def numbers(count, modulus, divisor, seed):
    """`count` multiples of 1 / divisor between -+(modulus // 2) / divisor: the same on every
    machine and version of NumPy, so that the checksum of the output can be recorded."""
    state, values = seed, []
    for _ in range(count):
        state = (state * 6364136223846793005 + 1442695040888963407) % (1 << 64)
        values.append(((state >> 33) % modulus - modulus // 2) / divisor)
    return values


def angles(positions):
    """The 32 angles of each position, multiplied on in single precision as rope's are."""
    scale, out = np.float32(1e7 ** (-2 / 64)), []
    for p in positions:
        theta = np.float32(p)
        for _ in range(32):
            out.append(float(theta))
            theta = np.float32(theta * scale)
    return out


# Five files.  Wide: 805 values (8 * 100 + 5: the vector loops and their tails) between -30
# and 30.  Small: values up to 1e-3, where the eps of the norm decides its scale.  Far:
# values up to +-100, beyond the bounds expf and vexp8 hold their argument to.  Edges: what is no
# number, and the largest and the smallest ones, by their bits.  Angles: of
# the first positions, of the borders (the 512 pools of 9.3, the powers of two, the limits
# of the context so far) and of 24 others; from 65,520 on a value is infinite in half precision.
wide = numbers(805, 60001, 1000, 1225)
wide[:8] = (1.7, 0.0, -0.0, 20.0, 20.5, -25.0, 1e-3, 19.999)   # x[0] is the factor of vec_scale
small = numbers(85, 2001, 1e6, 7)
far = numbers(85, 200001, 1000, 11)
far[:8] = (3.25, 88.5, -88.5, 100.0, -100.0, 88.37, -87.33, 87.0)
with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "src", "defs.inc")) as f:
    MAX_CTX = int(re.search(r"^\.equ MAX_CTX, (\d+)", f.read(), re.M).group(1))
borders = [1, 0, 2, 3, 4, 5, 2050, 2051, 2052, 65503, 65504, 65519, 65520]
borders += [p + d for p in (4096, 65536, 98304, 131072, 196608) for d in (-1, 0, 1)]
borders += [MAX_CTX - d for d in (4, 3, 2, 1)]
others = [int((v + 1) / 2 * MAX_CTX) for v in numbers(24, 2000001, 1000000, 23)]
turned = angles(borders + others)
EDGES = [0x7FC00000, 0xFFC00000, 0x7F800000, 0xFF800000, 0x7FA00000, 0xFF800001, 0x7FFFFFFF, 0x7F7FFFFF, 0xFF7FFFFF,
         0x00000000, 0x80000000, 0x00000001, 0x80000001, 0x007FFFFF, 0x807FFFFF, 0x00800000, 0x3F800000]
edges = np.array([0x40000000] + [EDGES[(k * 5 + k // 17) % 17] for k in range(84)], dtype=np.uint32).view(np.float32)
INPUTS = [("wide", wide), ("small", small), ("far", far), ("edges", edges), ("angles", turned)]


def E(v):
    """exp as the engine takes it: of the argument held between its two bounds."""
    return np.exp(np.clip(np.where(np.isnan(v), HI, v), LO, HI))


def sigmoid(v):
    return 1 / (1 + E(-v))


def softplus(v):
    u = E(np.where(v > 20, 20.0, v))
    return np.where(v > 20, v, np.where(u < 1e-9, u, np.log1p(u)))


def rms(v, g=None):
    """The norm as vec.s defines it: the scale in single precision, then the products."""
    s = np.float32(1) / np.sqrt(np.float32(np.float32(np.mean(v * v)) + np.float32(EPS)), dtype=np.float32)
    y = v * float(s) if g is None else v * float(s) * g
    return y, float(s)


def sections(x):
    """name, values expected, bound on the error relative to the larger of |value| and `floor`"""
    N = x.size
    M, Q = N // 8 * 8, N // 4 // 8 * 8
    X = x.astype(np.float64)
    n1, s1 = rms(X[:M])
    n2, s2 = rms(X[:M], X[:M])
    n4 = np.concatenate([rms(X[k * Q:(k + 1) * Q], X[k * Q:(k + 1) * Q])[0] for k in range(4)])
    with np.errstate(over="ignore"):    # (an angle can be beyond half precision: infinite)
        half = x[:M].astype(np.float16).astype(np.float64)
    tiny = 1e-30        # below it a value is a subnormal float, or close: its error is absolute
    return [
        ("sigmoidf", sigmoid(X), 2e-7, tiny), ("siluf", X * sigmoid(X), 2.5e-7, tiny),
        ("softplusf", softplus(X), 2.5e-7, tiny),
        ("sincos", np.column_stack([np.sin(np.abs(X)), np.cos(np.abs(X))]).reshape(-1), 6e-8, 1),
        ("vec_silu", X * sigmoid(X), 2.5e-7, tiny), ("vec_sigmoid", sigmoid(X), 2e-7, tiny),
        ("swiglu", X * sigmoid(X) * X, 3.5e-7, tiny), ("vec_mul", X[:M] * X[:M], 1.2e-7, tiny),
        ("vec_scale", X * X[0], 1.2e-7, tiny),
        ("rms_norm", np.append(n1, s1), 1.2e-7, tiny), ("rms_norm with weights", np.append(n2, s2), 2e-7, tiny),
        ("rms_norm4", n4, 2e-7, tiny), ("f16_round", half, 0, 0),
    ]


def edge_faults(part, want, x):
    """The places of a result that are wrong for the file `edges`: a NaN where one is expected, an infinity with its
    sign, and a number to 1e-6 of its value, the subnormal ones too."""
    with np.errstate(all="ignore"):
        want = want.astype(np.float32).astype(np.float64)       # (what does not fit is infinite)
        near = np.abs(part - want) <= 1e-6 * np.abs(want)
        return ~np.where(np.isnan(want), np.isnan(part), np.where(np.isinf(want), part == want, near & np.isfinite(part)))


failures, outputs = 0, []
with tempfile.TemporaryDirectory() as tmp:
    for binary in binaries:
        written, bad, worst, count = b"", 0, [], 0
        for label, values in INPUTS:
            x = np.array(values, dtype=np.float32)
            path = os.path.join(tmp, label + ".f32")
            x.tofile(path)
            run = subprocess.run([binary, "test-math", path], capture_output=True, timeout=120)
            got = np.frombuffer(run.stdout, dtype="<f4").astype(np.float64)
            bare = np.frombuffer(run.stdout, dtype="<u4").copy() if len(run.stdout) % 4 == 0 else np.zeros(0, "<u4")
            bare[np.isnan(bare.view("<f4"))] = 0x7FC00000       # (every NaN is the same one)
            written += bare.tobytes()
            with np.errstate(all="ignore"):
                expected = sections(x)
            total = sum(want.size for _, want, _, _ in expected)
            count += total
            if run.returncode != 0 or got.size != total:
                bad += 1
                print(f"T-MATH: {binary}: {label}: status {run.returncode}, {got.size} values (expected {total}), {run.stderr[:80]!r}")
                continue
            at = 0
            for name, want, bound, floor in expected:
                part = got[at:at + want.size]
                at += want.size
                if label == "edges":
                    if name == "sincos":        # (of a number so large the sine is not defined here: the bits are compared)
                        with np.errstate(invalid="ignore"):
                            a = np.repeat(np.abs(x.astype(np.float64)), 2)
                        wrong = np.where(np.isfinite(a), (a < 1e5) & ~(np.abs(part - want) <= 6e-8), np.isfinite(part))
                    else:
                        wrong = edge_faults(part, want, x)
                    if wrong.any():
                        bad += 1
                        i = int(np.argmax(wrong))
                        print(f"T-MATH: {binary}: {label}: {name}: {int(wrong.sum())} values, the first {i}: {part[i]!r}, expected {want[i]!r}")
                    continue
                with np.errstate(invalid="ignore"):     # infinite and expected so: set to 0 below
                    error = np.abs(part - want) / np.maximum(np.abs(want), max(floor, 1e-300))
                error[(part == want)] = 0
                top = float(error.max())
                worst.append(top)
                if not top <= bound:
                    bad += 1
                    i = int(np.argmax(error))
                    print(f"T-MATH: {binary}: {label}: {name}: value {i} is {part[i]!r}, expected {want[i]!r} (off by {top:.3g}, limit {bound})")
        outputs.append(written)
        failures += bad
        if not bad:
            print(f"T-MATH: {binary}: 13 functions on {len(INPUTS)} files, {count} values, the worst {max(worst):.2g} from NumPy")
if len(binaries) > 1 and not failures:
    if any(out != outputs[0] for out in outputs[1:]):
        failures += 1
        print("T-MATH: the binaries do not write the same bits")
    else:
        print(f"T-MATH: the {len(binaries)} binaries write the same bits")
if bits and not failures:
    for binary, out in zip(binaries, outputs):
        if hashlib.sha256(out).hexdigest() != bits:
            failures += 1
            print(f"T-MATH: {binary}: not the bits of the x86 engine (sha256 {hashlib.sha256(out).hexdigest()})")
    if not failures:
        print("T-MATH: the bits of the x86 engine as recorded")
elif os.environ.get("MATH_BITS") and not failures:
    print("MATHBITS", hashlib.sha256(outputs[0]).hexdigest())
sys.exit(1 if failures else 0)
