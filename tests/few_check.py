"""T-FEW: options -e and -E (fewer experts a token, src/zzfew.s) against NumPy, no model needed.

The check links the objects of the engine with tests/few_driver.s and has it run ffn of
src/model.s, the whole step from the router to the output of the block, on a written file: a
router, a stack of 256 experts and a shared expert (Q8_0; only the experts that the tokens
choose have weights in the file, the others are holes: 0).  It runs as block 0, 39 and 40, for
one token and for three that share experts, with every level of kernels the processor has, and
compares with a calculation in NumPy

- which eight experts are chosen, and their weights: p_i / (the sum of the K2 largest
  probabilities) for the K1 heaviest and 0 for the others; as block 40, the draft block, those
  of the model as it is;
- the sum of the experts and the output of the block;
- how many tokens have each expert computed, and that nothing is computed for one that is left
  out: its row of gate times up stays what the driver wrote there, and its row of the outputs,
  no numbers, does not get into the sum;
- that a file with a hole in the place of every expert that -e leaves out gives the same bytes:
  nothing of these gets into the result;
- the id of the weights, which the file of kept sequences carries: the one of the file without
  the options (also with -e 8, -E 8), another one for every other pair;
- that `-e 8` and `-E 8` give the bytes of a run without options, and what is said on stderr.

What the program refuses (-E below -e, fwd-route or a model of another architecture with either)
is in T-GGUF (tests/gguf_check.py), whose files have the metadata of a model.

usage: few_check.py <directory of the objects> <inferasm>
"""
import re
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).parent))
import objtools
from isa_check import Q8_0, clean, decode, levels, quantized, random_blocks, string

D, E, N_EXP, TOP, BLOCKS = 2048, 512, 256, 8, (0, 39, 40)
FIELDS = ("O_xm", "O_top_i", "O_top_w", "O_moe", "O_bo", "O_eg", "O_eu", "O_exs", "WS_SIZE", "X_FGI", "X_FGIS", "X_FGE", "X_FUE", "X_FDE",
          "X_FGS", "X_FUS", "X_FDS", "X_HAN")
SETS = [()] + [(k, None) for k in range(1, 9)] + [(None, 8), (None, 16), (4, 4), (4, 8), (6, 8), (6, 6), (3, 5), (1, 1), (4, 64), (7, 9), (8, 64), (6, 16)]


def build(objects, tmp, tokens):
    sh = objtools.tools(objects)
    names = sh("nm", objects / "model.o", capture_output=True, text=True).stdout
    sizes = {n: int(re.search(rf"^([0-9a-f]+) a {n}$", names, re.I | re.M).group(1), 16) for n in FIELDS}
    sizes["X_NEXT"] = 64 + sizes.pop("X_HAN")           # that tensor of the block behind this one
    sh("as", "--64", "-I", "src", *(w for n, v in sizes.items() for w in ("--defsym", f"{n}={v:#x}")),
       "--defsym", f"FEW_BT={tokens}", "-o", tmp / "driver.o", "tests/few_driver.s")
    sh("objcopy", "--globalize-symbol=ffn", "--globalize-symbol=set_block", objects / "model.o", tmp / "model.o")
    sh("objcopy", "--redefine-sym", "linear_at=few_test", objects / "main.o", tmp / "main.o")
    rest = [o for o in sorted(objects.glob("*.o")) if o.name not in ("model.o", "main.o")]
    binary = tmp / f"few{tokens}"
    sh("ld", "-static", "-e", "env_start", "-o", binary, tmp / "main.o", tmp / "model.o", *rest, tmp / "driver.o")
    return binary


def write(path, tensors):
    """A model file; tensors: (name, type, shape, bytes of the whole, [(place in it, bytes)])."""
    header = bytearray(struct.pack("<4sIQQ", b"GGUF", 3, len(tensors), 0))
    at = 0
    for name, kind, shape, size, _ in tensors:
        header += string(name) + struct.pack("<I", len(shape)) + struct.pack("<" + "Q" * len(shape), *shape)
        header += struct.pack("<IQ", kind, at)
        at += -(-size // 32) * 32
    start = -(-len(header) // 32) * 32
    with open(path, "wb") as f:
        f.truncate(start + at)
        f.write(header)
        at = 0
        for _, _, _, size, parts in tensors:
            for place, raw in parts:
                f.seek(start + at + place)
                f.write(raw)
            at += -(-size // 32) * 32


def matrix(raw, rows, n_in):
    q, factor, offset = decode(Q8_0, raw)
    return (q * factor + offset).reshape(rows, n_in)


def times(w, x):
    return w @ quantized(x.astype(np.float32), 32)


def silu(x):
    return x / (1 + np.exp(-x))


class Model:
    def __init__(self, rng, path, tokens):
        self.path, self.tokens = path, tokens
        base = rng.normal(size=D)
        self.x = np.stack([(base + 0.7 * rng.normal(size=D)) for _ in range(tokens)]).astype(np.float32)
        def blocks(rows, n_in, scale=None):
            raw = random_blocks(rng, Q8_0, rows * n_in // 32)
            if scale:
                raw[:, 0:2] = np.frombuffer(np.float16(scale).tobytes(), dtype=np.uint8)
            return raw
        self.router, self.sgate = blocks(N_EXP, D, 0.0005), blocks(1, D, 0.0005)
        self.shared = [blocks(E, D), blocks(E, D), blocks(D, E)]
        self.route()
        rows = self.router.reshape(N_EXP, -1)           # the first and the last expert among the further ones that
        for expert, rank in ((0, 9), (N_EXP - 1, 10)):  # -E counts: the ends of the search for them
            other = self.order[0, rank]
            rows[[expert, other]] = rows[[other, expert]]
            self.route()
        if not {0, N_EXP - 1} <= set(self.order[0, TOP:2 * TOP]):
            sys.exit("T-FEW: the first and the last expert are not among the further ones: take another seed")
        ranked = np.take_along_axis(self.p, self.order, axis=1)
        if (ranked[:, :TOP] / ranked[:, 1:TOP + 1]).min() < 1.0005:
            sys.exit("T-FEW: two experts of the written router are too close to have an order: take another seed")
        chosen = np.unique(self.order[:, :TOP])
        if tokens > 1 and len(chosen) == tokens * TOP:
            sys.exit("T-FEW: the tokens share no expert: take another seed")
        self.experts = {i: [blocks(E, D), blocks(E, D), blocks(D, E)] for i in chosen}
        self.out = {i: [times(matrix(d, D, E), silu(times(matrix(g, E, D), x)) * times(matrix(u, E, D), x)) for x in self.x]
                    for i, (g, u, d) in self.experts.items()}
        g, u, d = self.shared
        self.rest = [times(matrix(d, D, E), silu(times(matrix(g, E, D), x)) * times(matrix(u, E, D), x))
                     / (1 + np.exp(-times(matrix(self.sgate, 1, D), x)[0])) for x in self.x]

    def route(self):
        logits = np.stack([times(matrix(self.router, N_EXP, D), x) for x in self.x])
        p = np.exp(logits - logits.max(axis=1, keepdims=True))
        self.p = p / p.sum(axis=1, keepdims=True)
        self.order = np.argsort(-self.p, axis=1, kind="stable")

    def save(self, keep=TOP):
        """The file, with the experts that are among the `keep` heaviest of a token."""
        one = E * D // 32 * 34
        kept = np.unique(self.order[:, :keep])
        stack = [[(int(i) * one, self.experts[i][m].tobytes()) for i in kept] for m in range(3)]
        whole = lambda raw: (raw.size, [(0, raw.tobytes())])
        write(self.path, [("sgate", Q8_0, (D, 1), *whole(self.sgate)), ("router", Q8_0, (D, N_EXP), *whole(self.router)),
                          ("gate_exps", Q8_0, (D, E, N_EXP), N_EXP * one, stack[0]),
                          ("up_exps", Q8_0, (D, E, N_EXP), N_EXP * one, stack[1]),
                          ("down_exps", Q8_0, (E, D, N_EXP), N_EXP * one, stack[2]),
                          ("gate_sh", Q8_0, (D, E), *whole(self.shared[0])), ("up_sh", Q8_0, (D, E), *whole(self.shared[1])),
                          ("down_sh", Q8_0, (E, D), *whole(self.shared[2])),
                          ("x", 0, (D, self.tokens), self.x.nbytes, [(0, self.x.tobytes())])])


def numbers(pair):
    """K1 and K2 of the options, as docs/usage.md has them."""
    k1, k2 = pair if pair else (None, None)
    k1 = k1 or TOP
    return k1, k2 or (TOP if k1 == TOP else 2 * TOP)


def options(pair):
    k1, k2 = pair if pair else (None, None)
    return (["-e", str(k1)] if k1 else []) + (["-E", str(k2)] if k2 else [])


def run(binary, level, pair, model):
    done = subprocess.run([binary, "-t", "2", *options(pair), "test-linear", "sgate", model.path], capture_output=True,
                          env={**clean(), "INFERASM_ISA": level})
    if done.returncode:
        sys.exit(f"T-FEW: {level} {options(pair)}: status {done.returncode}: {done.stderr.decode()[-300:]}")
    return done


def said(pair):
    k1, k2 = numbers(pair)
    if (k1, k2) == (TOP, TOP):
        return ""
    return (f"inferasm: -e: {k1} of the 8 experts a token, their weights over the heaviest {k2}: "
            "the text is not the one of the model as it is\n")


def compare(what, got, model, pair):
    record = np.dtype([("i", "<u4", TOP), ("w", "<f4", TOP), ("moe", "<f4", D), ("bo", "<f4", D), ("eg", "<f4", (TOP, E))])
    block_record = np.dtype([("token", record, model.tokens), ("count", "<u4", N_EXP)])
    blocks = np.frombuffer(got, dtype=block_record)
    got = blocks["token"]
    for b, block in enumerate(BLOCKS):
        k1, k2 = numbers(pair) if block < 40 else (TOP, TOP)
        count = np.bincount(model.order[:, :k1].ravel(), minlength=N_EXP)
        if (blocks[b]["count"] != count).any():
            sys.exit(f"{what}, block {block}: {blocks[b]['count'].sum()} experts are computed for the tokens, not the {count.sum()} of -e")
        for t in range(model.tokens):
            at = f"{what}, block {block}, token {t}"
            order = model.order[t]
            if list(got[b, t]["i"]) != list(order[:TOP]):
                sys.exit(f"{at}: experts {got[b, t]['i']}, NumPy {order[:TOP]}")
            w = model.p[t][order[:TOP]] / model.p[t][order[:k2]].sum()
            w[k1:] = 0
            if (got[b, t]["w"][k1:] != 0).any() or np.abs(got[b, t]["w"] - w).max() > 1e-4 * w[0]:
                sys.exit(f"{at}: weights {got[b, t]['w']}, NumPy {w}")
            if (got[b, t]["eg"][k1:] != 2).any() or (got[b, t]["eg"][:k1] == 2).all(axis=1).any():
                sys.exit(f"{at}: gate times up is not computed for the {k1} heaviest experts and no other")
            moe = sum(w[r] * model.out[order[r]][t] for r in range(k1))
            for name, a, want in (("moe", got[b, t]["moe"], moe), ("bo", got[b, t]["bo"], moe + model.rest[t])):
                worst = np.abs(a - want).max() / np.abs(want).max()
                if not worst < 2e-3:
                    sys.exit(f"{at}: {name} is {worst:.2g} of its largest value away from NumPy")


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    objects, isa = Path(sys.argv[1]), levels(sys.argv[2])
    rng = np.random.default_rng(155)
    runs = 0
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        for tokens in (1, 3):
            binary, model = build(objects, tmp, tokens), Model(rng, tmp / "few.gguf", tokens)
            for level in isa:
                model.save()
                results, ids = {}, {}
                for pair in SETS:
                    what = f"T-FEW: {level}, {tokens} tokens, options {' '.join(options(pair)) or 'none'}"
                    done = run(binary, level, pair, model)
                    if done.stderr.decode() != said(pair):
                        sys.exit(f"{what}: it says {done.stderr.decode()!r}")
                    before, after = struct.unpack("<2Q", done.stdout[:16])
                    k1, k2 = numbers(pair)
                    want = before if (k1, k2) == (TOP, TOP) else (before * 1000003 % 2 ** 64) ^ (k2 << 8 | k1)
                    if after != want or ids.setdefault(after, (k1, k2)) != (k1, k2):
                        sys.exit(f"{what}: the id of the weights is {after:#x} (of the file {before:#x}, expected {want:#x})")
                    results[pair] = done.stdout[16:]
                    compare(what, results[pair], model, pair)
                    if (k1, k2) == (TOP, TOP) and results[pair] != results[()]:
                        sys.exit(f"{what}: other bytes than without options")
                    runs += 1
                for k1 in (4, 6):                       # as trunk blocks: the draft block reads all eight
                    model.save(k1)
                    trunk = len(results[()]) // len(BLOCKS) * 2
                    if run(binary, level, (k1, None), model).stdout[16:][:trunk] != results[k1, None][:trunk]:
                        sys.exit(f"T-FEW: {level}, {tokens} tokens, -e {k1}: an expert that is left out changes the result")
                    if run(binary, level, (), model).stdout[16:][:trunk] == results[()][:trunk]:
                        sys.exit("T-FEW: the check itself: a file without the lighter experts gives the bytes of the whole one")
                    runs += 2
    print(f"T-FEW: {runs} runs of ffn (1 and 3 tokens, blocks 0, 39 and 40; {', '.join(isa)}) with {len(SETS)} settings of -e and -E: "
          "the experts, their weights, their sum and the output of the block as NumPy has them, the draft block with its eight, "
          "the id of the weights, no byte from an expert that is left out")


if __name__ == "__main__":
    main()
