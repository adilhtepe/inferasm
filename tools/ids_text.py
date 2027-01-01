#!/usr/bin/env python3
"""Token ids saved by the server (-L, files <ms>.ids) as text.

    ids_text.py <model.gguf> <a.ids> [<from> [<to>]]   the text of tokens from..to
    ids_text.py <model.gguf> <a.ids> <b.ids>           how many tokens two prompts share,
                                                        and the text on both sides of where
                                                        they part

Reads only the token list of the GGUF file (its first split file).
"""
import re
import struct
import sys


def gguf_tokens(path):
    """The list of tokens, and whether they are written as SentencePiece does (U+2581 for a blank)."""
    f = open(path, "rb")
    tokens = kind = None
    if f.read(4) != b"GGUF":
        raise SystemExit("not a GGUF file: " + path)
    ver, = struct.unpack("<I", f.read(4))
    if ver < 2:
        raise SystemExit("GGUF version %d is not read" % ver)
    _, n_kv = struct.unpack("<QQ", f.read(16))
    size = {0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 1, 10: 8, 11: 8, 12: 8}

    def rstr():
        n, = struct.unpack("<Q", f.read(8))
        return f.read(n)

    def skip(t):
        if t == 8:
            rstr()
        elif t == 9:
            et, n = struct.unpack("<IQ", f.read(12))
            for _ in range(n):
                skip(et)
        else:
            f.seek(size[t], 1)

    for _ in range(n_kv):
        key = rstr()
        t, = struct.unpack("<I", f.read(4))
        if key == b"tokenizer.ggml.tokens":
            et, n = struct.unpack("<IQ", f.read(12))
            tokens = [rstr() for _ in range(n)]
        elif key == b"tokenizer.ggml.model" and t == 8:
            kind = rstr()
        else:
            skip(t)
        if tokens is not None and kind is not None:         # (either may stand first)
            break
    if tokens is None:
        raise SystemExit("no token list in " + path)
    return tokens, kind == b"llama"


def byte_decoder():
    bs = list(range(ord("!"), ord("~") + 1)) + list(range(ord("¡"), ord("¬") + 1)) + list(range(ord("®"), ord("ÿ") + 1))
    cs = bs[:]
    n = 0
    for b in range(256):
        if b not in bs:
            bs.append(b)
            cs.append(256 + n)
            n += 1
    return {chr(c): b for b, c in zip(bs, cs)}


def text(vocab, sentence, dec, ids):
    out = bytearray()
    for i in ids:
        if i >= len(vocab):
            raise SystemExit("token %d is not among the %d of the model file: the ids are of another one" % (i, len(vocab)))
        piece = vocab[i].decode("utf-8", "replace")
        if sentence:
            byte = re.fullmatch("<0x([0-9A-F]{2})>", piece)
            out += bytes([int(byte[1], 16)]) if byte else piece.replace("\u2581", " ").encode()
        elif all(ch in dec for ch in piece) and not (piece.startswith("<|") and piece.endswith("|>")):
            out += bytes(dec[ch] for ch in piece)
        else:                                               # (a special token with other letters: it stands for itself)
            out += piece.encode()
    return out.decode("utf-8", "replace")


def load_ids(path):
    data = open(path, "rb").read()
    return list(struct.unpack("<%dI" % (len(data) // 4), data))


def main():
    if not 3 <= len(sys.argv) <= 5:
        raise SystemExit(__doc__)
    vocab, sentence = gguf_tokens(sys.argv[1])
    dec = byte_decoder()
    a = load_ids(sys.argv[2])
    if len(sys.argv) > 3 and sys.argv[3].endswith(".ids"):
        b = load_ids(sys.argv[3])
        n = 0
        while n < min(len(a), len(b)) and a[n] == b[n]:
            n += 1
        print("%d and %d tokens, %d shared" % (len(a), len(b), n))
        print("--- shared, last 40 tokens:\n" + text(vocab, sentence, dec, a[max(0, n - 40):n]))
        print("--- first, next 40:\n" + text(vocab, sentence, dec, a[n:n + 40]))
        print("--- second, next 40:\n" + text(vocab, sentence, dec, b[n:n + 40]))
    else:
        lo = int(sys.argv[3]) if len(sys.argv) > 3 else 0
        hi = int(sys.argv[4]) if len(sys.argv) > 4 else len(a)
        sys.stdout.write(text(vocab, sentence, dec, a[lo:hi]) + "\n")


if __name__ == "__main__":
    main()
