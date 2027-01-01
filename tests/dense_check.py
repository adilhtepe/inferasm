#!/usr/bin/env python3
"""T-DENSE: the forward pass of the dense decoders (src/zzdense.s, the table of
both in src/dense.inc) on small models the test writes.

Each model is a GGUF file of one to 110 blocks with weights made from a formula. `inferasm fwd`
computes some tokens of it and writes the dump file: the embeddings, what the attention and
the feed-forward part of every block add, the stream after every block, the logits. All of
them are compared with a pass written here in NumPy in double precision from the definition
of the architecture (RMS norm, grouped-query attention with rotary positions, SwiGLU), on
the weights as gguf-py dequantizes them. A product with a quantized matrix takes the
activation quantized as the kernels define it (see tests/kfile_check.py), and keys and values
are rounded to half floats, as the caches hold them, so the bound is
for rounding, not for the loss of the type.  Where an activation or such a value lies at a half,
f32 and f64 can round it to different sides; the bound is then twice what such a choice moves
(Model.sides). So that such a choice does not grow from block to block, every half of a block
is computed from the stream as the program under test has written it.

The same model must give the same bits with every number of tokens per batch, every number
of threads, its matrices in private memory and in the file (INFERASM_MEM), every level of kernels the processor has (INFERASM_ISA) and in every binary given
(the AArch64 port beside the x86 engine). `--bits <sha256>` asks for the logits with that
checksum, where the x86 engine cannot be built; DENSE_BITS=1 prints it.

Then files and command lines that must be refused, each with a message that names what is
wrong and exit status 1. No model needed.

Usage: dense_check.py [--bits <sha256>] <inferasm> [<inferasm> ...]
"""
import hashlib
import os
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from kfile_check import TYPES, blocks, integers, string
from lora_check import gguf as lora_file
from gguf import GGMLQuantizationType
from gguf.quants import dequantize

FLOATS = {"f32": (0, 4), "f16": (1, 2), "bf16": (30, 2)}
# Types that become Q8_0 rows in memory: kind -> type, bytes and values per block, scales.
OPENED = {"q50": (GGMLQuantizationType.Q5_0, 22, 32, (0,)), "q51": (GGMLQuantizationType.Q5_1, 24, 32, (0, 2))}
U16, U32, I32, F32, STR, ARR, U64 = 2, 4, 5, 6, 8, 9, 10


def uniform(shape, seed):
    n = int(np.prod(shape))
    return ((integers(n, seed) >> np.uint64(12)).astype(np.float64) / 2.0 ** 52 * 2 - 1).reshape(shape)


def tensor(kind, dims, seed=0, scale=None, offset=0.0):
    """A tensor of dims (elements of a row first): its ggml type, its bytes, its values.  kind: also the values themselves."""
    if isinstance(kind, np.ndarray):
        return 0, kind.astype("<f4").tobytes(), kind
    rows = int(np.prod(dims[1:]))
    if kind in FLOATS:
        scale = 1.7 / np.sqrt(dims[0]) if scale is None else scale
        x = (uniform((rows, dims[0]), seed) * scale + offset).astype(np.float32)
        if kind == "f16":
            raw = x.astype(np.float16)
            x = raw.astype(np.float32)
        elif kind == "bf16":
            raw = (x.view(np.uint32) >> np.uint32(16)).astype(np.uint16)
            x = (raw.astype(np.uint32) << np.uint32(16)).view(np.float32)
        else:
            raw = x
        return FLOATS[kind][0], raw.tobytes(), x
    types = OPENED if kind in OPENED else TYPES
    ggml, size, per, scales = types[kind]
    raw = blocks(seed, kind, rows * dims[0] // per, types)
    for at in scales:                       # smaller scales: values of about 1 / sqrt(row)
        s = raw[:, at:at + 2].copy().view(np.float16) * np.float16(0.02 if kind != "q8" and kind not in OPENED else 0.05)
        raw[:, at:at + 2] = s.astype(np.float16).view(np.uint8)
    raw = raw.reshape(rows, -1)
    return int(ggml), raw.tobytes(), dequantize(raw, ggml).reshape(rows, dims[0])


def value(kind, v):
    if kind == STR:
        return string(v)
    if kind == ARR:                         # of bools, or of i32
        flags = isinstance(v[0], bool)
        return struct.pack("<IQ", 7 if flags else I32, len(v)) + struct.pack(f"<{len(v)}{'?' if flags else 'i'}", *v)
    return struct.pack({U16: "<H", U32: "<I", I32: "<i", F32: "<f", U64: "<Q"}[kind], v)


class Model:
    """A model file: keys (name -> (type, value)) and tensors (name -> (kind, dims, scale, offset))."""

    ffn_norm = "ffn_norm.weight"

    def __init__(self, arch, D=64, FF=96, H=4, KV=2, KL=None, blocks=2, vocab=131, kinds=None, bias="",
                 own_output=True, freqs=False, base=None, qknorm=False, tokens=40, eps=1e-5, context=2048, spare=True, seed=0,
                 experts=None, used=None, width=None, shared=None, scales=None, yarn=None):
        self.arch, self.D, self.FF, self.H, self.KV, self.blocks, self.vocab = arch, D, FF, H, KV, blocks, vocab
        self.KL, self.qknorm, self.halves = KL or D // H, qknorm, arch.startswith("qwen")
        self.experts, self.used, self.shared = experts, used, shared
        self.divided = arch != "qwen2moe"  # the weights of the chosen experts are divided by their sum
        # What the scores, the embeddings and what a half adds are multiplied with, what the logits are divided by.
        self.scales = {"attention.scale": self.KL ** -0.5, "embedding_scale": 1.0, "residual_scale": 1.0, "logit_scale": 1.0} | (scales or {})
        self.rot = self.KL                  # what rope turns of a head
        self.base, self.eps, self.tokens = base or 10000.0, eps, tokens
        self.seed, self.refs = seed, {}
        self.twice = []                     # (name, type, value) of keys written behind the others
        kinds = kinds or {}
        asked = set()

        def kind(name):
            asked.add(name)
            return kinds.get(name, kinds.get("", "f32"))
        a = arch + "."
        self.keys = {"general.architecture": (STR, arch), a + "block_count": (U32, blocks), a + "embedding_length": (U32, D),
                     a + "feed_forward_length": (U32, FF), a + "attention.head_count": (U32, H),
                     a + "attention.layer_norm_rms_epsilon": (F32, self.eps), }
        if context:
            self.keys[a + "context_length"] = (U32, context)
        if KV != H:
            self.keys[a + "attention.head_count_kv"] = (U64, KV)
        if KL:
            self.keys[a + "attention.key_length"] = self.keys[a + "attention.value_length"] = (U32, KL)
        if base:
            self.keys[a + "rope.freq_base"] = (F32, base)
        # Keys that say nothing of the computation: of the families a file has, of old converters.
        self.keys |= {} if not spare else {"tokenizer.ggml.model": (STR, "gpt2"), "quantize.imatrix.dataset": (STR, "x"), "split.count": (U16, 0),
                      "mradermacher.quantize_version": (STR, "2"), a + "expert_count": (U32, 0), a + "rope.scaling.type": (STR, "none"),
                      a + "tensor_data_layout": (STR, "Meta AI original pth"), a + "rope.dimension_count": (U32, self.KL),
                      a + "expert_used_count": (U32, 0), a + "vocab_size": (U32, vocab)}
        self.keys |= {a + name: (F32, v) for name, v in (scales or {}).items()}
        self.yarn = yarn                    # {the last part of the key: value}
        if yarn:
            self.keys[a + "rope.scaling.type"] = (STR, "yarn")
            self.keys |= {a + ("attention." if name.startswith("temp") else "rope.scaling.") + name: (U32 if name.startswith("orig") else F32, v)
                          for name, v in yarn.items()}
        if experts:
            self.keys |= {a + "expert_count": (U32, experts), a + "expert_used_count": (U32, used)}
        if width:
            self.keys[a + "expert_feed_forward_length"] = (U32, width)
        if shared and shared != FF:         # (without the key it is that of the feed-forward part)
            self.keys[a + "expert_shared_feed_forward_length"] = (U32, shared)
        q, k = H * self.KL, KV * self.KL
        t = {"token_embd.weight": (kind("embd"), (D, vocab)), "output_norm.weight": ("f32", (D,), 0.3, 1.0)}
        if own_output:
            t["output.weight"] = (kind("output"), (D, vocab))
        if freqs:
            t["rope_freqs.weight"] = ("f32", (self.KL // 2,), 3.0, 4.0)
        for i in range(blocks):
            b = f"blk.{i}."
            t[b + "attn_norm.weight"] = ("f32", (D,), 0.3, 1.0)
            t[b + "attn_q.weight"] = (kind("q"), (D, q))
            t[b + "attn_k.weight"] = (kind("k"), (D, k))
            t[b + "attn_v.weight"] = (kind("v"), (D, k))
            t[b + "attn_output.weight"] = (kind("o"), (q, D))
            for m in bias:
                t[b + f"attn_{m}.bias"] = ("f32", (q if m == "q" else k,), 0.5)
            if qknorm:
                t[b + "attn_q_norm.weight"], t[b + "attn_k_norm.weight"] = (("f32", (self.KL,), 0.3, 1.2),) * 2
            t[b + "ffn_norm.weight"] = ("f32", (D,), 0.3, 1.0)
            if not experts:
                t[b + "ffn_gate.weight"] = (kind("gate"), (D, FF))
                t[b + "ffn_up.weight"] = (kind("up"), (D, FF))
                t[b + "ffn_down.weight"] = (kind("down"), (FF, D))
                continue
            X = width or FF
            t[b + "ffn_gate_inp.weight"] = (kind("router"), (D, experts))
            t[b + "ffn_gate_exps.weight"] = (kind("gate"), (D, X, experts))
            t[b + "ffn_up_exps.weight"] = (kind("up"), (D, X, experts))
            t[b + "ffn_down_exps.weight"] = (kind("down"), (X, D, experts))
            if shared:
                t[b + "ffn_gate_inp_shexp.weight"] = ("f32", (D,), 0.5)
                t[b + "ffn_gate_shexp.weight"] = (kind("gate"), (D, shared))
                t[b + "ffn_up_shexp.weight"] = (kind("up"), (D, shared))
                t[b + "ffn_down_shexp.weight"] = (kind("down"), (shared, D))
        assert set(kinds) <= asked | {"", "output"}, f"no matrix has one of the types {kinds}"
        self.tensors = t

    def write_split(self, first, second):
        """The model in two files, as llama-gguf-split writes them, every second tensor in each."""
        said, names = self.keys, list(self.tensors)
        count = {"split.count": (U16, 2), "split.tensors.count": (I32, len(names))}
        self.keys = said | {"split.no": (U16, 0)} | count
        self.write(first, names[::2])
        self.keys = {"split.no": (U16, 1)} | count
        self.write(second, names[1::2])
        self.keys = said

    def write(self, path, names=None):
        keys = [(name, *entry) for name, entry in self.keys.items()] + self.twice
        names = list(self.tensors) if names is None else names
        header = bytearray(struct.pack("<4sIQQ", b"GGUF", 3, len(names), len(keys)))
        for name, kind, v in keys:
            header += string(name) + struct.pack("<I", kind) + value(kind, v)
        data, self.w = bytearray(), {}
        for seed, (name, spec) in enumerate(self.tensors.items()):
            ggml, raw, x = tensor(spec[0], spec[1], 1000 * seed + 17 + self.seed, *spec[2:])
            self.w[name] = (x.astype(np.float64), "f32" if isinstance(spec[0], np.ndarray) else spec[0])
            if name not in names:
                continue
            header += string(name) + struct.pack("<I", len(spec[1])) + struct.pack(f"<{len(spec[1])}Q", *spec[1])
            header += struct.pack("<IQ", ggml, len(data))
            data += raw + bytes(-len(raw) % 32)
        path.write_bytes(header + bytes(-len(header) % 32) + data)

    # The definition, in double precision.
    def mul(self, name, x, expert=None):
        w, kind = self.w[name]
        if expert is not None:              # one matrix of a stack
            w = w.reshape(self.experts, -1, w.shape[1])[expert]
        if kind not in FLOATS:
            b = x.reshape(len(x), -1, TYPES[kind][2] if kind != "q8" and kind not in OPENED else 32)
            d = np.abs(b).max(axis=2, keepdims=True) / 127
            b = b / np.where(d > 0, d, 1)
            q = np.rint(b)
            if self.other is not None:      # a value at a half: either side
                half = (np.abs(b - np.floor(b) - 0.5) < 1e-4) & (self.other.random(b.shape) < 0.5)
                q = np.where(half, 2 * np.floor(b) + 1 - q, q)
            x = (q * d).reshape(x.shape)
        return x @ w.T

    def half(self, y):                      # as a cache holds it
        r = y.astype(np.float16)
        s = np.spacing(np.abs(r)).astype(np.float64)
        r = r.astype(np.float64)
        d = (y - r) / s
        if self.other is not None:          # a value between two half floats: either one
            r = np.where((np.abs(np.abs(d) - 0.5) < 5e-3) & (self.other.random(y.shape) < 0.5), r + np.sign(d) * s, r)
        return r

    def norm(self, x, name):
        return x / np.sqrt((x * x).mean(axis=-1, keepdims=True) + np.float64(np.float32(self.eps))) * self.w[name][0][0]

    def rope(self, x):                      # [tokens, heads, KL]
        x, rest = x[..., :self.rot], x[..., self.rot:]
        half = self.rot // 2
        inv = np.float64(np.float32(self.base)) ** (-np.arange(half) / half)
        if "rope_freqs.weight" in self.w:
            inv = inv / self.w["rope_freqs.weight"][0][0]
        if self.yarn:
            inv = self.slowed(inv)
        z = np.exp(1j * np.arange(len(x))[:, None] * inv)[:, None, :]
        if self.halves:
            y = (x[..., :half] + 1j * x[..., half:]) * z
            return np.concatenate([y.real, y.imag, rest], axis=-1)
        y = (x[..., 0::2] + 1j * x[..., 1::2]) * z
        return np.stack([y.real, y.imag], axis=-1).reshape(x.shape)

    def told(self, name, other=0.0):        # a number of YaRN as the file has it
        return np.float64(np.float32(self.yarn.get(name, other)))

    def slowed(self, inv):
        """YaRN (arXiv 2309.00071, as its authors' program and those after it have it): the fast turns stay, the
        slow ones are those of a text shorter by the factor, and a ramp over the pairs goes from one to the other."""
        n, turns = 2 * len(inv), self.yarn["original_context_length"]
        pair = lambda times: n * np.log(turns / (times * 2 * np.pi)) / (2 * np.log(np.float64(np.float32(self.base))))
        low = max(np.floor(pair(self.told("yarn_beta_fast", 32.0))), 0)
        high = min(np.ceil(pair(self.told("yarn_beta_slow", 1.0))), n - 1)
        kept = 1 - np.clip((np.arange(len(inv)) - low) / max(0.001, high - low), 0, 1)
        return inv / self.told("factor") * (1 - kept) + inv * kept

    def grown(self):
        """What YaRN multiplies the scores with: q and k both by the one number, the published files' is 1.
        (The program keeps k without it: the half floats of the cache are those of the k that is only turned.)"""
        size = 0.1 * np.log(self.told("factor"))
        return ((1 + size) / (1 + self.told("yarn_log_multiplier") * size)) ** 2

    def gated(self, b, end, x, expert=None):
        g = self.mul(b + f"ffn_gate{end}.weight", x, expert)
        return self.mul(b + f"ffn_down{end}.weight", g / (1 + np.exp(-g)) * self.mul(b + f"ffn_up{end}.weight", x, expert), expert)

    def feed_forward(self, b, x):
        if not self.experts:
            return self.gated(b, "", x)
        p = self.mul(b + "ffn_gate_inp.weight", x)
        p = np.exp(p - p.max(axis=1, keepdims=True))
        p /= p.sum(axis=1, keepdims=True)
        kept = np.zeros_like(p)             # the probabilities of the chosen, 0 of the others
        rows = np.arange(len(x))[:, None]
        chosen = np.argsort(-p, axis=1, kind="stable")[:, :self.used]
        kept[rows, chosen] = p[rows, chosen]
        if self.divided:
            kept /= kept.sum(axis=1, keepdims=True)
        self.chosen.update(map(tuple, chosen))
        y = sum(kept[:, e:e + 1] * self.gated(b, "_exps", x, e) for e in range(self.experts))
        if self.shared:
            y = y + self.gated(b, "_shexp", x) / (1 + np.exp(-(x @ self.w[b + "ffn_gate_inp_shexp.weight"][0][0])))[:, None]
        return y

    def sides(self, ids, ref, seen):
        """How far the result can move because activations lie at a half, where the last bit of an
        f32 decides to which side they are rounded: by record, the largest of eight trials."""
        moved = {key: 0.0 for key in ref}
        for trial in range(8):
            for key, y in self.run(ids, np.random.default_rng(trial), seen).items():
                moved[key] = np.maximum(moved[key], distance(y, ref[key]))
        return moved

    def attention(self, b, x, scale=None, turned=True):
        n, heads = len(x), {}
        gate = None
        for m, c in (("q", self.H), ("k", self.KV), ("v", self.KV)):
            y = self.mul(b + f"attn_{m}.weight", x)
            if b + f"attn_{m}.bias" in self.w:
                y = y + self.w[b + f"attn_{m}.bias"][0][0]
            if m == "q" and y.shape[1] == 2 * self.H * self.KL:     # a head of q, its gate, the next head
                y = y.reshape(n, c, 2, self.KL)
                y, gate = y[:, :, 0], y[:, :, 1]
            y = y.reshape(n, c, self.KL)
            if m != "v":
                if self.qknorm:
                    y = self.norm(y, b + f"attn_{m}_norm.weight")
                if turned:
                    y = self.rope(y)
            if m == "q" and self.yarn:      # (the scores of the later stretches of the text, sharper)
                stretch = np.arange(n) // self.yarn["original_context_length"]
                y = y * (1 + self.told("temperature_scale") * np.log(1 + stretch))[:, None, None]
            if m != "q":
                y = self.half(y)
            heads[m] = np.repeat(y, self.H // c, axis=1)
        s = np.einsum("ihd,jhd->hij", heads["q"], heads["k"]) * (self.KL ** -0.5 if scale is None else scale)
        if self.yarn:
            s = s * self.grown()
        s = np.where(np.tri(n, dtype=bool), s, -np.inf)
        s = np.exp(s - s.max(axis=2, keepdims=True))
        s /= s.sum(axis=2, keepdims=True)
        y = np.einsum("hij,jhd->ihd", s, heads["v"])
        if gate is not None:
            y = y / (1 + np.exp(-gate))
        return self.mul(b + "attn_output.weight", y.reshape(n, -1))

    def run(self, ids, other=None, seen=None):
        """All records. seen: those of the program, which the next step then starts from."""
        self.other, self.chosen = other, set()
        by = {name: np.float64(np.float32(v)) for name, v in self.scales.items()}
        at = lambda name, block, own: own if seen is None else seen[name, block]
        out, n = {}, len(ids)
        h = self.w["token_embd.weight"][0][ids] * by["embedding_scale"]
        out["embd", -1] = h
        h = at("embd", -1, h)
        for i in range(self.blocks):
            b = f"blk.{i}."
            x = self.norm(h, b + "attn_norm.weight")
            a = self.attention(b, x, by["attention.scale"], self.arch != "smollm3" or i % 4 != 3) * by["residual_scale"]
            out["attn_out", i] = a
            h = h + at("attn_out", i, a)
            x = self.norm(h, b + self.ffn_norm)
            f = self.feed_forward(b, x) * by["residual_scale"]
            out["ffn_out", i] = f
            h = h + at("ffn_out", i, f)
            out["l_out", i] = h
            h = at("l_out", i, h)
        last = self.norm(h, "output_norm.weight")
        self.last = last                    # (tests/embed_check.py: the vector of an embedding is of these)
        out["logits", -1] = self.mul("output.weight" if "output.weight" in self.w else "token_embd.weight", last) / by["logit_scale"]
        return out


class Hybrid(Model):
    """The architecture qwen35 (src/zzdnlin.s): of its blocks some have the attention of the others,
    with a gate for every value it gives and rope on a part of a head; the rest have linear
    attention, whose memory is a matrix for each head and the last three inputs of a convolution.
    S: the width of its heads, G: those of q and k, T: those of v, full: the blocks with attention."""

    ffn_norm = "post_attention_norm.weight"

    def __init__(self, S=16, G=2, T=4, full=(1,), rot=None, said="array", kinds=None, own_output=False, **more):
        linear = {"qkv", "z", "alpha", "beta", "so", "conv"}
        given = kinds or {}
        super().__init__("qwen35", qknorm=True, own_output=own_output, kinds={k: v for k, v in given.items() if k not in linear}, **more)
        kind = lambda name, other="f32": given.get(name, other if name == "conv" else given.get("", "f32"))
        self.S, self.G, self.T, self.full, self.rot = S, G, T, full, rot or self.KL
        a, D, Q = "qwen35.", self.D, self.H * self.KL
        self.keys |= {a + "ssm.conv_kernel": (U32, 4), a + "ssm.state_size": (U32, S), a + "ssm.group_count": (U32, G),
                      a + "ssm.time_step_rank": (U32, T), a + "ssm.inner_size": (U32, T * S)}
        self.keys[a + "rope.dimension_count"] = (U32, self.rot)
        # Pair i belongs to section i mod 3, which has to reach it: then every pair turns with the
        # position of the token, as without sections.  (llama.cpp leaves the pairs beyond them alone.)
        self.keys[a + "rope.dimension_sections"] = (ARR, [(self.rot // 2 + 2 - i) // 3 for i in range(3)] + [0])
        if said == "array":                 # which blocks they are: a list, or every n-th
            self.keys[a + "attention.recurrent_layers"] = (ARR, [i not in full for i in range(self.blocks)])
        elif said:
            self.keys[a + "full_attention_interval"] = (U32, said)
        t = self.tensors
        for i in range(self.blocks):
            b = f"blk.{i}."
            t[b + self.ffn_norm] = t.pop(b + "ffn_norm.weight")
            if i in full:
                t[b + "attn_q.weight"] = (t[b + "attn_q.weight"][0], (D, 2 * Q))
                continue
            for m in "q.weight", "k.weight", "v.weight", "output.weight", "q_norm.weight", "k_norm.weight":
                t.pop(b + "attn_" + m)
            C = (2 * G + T) * S
            t[b + "attn_qkv.weight"] = (kind("qkv"), (D, C))
            t[b + "attn_gate.weight"] = (kind("z"), (D, T * S))
            t[b + "ssm_alpha.weight"], t[b + "ssm_beta.weight"] = (kind("alpha"), (D, T)), (kind("beta"), (D, T))
            t[b + "ssm_a"] = ("f32", (T,), 1.0, -1.5)
            t[b + "ssm_dt.bias"] = ("f32", (T,), 1.0, -2.0)
            t[b + "ssm_conv1d.weight"] = (kind("conv"), (4, C), 1.0)
            t[b + "ssm_norm.weight"] = ("f32", (S,), 0.3, 1.0)
            t[b + "ssm_out.weight"] = (kind("so"), (T * S, D))

    def attention(self, b, x, *more):
        if b + "ssm_a" not in self.w:
            return super().attention(b, x)
        n, S, G, T, w = len(x), self.S, self.G, self.T, lambda name: self.w[b + name][0]
        raw = np.concatenate([np.zeros((3, (2 * G + T) * S)), self.mul(b + "attn_qkv.weight", x)])
        y = sum(raw[i:i + n] * w("ssm_conv1d.weight")[:, i] for i in range(4))      # the oldest first
        y = y / (1 + np.exp(-y))
        q, k, v = y[:, :G * S].reshape(n, G, S), y[:, G * S:2 * G * S].reshape(n, G, S), y[:, 2 * G * S:].reshape(n, T, S)
        q, k = (u / np.sqrt((u * u).sum(axis=2, keepdims=True) + np.float64(np.float32(self.eps))) for u in (q, k))
        q, k = (np.tile(u, (1, T // G, 1)) for u in (q, k))     # head t of v has head t mod G of q and k
        beta = 1 / (1 + np.exp(-self.mul(b + "ssm_beta.weight", x)))
        keep = np.exp(np.log1p(np.exp(self.mul(b + "ssm_alpha.weight", x) + w("ssm_dt.bias")[0])) * w("ssm_a")[0])
        state, out = np.zeros((T, S, S)), np.zeros((n, T, S))
        for i in range(n):
            state = state * keep[i][:, None, None]
            miss = (v[i] - np.einsum("tvk,tk->tv", state, k[i])) * beta[i][:, None]
            state = state + miss[:, :, None] * k[i][:, None, :]
            out[i] = np.einsum("tvk,tk->tv", state, q[i]) / np.sqrt(S)
        z = self.mul(b + "attn_gate.weight", x)
        return self.mul(b + "ssm_out.weight", self.norm(out, b + "ssm_norm.weight").reshape(n, -1) * z / (1 + np.exp(-z)))


def distance(have, want):                   # of every token, relative
    size = np.linalg.norm(want, axis=1)     # (a row of blocks of scale 0 is 0)
    return np.linalg.norm(have - want, axis=1) / np.where(size > 0, size, 1e-30)


K = {"": "q4k", "embd": "q6k", "output": "q6k", "v": "q5k", "down": "q5k", "o": "q6k"}
PUBLISHED = {"factor": 16.0, "original_context_length": 16384, "yarn_beta_fast": 32.0, "yarn_beta_slow": 1.0, "yarn_log_multiplier": 1.0,
             "temperature_scale": 0.1}      # Ministral 3; Devstral Small 2 has 48 and 8,192
MODELS = {
    "llama": Model("llama", blocks=3, freqs=True, base=500000.0),
    "llama-f16": Model("llama", eps=1e-2, context=40, spare=False, kinds={"": "f16", "embd": "bf16", "down": "bf16"}, KV=4, FF=104),
    "qwen2": Model("qwen2", bias="qkv", eps=1e-6, context=None, own_output=False, KV=1, base=1e6),
    "qwen3": Model("qwen3", KL=32, qknorm=True, base=1e6, blocks=12, D=40, H=2, KV=1),
    "qwen3-q8": Model("qwen3", KL=32, qknorm=True, kinds={"": "q8"}, own_output=False, FF=160),
    "llama-k": Model("llama", D=256, FF=512, H=4, KV=2, vocab=300, kinds=K),
    "qwen3-k": Model("qwen3", D=512, FF=768, H=4, KV=2, KL=64, qknorm=True, vocab=300, kinds={**K, "v": "q6k", "gate": "q6k"}),
    "qwen2-q50": Model("qwen2", D=224, FF=608, H=14, KV=2, bias="qkv", kinds={"": "q50", "v": "q8", "o": "q8", "output": "q8"}),
    "llama-q51": Model("llama", D=96, FF=288, H=2, KV=1, own_output=False, kinds={"": "q51", "down": "q50"}),
    "wide-heads": Model("qwen3", FF=32, KL=64, qknorm=True, eps=1e-6, tokens=17),
    "wide-stream": Model("llama", D=128, FF=32, H=2, KL=16, bias="v", tokens=17),
    "wide-rows": Model("llama", D=48, FF=4712, H=3, KV=1, KL=16, blocks=1, kinds={"": "f16", "up": "f32"}),
    "wide-q8": Model("llama", D=96, FF=4704, H=3, KV=3, KL=32, blocks=1, tokens=40, kinds={"": "q8", "up": "q51", "gate": "q50"}),
    "wider-k": Model("llama", D=256, FF=14336, H=4, KV=2, blocks=1, vocab=300, tokens=20, kinds={**K, "output": "q8"}),
    "wider-q6k": Model("qwen2", D=256, FF=18944, H=4, KV=2, bias="qkv", blocks=1, vocab=300, tokens=20, kinds={"": "q4k", "embd": "q6k", "down": "q6k"}),
    "wider-q8": Model("qwen3", D=64, FF=24608, H=64, KV=2, KL=160, qknorm=True, blocks=1, tokens=20, kinds={"": "q8", "o": "q51"}),
    "wider-q51": Model("llama", D=64, FF=32768, H=2, KV=1, blocks=1, tokens=100, kinds={"": "f16", "down": "q51", "up": "q50"}),
    "wider-float": Model("qwen3", D=64, FF=32760, H=64, KV=2, KL=512, qknorm=True, blocks=1, tokens=20, kinds={"": "f16", "o": "bf16"}),
    "smollm3": Model("smollm3", blocks=9, own_output=False, base=5e6, eps=1e-6),
    # As the published files are; with 0 for two of the numbers, which is as without them; with all three ranges
    # of the ramp, a head of 128 and more than five stretches of text; with a ramp of no width; with one that
    # would begin before the first pair and end behind the last value of a head; and without YaRN.
    "mistral3": Model("mistral3", KL=32, own_output=False, base=1e6, blocks=3, yarn=PUBLISHED),
    "mistral3-scores": Model("mistral3", KL=64, base=1e9, kinds={"": "q8"}, tokens=60,
                             yarn={"factor": 4.0, "original_context_length": 1000, "yarn_log_multiplier": 0.0, "temperature_scale": -0.0}),
    "mistral3-long": Model("mistral3", D=32, H=2, KV=1, KL=128, FF=32, blocks=2, tokens=1500, base=1e4,
                           yarn={**PUBLISHED, "factor": 48.0, "original_context_length": 250, "yarn_beta_fast": 4.0, "yarn_log_multiplier": 0.5}),
    "mistral3-edge": Model("mistral3", KL=32, base=100.0, kinds={"": "f16"},
                           yarn={"factor": 8.0, "original_context_length": 7, "yarn_beta_fast": 0.01, "yarn_beta_slow": 0.5, "temperature_scale": 0.7}),
    "mistral3-bounds": Model("mistral3", KL=32, base=10.0,
                             yarn={"factor": 4.0, "original_context_length": 2000, "yarn_beta_fast": 1000.0, "yarn_log_multiplier": 1.0}),
    "mistral3-plain": Model("mistral3", KL=32, base=1e6),
    "granite": Model("granite", own_output=False, scales={"attention.scale": 0.0625, "embedding_scale": 12.0, "residual_scale": 0.22, "logit_scale": 8.0}),
    "granite-k": Model("granite", D=256, FF=512, H=4, KV=2, vocab=300, kinds=K, scales={"logit_scale": 0.3}),
    "granitemoe": Model("granitemoe", FF=40, experts=32, used=8, own_output=False, kinds={"router": "f16"}, scales={"attention.scale": 0.03, "embedding_scale": 7.0, "residual_scale": 0.3, "logit_scale": 6.0}),
    "llama-experts": Model("llama", FF=72, experts=8, used=2, KV=4, kinds={"": "f16"}, context=None),
    "llama-experts-k": Model("llama", D=256, FF=512, H=4, KV=2, vocab=300, experts=5, used=3, kinds={**K, "router": "q8"}),
    "one-expert": Model("llama", D=32, FF=32, H=2, KV=1, experts=1, used=1, kinds={"": "q8"}),
    "qwen3moe": Model("qwen3moe", D=96, FF=640, width=64, H=2, KV=1, KL=32, qknorm=True, experts=256, used=8, kinds={"": "q8", "router": "f32"}),
    "qwen3moe-q5": Model("qwen3moe", D=64, FF=640, width=96, KL=16, qknorm=True, experts=6, used=4, kinds={"": "q51", "gate": "q50", "embd": "q8", "v": "q8"}),
    "qwen2moe": Model("qwen2moe", FF=88, width=48, shared=88, bias="qkv", experts=10, used=4, kinds={"": "f16"}, base=1e6),
    "qwen2moe-q8": Model("qwen2moe", FF=640, width=32, shared=128, bias="qkv", experts=60, used=4, kinds={"": "q8", "router": "f32"}, own_output=False),
    "wide-experts": Model("llama", D=64, FF=14336, experts=3, used=4 - 1, blocks=1, tokens=20, kinds={"": "q8", "down": "q51"}),
    "even-experts": Model("qwen3moe", FF=32, width=32, KL=16, qknorm=True, blocks=1, experts=12, used=3),
    "110-blocks": Model("llama", D=16, FF=16, H=1, KV=1, blocks=110, vocab=1, tokens=3),
    "long": Model("qwen3", KL=16, qknorm=True, blocks=1, tokens=1500, D=32, H=2, KV=2, FF=32),
}
# A router that finds all experts equally likely: those with the lowest numbers are taken.
MODELS["even-experts"].tensors["blk.0.ffn_gate_inp.weight"] = ("f32", (64, 12), 0.0)
# With linear attention.
HYBRIDS = {
    "hybrid": Hybrid(blocks=5, full=(1, 4), KL=32, rot=16, base=1e7, eps=1e-6),
    "hybrid-k": Hybrid(S=32, G=2, T=8, blocks=4, full=(3,), said=None, D=256, FF=9216, KL=64, KV=1, rot=32, vocab=300, eps=1e-6, tokens=20,
                       kinds={**K, "z": "q5k", "beta": "q6k", "so": "q6k"}),
    "hybrid-q8": Hybrid(S=16, G=3, T=6, blocks=4, full=(1, 3), said=2, D=96, FF=160, H=2, KV=1, KL=64, rot=48, own_output=True,
                        kinds={"": "q8", "down": "q51", "so": "q50", "qkv": "q50", "conv": "f16"}),
    "hybrid-wide": Hybrid(S=64, G=1, T=1, blocks=2, full=(), D=32, FF=16416, H=1, KV=1, KL=16, tokens=9, kinds={"": "q8", "up": "f16", "down": "q51"}),
    "all-full": Hybrid(blocks=2, full=(0, 1), FF=8224, tokens=20, kinds={"": "f16", "down": "q8"}),
    # q and its gate are the widest vectors there are, and no block is linear
    "wide-gates": Hybrid(blocks=2, full=(0, 1), FF=64, H=8, KV=8, KL=64, tokens=40),
    "wide-gates-1": Hybrid(blocks=2, full=(0, 1), said=1, FF=64, H=8, KV=2, KL=64, tokens=130),
    "hybrid-long": Hybrid(S=16, G=1, T=2, blocks=2, full=(1,), KL=16, tokens=1000, D=32, H=2, KV=2, FF=32),
}
# Weights so large that some tokens overflow: no comparison with NumPy, but every run gives the same bits,
# where all NaN count as one. The keys leave the range of a half float; the feed-forward part the f32 range,
# and the block behind it must not see those infinities where its own vectors have none. True: there are
# infinite activations of Q8_0 matrices, for which the port has other products (a64/qdot.s), so each binary
# is held to its own first run.
OVERFLOW = {
    "large keys": (Model("llama", tokens=20, blocks=1), {"blk.0.attn_k.weight": 7e3}, False),
    "infinite blocks": (Model("llama", D=96, FF=288, H=2, KV=1, blocks=1, tokens=20, kinds={"": "q8", "k": "q50"}), {"blk.0.ffn_up.weight": 2e37}, True),
    # What block 1 leaves behind the 96 values that block 0 gives its last matrix, in rows of 256 in memory
    "infinite gates": (Hybrid(S=16, G=3, T=6, blocks=2, full=(1,), D=96, FF=160, H=2, KV=1, KL=64, tokens=20, kinds={"so": "q50"}),
                       {"blk.1.attn_v.weight": 1e7}, True),
    "infinite shared": (Model("qwen2moe", D=64, H=2, KV=1, KL=16, FF=64, width=32, shared=128, bias="qkv", experts=10, used=4, tokens=20,
                              kinds={"": "q8", "router": "f32"}), {"blk.0.ffn_up_shexp.weight": 2e37}, True),
}
BOUND = 2e-5                            # relative error of a vector (Euclidean norm)
# Tokens per batch, threads, where the matrices lie (INFERASM_MEM; the port has it not). "node": as the
# engine decides on the processors of one memory node alone, where kernels from AVX2 on copy only Q8_0.
RUNS = ((1, 1, ""), (1, 4, ""), (3, 2, ""), (16, 1, ""), (128, 4, ""), (1, 2, "file"), (16, 3, "file"), (7, 2, "copy"), (5, 3, "node"))


if os.environ.get("BATCH") == "256" and not any("a64" in a for a in sys.argv[1:]):      # make BATCH=256: a full batch,
    RUNS += ((256, 4, ""),)                                                             # and one with rows that take two slots each
    MODELS["wide-256"] = Model("llama", D=96, FF=9408, H=3, KV=1, KL=32, blocks=1, tokens=256, kinds={"": "q8", "up": "q51", "gate": "q50"})


def placed(memory, env):
    """The arguments of subprocess.run for the third field of RUNS."""
    if memory != "node":
        return {"env": {**env, "INFERASM_MEM": memory} if memory else env}
    mine, node = os.sched_getaffinity(0), set()
    for part in Path("/sys/devices/system/node/node0/cpulist").read_text().strip().split(","):
        first, _, last = part.partition("-")
        node |= set(range(int(first), int(last or first) + 1))
    return {"env": env, "preexec_fn": lambda: os.sched_setaffinity(0, mine & node or mine)}


def levels(binary):
    clean = {k: v for k, v in os.environ.items() if not k.startswith(("INFERASM_", "Q4ASM_"))}
    report = subprocess.run([binary, "env"], capture_output=True, env=clean)
    line = next((l for l in report.stdout.decode(errors="replace").splitlines() if l.startswith("processor:")), None)
    if report.returncode or line is None:
        return [("", clean)]
    if "ARM" in line:                       # the port has one level
        return [("neon", {**clean, "INFERASM_ISA": "neon"})]
    words = (("avx", ""), ("avx2", "AVX2"), ("vnni", "AVX-VNNI"), ("avx512", "AVX-512"))
    return [(l, {**clean, "INFERASM_ISA": l}) for l, word in words if word in line]


def records(raw):
    out, at = {}, 0
    while at < len(raw):
        name = raw[at:at + 24].split(b"\0")[0].decode()
        block, _, pos, n = struct.unpack_from("<iiii", raw, at + 24)
        key = (name, block, pos)
        assert key not in out, f"record {key} twice"
        out[key] = raw[at + 40:at + 40 + 4 * n]
        at += 40 + 4 * n
    return out


def overflow(folder, args):
    """The models of OVERFLOW -> how many runs, how many failures."""
    runs = bad = 0
    for name, (model, scales, infinite) in OVERFLOW.items():
        for tensor_name, scale in scales.items():
            model.tensors[tensor_name] = ("f32", model.tensors[tensor_name][1], scale)
        path, first = folder / "overflow.gguf", None
        model.write(path)
        for binary in args:
            if infinite:
                first = None
            for level, env in levels(binary):
                for batch, threads, memory in RUNS:
                    if memory and not level:
                        continue
                    what = f"{name}, {os.path.basename(binary)} {level}, -b {batch} -t {threads} {memory}"
                    dump = folder / "dump"
                    dump.unlink(missing_ok=True)
                    r = subprocess.run([binary, "-t", str(threads), "-b", str(batch), "fwd", str(dump), ",".join(map(str, token_ids(model))), str(path)],
                                       capture_output=True, timeout=600, **placed(memory, env))
                    runs += 1
                    if r.returncode:
                        print(f"  FAIL {what}: status {r.returncode}, {r.stderr.decode(errors='replace').strip()}")
                        bad += 1
                        continue
                    got = {}
                    for key, raw in records(dump.read_bytes()).items():
                        x = np.frombuffer(raw, np.float32)
                        got[key] = np.where(np.isnan(x), np.float32(np.nan), x)
                    if first is None:
                        first = got
                        fine = [np.isfinite(x).all() for x in got.values()]
                        if infinite and (all(fine) or not any(fine[len(fine) // 2:])):
                            print(f"  FAIL {what}: {sum(fine)} of {len(fine)} vectors are finite, which tests nothing")
                            bad += 1
                    other = [key for key in first if key not in got or got[key].tobytes() != first[key].tobytes()]
                    if other:
                        print(f"  FAIL {what}: other bits than the first run, in {len(other)} vectors from {other[:1]} on")
                        bad += 1
    return runs, bad


def token_ids(model):
    return (integers(model.tokens, 5) % np.uint64(model.vocab)).astype(int).tolist()


def refusals(folder, binary):
    """Runs what has to be refused -> how many cases, how many failures."""
    def file(change, arch="qwen3"):
        more = {"experts": 8, "used": 2, "width": 48} if arch.endswith("moe") else {}
        if arch.startswith("granite"):
            more = {**more, "width": None, "scales": {"logit_scale": 8.0}}
        if arch == "mistral3":
            more = {"yarn": PUBLISHED}
        m = Model(arch, KL=32, qknorm=arch.startswith("qwen3"), shared=arch == "qwen2moe" and 96, **more)
        change(m)
        path = folder / "bad.gguf"
        m.write(path)
        return str(path)
    def key(name, v, kind=U32):
        return lambda m: m.keys.__setitem__("qwen3." + name, (kind, v))
    def without(name):
        return lambda m: m.keys.pop("qwen3." + name)
    def shape(name, *spec):
        return lambda m: m.tensors.__setitem__(name, spec)
    def key16(m):
        m.keys["split.count"] = (U16, 2)
    def split(missing):                     # (an output matrix is one a model may lack)
        def change(m):
            key16(m)
            m.keys["split.tensors.count"] = (I32, len(m.tensors) + missing)
        return change
    cases = [
        ("no block_count", without("block_count"), "block_count: missing"),
        ("no eps", without("attention.layer_norm_rms_epsilon"), "layer_norm_rms_epsilon: missing"),
        ("no heads", without("attention.head_count"), "attention.head_count: missing"),
        ("257 blocks", key("block_count", 257), "block_count: missing"),
        ("negative width", key("embedding_length", -8, I32), "qwen3.embedding_length"),
        ("width 60", key("embedding_length", 60), "embedding_length"),
        ("width 2^32 + 64", key("embedding_length", 2 ** 32 + 64, U64), "embedding_length"),
        ("no feed-forward part", key("feed_forward_length", 0), "feed_forward_length"),
        ("wide feed-forward part", key("feed_forward_length", 32776), "feed_forward_length"),
        ("3 heads of k", key("attention.head_count_kv", 3), "head_count_kv"),
        ("heads of k by block", key("attention.head_count_kv", [2, 1], ARR), "head_count_kv"),
        ("head of 24", key("attention.key_length", 24), "attention.key_length"),
        ("v of another width", key("attention.value_length", 16), "attention.value_length"),
        ("rope on a part", key("rope.dimension_count", 16), "rope.dimension_count"),
        ("base a whole number", key("rope.freq_base", 10000), "rope.freq_base"),
        ("base infinite", key("rope.freq_base", float("inf"), F32), "rope.freq_base"),
        ("eps negative", key("attention.layer_norm_rms_epsilon", -1e-5, F32), "layer_norm_rms_epsilon"),
        ("experts", key("expert_count", 8), "qwen3.expert_count"),
        ("experts used", key("expert_used_count", 2), "qwen3.expert_used_count"),
        ("almost none", key("rope.scaling.type", "nonexyz", STR), "rope.scaling.type"),
        ("stream above 32768", key("embedding_length", 32776), "embedding_length"),
        ("heads above 32768", lambda m: (key("attention.head_count", 256)(m), key("attention.key_length", 144)(m), key("attention.value_length", 144)(m), key("rope.dimension_count", 144)(m)), "attention.head_count:"),
        ("head above 512", lambda m: [key(k, 528)(m) for k in ("attention.key_length", "attention.value_length", "rope.dimension_count")], "attention.key_length"),
        ("257 heads", lambda m: [key(k, 257)(m) for k in ("attention.head_count", "attention.head_count_kv")], "attention.head_count:"),
        ("heads that do not divide", lambda m: (without("attention.key_length")(m), key("attention.head_count", 6)(m)), "attention.head_count:"),
        ("feed-forward part of 100", key("feed_forward_length", 100), "feed_forward_length"),
        ("vocabulary above 2^20", lambda m: (without("vocab_size")(m), shape("token_embd.weight", "f16", (1, 2 ** 20 + 1))(m)), "vocab_size"),
        ("yarn", key("rope.scaling.type", "yarn", STR), "rope.scaling.type"),
        ("a window", key("attention.sliding_window", 4096), "sliding_window: this metadata key is not one"),
        ("0 heads of k", key("attention.head_count_kv", 0), "head_count_kv"),
        ("0 of a head turned", key("rope.dimension_count", 0), "rope.dimension_count"),
        ("base below 1", key("rope.freq_base", 0.5, F32), "rope.freq_base"),
        ("a transform before the products", lambda m: m.keys.__setitem__("prism.hadamard.version", (U32, 1)), "prism.hadamard.version: this metadata"),
        ("a key of another architecture", lambda m: m.keys.__setitem__("qwen3x.block_count", (U32, 2)), "qwen3x.block_count: this metadata"),
        ("the name alone", lambda m: m.keys.__setitem__("qwen3", (U32, 2)), "qwen3: this metadata"),
        ("a key twice", lambda m: m.twice.append(("qwen3.attention.head_count", U32, 2)), "attention.head_count: missing"),
        ("two architectures", lambda m: m.twice.append(("general.architecture", STR, "qwen2")), "general.architecture: missing"),
        ("a file missing", split(1), "split.count: not all files"),
        ("a file too many", split(-1), "split.count: not all files"),
        ("a split without its number of tensors", key16, "split.count: not all files"),
        ("frequencies in qwen3", shape("rope_freqs.weight", "f32", (16,), 3.0, 4.0), "rope_freqs.weight: the engine does not use"),
        ("another vocabulary", key("vocab_size", 99), "vocab_size"),
        ("no down", lambda m: m.tensors.pop("blk.1.ffn_down.weight"), "blk.1.ffn_down.weight: the model has no such"),
        ("no lookup", lambda m: m.tensors.pop("token_embd.weight"), "token_embd.weight: the model has no such"),
        ("no norm of q", lambda m: m.tensors.pop("blk.0.attn_q_norm.weight"), "blk.0.attn_q_norm.weight: the model has no"),
        ("k transposed", shape("blk.0.attn_k.weight", "f32", (32, 64)), "blk.0.attn_k.weight: the tensor has another shape"),
        ("long norm", shape("blk.0.ffn_norm.weight", "f32", (64, 2)), "blk.0.ffn_norm.weight: the tensor has another shape"),
        ("short up", shape("blk.1.ffn_up.weight", "f32", (64, 88)), "blk.1.ffn_up.weight: the tensor has another shape"),
        ("a stack of up", shape("blk.1.ffn_up.weight", "f32", (64, 96, 2)), "blk.1.ffn_up.weight: the tensor has another shape"),
        ("a stack of stacks", shape("blk.1.ffn_up.weight", "f32", (64, 96, 1, 2)), "blk.1.ffn_up.weight: the tensor has another shape"),
        ("bias of down", shape("blk.0.ffn_down.bias", "f32", (64,)), "blk.0.ffn_down.bias: the engine does not use"),
        ("a third block", shape("blk.2.attn_norm.weight", "f32", (64,)), "blk.2.attn_norm.weight: the engine does not use"),
    ]
    good = lambda m: None
    adapter = folder / "adapter.gguf"
    lora_file(adapter, [("blk.0.attn_q.weight.lora_b", np.ones((128, 1), np.float32)), ("blk.0.attn_q.weight.lora_a", np.ones((1, 64), np.float32))],
              (("general.architecture", 8, "qwen4exp"), ("adapter.type", 8, "lora"), ("adapter.lora.alpha", 6, 1.0)))
    out = []
    for what, change, word in cases:
        out.append((what, file, change, ["fwd", "-", "1,2", "FILE"], word))
    llama = lambda m: m.tensors.__setitem__("blk.0.attn_q_norm.weight", ("f32", (32,)))
    freq = lambda v: lambda m: m.tensors.__setitem__("rope_freqs.weight", ("f32", (16,), 0.0, v))
    for v in (0.0, float("nan"), 1e-40, -1.0, float("inf")):
        out.append((f"frequencies divided by {v}", lambda c: file(c, "llama"), freq(v), ["fwd", "-", "1,2", "FILE"], "rope_freqs.weight: a value"))
    of = lambda arch: lambda c: file(c, arch)
    states = lambda name, v, kind=U32: lambda m: m.keys.__setitem__(name, (kind, v))
    omits = lambda name: lambda m: m.keys.pop(name)
    drops = lambda name: lambda m: m.tensors.pop(name)
    for what, arch, change, word in (
            ("no number of experts", "qwen3moe", omits("qwen3moe.expert_count"), "expert_count: missing"),
            ("0 experts", "qwen3moe", states("qwen3moe.expert_count", 0), "expert_count: missing"),
            ("257 experts", "qwen3moe", states("qwen3moe.expert_count", 257), "expert_count: missing"),
            ("no experts of a token", "qwen3moe", omits("qwen3moe.expert_used_count"), "expert_used_count: missing"),
            ("9 experts of a token", "qwen3moe", states("qwen3moe.expert_used_count", 9), "expert_used_count: missing"),
            ("more of a token than there are", "granitemoe", lambda m: [states("granitemoe.expert_count", 4)(m), states("granitemoe.expert_used_count", 5)(m)],
             "expert_used_count: missing"),
            ("no width of an expert", "qwen3moe", omits("qwen3moe.expert_feed_forward_length"), "expert_feed_forward_length: missing"),
            ("a width of 50", "qwen3moe", states("qwen3moe.expert_feed_forward_length", 50), "expert_feed_forward_length: missing"),
            ("a width above 32768", "qwen3moe", states("qwen3moe.expert_feed_forward_length", 32776), "expert_feed_forward_length: missing"),
            ("5 wide experts of a token", "qwen3moe", lambda m: [states("qwen3moe.expert_feed_forward_length", 8200)(m), states("qwen3moe.expert_used_count", 5)(m)],
             "expert_used_count: missing"),
            ("a shared width of 50", "qwen2moe", states("qwen2moe.expert_shared_feed_forward_length", 50), "expert_shared_feed_forward_length: missing"),
            ("a shared expert in qwen3moe", "qwen3moe", states("qwen3moe.expert_shared_feed_forward_length", 48), "expert_shared_feed_forward_length: this metadata"),
            ("a width of the experts of llama", "llama", states("llama.expert_feed_forward_length", 48), "expert_feed_forward_length: this metadata"),
            ("a scale in llama", "llama", states("llama.logit_scale", 2.0, F32), "llama.logit_scale: this metadata"),
            ("no scale of the logits", "granite", omits("granite.logit_scale"), "logit_scale: missing"),
            ("experts of granite", "granite", states("granite.expert_count", 8), "expert_count: missing"),
            ("no router", "qwen3moe", drops("blk.1.ffn_gate_inp.weight"), "blk.1.ffn_gate_inp.weight: the model has no such"),
            ("no gate of the shared expert", "qwen2moe", drops("blk.0.ffn_gate_inp_shexp.weight"), "blk.0.ffn_gate_inp_shexp.weight: the model has no such"),
            ("a stack of 7 for 8 experts", "qwen3moe", lambda m: m.tensors.__setitem__("blk.0.ffn_up_exps.weight", ("f32", (64, 48, 7))),
             "blk.0.ffn_up_exps.weight: the tensor has another shape"),
            ("a dense part beside the experts", "qwen3moe", lambda m: m.tensors.__setitem__("blk.0.ffn_up.weight", ("f32", (64, 96))), "blk.0.ffn_up.weight: the engine does not use"),
            ("a router without experts", "llama", lambda m: m.tensors.__setitem__("blk.0.ffn_gate_inp.weight", ("f32", (64, 8))), "blk.0.ffn_gate_inp.weight: the engine does not use"),
            ("frequencies in smollm3", "smollm3", freq(1.0), "rope_freqs.weight: the engine does not use")):
        out.append((what, of(arch), change, ["fwd", "-", "1,2", "FILE"], word))
    scaling = lambda name, v, kind=F32: states("mistral3.rope.scaling." + name, v, kind)
    for what, change, word in (
            ("no factor", omits("mistral3.rope.scaling.factor"), "rope.scaling.factor: missing"),
            ("a factor below 1", scaling("factor", 0.99), "rope.scaling.factor: missing"),
            ("a factor of 0", scaling("factor", 0.0), "rope.scaling.factor"),
            ("a factor without end", scaling("factor", float("inf")), "rope.scaling.factor"),
            ("a factor that is a whole number", scaling("factor", 16, U32), "rope.scaling.factor"),
            ("no original length", omits("mistral3.rope.scaling.original_context_length"), "rope.scaling.original_context_length: missing"),
            ("an original length of 0", scaling("original_context_length", 0, U32), "rope.scaling.original_context_length"),
            ("a negative number of turns", scaling("yarn_beta_fast", -32.0), "yarn_beta_fast"),
            ("0 turns", scaling("yarn_beta_slow", 0.0), "yarn_beta_slow"),
            ("a multiplier that is no number", scaling("yarn_log_multiplier", float("nan")), "yarn_log_multiplier"),
            ("a negative temperature", states("mistral3.attention.temperature_scale", -0.1, F32), "attention.temperature_scale"),
            ("a base of 1", states("mistral3.rope.freq_base", 1.0, F32), "rope.freq_base: missing"),
            ("another scaling", scaling("type", "linear", STR), "rope.scaling.type"),
            ("almost yarn", scaling("type", "yarn2", STR), "rope.scaling.type"),
            ("a scaling that is a number", scaling("type", 2, U32), "rope.scaling.type"),
            ("a factor and no scaling", omits("mistral3.rope.scaling.type"), "rope.scaling.factor: missing"),
            ("a factor and the scaling none", scaling("type", "none", STR), "rope.scaling.factor: missing"),
            ("a temperature and no scaling", lambda m: (m.keys.clear() or m.keys.update(Model("mistral3", KL=32).keys),
                                                        states("mistral3.attention.temperature_scale", 0.1, F32)(m)), "attention.temperature_scale: missing"),
            ("a number of YaRN the engine does not know", scaling("yarn_ext_factor", 1.0), "yarn_ext_factor: this metadata"),
            ("the scaling twice", lambda m: m.twice.append(("mistral3.rope.scaling.type", STR, "yarn")), "rope.scaling.type"),
            ("experts of mistral3", states("mistral3.expert_count", 8), "mistral3.expert_count"),
            ("frequencies in mistral3", freq(1.0), "rope_freqs.weight: the engine does not use")):
        out.append((what, of("mistral3"), change, ["fwd", "-", "1,2", "FILE"], word))
    for name in ("factor", "original_context_length", "yarn_beta_fast", "yarn_beta_slow", "yarn_log_multiplier"):
        out.append((f"{name} in llama", of("llama"), states("llama.rope.scaling." + name, 16, U32), ["fwd", "-", "1,2", "FILE"], f"{name}: this metadata"))
    out += [("yarn in llama", of("llama"), states("llama.rope.scaling.type", "yarn", STR), ["fwd", "-", "1,2", "FILE"], "rope.scaling.type"),
            ("a temperature in llama", of("llama"), states("llama.attention.temperature_scale", 0.1, F32), ["fwd", "-", "1,2", "FILE"], "temperature_scale: this metadata")]
    def full(m):                                    # as many tensors as the table has, and no output matrix
        m.__dict__.update(Model("qwen2moe", D=16, H=1, KV=1, FF=8, width=8, shared=16, bias="qkv", experts=1, used=1, blocks=256, own_output=False).__dict__)
        for name in [n for n in m.tensors if n.endswith(".bias")][:len(m.tensors) - 4096]:
            m.tensors.pop(name)
        assert len(m.tensors) == 4096
    out.append(("4,096 tensors and no output matrix", of("qwen2moe"), full, ["fwd", "-", "1,2", "FILE"], "too many tensors"))
    for v in (0.0, float("nan"), -1.0, float("inf")):
        out.append((f"logits divided by {v}", of("granite"), states("granite.logit_scale", v, F32), ["fwd", "-", "1,2", "FILE"], "logit_scale: missing"))
    out += [("norm of q in llama", lambda c: file(c, "llama"), llama, ["fwd", "-", "1,2", "FILE"], "attn_q_norm.weight: the engine does not use"),
            ("id past the vocabulary", file, good, ["fwd", "-", "131,1", "FILE"], "not in the vocabulary"),
            ("id past 2^32", file, good, ["fwd", "-", "4294967297", "FILE"], ("not in the vocabulary", "usage: ")),
            ("id past 2^64", file, good, ["fwd", "-", "18446744073709551617", "FILE"], ("not in the vocabulary", "usage: ")),
            ("no id", file, good, ["fwd", "-", "1,,2", "FILE"], ("token ids with commas", "usage: ")),
            ("a letter", file, good, ["fwd", "-", "1x", "FILE"], ("token ids with commas", "usage: ")),
            ("past the context", file, key("context_length", 3), ["fwd", "-", "1,2,3,4", "FILE"], "context_length"),
            ("an adapter", file, good, ["--lora", str(adapter), "fwd", "-", "1", "FILE"], "adapters are not applied"),
            ("no dump file", file, good, ["fwd", str(folder / "none" / "x"), "1", "FILE"], "dump file")]
    if levels(binary)[0][0]:                # commands the port does not have
        out += [("fwd-route", file, good, ["fwd-route", "-", "1", str(adapter), "FILE"], "qwen3: of the commands that run a model"),
                ("bench-mv", file, good, ["bench-mv", "blk.0.attn_q.weight", "1", "FILE"], "qwen3: of the commands that run a model")]
        def hybrid(change, **numbers):
            m = Hybrid(**{"KL": 32, "rot": 16, **numbers})
            change(m)
            m.write(folder / "bad.gguf")
            return str(folder / "bad.gguf")
        def says(name, v, kind=U32):
            return lambda m: m.keys.__setitem__("qwen35." + name, (kind, v))
        def lacks(name):
            return lambda m: m.keys.pop("qwen35." + name)
        def has(name, *spec):
            return lambda m: m.tensors.__setitem__(name, spec)
        hybrids = [(f"no {k}", lacks(k), k + ": missing") for k in ("ssm.conv_kernel", "ssm.state_size", "ssm.group_count", "ssm.time_step_rank",
                                                                    "ssm.inner_size", "rope.dimension_sections")]
        hybrids += [
            ("a kernel of 3", says("ssm.conv_kernel", 3), "ssm.conv_kernel"),
            ("a state of 24", says("ssm.state_size", 24), "ssm.state_size"),
            ("a state of 528", says("ssm.state_size", 528), "ssm.state_size"),
            ("3 groups for 4 heads", says("ssm.group_count", 3), "ssm.time_step_rank"),
            ("257 groups", says("ssm.group_count", 257), "ssm.group_count"),
            ("257 heads of v", says("ssm.time_step_rank", 257), "ssm.time_step_rank"),
            ("another inner size", says("ssm.inner_size", 80), "ssm.inner_size"),
            ("an inner size above 32768", lambda m: (says("ssm.time_step_rank", 256)(m), says("ssm.state_size", 144)(m), says("ssm.inner_size", 36864)(m)), "ssm.inner_size"),
            ("rope on 24 of a head", says("rope.dimension_count", 24), "rope.dimension_count"),
            ("rope on more than a head", says("rope.dimension_count", 48), "rope.dimension_count"),
            ("a section too short", says("rope.dimension_sections", [2, 3, 2, 0], ARR), "rope.dimension_sections"),
            ("a negative section", says("rope.dimension_sections", [3, -3, 2, 0], ARR), "rope.dimension_sections"),
            ("three sections", says("rope.dimension_sections", [3, 3, 2], ARR), "rope.dimension_sections"),
            ("sections a number", says("rope.dimension_sections", 8), "rope.dimension_sections"),
            ("a block without a kind", says("attention.recurrent_layers", [True], ARR), "attention.recurrent_layers"),
            ("kinds as numbers", says("attention.recurrent_layers", [1, 0], ARR), "attention.recurrent_layers"),
            ("the kinds the other way", says("attention.recurrent_layers", [False, True], ARR), "blk.0.attn_q.weight: the model has no such"),
            ("a feed-forward part above 32768", says("feed_forward_length", 32776), "feed_forward_length"),
            ("a gate of attn_q missing", has("blk.1.attn_q.weight", "f32", (64, 128)), "blk.1.attn_q.weight: the tensor has another shape"),
            ("a longer convolution", has("blk.0.ssm_conv1d.weight", "f32", (5, 128)), "blk.0.ssm_conv1d.weight: the tensor has another shape"),
            ("no decay", lambda m: m.tensors.pop("blk.0.ssm_a"), "blk.0.ssm_a: the model has no such"),
            ("a block for drafts", has("blk.2.nextn.eh_proj.weight", "f32", (128, 64)), "blk.2.nextn.eh_proj.weight: the engine does not use"),
        ]
        out += [("qwen35, " + what, hybrid, change, ["fwd", "-", "1,2", "FILE"], word) for what, change, word in hybrids]
        out += [("linear attention in qwen3", file, key("ssm.state_size", 16), ["fwd", "-", "1,2", "FILE"], "qwen3.ssm.state_size: this metadata key is not one")]
    bad = 0
    for what, make, change, args, word in out:
        path = make(change)
        r = subprocess.run([binary, "-t", "2", *[path if a == "FILE" else a for a in args]], capture_output=True)
        err = r.stderr.decode(errors="replace")
        words = (word,) if isinstance(word, str) else word      # (src/main.s refuses some itself)
        if r.returncode != 1 or not any(w in err for w in words) or not err.startswith(("inferasm: ", "usage: ")) or r.stdout:
            print(f"  FAIL {what}: status {r.returncode}, {err.strip()!r}, asked for {word!r}")
            bad += 1
    return len(out), bad


def main():
    args, asked = sys.argv[1:], None
    if args[:1] == ["--bits"]:
        asked, args = args[1], args[2:]
    if not args:
        sys.exit(__doc__)
    bad = compared = 0
    total = hashlib.sha256()
    with tempfile.TemporaryDirectory() as folder:
        folder = Path(folder)
        for name, model in (MODELS | HYBRIDS).items():
            path = folder / f"{name}.gguf"
            model.write(path)
            ids = token_ids(model)
            worst, first, moved = 0.0, None, None
            for binary in args:
                for level, env in levels(binary):
                    for batch, threads, memory in RUNS:
                        if model.tokens > 100 and batch < 100 or memory and not level:
                            continue
                        what = f"{name}, {os.path.basename(binary)} {level}, -b {batch} -t {threads} {memory}"
                        dump = folder / "dump"
                        dump.unlink(missing_ok=True)
                        r = subprocess.run([binary, "-t", str(threads), "-b", str(batch), "fwd", str(dump),
                                            ",".join(map(str, ids)), str(path)], capture_output=True, timeout=600,
                                           **placed(memory, env))
                        if r.returncode:
                            print(f"  FAIL {what}: status {r.returncode}, {r.stderr.decode(errors='replace').strip()}")
                            bad += 1
                            continue
                        got = records(dump.read_bytes())
                        compared += 1
                        if first is not None:
                            if got != first[0] or r.stdout != first[1]:
                                keys = [k for k in first[0] if got.get(k) != first[0][k]]
                                print(f"  FAIL {what}: other bits than the first run, from {keys[:1]} on")
                                bad += 1
                            continue
                        first = (got, r.stdout)
                        names = [("embd", -1)] + [(n, b) for b in range(model.blocks) for n in ("attn_out", "ffn_out", "l_out")] + [("logits", -1)]
                        if set(got) != {(n, b, p) for (n, b) in names for p in range(len(ids))}:
                            print(f"  FAIL {what}: other records than expected")
                            bad += 1
                            continue
                        seen = {(n, b): np.stack([np.frombuffer(got[n, b, p], np.float32) for p in range(len(ids))]).astype(np.float64)
                                for n, b in names}
                        width = {"logits": model.vocab}
                        if any(seen[n, b].shape != (len(ids), width.get(n, model.D)) for n, b in names):
                            print(f"  FAIL {what}: a record of another length")
                            bad += 1
                            continue
                        ref = model.run(ids, None, seen)
                        if model.experts and model.used < model.experts and len(model.chosen) < 3 and name != "even-experts":
                            print(f"  FAIL {name}: {len(model.chosen)} choices of experts in all, which tests nothing")
                            bad += 1
                        for (n, b), want in ref.items():
                            have = seen[n, b]
                            if have.shape != want.shape:
                                print(f"  FAIL {what}: {n} of block {b} has the shape {have.shape}, not {want.shape}")
                                bad += 1
                                continue
                            error = distance(have, want)
                            worst = max(worst, error.max())
                            if not error.max() <= BOUND:
                                if moved is None:
                                    moved = model.sides(ids, ref, seen)
                                    print(f"  {name}: in {n} of block {b}, the first, a value at a half is rounded to the other side")
                                error = np.where(error <= 2 * moved[n, b], 0, error)
                            if not error.max() <= BOUND:
                                print(f"  FAIL {what}: {n} of block {b}, token {error.argmax()}: relative error {error.max():.3g}")
                                bad += 1
                                break
                        logits = np.stack([np.frombuffer(got["logits", -1, p], np.float32) for p in range(len(ids))])
                        lines = "".join(f"pos {p}: argmax {a}\n" for p, a in enumerate(logits.argmax(axis=1)))
                        if r.stdout.decode() != lines:
                            print(f"  FAIL {what}: the output is not the largest logit of every token")
                            bad += 1
                        if name != "wide-256":           # (the checksum is the one of the models every build has)
                            total.update(logits.tobytes())
                        halves = [folder / f"{name}-{i}.gguf" for i in (1, 2)]
                        model.write_split(*halves)
                        for order in (halves, halves[::-1]):
                            both = subprocess.run([binary, "fwd", "-", ",".join(map(str, ids)), *order], env=env, capture_output=True)
                            if both.stdout != r.stdout:
                                print(f"  FAIL {what}: other output from the model in two files, {both.stderr.decode(errors='replace').strip()}")
                                bad += 1
                        again = subprocess.run([binary, "fwd", "-", ",".join(map(str, ids)) + ",", str(path)], env=env, capture_output=True)
                        if again.stdout != r.stdout:    # without a dump file, a comma behind the last id
                            print(f"  FAIL {what}: other output with a comma behind the ids")
                            bad += 1
                        if level:                       # -l, which the port does not have: the logits alone
                            subprocess.run([binary, "-l", "fwd", str(dump), ",".join(map(str, ids)), str(path)], env=env, capture_output=True)
                            if records(dump.read_bytes()) != {k: v for k, v in got.items() if k[0] == "logits"}:
                                print(f"  FAIL {what}: -l writes something else than the logits")
                                bad += 1
            print(f"  {name}: largest relative error {worst:.2e} (bound {BOUND:g})")
        n, b = overflow(folder, args)
        compared, bad = compared + n, bad + b
        refused = 0
        for binary in args:
            n, b = refusals(folder, binary)
            refused, bad = refused + n, bad + b
    if os.environ.get("DENSE_BITS"):
        print("DENSEBITS", total.hexdigest())
    if asked and total.hexdigest() != asked:
        print(f"  FAIL: the logits have the checksum {total.hexdigest()}, not {asked}")
        bad += 1
    print(f"T-DENSE: {len(MODELS) + len(HYBRIDS) + len(OVERFLOW)} models, {compared} runs of {len(args)} binaries, {refused} files and command lines to refuse, failures: {bad}")
    sys.exit(bad > 0)


if __name__ == "__main__":
    main()
