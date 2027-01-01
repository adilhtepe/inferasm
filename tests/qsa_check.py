#!/usr/bin/env python3
"""T-QSA: the block-sparse selection of the full-attention blocks (SPEC.md 9.2) and the
angles of the positions (SPEC.md 10), up to the last position of the context, against NumPy.
No model needed.

A check with the model would have to read a conversation as long as the context to come to the
last positions. This one links the objects of the engine with tests/qsa_driver.s, writes the
tensors of one block and a raw indexer key for every position, and calls the engine's own
routines:

- qsa_pool, token after token from position 0 to the last: the pooled keys must be those
  computed here (they are rounded to half precision: at most one step of it apart; the
  scores below are computed from the engine's keys and queries, once these are found right), and
  around the first, the middle and the last position every single call must write the key
  of the pool it completes, and no other of all pools;
- full_attn, which calls qsa_pool, qsa_prep, score_job through the thread pool and qsa_sel,
  for single tokens and for batches of 3, 17 and 128 tokens (256 with make BATCH=256), all pools up to the end of the
  context being filled, also those behind the token. For every token: the cos and sin of
  its angles, its indexer query, the scores of the pools it sees and of no other, and the
  list of its cells: the 512 pools with the best scores, of equal ones those with the
  lowest numbers, and the unfinished tail; every cell up to its own while it sees at most
  512 pools. The list is compared exactly, with a sort of the engine's own scores;
- a token of a batch gets the same bytes as alone, and a pass changes no pooled key;
- a batch that would go beyond the context ends the program with a message.

The queries are of five kinds: random; one that many equal keys answer best, so that the
512th place falls among equal scores; two such groups, one above the other; one that gives
few pools a score above 0; and zero, where all scores are 0. The matrices of q, k, v and of
the output are zero: what the attention computes from the cells is not looked at.

usage: qsa_check.py <directory of the objects>
"""
import os
import re
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

os.environ.setdefault("OPENBLAS_NUM_THREADS", "2")
import numpy as np  # noqa: E402

sys.path.insert(0, str(Path(__file__).parent))
import objtools  # noqa: E402
from isa_check import Q8_0, gguf  # noqa: E402

MAX_CTX = int(re.search(r"^\.equ MAX_CTX, (\d+)", Path("src/defs.inc").read_text(), re.M).group(1))
POOLS, TOP, SEL_MAX, D = MAX_CTX // 4, 512, 2056, 2048
SLOW = float(os.environ.get("CHECK_SLOW", 1))     # limits of time, times this: a slow machine or an emulator
LOCAL = ("full_attn", "qsa_pool", "tk_pos", "tk_cx", "cur_co", "cur_il", "q_scores", "mcx", "st_r", "bt")
KINDS = ("random", "one group", "two groups", "few", "zero")
ANGLE, SCORE = 6e-8, 1e-6                       # bounds; the errors found are printed
F16_STEP, NEAR = 2.0 ** -10, 1e-6               # a step of half precision, of the value; and of values
                                                # near 0, what single precision leaves of a difference
OUT = np.dtype([("n", "<u8"), ("sel", "<i4", SEL_MAX), ("cos", "<f4", 32), ("sin", "<f4", 32),
                ("query", "<f4", (4, 128)), ("score", "<f4", POOLS)])
failures = 0


def fault(text):
    global failures
    failures += 1
    if failures <= 20:
        print("T-QSA: " + text)


def build(objects, tmp):
    sh = objtools.tools(objects)
    source = Path("tests/qsa_driver.s").read_text()
    names = sh("nm", objects / "model.o", capture_output=True, text=True).stdout
    known = {n: v for v, n in re.findall(r"^([0-9a-f]+) [aA] (\w+)$", names, re.M)}
    sizes = sorted(set(re.findall(r"\b(?:O_\w+|X_\w+|WS_SIZE)\b", source)))
    sh("as", "--64", "-I", "src", *(w for n in sizes for w in ("--defsym", f"{n}=0x{known[n]}")),
       "-o", tmp / "driver.o", "tests/qsa_driver.s")
    sh("objcopy", *(f"--globalize-symbol={n}" for n in LOCAL), objects / "model.o", tmp / "model.o")
    sh("objcopy", "--redefine-sym", "linear_at=qsa_test", objects / "main.o", tmp / "main.o")
    rest = [o for o in sorted(objects.glob("*.o")) if o.name not in ("model.o", "main.o")]
    sh("ld", "-static", "-e", "env_start", "-o", tmp / "qsa", tmp / "main.o", tmp / "model.o", *rest, tmp / "driver.o")
    return tmp / "qsa"


# The computation of SPEC.md, in float64; only what the engine rounds on purpose is rounded:
# the angles (multiplied on in single precision) and what it keeps in half precision.
def half(x):
    return x.astype(np.float32).astype(np.float16).astype(np.float64)


def turning(positions):
    """cos and sin of the 32 angles of every position"""
    scale = np.float32(1e7 ** (-2 / 64))
    theta = np.empty((len(positions), 32), dtype=np.float32)
    theta[:, 0] = positions
    for j in range(1, 32):
        theta[:, j] = theta[:, j - 1] * scale
    return np.cos(theta.astype(np.float64)), np.sin(theta.astype(np.float64))


def rotated(v, cos, sin):
    a, b = v[..., :32].copy(), v[..., 32:64].copy()
    v[..., :32], v[..., 32:64] = a * cos - b * sin, a * sin + b * cos
    return v


def normed(v, weight):
    return v / np.sqrt((v * v).mean(axis=-1, keepdims=True) + 1e-6) * weight


def steps_off(got, want):
    """Where two values rounded to half precision are more than one step of it apart."""
    return ~(np.abs(got - want) <= np.maximum(np.abs(want) * F16_STEP, NEAR))


def pooled(rows, which, weight):
    mean = half(rows)[which.reshape(-1, 4)].mean(axis=1)
    return half(rotated(normed(mean, weight), *turning(np.arange(0, MAX_CTX, 4))))


def inputs(rng):
    """Raw keys: most are random with a large positive last value. In one pool of 40 and in one
    of 100 all four are one row of a group, 0 in the first 64 values, so that the rotation
    leaves the pooled keys equal; in one of 300 the last value is negative ("few")."""
    n = 4096
    rows = rng.normal(size=(n + 2, 128)).astype(np.float32)
    rows[:, 127] = 3
    rows[n - 256:n, 127] = -3
    rows[n:, :64] = 0
    which = rng.integers(0, n - 256, size=MAX_CTX)
    kind = rng.random(POOLS)
    which = which.reshape(POOLS, 4)
    which[kind < 1 / 40] = n
    which[(kind >= 1 / 40) & (kind < 1 / 40 + 1 / 100)] = n + 1
    few = kind > 1 - 1 / 300
    which[few] = rng.integers(n - 256, n, size=(int(few.sum()), 4))
    return rows, which.reshape(-1)


def query(rng, kind, rows):
    q = np.zeros((4, 128))
    if kind == "random":
        q = rng.normal(size=(4, 128))
        q[:, 127] = 0
    elif kind in ("one group", "two groups"):
        q[0], q[1:, 127] = rows[-2], -1
        if kind == "two groups":
            q[1] = rows[-1] + 0.3 * rng.normal(size=128) * (np.arange(128) >= 64)
    elif kind == "few":
        q = 0.02 * rng.normal(size=(4, 128))
        q[:, 127] = -1
    return q.astype(np.float32)


def cells(score, position):
    """The list a token at `position` must get, for the scores of the pools it sees."""
    if len(score) <= TOP:
        return np.arange(position + 1)
    best = np.sort(np.argsort(-score, kind="stable")[:TOP])         # stable: equal ones in order
    return np.concatenate([(best[:, None] * 4 + np.arange(4)).reshape(-1), np.arange(len(score) * 4, position + 1)])


class Program:
    def __init__(self, binary, model):
        self.command = [binary, "-t", "4", "test-linear", "blk.3.attn_k.weight", model]
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(("INFERASM_", "Q4ASM_"))}

    def start(self, orders):
        return subprocess.run(self.command, input=b"".join(orders), capture_output=True, env=self.env, timeout=120 * SLOW)


def words(*numbers):
    return struct.pack(f"<{len(numbers)}Q", *numbers)


def pooling(program, keys):
    """Order 1 from 0 to the end of the context, one token at a time around three places."""
    middle = MAX_CTX // 2
    steps, at = [], 0
    for a, b in ((0, 12), (middle - 9, middle + 9), (MAX_CTX - 9, MAX_CTX)):
        if a > at:
            steps.append((at, a))
        steps += [(p, p + 1) for p in range(a, b)]
        at = b
    done = program.start([words(1, a, b, 2) for a, b in steps] + [words(3)])
    if done.returncode:
        sys.exit(f"T-QSA: qsa_pool: status {done.returncode}: {done.stderr.decode()[-300:]}")
    out, at = done.stdout, 0
    for a, b in steps:
        n = struct.unpack_from("<Q", out, at)[0]
        got = np.frombuffer(out, dtype="<u8", count=n, offset=at + 8)
        at += 8 * n + 8
        want = np.arange(a // 4, b // 4)
        if not np.array_equal(got, want):
            fault(f"qsa_pool for the tokens {a} to {b - 1} wrote {n} pools ({got[:6]}..), not the {len(want)} from {a // 4} on")
    got = np.frombuffer(out, dtype="<f4", offset=at).reshape(POOLS, 128).astype(np.float64)
    bad = steps_off(got, keys).any(axis=1)
    if bad.any():
        pool = int(np.argmax(bad))
        fault(f"{int(bad.sum())} pooled keys differ from NumPy, the first of pool {pool} "
              f"(by {np.abs(got - keys)[pool].max():.3g})")
    return steps, got, int((got != keys).sum())


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    rng = np.random.default_rng(262)
    rows, which = inputs(rng)
    gains = {n: rng.uniform(0.5, 1.5, 128).astype(np.float32) for n in ("q", "k")}
    keys = pooled(rows, which, gains["k"].astype(np.float64))
    take = np.zeros((640, D), dtype=np.float32)
    take[np.arange(640), np.arange(640)] = 1        # x = the raw key, the query, 0
    zeros = [("attn_q", D, 8192), ("attn_k", D, 512), ("attn_v", D, 512), ("attn_output", 4096, D)]
    ones = np.ones(256, dtype=np.float32).tobytes()
    limit = MAX_CTX - 1
    singles = [2050, 2051, 2052, 2054, 98303, 98304, MAX_CTX // 2 - 1, MAX_CTX // 2, 131071, 131072,
               250000, limit - 3, limit - 2, limit - 1, limit]
    singles = [p for p in dict.fromkeys(singles) if p <= limit]
    # batches: the first position, tokens, every how many-th of them is also run alone
    full = 128 if "a64" in sys.argv[1] else int(os.environ.get("BATCH") or 128)     # (Makefile; the port: 128)
    batches = [(1990, full, 1), (MAX_CTX // 2 - 7, 17, 1), (MAX_CTX // 2 - 60, full, 7), (limit - 2, 3, 1),
               (limit - full + 1, full, 7)]
    plan, alone = [], []                            # (position, kinds of the tokens); (batch, token, its own pass)
    for p in singles:
        plan += [(p, [k]) for k in KINDS]
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        program = Program(build(Path(sys.argv[1]), tmp), tmp / "qsa.gguf")
        gguf(tmp / "qsa.gguf",
             [(f"blk.3.{n}.weight", Q8_0, (a, b), bytes(a * b // 32 * 34)) for n, a, b in zeros] +
             [("blk.3.attn_q_norm.weight", 0, (256,), ones), ("blk.3.attn_k_norm.weight", 0, (256,), ones),
              ("blk.3.indexer.q_proj.weight", 0, (D, 512), take[128:].tobytes()),
              ("blk.3.indexer.k_proj.weight", 0, (D, 128), take[:128].tobytes()),
              ("blk.3.indexer.q_norm.weight", 0, (128,), gains["q"].tobytes()),
              ("blk.3.indexer.k_norm.weight", 0, (128,), gains["k"].tobytes()),
              ("qsa.rows", 0, (128, len(rows)), rows.tobytes()),
              ("qsa.which", 0, (MAX_CTX,), which.astype("<u4").tobytes())])
        steps, keys, other = pooling(program, keys)     # the engine's from here on

        passes = [(p, [query(rng, k, rows) for k in kinds], kinds) for p, kinds in plan]
        for first, n, every in batches:
            kinds = [KINDS[t % len(KINDS)] for t in range(n)]
            asked = [query(rng, k, rows) for k in kinds]
            batch = len(passes)
            passes.append((first, asked, kinds))
            for t in range(0, n, every):
                alone.append((batch, t, len(passes)))
                passes.append((first + t, [asked[t]], [kinds[t]]))
        worst = {"angle": 0.0, "score": 0.0}
        seen = {"ties": 0, "few": 0, "all": 0, "chosen": 0}
        kept = {}
        weight = gains["q"].astype(np.float64)
        # a few passes a program: what they write is 270 KB a token
        for start in range(0, len(passes), 24):
            part = passes[start:start + 24]
            orders = [words(1, 0, MAX_CTX, 2)]
            for first, asked, _ in part:
                orders += [words(4, len(asked), first), np.stack(asked).tobytes(), words(2)]
            done = program.start(orders)
            if done.returncode:
                sys.exit(f"T-QSA: full_attn: status {done.returncode}: {done.stderr.decode()[-300:]}")
            at = 8 + 8 * struct.unpack_from("<Q", done.stdout)[0]     # the pools order 1 has filled
            for number, (first, asked, kinds) in enumerate(part, start):
                n = len(asked)
                got = np.frombuffer(done.stdout, dtype=OUT, count=n, offset=at)
                at += n * OUT.itemsize
                changed = struct.unpack_from("<Q", done.stdout, at)[0]
                at += 8 + 8 * changed
                if changed:
                    fault(f"a pass of {n} tokens from position {first} on changed {changed} pooled keys")
                check(first, asked, kinds, got, keys, weight, worst, seen)
                for batch, t, single in alone:
                    if batch == number:
                        kept[single] = compared(got[t])
                    elif single == number and compared(got[0]) != kept.pop(single):
                        fault(f"token {t} of the batch of {len(passes[batch][1])} from position {passes[batch][0]} on "
                              "does not get the bytes it gets alone")
            if at != len(done.stdout):
                sys.exit(f"T-QSA: {len(done.stdout)} bytes written, {at} expected")
        beyond = program.start([words(4, 2, limit), bytes(2 * 2048)])
        if beyond.returncode == 0 or f"capped at {MAX_CTX} tokens".encode() not in beyond.stderr:
            fault(f"a batch that ends at position {MAX_CTX}: status {beyond.returncode}, {beyond.stderr[-100:]!r}")
    if not (seen["ties"] and seen["few"] and seen["all"] and seen["chosen"]):
        fault(f"the cases meant to be here are not: {seen}")
    if failures:
        sys.exit(f"T-QSA: {failures} differences")
    print(f"T-QSA: {POOLS} pools, positions up to {limit}: qsa_pool writes each pooled key once, alone in "
          f"{sum(b - a == 1 for a, b in steps)} calls looked at one by one ({other} of {POOLS * 128} values a "
          f"step of half precision from NumPy); {sum(len(a) for _, a, _ in passes)} tokens in {len(passes)} passes, {seen['chosen']} "
          f"with a choice of pools, exactly the cells of a sort ({seen['ties']} with equal scores above 0 at the border, "
          f"{seen['few']} with fewer than {TOP} scores above 0); {len(alone)} tokens of {len(batches)} batches the same bytes "
          f"alone; sin and cos within {worst['angle']:.1g}, scores within {worst['score']:.1g} of the largest")


def compared(got):
    """What a token must have in a batch as alone: without the query where it is not used."""
    return got.tobytes() if (got["score"].view(np.uint32) != 0xffffffff).any() else \
        got["n"].tobytes() + got["sel"].tobytes() + got["cos"].tobytes() + got["sin"].tobytes()


def check(first, asked, kinds, got, keys, weight, worst, seen):
    positions = np.arange(first, first + len(asked))
    cos, sin = turning(positions)
    off = max(np.abs(got["cos"] - cos).max(), np.abs(got["sin"] - sin).max())
    worst["angle"] = max(worst["angle"], off)
    if not off <= ANGLE:
        fault(f"the angles of the positions {first} to {positions[-1]} are {off:.3g} from NumPy")
    q = half(rotated(normed(np.stack(asked).astype(np.float64), weight), cos[:, None], sin[:, None]))
    for t in range(0, len(asked), 16):              # q . K of 16 tokens at a time
        some = got["query"][t:t + 16].astype(np.float64)
        score = np.maximum(keys @ some.reshape(-1, 128).T, 0).reshape(POOLS, -1, 4).sum(axis=2) / np.sqrt(128)
        for i in range(len(some)):
            token(int(positions[t + i]), kinds[t + i], len(asked), got[t + i], q[t + i], score[:, i], worst, seen)


def token(position, kind, batch, got, q, score, worst, seen):
    what = f"position {position}, {kind}, batch of {batch}"
    visible = (position + 1) // 4
    own = got["score"]
    scored = visible if visible > TOP else 0        # with 512 pools or fewer nothing is scored
    if (own.view(np.uint32)[scored:] != 0xffffffff).any():
        fault(f"{what}: a score of a pool that the token does not see was written")
    if scored:
        if steps_off(got["query"], q).any():
            fault(f"{what}: the query is {np.abs(got['query'] - q).max():.3g} from NumPy")
        off = float(np.abs(own[:visible] - score[:visible]).max()) / max(float(score[:visible].max()), 1e-30)
        worst["score"] = max(worst["score"], off)
        if not off <= SCORE:
            fault(f"{what}: the scores are {off:.3g} of the largest from NumPy")
        order = np.sort(own[:visible])[::-1]
        seen["ties"] += bool(order[TOP - 1] == order[TOP] > 0)
        seen["few"] += bool(order[TOP - 1] == 0)
        seen["chosen"] += 1
    else:
        seen["all"] += 1
    want = cells(own[:visible], position)
    n = int(got["n"])
    if n != len(want) or not np.array_equal(got["sel"][:n], want):
        fault(f"{what}: {n} cells, not the {len(want)} of a sort of the scores")
    elif (got["sel"][n:] != -1).any():
        fault(f"{what}: cells written behind the end of the list")


if __name__ == "__main__":
    main()
