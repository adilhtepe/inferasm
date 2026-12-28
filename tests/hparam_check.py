#!/usr/bin/env python3
"""T-HPARAM: the numbers that hp_check compares with a model file (src/zhparam.s) are those
the forward pass computes with (src/model.s).

src/zhparam.s has 38 keys, and the values of all but the three tables of the PLE hash are
written there a second time.  Here each value is derived from what src/model.s defines: its constants
(the symbols of build/model.o), the tables of the shapes of the tensors (gn_dims,
sfx_dims), the floats and the tables of the PLE hash in it, the places of its workspace,
and in four cases an instruction of its text, which must be there.  Then the program is
given two files for each key: one that states the derived value, whose metadata must pass
(it then stops at the first tensor, which the file does not have), and one that states
another, which must be refused with the derived value as the engine's.

Two values have no definition in the code to compare with: the name of the architecture
(src/lora.s compares adapters with it: from there), and how the 32 rotated pairs are
shared among the four sections of rope, which text does not need (from SPEC.md 0.2; their
sum is compared with the workspace).  A width that is a literal of an instruction in the
forward pass and not in a table is not seen here: T-FWD compares what is computed.
No model needed.

Usage: hparam_check.py <inferasm> <build/model.o> <src>    (built from these sources)
"""
import os
import re
import struct
import subprocess
import sys
import tempfile

A = "qwen4exp."
U32, I32, F32, BOOL, STR, ARR, U64 = 4, 5, 6, 7, 8, 9, 10
FMT = {U32: "<I", I32: "<i", F32: "<f", BOOL: "<?", U64: "<Q"}


class Object:
    """The symbols, the bytes of the sections and the addends of the relocations of an
    ELF object file."""

    def __init__(self, path):
        with open(path, "rb") as f:
            b = f.read()
        at, (size, count, names) = struct.unpack_from("<Q", b, 40)[0], struct.unpack_from("<3H", b, 58)
        heads = [struct.unpack_from("<IIQQQQIIQQ", b, at + i * size) for i in range(count)]
        text = lambda table, i: b[table + i:b.index(b"\0", table + i)].decode()
        self.data = [b[h[4]:h[4] + h[5]] for h in heads]
        self.section = {text(heads[names][4], h[0]): i for i, h in enumerate(heads)}
        table = heads[self.section[".symtab"]]
        self.symbols, self.list = {}, []
        for i in range(table[5] // 24):
            name, _, _, where, value, _ = struct.unpack_from("<IBBHQQ", b, table[4] + 24 * i)
            self.list.append((where, value))
            self.symbols[text(heads[table[6]][4], name)] = (where, value)
        self.pointers = {}
        for h in heads:
            if h[1] == 4:                       # RELA, of the section h[7]
                for i in range(h[5] // 24):
                    place, info, addend = struct.unpack_from("<QQq", b, h[4] + 24 * i)
                    where, value = self.list[info >> 32]
                    self.pointers[h[7], place] = (where, value + addend)

    def const(self, name):
        where, value = self.symbols[name]
        if where != 0xfff1:
            sys.exit(f"T-HPARAM: {name} is no constant of src/model.s any more")
        return value

    def read(self, name, form, count):
        where, value = self.symbols[name]
        return list(struct.unpack_from(f"<{count}{form}", self.data[where], value))

    def names(self, table, count):
        """The texts that a table of pointers points to."""
        where, value = self.symbols[table]
        found = []
        for i in range(count):
            there, at = self.pointers[where, value + 8 * i]
            found.append(self.data[there][at:self.data[there].index(b"\0", at)].decode())
        return found

    def between(self, a, b):
        return self.symbols[b][1] - self.symbols[a][1]


def derive(o, source, lora, spec):
    """{key: (type, value)} as src/model.s has them."""
    def instruction(what, pattern, text=source):
        found = re.findall(pattern, text, re.M)
        if len(found) != 1:
            sys.exit(f"T-HPARAM: {what}: {len(found)} places look like it, not one: change the pattern in this script")
        return found[0]

    c = o.const
    dims = {}
    for table, names, count in (("gn_dims", "gn_tab", 6), ("sfx_dims", "sfx_tab", c("N_SFX"))):
        rows = o.read(table, "Q", 4 * count)
        dims.update({n: rows[4 * i:4 * i + 4] for i, n in enumerate(o.names(names, count))})
    d = lambda name, i=0: dims[name + ".weight"][i]
    blocks, trunk, inner, head = c("N_BLK"), c("N_LAYER"), d("ssm_out"), d("ssm_norm")
    # model_init: block i with i & mask = rest, and the block `draft`, have full attention.
    mask, rest = map(int, instruction("which blocks have full attention",
                     r"mov rbx, REQ_ALL \| REQ_L\n +mov eax, r12d\n +and eax, (\d+)\n +cmp eax, (\d+)\n +jne 3f\n +mov rbx, REQ_ALL \| REQ_A"))
    draft = int(instruction("the draft block", r"cmp r12d, (\d+)\n +jne 31f\n +mov rbx, REQ_ALL \| REQ_A"))
    ple = int(instruction("the block of the PLE", r"cmp r12d, (\d+)\n +jne 4f\n +mov rax, REQ_P"))
    pools = int(instruction("the pools the indexer keeps", r"mov ebx, (\d+) +# still to take"))
    full = [i & mask == rest or i == draft for i in range(blocks)]
    pool = c("MAX_CTX") * 512 // (c("CTX_BLK") - 2 * c("MAX_CTX") * 1024)        # tokens of a pooled key
    theta = o.read("f_theta", "f", 1)[0]
    base = float(f"{theta ** -32:.2e}")         # theta = base^(-2/64), rounded: the base to 3 digits
    if struct.pack("<f", base ** (-1 / 32)) != struct.pack("<f", theta):
        sys.exit(f"T-HPARAM: f_theta is not powf(base, -2/64) for a base of three digits: {theta}")
    eps, eps_l2 = o.read("f_eps", "f", 2)
    if abs(eps_l2 * head / eps - 1) > 1e-6:
        sys.exit(f"T-HPARAM: f_eps_l2 of src/model.s is not f_eps / {head}")
    rope = (c("O_ple_emb") - c("O_rope_cs")) // 4                       # cosines and sines
    sections = [int(x) for x in re.search(r"sections \[([\d,]+)\]", spec)[1].split(",")]
    if 2 * sum(sections) != rope:
        sys.exit(f"T-HPARAM: the sections of SPEC.md {sections} do not make the {rope // 2} pairs of src/model.s")
    heads = o.between("ple_off", "ple_voc") // 8
    grams = o.between("ple_mul", "ple_off") // 8
    arch = struct.pack("<Q", int(instruction("the architecture", r"mov rcx, 0x([0-9a-f]{16}) # qwen4exp", lora), 16)).decode()
    return {
        "general.architecture": (STR, arch),
        A + "block_count": (U32, blocks),
        A + "nextn_predict_layers": (U32, blocks - trunk),
        A + "embedding_length": (U32, c("D")),
        A + "embedding_length_per_layer_input": (U32, d("per_layer_token_embd")),
        A + "full_attention_interval": (U32, mask + 1),
        A + "expert_count": (U32, d("ffn_gate_inp", 1)),
        A + "expert_used_count": (U32, (c("O_top_w") - c("O_top_i")) // 4),
        A + "expert_feed_forward_length": (U32, d("ffn_gate_exps", 1)),
        A + "expert_shared_feed_forward_length": (U32, d("ffn_gate_shexp", 1)),
        A + "attention.head_count": (U32, d("attn_output") // d("attn_q_norm")),
        A + "attention.head_count_kv": (U32, d("attn_k", 1) // d("attn_k_norm")),
        A + "attention.key_length": (U32, d("attn_k_norm")),
        A + "attention.value_length": (U32, d("attn_v", 1) * d("attn_k_norm") // d("attn_k", 1)),
        A + "attention.layer_norm_rms_epsilon": (F32, eps),
        A + "attention.recurrent_layers": (BOOL, [not f for f in full]),
        A + "attention.compress_ratios": (I32, [pool * f for f in full]),
        A + "attention.indexer.head_count": (U32, d("indexer.q_proj", 1) // d("indexer.q_norm")),
        A + "attention.indexer.key_length": (U32, d("indexer.k_proj", 1)),
        A + "attention.indexer.top_k": (U32, pools * pool),
        A + "rope.dimension_count": (U32, rope),
        A + "rope.dimension_sections": (I32, sections),
        A + "rope.freq_base": (F32, base),
        A + "ssm.conv_kernel": (U32, d("ssm_conv1d")),
        A + "ssm.state_size": (U32, head),
        A + "ssm.group_count": (U32, (d("attn_qkv_gate", 1) - 2 * inner) // (2 * head)),     # q, k; v, gate
        A + "ssm.time_step_rank": (U32, dims["ssm_dt.bias"][0]),
        A + "ssm.inner_size": (U32, inner),
        A + "hyper_connection.count": (U32, c("HCD") // c("D")),
        A + "hyper_connection.low_rank": (U32, d("output_hc_down", 1)),
        A + "ple.layers": (I32, [ple]),
        A + "ple.ngram_size": (U32, grams),
        A + "ple.heads_per_ngram": (U32, heads // (grams - 1)),         # n-grams of 2 .. ngram_size
        A + "ple.conv_kernel": (U32, d("ple_conv1d")),
        A + "ple.eos_token_id": (U32, c("PLE_EOS")),
        A + "ple.layer_multipliers": (U64, o.read("ple_mul", "Q", grams)),
        A + "ple.head_offsets": (U64, o.read("ple_off", "Q", heads)),
        A + "ple.head_vocab_sizes": (U64, o.read("ple_voc", "Q", heads)),
    }


def gguf(key, t, v):
    """A model file with this key alone and no tensor."""
    s = lambda x: struct.pack("<Q", len(x)) + x.encode()
    one = lambda x: s(x) if t == STR else struct.pack(FMT[t], x)
    if isinstance(v, list):
        body = struct.pack("<IIQ", ARR, t, len(v)) + b"".join(map(one, v))
    else:
        body = struct.pack("<I", t) + one(v)
    whole = b"GGUF" + struct.pack("<IQQ", 3, 0, 1) + s(key) + body
    return whole + b"\0" * (-len(whole) % 32)


def shown(t, v):
    """A value as the engine writes it (a float: nine digits, then the power of ten)."""
    if t != F32:
        return str(v if t == STR else int(v))
    m, e = ("%.8e" % v).split("e")
    return f"{m}e{int(e)}"


def main():
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    program, src = os.path.abspath(sys.argv[1]), sys.argv[3]
    text = {}
    for name in ("model.s", "lora.s", "zhparam.s", "../SPEC.md"):
        with open(os.path.join(src, name), encoding="utf-8") as f:
            text[name] = f.read()
    want = derive(Object(sys.argv[2]), text["model.s"], text["lora.s"], text["../SPEC.md"])
    table = re.search(r"^hp_tab:\n(.*?)^    \.byte 0$", text["zhparam.s"], re.M | re.S)
    keys = [("qwen4exp" + k if k[0] == "." else k) for k in re.findall(r'^    HP_\w+ .*?"([^"]+)"', table[1] if table else "", re.M)]
    faults = 0
    if sorted(keys) != sorted(want):
        faults += 1
        print("T-HPARAM: hp_tab of src/zhparam.s and this script differ in the keys: "
              + (" ".join(sorted(set(keys) ^ set(want))) or "one is there twice"))
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "m.gguf")

        def run(key, t, v):
            with open(path, "wb") as f:
                f.write(gguf(key, t, v))
            got = subprocess.run([program, "fwd", "-", "1", path], capture_output=True, timeout=60)
            return got.returncode, got.stderr.decode(errors="replace").strip()
        for key, (t, v) in want.items():
            got = run(key, t, v)
            if got != (1, "token_embd.weight: inferasm: the model has no such tensor, the engine needs it"):
                faults += 1
                print(f"T-HPARAM: {key}: src/model.s has {v}; a file that says so: status {got[0]}, {got[1][:200]}")
            last = v[-1] if isinstance(v, list) else v
            other = {STR: "other", F32: 3.0}.get(t) or (not last if t == BOOL else last + 1)
            got = run(key, t, v[:-1] + [other] if isinstance(v, list) else other)
            if got[0] != 1 or not got[1].endswith(f"this engine is built for {shown(t, last)}"):
                faults += 1
                print(f"T-HPARAM: {key}: src/model.s has {v}; a file with another value: status {got[0]}, {got[1][:200]}")
    if faults:
        sys.exit(1)
    print(f"T-HPARAM: the {len(want)} values that src/zhparam.s compares with a model file are those of src/model.s")


if __name__ == "__main__":
    main()
