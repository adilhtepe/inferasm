#!/usr/bin/env python3
"""T-JSON: the JSON reader and writer (src/json.s), without a model.

Everything a client sends goes through these routines first, and what a model writes as the arguments of a call, too.  Here a
program of its own (tests/json_driver.s with build/json.o) gets documents made at random from the grammar, the same with one
to three bytes changed, lists of special cases, and bytes at random.

The reference is Python's json module: which texts are JSON (without NaN and Infinity, which it takes, and with at most 64
levels), where a value ends, and what the members of an object are.  Strings are decoded by the rules written in src/json.s
(half a pair of surrogates becomes U+FFFD, a byte 0xff is dropped), and numbers compared with float().  What is no JSON
js_valid has to refuse; the others have to come to an end there, and for some such texts there is a list of what the comments
in src/json.s say (outside).

Each text lies with its zero as the last byte before a page that cannot be touched, and so does the place for the output with
the length that the comments name (js_str: no longer than the text; js_copy and js_esc: six times), so that reading or
writing further ends the driver.

No model needed.  Usage: json_check.py <directory with the objects> [<seed>]
"""
import json
import math
import os
import random
import re
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

import objtools

SLOW = float(os.environ.get("CHECK_SLOW", 1))
VALID, STR, NUM, COPY, ESC, SKIP, WALK, GET, IS, NONE = range(10)
NAMES = "js_valid js_str js_num js_copy js_esc js_skip js_first/js_obj_first js_get js_is_str js_first/js_get".split()
WS = re.compile(r"[ \t\n\r]*")
STRING = re.compile(rb'"(?:[^"\\]|\\.)*"', re.S)
ESCAPES = {"b": 8, "f": 12, "n": 10, "r": 13, "t": 9}


def refused(name):
    raise ValueError(name)


PYTHON = json.JSONDecoder(parse_constant=refused, parse_int=str, parse_float=str)


def kind(text):
    """What js_valid has to say: 0 no JSON, 1 object, 2 array, 3 number, 4 true or false, 5 null, 6 string."""
    s = text.decode("latin-1")              # (a byte is a character: where a text ends does not depend on the encoding)
    try:
        begin = WS.match(s).end()
        _, end = PYTHON.raw_decode(s, begin)
    except (ValueError, RecursionError):
        return 0
    if WS.match(s, end).end() != len(s):
        return 0
    depth = most = 0
    for c in STRING.sub(b"", text):
        depth += (c in b"[{") - (c in b"]}")
        most = max(most, depth)
    return 0 if most > 64 else {"{": 1, "[": 2, "t": 4, "f": 4, "n": 5, '"': 6}.get(s[begin], 3)


def decoded(inside):
    """The inside of a JSON string -> its text in UTF-8."""
    out, i = bytearray(), 0
    code = lambda at: int(inside[at + 2:at + 6], 16) if inside[at:at + 2] == b"\\u" else -1
    while i < len(inside):
        c = inside[i]
        if c != 0x5c:
            if c != 0xff:
                out.append(c)
            i += 1
        elif inside[i + 1:i + 2] != b"u":
            e = chr(inside[i + 1])
            out.append(ESCAPES.get(e, ord(e)))
            i += 2
        else:
            a, b = code(i), code(i + 6)
            i += 6
            if 0xd800 <= a < 0xdc00 and 0xdc00 <= b < 0xe000:
                a = 0x10000 + (a - 0xd800 << 10) + b - 0xdc00
                i += 6
            out += chr(0xfffd if 0xd800 <= a < 0xe000 else a).encode()
    return bytes(out)


def written(text):
    """A text as the inside of a JSON string, its bytes from 0x80 on as they are."""
    return b"".join({34: b'\\"', 92: b"\\\\", 8: b"\\b", 9: b"\\t", 10: b"\\n", 12: b"\\f", 13: b"\\r"}.get(
        c, b"\\u%04x" % c if c < 32 else bytes([c])) for c in text)


def copied(text):
    """A document as llama.cpp's tojson writes it."""
    out, at = b"", 0
    for m in STRING.finditer(text):
        out += between(text[at:m.start()]) + b'"' + written(decoded(m[0][1:-1])) + b'"'
        at = m.end()
    return out + between(text[at:])


def between(text):
    return re.sub(rb"[ \t\n\r]", b"", text).replace(b",", b", ").replace(b":", b": ")


def utf8(data):
    """Any bytes as the inside of a JSON string: a byte that belongs to no character is U+FFFD."""
    out, i = b"", 0
    while i < len(data):
        for n in 1, 2, 3, 4:
            try:
                data[i:i + n].decode()
            except UnicodeDecodeError:
                continue
            out += written(data[i:i + n])
            i += n
            break
        else:
            out += "\ufffd".encode()
            i += 1
    return out


def whole(key):
    """Can this be all of what stands between two quotes?  (No name that is asked for ends inside an escape.)"""
    return STRING.fullmatch(b'"' + key + b'"') is not None


def members(text):
    """Of an object the places of its keys and values, of an array those of its elements, and where each value ends."""
    s = text.decode("latin-1")
    at, places = WS.match(s, 1).end(), []
    while s[at] not in "]}":
        if s[0] == "{":
            places.append(at)
            at = WS.match(s, PYTHON.raw_decode(s, at)[1]).end() + 1     # (behind the colon)
            at = WS.match(s, at).end()
        end = PYTHON.raw_decode(s, at)[1]
        places += [at, end]
        at = WS.match(s, end).end()
        if s[at] == ",":
            at = WS.match(s, at + 1).end()
    return places


class Maker:
    """Documents at random."""
    PIECES = [b"a", b"name", b" ", b"\xc3\xa9", b"\xe2\x82\xac", b"\xf0\x9f\x98\x80", b"\xff", b"\x80", b"\x7f", b"/", b"{", b"}", b"[", b"]", b",", b":",
              b"\\n", b"\\t", b"\\r", b"\\b", b"\\f", b'\\"', b"\\\\", b"\\/", b"\\u0000", b"\\u001f", b"\\u0041", b"\\u007F", b"\\u0080", b"\\u07ff", b"\\u0800",
              b"\\ud7ff", b"\\uE000", b"\\uffff", b"\\ud800", b"\\uDBFF", b"\\udc00", b"\\uDFFF", b"\\ud83d\\ude00", b"\\ud800\\udc00", b"\\udbff\\udfff", b"\\ud800\\n",
              b"\\ud800\\u0041", b"\\ud800\\ud800\\udc00", b"\\udc00\\ud800"]

    def __init__(self, r):
        self.r = r

    def ws(self):
        return b"".join(self.r.choices([b" ", b"\t", b"\n", b"\r"], k=self.r.choice([0, 0, 0, 1, 2])))

    def string(self):
        return b'"' + b"".join(self.r.choices(self.PIECES, k=self.r.choice([0, 1, 1, 2, 3, 8]))) + b'"'

    def number(self):
        r = self.r
        digits = lambda least, most: "".join(r.choices("0123456789", k=r.randint(least, most)))
        whole = "0" if r.random() < .2 else r.choice("123456789") + digits(0, r.choice([2, 17]))
        part = "." + digits(1, r.choice([3, 20])) if r.random() < .5 else ""
        power = r.choice("eE") + r.choice(["", "+", "-"]) + digits(1, 2) if r.random() < .3 else ""
        return (r.choice(["", "-"]) + whole + part + power).encode()

    def value(self, depth):
        r = self.r
        k = r.randrange(10) if depth else r.randrange(6)
        if k < 2:
            return self.string()
        if k < 4:
            return self.number()
        if k < 6:
            return r.choice([b"true", b"false", b"null"])
        count = r.choice([0, 1, 1, 2, 3, 5])
        item = lambda: self.ws() + (self.string() + self.ws() + b":" + self.ws() if k < 8 else b"") + self.value(depth - 1) + self.ws()
        inside = b",".join(item() for _ in range(count)) or self.ws()
        return b"{" + inside + b"}" if k < 8 else b"[" + inside + b"]"

    def changed(self, text):
        t = bytearray(text)
        for _ in range(self.r.choice([1, 1, 2, 3])):
            at, c = self.r.randrange(len(t) + 1), self.r.choice(b'{}[]",:\\u0123456789abcdefE+-. \t\n\r\x01\x1f\x7f\x80\xfftrn')
            how = self.r.randrange(4)
            if how == 0:
                t.insert(at, c)
            elif at < len(t):
                if how == 1:
                    del t[at]
                elif how == 2:
                    t[at] = c
                else:
                    del t[at:]
        return bytes(t)


def special():
    """Texts chosen by hand, and every single byte in the places where one decides."""
    for d in 1, 2, 63, 64, 65, 66, 1000:
        for a, b in (b"[", b"]"), (b'{"a":', b"}"), (b'[{"a":', b"}]"):
            for inner in b"1", b"":
                yield a * d + inner + b * d
        yield b"[" * d
        yield b"]" * d
        yield b"[" * 64 + b'"' + b"[" * d + b'"' + b"]" * 64
        yield b"[" + b"[]," * d + b"[]]"
    for c in range(1, 256):
        c = bytes([c])
        for form in b"%s", b'"%s"', b'"\\%s"', b'"\\u%s123"', b'"\\u1%s23"', b'"\\u123%s"', b"1%s", b"-%s", b"0%s", b"1.%s", b"1.5%s", b"1e%s", b"1e+%s", b"1e5%s", b"tru%s", b"true%s", \
                b"[1%s2]", b'{"a"%s1}', b'{%s"a":1}', b'{"a":1%s"b":2}', b"[%s]", b"[1]%s", b"%s[1]":
            yield form % c
    yield from (b"", b" ", b'"', b'"\\', b'"\\"', b'"a', b'"\\u', b'"\\u1', b'"\\u12', b'"\\u123', b'"\\u1234', b'"\\ud800', b'"\\ud800\\', b'"\\ud800\\u', b'"\\ud800\\udc0', b"-", b"1.", b"1e",
                b"1e+", b"tru", b"{", b'{"a"', b'{"a":', b'{"a":1', b'{"a":1,', b"[1", b"[1,", b"[1,]", b"[,1]", b'{"a":1,}', b"{,}", b'{"a" 1}', b"[1 2]", b"[1]]", b"{]", b"[}", b"NaN", b"Infinity",
                b"-Infinity", b"nul", b"nulll", b"True", b"01", b"-01", b"00", b"1.e5", b".5", b"+1", b"1E5", b"-0", b"-0.0e-0", b"'a'", b"{a:1}", b"// a\n1", b"\xef\xbb\xbf1", b"1 2")


def outside():
    """What the comments in src/json.s say of texts that are no JSON."""
    for text, want in ((b'"\\u12:4"', b"\x12:4"), (b'"\\u12/4"', b"\x12/4"), (b'"\\u4g"', b"\x04g"), (b'"\\u4`"', b"\x04`"), (b'"\\uz"', b"\0z"), (b'"\\q"', b"q"),
                       (b'"\\\x7f"', b"\x7f"), (b'"\\\x80"', b"\x80"), (b'"\\\xc3\xa9"', "\u00e9".encode()), (b'"a\nb"', b"a\nb"), (b'"ab', b"ab"), (b'"ab\\', b"ab")):
        yield STR, text, b"", len(text), (len(text), want)
    for text, want in (b"1:", 1), (b"1/", 1), (b"1.5:", 1.5), (b"1.5/", 1.5), (b"1e1:", 10), (b"1e1/", 10), (b"1d5", 1), (b"", 0), (b"-", 0), (b"x", 0), (b"-x1", 0), (b"007", 7):
        yield NUM, text, b"", 0, want
    for text, places in ((b"[", ()), (b"[ ", ()), (b"[1,", (1, 2, 3, 3)), (b"{", ()), (b"{1:2}", ()), (b'{"a":1,}', (1, 5, 6)), (b'{"a":1,b:2}', (1, 5, 6)), (b'{"a":1,', (1, 5, 6)), (b'{"a":1 "b":2}', (1, 5, 6)),
                         (b'{"a",1}', (1, 4, 4)), (b'{"a" "b":2}', (1, 5, 8))):
        yield WALK, text, b"", 4 * len(places), struct.pack(f"<{len(places)}I", *places)
    for text, want in (b'{"b":1,}', 0), (b'{"b":1,a:2}', 0), (b'{"b":1', 0), (b'{"a"', 4), (b"[1]", 0), (b'"a"', 0), (b"", 0):
        yield GET, text, b"a", 0, want
    for text in b"a", b"1", b"", b"'a'", b'"a', b'"ab"', b'"b"':
        yield IS, text, b"a", 0, 0
    yield NONE, b"", b"a", 0, 0


def main():
    objects = Path(sys.argv[1])
    r = random.Random(int(sys.argv[2]) if sys.argv[2:] else 1)
    make = Maker(r)
    documents = list(special())
    documents += [make.ws() + make.value(r.choice([0, 1, 2, 4, 6])) + make.ws() for _ in range(6000)]
    documents += [make.changed(d) for d in documents[-6000:] for _ in range(5)]
    documents += [bytes(r.choices(b'{}[]",:\\u0d8 \n1e-.\xe2', k=r.randrange(1, 24))) for _ in range(20000)]
    records, valid = list(outside()), 0
    for d in documents:
        k = kind(d)
        valid += k > 0
        records.append((VALID, d, b"", 0, k))
        text = d.lstrip(b" \t\n\r")
        if not k:                       # (they have to end, no more)
            records += [(SKIP, d, b"", 0, None), (COPY, d, b"", 6 * len(d), None), (WALK, d, b"", 12 * len(d) + 12, None), (GET, d, b"a", 0, None),
                        (NUM, d, b"", 0, None)]
            if text[:1] == b'"':        # (js_str is asked for what begins so)
                records.append((STR, text, b"", len(text), None))
            continue
        end = len(d.rstrip(b" \t\n\r"))
        records += [(SKIP, d, b"", 0, end), (COPY, d, b"", 6 * len(d), copied(d))]
        if k == 3:
            records.append((NUM, text, b"", 0, float(text)))
        if k == 6:
            inside = text.rstrip(b" \t\n\r")[1:-1]
            records.append((STR, text, b"", len(text), (len(inside) + 2, decoded(inside))))
            for key in inside, inside + b"a", inside[:-1], b"name":
                if whole(key):
                    records.append((IS, text, key, 0, int(key == inside)))
        if k < 3:
            places = members(text)
            records.append((WALK, text, b"", 4 * len(places), struct.pack(f"<{len(places)}I", *places)))
            if places:                  # a value with what stands behind it: the copy ends before that
                at = r.randrange(len(places) // (4 - k)) * (4 - k) + 2 - k
                records.append((COPY, text[places[at]:], b"", 6 * (places[at + 1] - places[at]), copied(text[places[at]:places[at + 1]])))
            first = {}
            for a, b in zip(places[::3], places[1::3]) if k == 1 else ():
                key = STRING.match(text, a)[0][1:-1]
                first.setdefault(key, b)
            records += [(GET, text, key, 0, first.get(key, 0)) for key in {*first, *(f + b"a" for f in first), *(f[:-1] for f in first), b"name"} if whole(key)]
    for data in [bytes([a, b]) for a in range(256) for b in (0, 0x22, 0x7f, 0x80, 0x8f, 0x90, 0x9f, 0xa0, 0xbf, 0xc0)] + [
            bytes(r.choices([0xe0, 0xe1, 0xed, 0xef, 0xf0, 0xf1, 0xf4, 0xf5, 0xc1, 0xc2, 0xdf, 0x7f, 0x80, 0x8f, 0x90, 0x9f, 0xa0, 0xbf, 0x41, 0x22, 0x0a, 0], k=r.randrange(9))) for _ in range(20000)] + [
            chr(c).encode() for c in range(0x110000) if not 0xd800 <= c < 0xe000 and (c < 0x900 or c % 251 == 0 or c & 0xfff in (0, 0xfff))]:
        records.append((ESC, data, b"", 6 * len(data), utf8(data)))

    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        sh = objtools.tools(objects)
        sh("as", "--64", "-I", "src", "-o", tmp / "driver.o", "tests/json_driver.s")
        sh("ld", "-static", "-e", "_start", "-o", tmp / "json", tmp / "driver.o", objects / "json.o")

        def run(part):
            """-> the faults of these records.  Where the driver does not come back, the half that does it is looked for."""
            data = b"".join(struct.pack("<4I", op, len(text), len(key), room) + text + key for op, text, key, room, _ in part)
            try:
                p = subprocess.run([tmp / "json"], input=data, capture_output=True, timeout=5 * SLOW)
                how = f"ends with status {p.returncode}"
            except subprocess.TimeoutExpired:
                p, how = None, "does not end"
            if p is None or p.returncode:
                if len(part) == 1:
                    return [f"{NAMES[part[0][0]]} {part[0][1][:80]!r} {part[0][2][:20]!r}: {how}"]
                return run(part[:len(part) // 2]) or run(part[len(part) // 2:]) or [
                    f"the driver {how} for {len(part)} calls one behind the other, from {NAMES[part[0][0]]} {part[0][1][:80]!r} on, and for neither half of them"]
            faults, at = [], 0
            for op, text, key, room, want in part:
                a, _, n = struct.unpack_from("<qqI", p.stdout, at)
                got = p.stdout[at + 20:at + 20 + n]
                at += 20 + n
                if want is None:
                    continue
                if op == NUM:
                    a = struct.unpack("<d", struct.pack("<q", a))[0]
                    good = a == want or math.isclose(a, want, rel_tol=1e-13)
                    have = a
                else:
                    have = (a, got) if op == STR else got if op in (COPY, ESC, WALK) else a
                    good = have == want
                if not good:
                    faults.append(f"{NAMES[op]} {text[:80]!r} {key[:20]!r}: {have!r:.120}, not {want!r:.120}")
            return faults

        faults = []
        for i in range(0, len(records), 4000):
            faults += run(records[i:i + 4000])
            if faults:
                break
    if faults:
        print("\n".join("FAIL " + f for f in faults[:20]))
        sys.exit(f"T-JSON: {len(faults)} faults or more")
    print(f"T-JSON: {len(documents):,} texts, {valid:,} of them JSON, {len(records):,} calls as Python's json has it, and none reads or writes beyond its end")


if __name__ == "__main__":
    main()
