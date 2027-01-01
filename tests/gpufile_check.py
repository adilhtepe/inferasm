#!/usr/bin/env python3
"""T-GPUFILE: what the program for the GPU believes of a file (gpu/files.h, a part of gpu/q4g.c
that is compiled here alone: no GPU, no OpenCL and no model needed).  A small GGUF file with every
kind of metadata is read, and its table of tensors is the one that was written.  Then the file is
cut at every length, and 22 values are written over every 4 and every 8 bytes of its header: each
is refused or read inside its bounds, which the address sanitizer of the compiler watches.  A file
with one wrong number is refused with the sentence for it; a tensor of another shape is not given
out; the names q4g.c asks for are those of the table of shapes; and a file whose writing failed is
said not to be complete.  gpu/q4g.c itself is read by the compiler as far as it can be without the
library.  That the check can fail is tried with every guard of files.h taken out, one at a time.
Without a C compiler it says so and asks nothing: inferasm itself needs none.

usage: gpufile_check.py
"""
import os
import platform
import re
import shutil
import struct
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
GPU = ROOT / "gpu"
FLAGS = "-O1 -g -Wall -Wextra -Wno-unused-function".split()
WATCH = "-fsanitize=address,undefined -fno-sanitize-recover=all".split()
U32, STR, ARR, U64 = 4, 8, 9, 10
BYTES = {0: (1, 4), 1: (1, 2), 8: (32, 34), 12: (256, 144), 13: (256, 176), 14: (256, 210), 20: (32, 18), 30: (1, 2)}
# the shapes as the headers of the 35B model gave them on the day of D182: a second record, held against files.h
SHAPES = {
    "blk.attn_k_norm.weight": (256,), "blk.attn_k.weight": (2048, 512), "blk.attn_output.weight": (4096, 2048),
    "blk.attn_qkv_gate.weight": (2048, 12288), "blk.attn_q_norm.weight": (256,), "blk.attn_q.weight": (2048, 8192),
    "blk.attn_v.weight": (2048, 512), "blk.ffn_down_exps.weight": (512, 2048, 256), "blk.ffn_down_shexp.weight": (512, 2048),
    "blk.ffn_gate_exps.weight": (2048, 512, 256), "blk.ffn_gate_inp_shexp.weight": (2048,), "blk.ffn_gate_inp.weight": (2048, 256),
    "blk.ffn_gate_shexp.weight": (2048, 512), "blk.ffn_up_exps.weight": (2048, 512, 256), "blk.ffn_up_shexp.weight": (2048, 512),
    "blk.hc_attn_down_inject.weight": (8192, 260), "blk.hc_attn_norm.weight": (8192,), "blk.hc_attn_up.weight": (256, 8192),
    "blk.hc_ffn_down_inject.weight": (8192, 260), "blk.hc_ffn_norm.weight": (8192,), "blk.hc_ffn_up.weight": (256, 8192),
    "blk.indexer.k_norm.weight": (128,), "blk.indexer.k_proj.weight": (2048, 128), "blk.indexer.q_norm.weight": (128,),
    "blk.indexer.q_proj.weight": (2048, 512), "blk.ple_conv1d.weight": (4, 8192), "blk.ple_key.weight": (2048, 8192),
    "blk.ple_norm_conv.weight": (8192,), "blk.ple_norm_key.weight": (8192,), "blk.ple_norm_query.weight": (8192,),
    "blk.ple_value.weight": (2048, 2048), "blk.ssm_a": (32,), "blk.ssm_beta_alpha.weight": (2048, 64), "blk.ssm_conv1d.weight": (4, 8192),
    "blk.ssm_dt.bias": (32,), "blk.ssm_norm.weight": (128,), "blk.ssm_out.weight": (4096, 2048), "output_hc_down.weight": (8192, 256),
    "output_hc_norm.weight": (8192,), "output_hc_up.weight": (256, 8192), "output.weight": (2048, 248320),
    "per_layer_token_embd.weight": (128, 160003584), "token_embd.weight": (2048, 248320),
}
# the guards of files.h: what is taken out -> what stands there then
GUARDS = {
    "if (n > (uint64_t) (c->e - c->p)) die(": "if (0) die(",
    "if (depth == 4) die(": "if (0) die(",
    "else if (et > 12) die(": "else if (0) die(",
    "else if (n > (uint64_t) (c->e - c->p) / sz[et]) die(": "else if (0) die(",
    "if (!align || align & (align - 1)) die(": "if (0) die(",
    "if (ntt == 1024) die(": "if (0) die(",
    "if (nl >= sizeof x->name) die(": "if (0) die(",
    "if (x->nd < 1 || x->nd > 4) die(": "if (0) die(",
    "if (__builtin_mul_overflow(n, x->d[j], &n)) die(": "n *= x->d[j]; if (0) die(",
    "__builtin_mul_overflow(n / vb, bb, &x->size)": "(x->size = n / vb * bb, 0)",
    "x->d[0] % vb ||": "",
    "base > size ||": "",
    "off > size - base ||": "",
    "tt[i].size > size - base - off": "0",
    "if (x->d[0] != d[0] || x->d[1] != d[1] || x->d[2] != d[2] || x->d[3] != 1)": "if (0)",
    "if (!x->size) die(": "if (0) die(",
    "int bad = ferror(f);": "int bad = 0;",
    "if (fclose(f) || bad) die(": "fclose(f); if (bad) die(",
}


def text(s):
    return struct.pack("<Q", len(s)) + s.encode()


def model(tensors, extra=b"", nkv=0, align=32, count=None, tail=0):
    """A GGUF file: tensors = [(name, type, dims)], or with a fourth number the offset that is written for it -> (bytes, size of the header)."""
    head, data, rows = b"", b"", []
    for name, kind, dims, *at in tensors:
        n = 1
        for d in dims:
            n *= d
        per, size = BYTES.get(kind, (1, 1))
        data += b"\0" * (-len(data) % align)
        off = at[0] if at else len(data)
        size = n // per * size if n < 1 << 20 else 0
        head += text(name) + struct.pack("<I", len(dims)) + b"".join(struct.pack("<Q", d) for d in dims) + struct.pack("<IQ", kind, off)
        rows.append([name, kind, len(dims), *dims, *[1] * (4 - len(dims)), size if kind in BYTES else 0, off])
        data += bytes((i * 7 + 1) & 255 for i in range(size))
    head = struct.pack("<IIQQ", 0x46554747, 3, len(tensors) if count is None else count, nkv) + extra + head
    base = len(head) + -len(head) % align
    for r in rows:
        r[-1] += base
    return head + b"\0" * (base - len(head)) + data + b"\0" * tail, len(head), rows


def metadata():
    """Every kind, arrays of every kind, and an array of arrays."""
    form = {0: "B", 1: "b", 2: "H", 3: "h", 4: "I", 5: "i", 6: "f", 7: "?", 10: "Q", 11: "q", 12: "d"}
    kv = [text("general.alignment") + struct.pack("<II", U32, 64)]
    kv += [text(f"k{t}") + struct.pack("<I" + f, t, 1) for t, f in form.items()]
    kv += [text(f"a{t}") + struct.pack("<IIQ", ARR, t, 3) + struct.pack("<3" + f, 1, 0, 1) for t, f in form.items()]
    kv += [text("s") + struct.pack("<I", STR) + text("word"), text("as") + struct.pack("<IIQ", ARR, STR, 2) + text("one") + text("")]
    inner = struct.pack("<IQ", STR, 1) + text("deep")
    kv += [text("aa") + struct.pack("<IIQ", ARR, ARR, 2) + inner + struct.pack("<IQ2H", 2, 2, 1, 2)]
    return b"".join(kv), len(kv)


def run(program, *args):
    r = subprocess.run([str(program), *map(str, args)], capture_output=True, text=True, timeout=60,
                       env={**os.environ, "ASAN_OPTIONS": "detect_leaks=0"})       # (what the driver keeps until its end is no fault of files.h)
    return r.returncode, r.stdout, r.stderr


def faults(program, tmp):
    """What is wrong with a build of files.h, as a list of sentences."""
    bad = []
    extra, nkv = metadata()
    small = [("token.a", 0, [3, 5]), ("b", 1, [7]), ("blk.1.ssm_a", 0, [32]), ("c", 8, [64, 2]), ("d", 12, [256, 3]), ("e", 13, [256]), ("f", 14, [512, 1, 2]),
             ("g", 20, [32, 2, 1, 2]), ("h", 30, [9]), ("blk.0.ssm_dt.bias", 2, [32]), ("blk.7.ssm_dt.bias", 0, [31]), ("blk.12.ssm_dt.bias", 0, [32])]
    data, head, rows = model(small, extra, nkv, 64)
    good = tmp / "good.gguf"
    good.write_bytes(data)
    code, out, err = run(program, "table", good)
    if code or out.split("\n")[:-1] != [" ".join(map(str, r)) for r in rows]:
        bad.append(f"the table of a good file: {(err or out)[:300]}")
    code, out, err = run(program, "cuts", good)
    if code or out != f"{len(data) + 1} cuts, 1 taken\n":
        bad.append(f"a file cut short: {(err or out)[:300]}")
    code, out, err = run(program, "fields", good, head)
    if code or not re.match(r"\d+ changes, \d+ taken\n$", out):
        bad.append(f"a changed header: {(err or out)[:300]}")
    deep = text("k") + struct.pack("<I", ARR) + struct.pack("<IQ", ARR, 1) * 200000 + struct.pack("<IQ", 0, 0)
    one = [("a", 0, [4])]
    for name, file, sentence in (
            ("no GGUF file", b"GGML" + b"\0" * 60, "is not a GGUF file"), ("3 bytes", b"GGU", "is not a GGUF file"),
            ("arrays 200,000 deep", model(one, deep, 1)[0], "arrays in arrays"),
            ("a kind of metadata", model(one, text("k") + struct.pack("<I", 13), 1)[0], "unknown metadata type 13"),
            ("an array of a kind", model(one, text("k") + struct.pack("<IIQ", ARR, 77, 1), 1)[0], "unknown metadata type 77"),
            ("an array whose size wraps", model(one, text("k") + struct.pack("<IIQ", ARR, U64, 1 << 61), 1)[0], "ends inside its header"),
            ("alignment 0", model(one, text("general.alignment") + struct.pack("<II", U32, 0), 1)[0], "an alignment of 0"),
            ("alignment 24", model(one, text("general.alignment") + struct.pack("<II", U32, 24), 1)[0], "an alignment of 24"),
            ("1,025 tensors", model([("a", 0, [1])] * 1025)[0], "more than 1024 tensors"),
            ("a name of 80 bytes", model([("n" * 80, 0, [1])])[0], "has 80 bytes"),
            ("no dimension", model([("a", 0, [])])[0], "has 0 dimensions"), ("5 dimensions", model([("a", 0, [1] * 5)])[0], "has 5 dimensions"),
            ("numbers that wrap", model([("a", 0, [1 << 33, 1 << 31])])[0], "the size of a"), ("bytes that wrap", model([("a", 0, [1 << 62])])[0], "the size of a"),
            ("half a block", model([("a", 8, [48])], tail=99)[0], "the size of a"),
            ("no data at all", model([("a", 0, [0])])[0][:-1 - 8], "ends "),
            ("an offset behind the end", model([("a", 0, [4], 1 << 40)])[0], "ends before the end of a"),
            ("an offset that wraps", model([("a", 0, [4], 2 ** 64 - 64)])[0], "ends before the end of a"),
            ("an empty tensor behind the end", model([("a", 0, [0], 1 << 40)])[0], "ends before the end of a"),
            ("a tensor longer than the file", model([("a", 0, [1000])])[0][:-1], "ends before the end of a")):
        path = tmp / "bad.gguf"
        path.write_bytes(file)
        code, out, err = run(program, "table", path)
        if code != 1 or sentence not in err or not err.startswith("q4g: "):
            bad.append(f"{name}: expected '{sentence}', said {(err or out)[:200]!r}")
    for name, sentence in (("blk.1.ssm_a", None), ("blk.12.ssm_dt.bias", None), ("blk.0.ssm_dt.bias", "a format this program does not know (2)"),
                           ("blk.7.ssm_dt.bias", "blk.7.ssm_dt.bias is 31 x 1 x 1 x 1, not 32 x 1 x 1"), ("blk.3.ssm_a", "the model has no tensor blk.3.ssm_a"),
                           ("token.a", "no entry in the table of shapes")):
        code, out, err = run(program, "find", good, name)
        if (code, out) != (0, f"{name} 128\n") if sentence is None else code != 1 or sentence not in err:
            bad.append(f"find {name}: expected {sentence}, said {(err or out)[:200]!r}")
    code, out, err = run(program, "find", tmp, "a")
    if code != 1 or "is not a GGUF file" not in err:
        bad.append(f"a directory: said {(err or out)[:200]!r}")
    for n in (0, 10, 1 << 20):
        if run(program, "full", tmp / "out", n) != (0, "complete\n", "") or (tmp / "out").stat().st_size != n:
            bad.append(f"a file of {n} bytes that can be written")
        if Path("/dev/full").exists() and n and "is not complete" not in run(program, "full", "/dev/full", n)[2]:
            bad.append(f"a full disk after {n} bytes is not said")
    if "is not complete" not in run(program, "once", tmp / "out")[2]:
        bad.append("a disk that was full for a while is not said")
    return bad


def can(compiler, text, *flags):
    """Does this compiler make a program of the text, one that runs?  (Its sanitizer may not be installed, and a gcc before 12 has no _Float16.)"""
    with tempfile.TemporaryDirectory() as t:
        (Path(t) / "a.c").write_text(text)
        return not subprocess.run([compiler, *flags, "-o", f"{t}/a", f"{t}/a.c"], capture_output=True).returncode and not subprocess.run([f"{t}/a"], capture_output=True).returncode


def build(compiler, header, tmp):
    (tmp / "files.h").write_text(header)
    r = subprocess.run([compiler, *FLAGS, "-I", str(tmp), "-o", str(tmp / "driver"), str(ROOT / "tests" / "gpufile_driver.c")], capture_output=True, text=True)
    return r.stderr if r.returncode else None


def main():
    compiler = shutil.which("gcc") or shutil.which("clang")
    if not compiler:
        print("T-GPUFILE: no C compiler here: NOTHING was asked")
        return
    small = "int main(void) { return 0; }"
    watched = can(compiler, small, *WATCH)
    if watched:
        FLAGS.extend(WATCH)
    header, source = (GPU / "files.h").read_text(), (GPU / "q4g.c").read_text()
    asked = {"blk." + n + ".weight" for n in re.findall(r'\bWP?\("([\w.]+)"\)', source)} | {n.replace("%d.", "") for n in re.findall(r'"((?:blk\.%d\.|output|token_embd|per_layer)[\w.]+)"', source)}
    shapes = {n: tuple(map(int, d.split(","))) for n, d in re.findall(r'\{ "([\w.]+)", \{ ([\d, ]+) \}', header)}
    if asked != set(shapes):
        sys.exit(f"T-GPUFILE: q4g.c asks for other tensors than files.h has shapes for: {sorted(asked ^ set(shapes))}")
    if wrong := [n for n in {*shapes, *SHAPES} if shapes.get(n) != (*SHAPES.get(n, ()), 1, 1)[:3]]:
        sys.exit(f"T-GPUFILE: files.h has other shapes than the model: {sorted(wrong)}")
    with tempfile.TemporaryDirectory() as t:
        t = Path(t)
        (t / "true").mkdir()
        if said := build(compiler, header, t / "true"):
            sys.exit(f"T-GPUFILE: the driver does not build:\n{said[:2000]}")
        if bad := faults(t / "true" / "driver", t / "true"):
            sys.exit("T-GPUFILE: " + "\n  ".join(bad))
        whole = ""
        if platform.machine() == "x86_64" and can(compiler, "_Float16 x; " + small):
            r = subprocess.run([compiler, "-O2", "-w", "-fsyntax-only", str(GPU / "q4g.c")], capture_output=True, text=True)
            if r.returncode:
                sys.exit(f"T-GPUFILE: gpu/q4g.c does not compile:\n{r.stderr[:2000]}")
            whole = "; gpu/q4g.c compiles"

        def without(k):
            old, new = list(GUARDS.items())[k]
            if header.count(old) != 1:
                return f"the guard '{old}' stands {header.count(old)} times in files.h"
            d = t / f"g{k}"
            d.mkdir()
            if said := build(compiler, header.replace(old, new), d):
                return f"without '{old}' the driver does not build: {said[:400]}"
            try:
                return None if faults(d / "driver", d) else f"nobody sees that '{old}' is gone"
            except subprocess.TimeoutExpired:
                return f"without '{old}' a file takes more than a minute"
        if not watched:
            print(f"T-GPUFILE: {compiler} has no address sanitizer here: {len(shapes)} shapes and the sentence for each fault are as they should be{whole}; "
                  "NOT asked: reads outside a file, and that each guard is missed")
            return
        with ThreadPoolExecutor(4) as pool:
            if bad := [b for b in pool.map(without, range(len(GUARDS))) if b]:
                sys.exit("T-GPUFILE: " + "\n  ".join(bad))
    print(f"T-GPUFILE: a GGUF file with every kind of metadata is read as written, cut at every length and changed at every place of its header without a read outside it; "
          f"{len(shapes)} tensors have to have their shape; a failed write is said; {len(GUARDS)} guards, each missed when it is gone{whole}")


if __name__ == "__main__":
    main()
