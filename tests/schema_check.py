#!/usr/bin/env python3
"""T-SCHEMA: answers in JSON with a schema (src/zzzschema.s), no model needed.

tests/schema_driver.s is linked with src/zzzschema.s and the reader of JSON of gen.o.  It says of a
text how many of its bytes may come and whether the answer may end behind them, and it draws answers
at random from the bytes that may come.  This file has a definition of its own of what fits a schema
(`fits`: all ways to choose, each with all that holds at once), and compares:

- cases written by hand: what each word of JSON Schema that is kept to allows and what it does not,
  what is refused as a schema, and what is said of it;
- schemas made at random, with references, choices and parts that hold together: answers drawn at
  random all fit, and none finds itself where no byte may come; values made to fit are taken to the
  last byte, and the same values with something changed are taken when they still fit, and else not.

Each of them is asked about a second time as the arguments of a call of a tool with this schema, and a third time as the
one parameter of a tool (`as_arguments`): through the reader of calls (src/zzcall.s) the answers are the same.

usage: schema_check.py <directory of the objects> [<number of schemas> [<seed>]]
"""
import itertools
import json
import os
import random
import re
import resource
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from fractions import Fraction
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import objtools

FAILED = []
HOWS = {}                               # how the values of calls in XML are read, and how many schemas each has
LOST = []                               # values that fit and are not taken, where one may need more than 64 readings
COUNT = 0
SKIP = object()
STEPS = 24 << 20                        # SB_STEPS
DEPTH = 32                              # JC_DEPTH
AGAIN = "\uffff"                        # see every()


def check(good, what, more=None):
    global COUNT
    COUNT += 1
    if not good:
        FAILED.append(what)
        if len(FAILED) <= 20:
            print(f"FAIL {what}" + ("" if more is None else f": {more!r}"[:6000]))


# ---- what fits a schema ----

def target(root, ref):
    at = root
    for name in ref[1:].split("/")[1:]:
        name = name.replace("%7E", "~").replace("%2F", "/").replace("~1", "/").replace("~0", "~").replace("%25", "%")
        at = at[int(name)] if isinstance(at, list) else at[name]
    return at


def ways(root, s):
    """The ways to take the schema s: each a list of schemas without choices that hold all at once."""
    if isinstance(s, bool):
        return [[{}]] if s else [[{"type": []}]]
    parts = [[[{k: v for k, v in s.items() if k not in ("$ref", "allOf", "anyOf", "oneOf")}]]]
    if "$ref" in s:
        parts.append(ways(root, target(root, s["$ref"])))
    parts += [ways(root, t) for t in s.get("allOf", ())]
    parts += [[w for t in s[k] for w in ways(root, t)] for k in ("anyOf", "oneOf") if k in s]
    return [sum(p, []) for p in itertools.product(*parts)]


def kinds(v):
    if isinstance(v, bool):
        return {"boolean"}
    if v is None:
        return {"null"}
    if isinstance(v, int):
        return {"integer", "number"}
    return {{float: "number", str: "string", list: "array", dict: "object"}[type(v)]}


def same(a, b):
    return json.dumps(a) == json.dumps(b)


def fits(root, schemas, v):
    """Does v fit all of the schemas at once?"""
    return any(fits_way(root, sum(w, []), v) for w in itertools.product(*(ways(root, s) for s in schemas)))


def fits_way(root, parts, v):
    listed = any("enum" in p or "const" in p for p in parts)    # of a listed value only the type is asked
    types = kinds(v) | ({"integer"} if listed and isinstance(v, float) and v.is_integer() else set())
    none = lambda least, most: max(p.get(least, 0) for p in parts) > min(p.get(most, 1 << 60) for p in parts)
    if parts and (isinstance(v, str) and none("minLength", "maxLength") or isinstance(v, list) and none("minItems", "maxItems")):
        return False                                # (there is none at all, listed or not)
    for p in parts:
        t = p.get("type", SKIP)
        if t is not SKIP:
            names = {t} if isinstance(t, str) else set(t)
            if p.get("nullable"):
                names.add("null")
            if not names & types:
                return False
        if "enum" in p and not any(same(v, e) for e in p["enum"]) or "const" in p and not same(v, p["const"]):
            return False
        if listed:
            continue
        if isinstance(v, (int, float)) and not isinstance(v, bool):
            if not (p.get("minimum", v) <= v <= p.get("maximum", v)):
                return False
            if "exclusiveMinimum" in p and v <= p["exclusiveMinimum"] or "exclusiveMaximum" in p and v >= p["exclusiveMaximum"]:
                return False
        if isinstance(v, str) and not (p.get("minLength", 0) <= len(v) <= p.get("maxLength", 1 << 60)):
            return False
        if isinstance(v, list) and not (p.get("minItems", 0) <= len(v) <= p.get("maxItems", 1 << 60)):
            return False
    if listed:
        return True
    if isinstance(v, list):
        for i, x in enumerate(v):
            here = [p["prefixItems"][i] if i < len(p.get("prefixItems", ())) else p.get("items", True) for p in parts]
            if not fits(root, here, x):             # (all at once, as for a property)
                return False
    if isinstance(v, dict):
        must = {k for p in parts for k in p.get("required", ())}
        if not must <= set(v):
            return False
        named = {k for p in parts for k in p.get("properties", ())}
        patterns_of = lambda p: [x for x in p.get("patternProperties", {}).values() if x is not False]
        said = any("additionalProperties" in p or patterns_of(p) for p in parts)
        for k, x in v.items():
            if k.endswith(AGAIN) and k.rstrip(AGAIN) in named:
                return False
            k = k.rstrip(AGAIN)
            here = [p["properties"][k] for p in parts if k in p.get("properties", ())]
            for p in parts:                     # each object speaks of those that it does not describe itself
                if k in p.get("properties", ()):
                    continue
                more = p.get("additionalProperties", True)
                patterns = patterns_of(p)
                if patterns:                    # which names fit a pattern is not looked at: it may be one or the other
                    if k not in named and len(patterns) == 1 and (more in (True, False) or more == {}):
                        here += patterns
                else:
                    here.append(more)
            if k not in named and any("properties" in p for p in parts) and not said and k not in must:
                return False
            if here and not fits(root, here, x):
                return False
    return True


# ---- the driver ----

def driver(objects, tmp):
    objects = Path(objects)
    sh = objtools.tools(objects)
    sh("as", "--64", "-I", "src", "-o", tmp / "driver.o", "tests/schema_driver.s")
    parts = [tmp / "driver.o", *(objects / f"{n}.o" for n in ("json", "gen", "zzcall", "zzxcall", "zzzschema", "util"))]
    # Most of what gen.o and the readers of calls ask for is not there, and is not reached.  Of src/zzzschema.s all is but these: a
    # call of another one would jump to address 0.
    def names(of, *how):
        return {line.split()[-1] for line in sh("nm", *how, of, capture_output=True, text=True).stdout.splitlines() if line.strip()}
    there = set().union(*(names(p, "-g", "--defined-only") for p in [*parts, *objects.glob("page.o")]))
    missing = names(objects / "zzzschema.o", "-u") - there - {"http_reply", "lp_begin", "lp_bad", "k_tool_choice", "rb_cstr", "rb_reset", "st_400", "tg_build"}
    if missing:
        sys.exit("tests/schema_driver.s lacks what src/zzzschema.s asks for: " + ", ".join(sorted(missing)))
    sh("ld", "-static", "--unresolved-symbols=ignore-all", "-o", tmp / "driver", *parts)
    return tmp / "driver"


def text_of(s):
    return s if isinstance(s, str) else json.dumps(s)


class Batch:
    """Lines for the driver, and what is asked of its answers."""
    def __init__(self):
        self.lines, self.asked = [], []

    def add(self, line, then):
        self.lines.append(line)
        self.asked.append(then)

    def schema(self, s, then=None):
        self.add("S" + text_of(s), then or (lambda a: check(a == "ok", f"a schema: {text_of(s)[:300]}", a)))

    def text(self, t, good, what):
        """t is an answer, or it is none: byte by byte, and in tokens of several bytes."""
        raw = t.encode("utf-8", "surrogatepass") if isinstance(t, str) else t
        whole = f"{len(raw)} 1"
        for line in ("T", f"P{len(self.lines) * 7919 + 1} "):
            self.add(line + raw.hex(), lambda a, line=line: check((a == whole) == good, f"{what}: {raw!r} is {'an' if good else 'no'} answer ({line[0]})", a))

    def tokens(self, what, t, how=2, over=False, least=0):
        """Behind the text t a whole vocabulary is asked about.  Each token that may come is taken, unless that takes
        too many steps (over): then all of one byte are, and of the others none that may not come.  least: so many steps are
        counted at least.  how: see V in tests/schema_driver.s."""
        def asked(a, call=False):
            one, first, more, all_, wrong_, steps = map(int, a.split())
            if call and not how & 4:                    # in a call a token of one byte, or one that begins with blanks, is
                                                        # looked at as any other: more steps
                check(one == first > 0 and not wrong_ and more <= all_ and steps < STEPS * 1.2, f"{what}: the tokens taken in a call are right, and all of one byte are", a)
                check(more == all_ or steps >= STEPS, f"{what}: which of the others are taken in a call", a)
                return
            if how & 4:                                 # none of one byte: it goes on until there is one
                check(first > 0 and one == 0 and more == all_ == 1 and not wrong_ and steps > STEPS * 1.5, f"{what}: one is found", a)
                return
            check(one == first > 0 and not wrong_ and more <= all_ and steps < STEPS * 1.02, f"{what}: the tokens taken are right, and all of one byte are", a)
            check(over or more == all_, f"{what}: which of the others are taken", a)
            check(over == (steps >= STEPS) and steps >= least, f"{what}: the steps", a)
        self.add(f"V{how} " + t.encode().hex(), asked)

    def draws(self, what, s, count=12, most=300):
        """Answers to the schema s at random fit, and none is where no byte may come."""
        self.schema(s)
        root = json.loads(text_of(s))

        def drawn(a):
            how, _, text = a.partition(" ")
            raw = bytes.fromhex(text)
            good = how == "long"
            if how == "end":
                try:
                    good = fits(root, [root], json.loads(raw, object_pairs_hook=every))
                except (ValueError, TypeError):
                    pass
            check(good, f"{what}: an answer at random fits and has an end", (how, raw))
        for k in range(count):
            self.add(f"R{k * 104729 + 1} {most}", drawn)

    def run(self, program, ways="all"):
        """ways: "answers", then what came is kept for "arguments"; or both."""
        if ways != "arguments":
            self.came = self.answers(program, self.lines)
            for a, then in zip(self.came, self.asked):
                then(a)
        if ways != "answers":
            self.as_arguments(program, False)
            self.as_arguments(program, True)
            for way, nullable in (b"X", False), (b"X", True), (b"Y", False), (b"Z", True), (b"W", False), (b"W", True):
                self.as_xml(program, way, nullable)

    took = 0                                    # the longest that one run of the program took, in seconds of its processor time

    def answers(self, program, lines):
        before = resource.getrusage(resource.RUSAGE_CHILDREN).ru_utime
        done = subprocess.run([program], input=b"".join((x if isinstance(x, bytes) else x.encode()) + b"\n" for x in lines), stdout=subprocess.PIPE, timeout=300)
        self.took = max(self.took, resource.getrusage(resource.RUSAGE_CHILDREN).ru_utime - before)
        out = done.stdout.decode().split("\n")
        check(done.returncode == 0 and len(out) == len(lines) + 1, "the driver answers every line", (done.returncode, len(out), len(lines)))
        return out[:-1]

    def as_arguments(self, program, inside):
        """The same schemas as those of a tool, or, inside, of the parameter "a" that is all a tool has.  What was said of a
        text is said of it there, too: where it begins an object, or behind {"a": .  A tool of which nothing fits is held to
        nothing here, and one whose arguments can be no object neither."""
        lines, asked = [], []
        held = [None, None]                             # does the driver hold to the last schema, and which is it
        for line, then, a in zip(self.lines, self.asked, self.came):
            raw = line if isinstance(line, bytes) else line.encode()
            kind, rest = raw[:1], raw[1:]
            if kind == b"S":
                def opened(x, ok=a == "ok", rest=rest):
                    held[:] = x == "ok", rest
                    check(ok or x == "no ", "a schema that is refused is one a tool is not held to", (rest[:300], x))
                lines.append(b'A{"type": "object", "properties": {"a": %s}, "required": ["a"]}' % re.sub(rb'("\$ref": "#)', rb"\1/properties/a", rest) if inside else b"B" + rest)
                asked.append(opened)
                continue
            head, blank, text = rest.rpartition(b" ")
            text = bytes.fromhex((text if kind != b"T" else rest).decode()) if kind != b"R" else b""
            if a == "no " or kind != b"R" and (text != text.strip() or not inside and text[:1] != b"{" or deep(text) >= DEPTH - 1 - inside):
                continue
            if kind == b"R" or kind == b"V":
                if kind == b"R" and inside:
                    continue
                lines.append(kind + head + blank + (b'{"a": ' + text).hex().encode() if inside else raw)
                asked.append(lambda x, then=then, more=(True,) * (kind == b"V"): held[0] and then(x, *more))
                continue
            good = a == f"{len(text)} 1"
            sent = b'{"a": ' + text + b"}" if inside else text
            lines.append(kind + head + blank + sent.hex().encode())

            def tried(x, good=good, sent=sent, whole=f"{len(sent)} 1"):
                if held[0]:
                    check((x == whole) == good, f"as arguments: {'they fit' if good else 'they do not fit'}", (held[1][:3000], sent, x))
                else:
                    check(not good, "a tool whose arguments can be written is held to its schema", (held[1][:3000], sent))
            asked.append(tried)
        for x, then in zip(self.answers(program, lines), asked):
            then(x)

    def as_xml(self, program, way, nullable):
        """The same schemas as those of the one parameter of a tool whose calls are XML.  There a value that can only be a text
        has no quotation marks, and one that can be a text or null is null when it is written so.  way: which calls, as in tests/schema_driver.s.  nullable: null fits, too."""
        end = XML_ENDS[way]
        def inside(rest):
            if nullable:
                rest = b'{"anyOf": [%s, {"type": "null"}]}' % re.sub(rb'("\$ref": "#)', rb"\1/anyOf/0", rest)
            return way + b'{"type": "object", "properties": {"a": %s}, "required": ["a"]}' % re.sub(rb'("\$ref": "#)', rb"\1/properties/a", rest)
        raw = [x if isinstance(x, bytes) else x.encode() for x in self.lines]
        hows = iter(self.answers(program, [inside(x[1:]) for x in raw if x[:1] == b"S"]))
        lines, asked = [], []
        how = root = None
        for line, then, a in zip(raw, self.asked, self.came):
            kind, rest = line[:1], line[1:]
            if kind == b"S":
                how, root = next(hows), rest
                HOWS[how] = HOWS.get(how, 0) + 1
                lines.append(inside(rest))
                asked.append(lambda x, ok=a == "ok", how=how, rest=rest: check(x == how and (ok or x == "no " or nullable), "a schema that is refused is one a value is not held to", (rest[:300], x, how)))
                continue
            if how == "no " or a == "no " or way == b"W" and how == "ok json":       # (what is marked is a text)
                continue
            head, blank, text = rest.rpartition(b" ")
            if kind == b"R":
                def drawn(x, then=then, how=how):
                    says, _, t = x.partition(" ")
                    t = bytes.fromhex(t).removesuffix(end)
                    if way == b"Z" and how != "ok json" and t.startswith(b"<![CDATA["):
                        return                          # (W asks about these)
                    if nullable and way != b"W" and says == "end" and t.strip() == b"null":
                        return
                    if says == "end" and how != "ok json" and (how, t, way == b"W") != ("ok null", b"null", False):
                        t = json.dumps(t.decode()).encode()
                    then(f"{says} {t.hex()}")
                lines.append(line)
                asked.append(drawn)
                continue
            text = bytes.fromhex((text if kind != b"T" else rest).decode())
            if text != text.strip() or deep(text) >= DEPTH - 1:
                continue
            good = a == f"{len(text)} 1" or nullable and way != b"W" and text == b"null"
            if how != "ok json":
                try:
                    if kind == b"V":                    # (the begin of a text)
                        text = json.loads(text + b'"').encode()
                    else:
                        v = json.loads(text)
                        if v is None and way == b"W":
                            continue
                        if not good and isinstance(v, str) and json.dumps(v, ensure_ascii=False).encode() != text:
                            continue                    # (it was not taken as it is written there; here it has one form)
                        good = good or (how, v, way == b"W") == ("ok null", "null", False)
                        text = b"null" if v is None and how == "ok null" else v.encode()
                except (ValueError, AttributeError):    # (no text, or one of half a character)
                    continue
                if end in text + end[:-1] or text.startswith(b"<![CDATA[") or way == b"W" and b"]]>" in text:     # (see which_are_held)
                    continue
            lines.append(kind + head + blank + text.hex().encode())
            if kind == b"V":
                asked.append(lambda x, then=then: then(x, True))
            else:
                asked.append(lambda x, good=good, text=text, how=how, root=root: check((x == f"{len(text)} 1") == good, f"in XML, {how}: {'it fits' if good else 'it does not fit'}", (root[:3000], text, x)))
        for x, then in zip(self.answers(program, lines), asked):
            then(x)


XML_ENDS = {b"X": b"\n</parameter>\n", b"Y": b"</parameter>", b"Z": b"</param>", b"W": b"]]></param>"}


def deep(text):
    """How many brackets of text are open at a time."""
    now = most = 0
    for c in re.sub(rb'"(\\.|[^"\\])*"?', b"", text):
        now += (c in b"[{") - (c in b"]}")
        most = max(most, now)
    return most


# ---- by hand ----

def by_hand(program):
    b = Batch()

    def case(what, schema, good, bad):
        b.schema(schema)
        for t in good:
            b.text(t if isinstance(t, (str, bytes)) else json.dumps(t, ensure_ascii=False), True, what)
        for t in bad:
            b.text(t if isinstance(t, (str, bytes)) else json.dumps(t, ensure_ascii=False), False, what)

    def wrong(what, schema, says):
        b.schema(schema, lambda a: check(a.startswith("no ") and says in a, f"{what}: refused", a))

    obj = lambda **p: {"type": "object", "properties": p}
    any_ = ['{}', '[]', '1', '-0.5e+3', '"a"', 'true', 'null', '{"a": [1, {"b": null}]}', '"\\u00e9\\n"']
    case("texts that look like the end of a marked one, or its begin", {"enum": ["a]]", "]", "]]]", "b]", "<![CDATA", "<", "</para", "null]", "n"]}, ['"a]]"', '"]"', '"]]]"', '"b]"', '"<![CDATA"', '"<"', '"</para"', '"null]"', '"n"'],
         ['"a]"', '"]]"', '"]]]]"', '"b"', '"b]]"', '"<![CDAT"', '"<!"', '"</par"', '"null"', '"a]]>"'])
    case("the same with a length", {"type": "string", "minLength": 2, "maxLength": 3}, ['"]]"', '"]]]"', '"<!["', '"</p"', '"]]>"'], ['"]"', '"]]]]"', '"<![C"', '"</pa"', '"<"'])
    case("any value", {}, any_, ['', '{', ' {}', '{} ', '01', '1.', '"a', 'tru', '[1,]', '{"a"}', '{"a":1,}', '1 ', '1,', '"a",', 'null '])
    case("true", "true", any_, ['', '{'])
    case("types", {"type": "string"}, ['"a"', '""'], ['1', 'null', '{}', '[]', 'true'])
    case("types", {"type": "integer"}, ['1', '-10', '0', '123456789012345678901234567890'], ['1.0', '1e3', '"1"', '-', '1.'])
    case("types", {"type": "number"}, ['1', '1.5', '-0.1e-7', '2E+5'], ['.5', 'null', '1.', '1e'])
    case("types", {"type": "boolean"}, ['true', 'false'], ['null', '0', 'truee'])
    case("types", {"type": "null"}, ['null'], ['false', 'nul'])
    case("types", {"type": ["string", "null"]}, ['"x"', 'null'], ['1', 'true'])
    case("types", {"type": "string", "nullable": True}, ['"x"', 'null'], ['1'])
    case("types", {"type": "array"}, ['[]', '[1, "a", [], {"x": 1}]'], ['{}'])
    case("types", {"type": "object"}, ['{}', '{"a": 1, "b": [2]}'], ['[]'])
    # objects
    s = {**obj(name={"type": "string"}, age={"type": "integer"}, nam={"type": "null"}), "required": ["name"]}
    case("properties", s, ['{"name": "a"}', '{"age": 1, "name": "a"}', '{"name":"a","age":1}', '{ "nam" : null , "name" : "a" }', '{\n  "name": "a"\n}'],
         ['{}', '{"age": 1}', '{"name": 1}', '{"name": "a", "x": 1}', '{"name": "a", "name": "b"}', '{"na": 1}', '{"name": "a",}', '{"n\\u0061me": "a"}', '{"name": "a", "": 1}'])
    case("other properties", {**s, "additionalProperties": True}, ['{"name": "a", "x": 1}', '{"name": "a", "names": 1, "namex": [2]}', '{"": 0, "name": ""}', '{"name": "a", "x\\n\\"y": 1}', '{"é": 1, "name": "a"}'],
         ['{"x": 1}', '{"name": 1}', '{"name": "a", "x": 1, "name": "b"}', '{"name": "a", "n\\u0061m": 1}', '{"name": "a", "a\\/b": 1}'])
    case("other properties", {**s, "additionalProperties": {"type": "integer"}}, ['{"name": "a", "x": 1}'], ['{"name": "a", "x": "1"}', '{"name": "a", "x": {}}'])
    case("other properties", {**s, "additionalProperties": False}, ['{"name": "a", "age": 2}'], ['{"name": "a", "x": 1}'])
    case("other properties", {**s, "additionalProperties": {"type": "array", "minItems": 2, "maxItems": 1}}, ['{"name": "a", "age": 2}'], ['{"name": "a", "x', '{"name": "a", "x": []}'])
    case("other properties", {"type": "object", "additionalProperties": {"type": "integer"}}, ['{}', '{"a": 1, "b": 2}'], ['{"a": "b"}'])
    case("no properties", {"type": "object", "properties": {}}, ['{}', '{ }'], ['{"', '{"a": 1}'])
    case("no properties, but others", {"type": "object", "properties": {}, "additionalProperties": True}, ['{}', '{"a": 1}'], [])
    case("no properties, and one that is required", {"type": "object", "properties": {}, "required": ["a"]}, ['{"a": 1}'], ['{}', '{"b": 1}', '{"a": 1, "b": 1}'])
    case("no properties inside", {"type": "array", "items": {"properties": {}, "type": "object"}}, ['[{}, {}]'], ['[{"a": 1}]'])
    case("no properties in one part", {"allOf": [{"type": "object", "properties": {}}, {"type": "object"}]}, ['{}'], ['{"a": 1}'])
    case("other properties", {"type": "object", "additionalProperties": False}, ['{}', '{ }'], ['{"', '{"a": 1}'])
    case("patterns", {**obj(a={"type": "null"}), "patternProperties": {"^x": {}}}, ['{"xy": 1, "a": null}'], ['{"a": 1}'])
    case("patterns", {"type": "object", "patternProperties": {"^x": {"type": "integer"}}, "additionalProperties": False, "required": ["x1"]}, ['{"x1": 1}', '{"x1": 1, "x2": 2}'], ['{}', '{"x1": "a"}'])
    case("patterns", {**obj(a={"type": "null"}), "patternProperties": {"^x": {"type": "integer"}, "^y": {"type": "null"}}, "additionalProperties": False}, ['{"x": 1, "y": null}'], ['{"a": 1}'])
    case("patterns", {**obj(a={"type": "null"}), "patternProperties": {}}, ['{"a": null}'], ['{"x": 1}'])
    # one of a pattern and one of the others: which of the two it is nobody looks at
    named = {"type": "object", "patternProperties": {"^n_": {"type": "integer"}}, "additionalProperties": {"type": "string"}}
    case("patterns", {**named, "required": ["b"]}, ['{"b": "x"}', '{"n_a": 1, "b": "x"}'], ['{"n_a": 1}'])
    case("patterns", {**named, "properties": {"a": {"type": "boolean"}}}, ['{"a": true, "n_a": 1, "b": "x"}'], ['{"a": 1}'])
    case("patterns", {"type": "object", "patternProperties": {"^_": False}, "required": ["b"]}, ['{"b": 1}'], ['{}'])
    case("patterns", {**obj(a={"type": "null"}), "patternProperties": {"^_": False, "^x": {"type": "integer"}}}, ['{"a": null, "x": 1}'], ['{"x": "a"}', '{"a": 1}'])
    case("patterns", {**obj(a={"type": "null"}), "patternProperties": {"^_": False}, "additionalProperties": {"type": "integer"}}, ['{"b": 1}'], ['{"b": "x"}'])
    case("patterns", {**obj(a={"type": "null"}), "patternProperties": {"^_": False}}, ['{"a": null}'], ['{"b": 1}'])
    case("others that may be anything", {**obj(a={"type": "null"}), "additionalProperties": { }}, ['{"a": null, "b": 1}'], ['{"a": 1}'])
    case("others that may be anything", '{"type": "object", "properties": {"a": {"type": "null"}}, "additionalProperties": {\r\t }}', ['{"a": null, "b": 1}'], ['{"a": 1}'])
    case("required alone", {"type": "object", "required": ["a", "b"]}, ['{"b": 1, "a": 2}', '{"c": 0, "b": 1, "a": 2}'], ['{"a": 1}', '{}'])
    case("required beside", {**obj(a={"type": "null"}), "required": ["b"]}, ['{"b": [1]}', '{"a": null, "b": 1}'], ['{"a": null}', '{"b": 1, "c": 1}'])
    case("required, one of the others", {**obj(a={"type": "null"}), "required": ["b"], "additionalProperties": {"type": "integer"}}, ['{"b": 1}'], ['{"b": "1"}'])
    case("names with escapes", obj(**{'a"b': {"type": "integer"}, "c\\d": {"type": "integer"}, "e\nf": {"type": "integer"}, "g/h": {"type": "integer"}, "ğ": {"type": "integer"}, "": {"type": "integer"}, "\u0001": {"type": "null"}}),
         ['{"a\\"b": 1, "c\\\\d": 2, "e\\nf": 3, "g/h": 4, "ğ": 5, "": 6, "\\u0001": null}'], ['{"a": 1}', '{"g\\/h": 4}', '{"\\u011f": 5}', '{"a\\"": 1}'])
    odd = {**obj(a={"type": "integer"}, **{"\u0001": {"type": "integer"}, "\u001f": {"type": "integer"}}), "additionalProperties": True}
    case("names written with \\u", odd, ['{"a": 1, "\\u0001": 2, "\\u001f": 3, "b": "x"}', '{"\\u0001": 2, "\\n": "x"}'],
         ['{"\\u0061": "x"}', '{"a": 1, "\\u0061": "x"}', '{"\\u001F": "x"}', '{"\\u001F": 1}', '{"\\u0001": "x"}', '{"\\u0001": 1, "\\u0001": 1}', '{"\\u0001": 1, "\\u00'])
    b.draws("names written with \\u", {**odd, "properties": {k: {"type": "null"} for k in ("\u0001", "\u0001b", "\u0002")}}, 60)
    many = {f"p{i}": {"type": "integer"} for i in range(64)}
    case("64 properties", {**obj(**many), "required": list(many)}, [{k: 1 for k in many}, {k: 1 for k in reversed(many)}], [{k: 1 for k in list(many)[:63]}, {k: 1 for k in list(many)[1:]}, {**{k: 1 for k in many}, "p64": 1}])
    # lists of values
    case("enum", {"enum": ["a", "ab", "b", 1, 12, 1.5, None, True, [1, 2], {"k": "v"}]}, ['"a"', '"ab"', '"b"', '1', '12', '1.5', 'null', 'true', '[1, 2]', '{"k": "v"}'],
         ['"abc"', '""', '"', '2', '123', '1.', '1.55', 'false', '[1]', '[1,2]', '{}', '"c"', '1.50'])
    case("enum in an object", {**obj(u={"type": "string", "enum": ["celsius", "fahrenheit"]}, n={"enum": [1, 10, 100]}), "required": ["u"]},
         ['{"u": "celsius"}', '{"n": 1, "u": "celsius"}', '{"n": 10 , "u": "fahrenheit"}', '{"n":100,"u":"celsius"}'], ['{"u": "kelvin"}', '{"u": "cel"}', '{"n": 1000, "u": "celsius"}', '{"n": 2'])
    case("enum with a type", {"type": "string", "enum": ["a", 1]}, ['"a"'], ['1'])
    case("enum with a type", {"type": "integer", "enum": [1, 1.5, -2, 25, 2.5, 1e3]}, ['1', '-2', '25', '1000.0'], ['1.5', '2', '2.5', '1000'])
    case("enum with a type", '{"type": "integer", "enum": [1.0, 25e-1, 250e-1, 1.50e1, 0.0, -0e5, 12.5e+1, 1.25e1]}', ['1.0', '250e-1', '1.50e1', '0.0', '-0e5', '12.5e+1'], ['25e-1', '1.25e1'])
    case("enum with escapes", {"enum": ["é\n", "\"", "a/b"]}, ['"é\\n"', '"\\""', '"a/b"'], ['"\\u00e9\\n"', '"a\\/b"'])
    case("enum with characters of three and four bytes", '{"enum": ["€", "a€b", "🌊", "🌊€"]}', ['"€"', '"a€b"', '"🌊"', '"🌊€"'], ['"a"', '"€b"'])
    case("enum with a type and an exponent of two digits", '{"type": "integer", "enum": [1.2345678901e10, 1.2345678901e9]}', ['1.2345678901e10'], ['1.2345678901e9'])
    case("const", {"const": "x"}, ['"x"'], ['"y"', 'null'])
    case("const", obj(kind={"const": "cat"}), ['{"kind": "cat"}', '{}'], ['{"kind": "dog"}', '{"kind": 1}'])
    # texts and arrays
    case("lengths", {"type": "string", "minLength": 2, "maxLength": 3}, ['"ab"', '"abc"', '"éğ"', '"\\n\\u0041"', '"a😀b"'], ['""', '"a"', '"abcd"', '"é"', '"\\n"'])
    pair = ['"\\ud83d\\ude00"', '"\\uD83D\\uDE00"']     # one character: where they are counted it comes as itself
    case("lengths", {"type": "string", "minLength": 2}, ['"😀😀"', '"\\u00e9\\u0041"', '"\\n\\u1234"'], pair + ['"😀"'])
    case("lengths", {"type": "string", "maxLength": 1}, ['"😀"', '"\\u00e9"'], pair)
    case("lengths", {"type": "string", "maxLength": 1}, ['"\\u0ddd"', '"\\u1D0d"'], ['"\\ud800"', '"\\u0ddda"'])
    case("lengths", {"type": "string", "maxLength": 2}, ['"😀😀"'], pair)
    case("lengths", {"type": "string"}, pair, [])
    case("lengths", {"type": "string", "maxLength": 0}, ['""'], ['"a"'])
    case("items", {"type": "array", "items": {"type": "integer"}, "minItems": 1, "maxItems": 3}, ['[1]', '[1, 2, 3]', '[ 1 , 2 ]'], ['[]', '[1, 2, 3, 4]', '["a"]', '[1, 2, 3,', '[1.5]'])
    case("items", {"type": "array", "maxItems": 0}, ['[]', '[ ]'], ['[1]'])
    case("items", {"type": "array", "items": False}, ['[]'], ['[1]', '[n'])
    case("first items", {"type": "array", "prefixItems": [{"type": "string"}, {"type": "integer"}], "items": False}, ['["a", 1]', '["a"]', '[]'], ['[1]', '["a", "b"]', '["a", 1, 2]', '["a", 1,'])
    case("first items", {"type": "array", "prefixItems": [{"type": "string"}], "items": {"type": "null"}, "minItems": 2}, ['["a", null]', '["a", null, null]'], ['["a"]', '["a", 1]'])
    case("first items", {"type": "array", "items": [{"type": "string"}]}, ['["a", 1, null]'], ['[1]'])
    case("first items", {"type": "array", "items": [{"type": "string"}], "additionalItems": {"type": "null"}}, ['["a", null]', '["a"]'], ['["a", 1]'])
    case("first items", {"type": "array", "additionalItems": False, "items": [{"type": "string"}]}, ['["a"]'], ['["a", 1]'])
    case("first items", {"type": "array", "additionalItems": False, "items": {}}, ['["a", 1]'], [])
    # bounds
    case("bounds", {"type": "integer", "minimum": 5, "maximum": 120}, ['5', '6', '10', '99', '100', '120'], ['0', '4', '121', '130', '-5', '1', '12000', '-', '5.0'])
    case("bounds", {"type": "integer", "minimum": -12, "maximum": -3}, ['-3', '-12', '-10'], ['-2', '-13', '3', '0', '-1', '-0'])
    case("bounds", {"type": "integer", "exclusiveMinimum": 0, "exclusiveMaximum": 3}, ['1', '2'], ['0', '3', '-1', '10'])
    case("bounds", {"type": "integer", "minimum": 0.5, "maximum": 2.5}, ['1', '2'], ['0', '3'])
    case("bounds", {"type": "integer", "minimum": -2.5, "maximum": -0.5}, ['-1', '-2'], ['0', '-3'])
    case("bounds", {"type": "integer", "minimum": 0}, ['0', '7', '123456789012345'], ['-', '-1', '1234567890123456'])
    case("bounds", {"type": "number", "minimum": 0, "maximum": 1}, ['0', '1', '0.5', '0.999', '1.0', '0.0', '-0', '1.000'], ['1.1', '2', '-1', '-0.1', '1.01', '10', '1e0', '0.5e1'])
    case("bounds", {"type": "number", "exclusiveMinimum": 0, "exclusiveMaximum": 1}, ['0.5', '0.001', '0.9'], ['0', '1', '0.0', '1.0', '-'])
    case("bounds", {"type": "number", "minimum": 0.3, "maximum": 0.3}, ['0.3', '0.30'], ['0.2', '0.4', '0', '0.31', '3'])
    case("bounds", {"type": "number", "maximum": -1.5}, ['-1.5', '-2', '-100.25'], ['-1', '-1.4', '1', '0'])
    case("bounds", {"type": "integer", "exclusiveMaximum": 5 * 10 ** 14}, ['499999999999999'], ['500000000000000', '500000000000001'])
    case("bounds", {"type": "integer", "exclusiveMinimum": -5 * 10 ** 14}, ['-499999999999999'], ['-500000000000000'])
    case("bounds", {"type": "integer", "minimum": 200000000000000, "maximum": 300000000000000}, ['200000000000000', '300000000000000'], ['5', '-0', '199999999999999', '300000000000001'])
    case("bounds", {"type": "integer", "minimum": 999999999999999}, ['999999999999999'], ['999999999999998', '1'])
    for n in range(1, 15):
        t = f"{10.0 ** -n:.{n}f}"
        for e in (f"1e-{n}", f"1E-0{n}", t, f"10e-{n + 1}", f"0.1e-{n - 1}"):
            case("bounds with exponents", '{"type": "number", "minimum": %s}' % e, [t, "1"], ["0", "0." + "0" * n])
            case("bounds with exponents", '{"type": "number", "exclusiveMaximum": %s}' % e, ["0", "-1"], [t])
    case("bounds with exponents", '{"type": "integer", "minimum": 1.2e+3, "maximum": 13E2}', ['1200', '1300'], ['1199', '1301'])
    case("bounds of other sizes", '{"type": "number", "minimum": -1e300, "maximum": 1e-30}', ['0', '-5.5'], ['0.1', '1'])
    case("bounds with few numbers", {"type": "number", "minimum": 0.999999999999995, "maximum": 2}, ['1', '1.0', '2'], ['0.999999999999995', '0.99999999999999'])
    for low, high in ((0.999999999999995, 2), (99999999999999.5, 99999999999999.5), (0.12345678901234, 0.12345678901234), (-1e-14, -1e-14), (1e-14, 1.5e-14), (123456.789, 123456.7890001), (-5e14, -4.99999e14)):
        for t in ("number", "integer"):
            if t == "number" or low == -5e14 or low < 1 < high:
                b.draws(f"bounds with few numbers, {low}", {"type": t, "minimum": low, "maximum": high}, 20)
    b.draws("bounds with few numbers", {"type": "number", "exclusiveMinimum": -1e-14, "exclusiveMaximum": 1.1e-14}, 20)
    # more digits than a double has, and zeros that are none
    for t, good, bad in (('"minimum": 9.200000000000001', ["9.3", "9.20000000000001"], ["9.2", "9.20"]), ('"maximum": 9.639999999999999', ["9.63"], ["9.64"]), ('"exclusiveMaximum": 9.200000000000001', ["9.2"], ["9.3", "9.20000000000001"]),
                         ('"maximum": 0.9999999999999999', ["0.9"], ["1", "1.0"]), ('"minimum": -9.200000000000001', ["-9.2", "0"], ["-9.3"]), ('"maximum": -9.200000000000001', ["-9.3"], ["-9.2", "0"]),
                         ('"exclusiveMinimum": -9.200000000000001', ["-9.2"], ["-9.3"]), ('"minimum": 1.00000000000000e-13', ["0.00000000000010", "0.0000000000001", "1"], ["0.00000000000009", "0"]),
                         ('"exclusiveMaximum": 1.00000000000e-12', ["0", "0.0000000000009"], ["0.000000000001"]), ('"minimum": 0.7000000000000000000, "maximum": 0.7', ["0.7", "0.70"], ["0.6", "0.8"]),
                         ('"minimum": 0.000000000000000000000001', ["0.0000000000001"], ["0", "-1"]), ('"minimum": 100000000000000000000e-20', ["1", "1.0"], ["0.9"]), ('"minimum": 0.0000', ["0", "-0"], ["-1"]),
                         ('"exclusiveMinimum": 0.1000000000000000055511151231257827', ["0.2"], ["0.1", "0.10"]), ('"minimum": 1e-400', ["1"], ["0"]), ('"maximum": 1e400', ["1"], []), ('"maximum": -1e-400', ["-1"], ["0"])):
        case("bounds with many digits", '{"type": "number", %s}' % t, good, bad)
    case("bounds with many digits", '{"type": "integer", "maximum": 3.9999999999999996}', ["3"], ["4"])
    case("bounds with many digits", '{"type": "integer", "minimum": 3.9999999999999996}', ["4"], ["3"])
    for n in range(1, 14):
        for d in (1, 3, 7, 9):
            t = f"{Fraction(d, 10 ** n):.{n}f}"
            for word, good in (("minimum", True), ("exclusiveMinimum", False), ("maximum", True), ("exclusiveMaximum", False)):
                case("bounds with zeros behind them", '{"type": "number", "%s": %s}' % (word, f"{d * 10.0 ** -n:.13e}"), [t] * good, [t] * (not good))
    r = random.Random(3)
    for i in range(150):                                # as programs print them
        x = r.choice((-1, 1)) * r.choice((r.random(), r.uniform(0, 100), r.randint(1, 99) / 10 + r.randint(1, 99) / 100, r.uniform(0, 1e6), 1 - 2 ** -r.randint(20, 53)))
        written, word = r.choice((repr(x), f"{x:.17g}", f"{x:.17f}", f"{x:.14e}")), r.choice(("minimum", "maximum", "exclusiveMinimum", "exclusiveMaximum"))
        limit, places = Fraction(written), r.randint(0, 14 - len(str(int(abs(x)))))
        near = [t for t in (f"{Fraction(round(limit * 10 ** places) + k, 10 ** places):.{places}f}" for k in (-1, 0, 1)) if Fraction(t) or t[0] != "-"]
        holds = {"minimum": lambda y: y >= limit, "maximum": lambda y: y <= limit, "exclusiveMinimum": lambda y: y > limit, "exclusiveMaximum": lambda y: y < limit}[word]
        case(f"a bound as it is printed, {word} {written}", '{"type": "number", "%s": %s}' % (word, written), [t for t in near if holds(Fraction(t))], [t for t in near if not holds(Fraction(t))])
    case("bounds as before draft 6", {"type": "integer", "minimum": 0, "exclusiveMinimum": True, "exclusiveMaximum": True, "maximum": 3}, ['1', '2'], ['0', '3'])
    case("bounds as before draft 6", {"type": "integer", "minimum": 0, "exclusiveMinimum": False, "exclusiveMaximum": True}, ['0', '99'], ['-1'])
    case("a list has no bounds", {"enum": [1, 20], "minimum": 2, "maximum": 1}, ['1', '20'], ['2'])
    case("bounds of 64 bits", {"type": "integer", "minimum": -2 ** 63, "maximum": 2 ** 63 - 1}, ['5', '-5', '-999999999999999'], ['5.5'])
    case("bounds say nothing of other types", {"minimum": 5}, ['"a"', '5', '6.5', '{}'], ['4'])
    # choices
    cat, dog = {**obj(kind={"const": "cat"}, lives={"type": "integer"}), "required": ["kind", "lives"]}, {**obj(kind={"const": "dog"}, name={"type": "string"}), "required": ["kind"]}
    case("anyOf", {"anyOf": [cat, dog]}, ['{"kind": "cat", "lives": 9}', '{"lives": 9, "kind": "cat"}', '{"kind": "dog"}', '{"name": "x", "kind": "dog"}'],
         ['{"kind": "cat"}', '{"kind": "dog", "lives": 9}', '{"lives": 9, "kind": "dog"}', '{"kind": "cow"}', '{}'])
    case("oneOf", {"oneOf": [{"type": "integer"}, {"type": "array", "items": {"type": "integer"}}]}, ['1', '[1]'], ['"a"', '[[1]]'])
    case("anyOf in an array", {"type": "array", "items": {"anyOf": [cat, dog, {"type": "null"}]}}, ['[]', '[null, {"kind": "dog"}, {"kind": "cat", "lives": 1}]'], ['[{"kind": "cat"}]', '[1]'])
    case("anyOf that are the same", {"type": "array", "items": {"anyOf": [{"type": "number"}, {"type": "integer"}, {"type": "number", "minimum": -5}]}}, [list(range(100)), [1.5] * 40], ['[1, "a"]'])
    case("anyOf beside others", {**obj(a={"type": "integer"}, b={"type": "integer"}), "anyOf": [{"required": ["a"]}, {"required": ["b"]}]}, ['{"a": 1}', '{"b": 1}', '{"b": 1, "a": 2}'], ['{}', '{"c": 1}'])
    case("anyOf in anyOf", {"anyOf": [{"anyOf": [{"const": 1}, {"const": 2}]}, {"const": 3}]}, ['1', '2', '3'], ['4', '12'])
    case("allOf", {"allOf": [{**obj(a={"type": "integer"}), "required": ["a"]}, {**obj(b={"type": "string"}), "required": ["b"]}]}, ['{"a": 1, "b": "x"}', '{"b": "x", "a": 1}'], ['{"a": 1}', '{"a": 1, "b": "x", "c": 1}'])
    case("allOf, the same property", {"allOf": [obj(a={"type": ["integer", "null"]}), obj(a={"minimum": 3, "type": ["integer", "string"]})]}, ['{"a": 3}', '{}'], ['{"a": 2}', '{"a": null}', '{"a": "x"}'])
    case("allOf, three times the same property", {"allOf": [obj(a={"type": "integer"}), obj(a={"minimum": 3}), obj(a={"maximum": 5})]}, ['{"a": 4}', '{}'], ['{"a": 2}', '{"a": 6}', '{"a": "x"}'])
    # additionalProperties is of the properties that its own object does not describe
    case("allOf, strict twice", {"allOf": [{**obj(a={}), "additionalProperties": False}, {**obj(b={}), "additionalProperties": False}]}, ['{}'], ['{"a": 1}', '{"b": 2}', '{"c": 1}'])
    case("allOf, strict once", {"allOf": [{**obj(a={"type": "string"}), "additionalProperties": False}, obj(b={"type": "integer"})]}, ['{"a": "x"}'], ['{"a": "x", "b": 1}'])
    case("allOf, others that are integers", {"allOf": [obj(a={"type": ["string", "integer"]}), {"additionalProperties": {"type": "integer"}}]}, ['{"a": 1}', '{"a": 1, "x": 2}'], ['{"a": "x"}', '{"x": "y"}'])
    case("allOf, others twice", {"allOf": [{**obj(a={}), "additionalProperties": {"type": ["integer", "null"]}}, {**obj(b={}), "additionalProperties": {"type": ["integer", "string"]}}]},
         ['{"a": 1, "b": null, "c": 3}', '{"a": "x"}'], ['{"a": null}', '{"b": "x"}', '{"c": null}', '{"c": "x"}'])
    base = {"$defs": {"n": {**obj(a={"type": "string"}), "additionalProperties": False}}}
    case("$ref, strict", {**base, "$ref": "#/$defs/n", **obj(b={"type": "integer"})}, ['{"a": "x"}'], ['{"b": 1}'])
    case("anyOf, strict", {**obj(k={"type": "integer"}), "anyOf": [{**obj(k={}, a={"type": "null"}), "additionalProperties": False}, {**obj(b={"type": "null"}), "additionalProperties": {"minimum": 5}}]},
         ['{"k": 1, "a": null}', '{"k": 5, "b": null}', '{"k": 6, "z": 7}'], ['{"k": 1, "b": null}', '{"k": 1, "z": 7}', '{"k": 6, "a": 1, "z": 7}'])
    case("a required one, with others in each choice", {"type": "object", "required": ["r"], "anyOf": [{**obj(a={}), "additionalProperties": {"type": "null"}}, {**obj(b={}), "additionalProperties": {"type": "integer"}}]},
         ['{"r": null, "a": 1}', '{"r": 1, "b": "x"}'], ['{"r": "x"}', '{"r": null, "b": 1}', '{"a": 1}'])
    kinds3 = {**obj(a={"type": ["integer", "string", "null"]}, k={}), "required": ["a", "k"]}
    case("a property of the parent and of each choice", {**kinds3, "anyOf": [obj(a={"type": ["integer", "null"]}, k={"const": 1}), obj(a={"type": "string"}, k={"const": 2}), obj(k={"const": 3})]},
         ['{"a": 5, "k": 1}', '{"a": "x", "k": 2}', '{"a": 5, "k": 3}', '{"k": 3, "a": "x"}', '{"k": 1, "a": null}'], ['{"a": "x", "k": 1}', '{"a": 5, "k": 2}', '{"k": 2, "a": null}', '{"a": 1.5, "k": 3}'])
    case("the same place twice", {**base, "allOf": [{"$ref": "#/$defs/n"}, {"$ref": "#/$defs/n"}]}, ['{"a": "x"}'], ['{"b": 1}'])
    # as many readings as are followed
    wide = lambda n: {"anyOf": [{**obj(k={}, **{f"v{i}": {}}), "required": [f"v{i}"]} for i in range(n)]}
    case("64 readings", wide(64), ['{"k": 1, "v0": 1}', '{"k": 1, "v63": 1}'], ['{"k": 1}'])
    case("65 readings", wide(65), ['{"k": 1, "v0": 1}', '{"k": 1, "v63": 1}'], ['{"k": 1, "v64": 1}'])
    case("allOf of one", {"allOf": [{"$ref": "#/$defs/x"}], "description": "d", "$defs": {"x": {"type": "null"}}}, ['null'], ['1'])
    # references
    tree = {"$ref": "#/$defs/node", "$defs": {"node": {**obj(value={"type": "integer"}, children={"type": "array", "items": {"$ref": "#/$defs/node"}}), "required": ["value"]}}}
    case("a tree", tree, ['{"value": 1}', '{"value": 1, "children": [{"value": 2, "children": []}, {"value": 3}]}'], ['{"children": []}', '{"value": 1, "children": [{}]}', '{"value": 1, "children": [1]}'])
    deep = lambda n: '{"value": 1, "children": [' * n + '{"value": 2}' + "]}" * n
    case("a tree as deep as JSON is read", tree, [deep(15)], [deep(16), '{"value": 1, "children": [' * 16])
    lst = {"$ref": "#/definitions/l", "definitions": {"l": {**obj(v={"type": "null"}, next={"anyOf": [{"type": "null"}, {"$ref": "#/definitions/l"}]}), "required": ["next"]}}}
    case("a list", lst, ['{"next": null}', '{"next": {"next": {"next": null, "v": null}}}'], ['{}', '{"next": {}}', '{"next": 1}'])
    b.schema(lst)
    b.text('{"next": ' * 32 + "null" + "}" * 32, True, "a list with 32 places")
    b.text('{"next": ' * 32 + "{", False, "a list with 32 places")
    case("the schema itself", {"type": "array", "items": {"$ref": "#"}}, ['[]', '[[], [[]]]'], ['[1]'])
    case("a place in the schema", {**obj(a={"type": "integer"}, b={"$ref": "#/properties/a"}, c={"$ref": "#/$defs/x~1y~0z/anyOf/1"}, d={"$ref": "#/$defs/p%25q"}), "$defs": {"x/y~z": {"anyOf": [{"type": "null"}, {"type": "string"}]}, "p%q": {"const": 7}}},
         ['{"b": 1, "c": "x", "d": 7}'], ['{"b": "x"}', '{"c": null}', '{"d": 8}'])
    case("a place with ~ as %7E", {"$ref": "#/$defs/x%7E1y", "$defs": {"x/y": {"type": "null"}, "x~1y": {"type": "integer"}}}, ['null'], ['1'])
    case("a place with / as %2F", {"$ref": "#/$defs%2Fx", "$defs": {"x": {"type": "null"}}}, ['null'], ['1'])
    # a definition inside itself, where two parts speak of the property it is in
    twice = {"$defs": {"base": obj(name={"type": "string"}, parent={"type": ["object", "null"]}),
                       "dir": {"allOf": [{"$ref": "#/$defs/base"}, obj(parent={"anyOf": [{"$ref": "#/$defs/dir"}, {"type": "null"}]})]}}, "$ref": "#/$defs/dir"}
    case("a definition inside itself, in two parts", twice, ['{"name": "a", "parent": {"name": "b", "parent": {"parent": null}}}', '{}'], ['{"parent": {"parent": 1}}', '{"parent": {"name": 1}}', '{"x": 1}'])
    twice = {"$defs": {"n": {"allOf": [obj(next={"$ref": "#/$defs/n"}, v={"type": "integer"}), obj(next={"type": "object"}, w={"type": "null"})]}}, "$ref": "#/$defs/n"}
    case("a definition inside itself, in two parts", twice, ['{"next": {"next": {"v": 1}, "w": null}}'], ['{"next": 1}', '{"next": {"next": {"v": "a"}}}'])
    twice = {"$defs": {"n": {"allOf": [obj(id={"type": "integer"}, sub={"$ref": "#/$defs/n"}), {"additionalProperties": {"type": ["integer", "object"]}}]}}, "$ref": "#/$defs/n"}
    case("a definition inside itself, with others", twice, ['{"id": 1}', '{"id": 1, "sub": {"sub": {"id": 2}, "x": 3}}'], ['{"id": "a"}', '{"sub": {"sub": 1.5}}', '{"sub": {"x": "a"}}'])
    three = {"d": obj(p={"type": ["integer", "string", "null"]}), "e": obj(p={"type": ["integer", "string"]}), "f": obj(p={"type": "string"})}
    of = lambda t: {"allOf": [{"$ref": f"#/$defs/{k}"} for k in t]}
    case("two parts and those with a third", {"$defs": three, **obj(a=of("def"), b=of("de"), c=of("fde"), g=of("ed"))}, ['{"a": {"p": "x"}, "b": {"p": 1}, "c": {"p": "x"}, "g": {"p": 2}}', '{"b": {"p": "x"}}'],
         ['{"a": {"p": 1}}', '{"c": {"p": 1}}', '{"b": {"p": null}}', '{"g": {"p": null}}'])
    case("three parts and then two of them", {"$defs": three, **obj(a=of("fde"), b=of("de"), c=of("efd"), g=of("fd"), h=of("d"))}, ['{"a": {"p": "x"}, "b": {"p": 1}, "c": {"p": "x"}, "g": {"p": "x"}, "h": {"p": null}}'],
         ['{"a": {"p": 1}}', '{"b": {"p": null}}', '{"c": {"p": 1}}', '{"g": {"p": 1}}'])
    chain = {f"d{i}": {"allOf": [obj(l={"$ref": f"#/$defs/d{i + 1}"}, r={"$ref": f"#/$defs/d{i + 1}"}), obj(l={"type": "object"}, r={"type": "object"})]} for i in range(25)}
    case("a chain of definitions in two parts", {"$defs": {**chain, "d25": obj(end={"type": "null"})}, "$ref": "#/$defs/d0"}, ['{"l": {"r": {"l": {}}}}', '{"r": ' * 25 + '{"end": null}' + "}" * 25], ['{"l": {"r": {"l": 1}}}', '{"r": {"end": null}}'])
    case("a name with escapes", '{"$ref": "#/$defs/\\u011f", "$defs": {"ğ": {"type": "null"}}}', ['null'], ['1'])
    case("and the other way", '{"$ref": "#/$defs/ğ", "$defs": {"\\u011f": {"type": "null"}}}', ['null'], ['1'])
    def under(n, s):                                    # n arrays around it, all but the innermost with an item
        for i in range(n):
            s = {"type": "array", "items": s, **({"minItems": 1} if i else {})}
        return s
    b.draws("listed values that are too deep", under(31, {"enum": [[[1]]]}), 12, 2000)
    b.draws("listed values that are too deep, or null", under(31, {"anyOf": [{"enum": [[[1]]]}, {"type": "null"}]}), 24, 2000)
    case("listed values that are not", under(30, {"enum": [[[1]]]}), ["[" * 30 + "[[1]]" + "]" * 30], [])
    b.draws("others that are too deep", under(31, {**obj(a={"type": "null"}), "additionalProperties": {"type": "array"}}), 12, 2000)
    never = {"allOf": [{"type": "string"}, {"type": "integer"}]}
    b.draws("others that can have no value", {**obj(a={"type": "null"}), "additionalProperties": never}, 12, 2000)
    b.draws("others that can have no value, inside", {"type": "array", "items": {**obj(a={"type": "null"}), "additionalProperties": {**obj(b=never), "required": ["b"]}}}, 12, 2000)
    case("words where anything may stand", {"type": "array", "items": {}}, ['[true]', '[false, null, true]', '[[true], {"a": null}]'], ['[tru]', '[nul, 1]', '[truee]'])
    b.draws("first items of which the second is too deep", under(29, {"anyOf": [{"type": "array", "prefixItems": [{"type": "null"}, under(3, {"type": "null"})], "minItems": 2}, {"type": "null"}]}), 24, 2000)
    # white space
    b.schema({"type": "object"})
    b.text("{" + " " * 32 + "}", True, "32 blanks")
    b.text("{" + " " * 33 + "}", False, "33 blanks")
    # what is no schema
    for t in ('1', '"a"', '[]', 'null', '{"type": "object", "properties": []}', '{"properties": {"a": 1}}', '{"anyOf": {}}', '{"items": 1}', '{"enum": 1}', '{"required": [1]}', '{"allOf": [1]}'):
        wrong(f"no schema: {t}", t, "a schema is an object")
    for t in ("a", "#/$defs/y", "#/$defs/x/1", "#x", "http://x/y", "#/$defs/x/type/0"):
        wrong(f"a reference: {t}", {"$ref": t, "$defs": {"x": {"type": "null"}}}, "$ref" if t != "#/$defs/x/type/0" else "$ref")
    wrong("a reference that is no text", {"$ref": 1}, "$ref")
    for t in ('"maxLength": null', '"maxItems": "3"', '"minimum": "5"', '"minimum": null', '"exclusiveMaximum": "a"', '"minLength": -1', '"additionalProperties": 1', '"patternProperties": []', '"properties": {"a": null}', '"items": {"properties": {"a": 1}}'):
        wrong(f"no schema: {t}", "{" + t + "}", "a schema is an object")
    for raw in (b"\x80", b"\xc3", b"\xc1\x81", b"\xf5\x80\x80\x80", b"\xe2\x82"):
        wrong(f"not UTF-8: {raw!r}", '{"const": "' + raw.decode("latin-1") + '"}', "UTF-8")
        b.lines[-1] = b'S{"const": "' + raw + b'"}'
    case("an escape that is no character", '{"const": "\\ud800"}', ['"\ufffd"'], [])
    # requests made to take long, or all the room (at any place: then nothing may go round for ever)
    for n in range(0, 9000, 250):
        s = {"r": {"required": [f"n{i:02}" for i in range(64)], "additionalProperties": {}}, "const": "x" * n, "prefixItems": [{"$ref": "#/r"}] * 1000}
        b.schema(s, lambda a: check(a == "ok" or "too large" in a, "a schema for all the room", a))
    wrong("the same place again and again", '{"b": {%s}, "c": {"allOf": [%s]}, "allOf": [%s]}' % (", ".join(['"a": 0'] * 20000), ", ".join(['{"$ref": "#/b"}'] * 90), ", ".join(['{"$ref": "#/c"}'] * 90)), "too large")
    names = ["x" * 500 + f"{i:02}" for i in range(64)]
    wrong("the same name again and again", {"b": {"properties": {k: {} for k in names}, "required": names[:1] * 380}, "allOf": [{"$ref": "#/b"}] * 20}, "too large")
    wrong("a place far behind, again and again", {"$defs": {**{f"p{i}": {"description": "x" * 200} for i in range(200)}, "last": {}}, "prefixItems": [{"$ref": "#/$defs/last"}] * 2000}, "too large")
    s = {"type": "object"}
    for i in range(300):
        s = {"type": "object", "properties": {"a": s}}
    b.schema(s)
    b.text('{"a": {"a": {}}}', True, "objects in each other")
    b.text('{"a": {"a": 1}}', False, "objects in each other")
    # definitions that lead to each other: only those without a value between are inside each other
    n = 1000
    ref = lambda i: {"$ref": f"#/$defs/n{i % n}"}
    for what, f in (("in a ring, by items of a choice", lambda i: obj(kind={"const": i}, next={"type": "array", "items": {"anyOf": [ref(i + 1), ref(7 * i + 3)]}})),
                    ("in a ring, by properties", lambda i: obj(kind={"const": i}, next=ref(i + 1))),
                    ("in a ring, by first items", lambda i: obj(kind={"const": i}, next={"prefixItems": [ref(i + 1)]}))):
        n = 400
        s = {**ref(0), "$defs": {f"n{i}": {**f(i), "required": ["kind"]} for i in range(n)}}
        b.schema(s)
        inner = '{"kind": 1}'
        b.text('{"kind": 0, "next": %s}' % (f"[{inner}]" if "items" in what else inner), True, f"definitions {what}")
        b.text('{"kind": 0, "next": %s}' % ('[{"kind": 2}]' if "items" in what else '{"kind": 2}'), False, f"definitions {what}")
    n = 50
    tree = {f"n{i}": {"allOf": [{"$ref": "#/$defs/base"}, {**obj(kind={"const": f"n{i}"}, body={"type": "array", "items": {"anyOf": [{"$ref": "#/$defs/node"}, {"type": "null"}]}}), "required": ["kind"]}]} for i in range(n)}
    b.schema({"$ref": "#/$defs/node", "$defs": {"base": obj(line={"type": "integer"}), "node": {"anyOf": [ref(i) for i in range(n)]}, **tree}})
    b.text('{"line": 1, "kind": "n49", "body": [null, {"kind": "n3", "body": []}]}', True, "a tree of 50 kinds")
    b.text('{"line": 1, "kind": "n49", "body": [{"line": 1}]}', False, "a tree of 50 kinds")
    for n, good in ((250, True), (300, False)):
        b.schema({**ref(0), "$defs": {**{f"n{i}": ref(i + 1) for i in range(n - 1)}, f"n{n - 1}": {"type": "null"}}},
                 lambda a, good=good: check(a == "ok" if good else "without an end" in a, "references to references", a))
    for n, good in ((250, True), (300, False)):
        b.schema({**ref(0), "$defs": {**{f"n{i}": {"anyOf": [ref(i + 1), {"type": "null"}]} for i in range(n - 1)}, f"n{n - 1}": {"type": "string"}}},
                 lambda a, good=good: check(a == "ok" if good else "without an end" in a, "choices of choices", a))
    # a choice that describes the same 60 properties again, in itself
    s = {}
    for i in range(12):
        s = {"properties": {f"p{k}": {"minimum": 10 * i + k} for k in range(60)}, "anyOf": [s, {"required": [f"p{i}"]}]}
    b.schema({"type": "object", "properties": {f"p{k}": {"type": "integer"} for k in range(60)}, **{"anyOf": [s]}})
    b.text('{"p59": 169, "p0": 111, "p1": 111}', True, "choices in each other that describe the same properties")
    b.text('{"p59": 168, "p0": 109}', False, "choices in each other that describe the same properties")
    b.text('{"p59": "169"}', False, "choices in each other that describe the same properties")
    wrong("a list in each choice", {"enum": [""] * 1000, "anyOf": [{}] * 1300}, "too large")
    b.schema({"enum": [str(i) for i in range(20000)]})
    b.text('"19999"', True, "a long list")
    wrong("a circle", {"$ref": "#/$defs/a", "$defs": {"a": {"$ref": "#/$defs/b"}, "b": {"$ref": "#/$defs/a"}}}, "without an end")
    wrong("a circle of choices", {"anyOf": [{"$ref": "#"}, {"type": "null"}]}, "without an end")
    wrong("nothing", "false", "nothing fits")
    wrong("nothing", {"type": "string", "enum": [1]}, "nothing fits")
    wrong("nothing", {"allOf": [{"type": "string"}, {"type": "null"}]}, "nothing fits")
    wrong("nothing", {"enum": []}, "nothing fits")
    wrong("nothing", {"anyOf": []}, "nothing fits")
    wrong("nothing", {"type": "integer", "minimum": 3, "maximum": 2}, "nothing fits")
    wrong("nothing", {"type": "integer", "exclusiveMinimum": 3, "exclusiveMaximum": 4}, "nothing fits")
    wrong("nothing", {"type": "number", "minimum": 3, "exclusiveMaximum": 3}, "nothing fits")
    wrong("nothing", {**obj(a=False), "required": ["a"]}, "nothing fits")
    wrong("nothing", {"type": "object", "additionalProperties": False, "required": ["a"]}, "nothing fits")
    wrong("no end", {"type": "object", "properties": {"a": {"$ref": "#"}}, "required": ["a"]}, "nothing fits")
    wrong("no end", {"type": "array", "items": {"$ref": "#"}, "minItems": 1}, "nothing fits")
    wrong("a type", {"type": "float"}, "a type")
    wrong("a type", {"type": ["string", 1]}, "a type")
    wrong("65 properties", obj(**{f"p{i}": {} for i in range(65)}), "64 properties")
    wrong("two choices", {"anyOf": [{}], "oneOf": [{}]}, "twice")
    wrong("two lists", {"enum": [1], "const": 1}, "twice")
    few = {"items": {"maxLength": 3}}
    wrong("two of items", {"allOf": [few, {"prefixItems": [{}]}]}, "twice")
    wrong("two of items", {"allOf": [{"prefixItems": [{}]}], **few}, "twice")
    wrong("two of items", {**few, "allOf": [{"prefixItems": [{}]}]}, "twice")
    wrong("two of items", {"allOf": [few, {**few, "prefixItems": [{}]}]}, "twice")
    wrong("two of items", {"allOf": [few, {"prefixItems": [{}], **few}]}, "twice")
    wrong("two of items", {"allOf": [{"prefixItems": [{}]}, {"prefixItems": [{}]}]}, "twice")
    whole = {"type": "integer"}                     # (in the order of the keys: another part speaks between two words of one)
    wrong("two of items", {"items": whole, "allOf": [few], "prefixItems": [{}]}, "twice")
    wrong("two of items", {"allOf": [few], "items": whole, "prefixItems": [{}]}, "twice")
    wrong("two of items", {"items": whole, "prefixItems": [{}], "allOf": [few]}, "twice")
    wrong("two of items", {"prefixItems": [{}], "allOf": [few], "items": whole}, "twice")
    wrong("two of items", {"items": whole, "$ref": "#/d", "prefixItems": [{}], "d": few}, "twice")
    wrong("two of items", {"additionalItems": whole, "allOf": [few], "items": [{}]}, "twice")
    wrong("two of items", '{"items": {"type": "integer"}, "$ref": "#/d", "items": [{}], "d": {"items": {"maxLength": 3}}}', "twice")
    for s in ({"items": whole, "prefixItems": [{"type": "null"}]}, {"prefixItems": [{"type": "null"}], "items": whole}, {"items": whole, "allOf": [{"minItems": 0}, {"items": {}}], "prefixItems": [{"type": "null"}]},
              {"additionalItems": whole, "items": [{"type": "null"}]}, {"items": [{"type": "null"}], "additionalItems": whole}):
        case("items behind first ones, of one object", {"type": "array", **s}, ['[]', '[null]', '[null, 1, 2]'], ['[1]', '[null, null]'])
    for s in ({"items": {"type": "string"}, "allOf": [few]}, {"allOf": [few, {"items": {"type": "string"}}, few, {"items": {}}, {"items": []}]}, {"allOf": [{"items": {"type": "string"}}], "anyOf": [few, {"items": False}]}):
        case("items of two schemas", {"type": "array", **s}, ['[]', '["abc"]', '["", "a"]'], ['["abcd"]', '[1]', '["a", 1]'])
    case("items that say nothing beside first ones", {"allOf": [{"prefixItems": [{"type": "null"}]}, {"items": {}}, {"items": { }}, {"items": True}, {"items": []}]}, ['[null, 1]', '[]'], ['[1]'])
    case("first items beside items that say nothing", {"items": {}, "allOf": [{"prefixItems": [{"type": "null"}], "items": {"type": "integer"}}]}, ['[null, 1]', '[]'], ['[1]', '[null, null]'])
    # what a choice says of a property that is described beside it holds with that
    case("a property again in a choice", {"type": "object", "properties": {"a": {"type": "integer"}}, "anyOf": [{"properties": {"a": {"minimum": 3}}}, {"properties": {"a": {"maximum": -3}}}]}, ['{"a": 3}', '{"a": -3}', '{}'], ['{"a": "x"}', '{"a": 0}', '{"a": null}'])
    case("a property among the others of a choice", {"type": "object", "properties": {"a": {"type": "integer"}}, "anyOf": [{"additionalProperties": {"maximum": -3}, "required": ["a"]}, {"properties": {"a": {"maximum": -3}}}]}, ['{"a": -3}', '{}'], ['{"a": 0}', '{"a": "x"}'])
    case("a property that a pattern may be about", {"allOf": [obj(a={"type": "integer"}), {"patternProperties": {"^a": {}}, "additionalProperties": False}]}, ['{"a": 1}', '{}'], ['{"a": "x"}'])
    case("a choice in the middle of a token", {"type": "array", "maxItems": 1, "items": {"anyOf": [{"const": "xy"}, {"type": "string"}, {"enum": ["y", "xz"]}]}}, ['[ "x"]'] * 6, ['[ "x", "y"]'] * 20)
    for n in (64, 65):
        b.schema({"type": "object", "allOf": [{"properties": {"a": {"minLength": i}}} for i in range(n)]}, lambda a, n=n: check(a == "ok" if n == 64 else "too large" in a, "schemas for one property", a))
    case("counts with an exponent", {"type": "array", "items": {"type": "null"}, "minItems": 1e-300, "maxItems": 0.2e1}, ['[]', '[null, null]'], ['[null, null, null]'])
    case("counts with an exponent", '{"type": "array", "minItems": 1e-400, "maxItems": 1e400}', ['[]', '[null, null]'], [])
    wrong("listed values and a length that none has", {"minLength": 3, "maxLength": 1, "enum": ["abc", "a"]}, "nothing fits")
    case("listed values beside a length", {"minLength": 3, "enum": ["abc", "a"]}, ['"abc"', '"a"'], ['"ab"'])
    case("a name with a 0 in it is another one", {"$ref": "#/$defs/a", "$defs": {"a\0b": {"type": "string"}, "a": {"type": "integer"}}}, ['1'], ['"x"'])
    wrong("a name with a 0 in it is another one", {"$ref": "#/$defs/a", "$defs": {"a\0b": {"type": "string"}}}, "$ref")
    for t in ("#/$defs/a%00b", "#/$defs/a\0b", "#/$defs/a%00", "#%00", "#/$defs/a\0"):
        wrong("a reference with a 0", {"$ref": t, "$defs": {"a": {"type": "null"}, "a\0b": {"type": "null"}}}, "$ref")
    wrong("too long", {"description": "x" * (256 << 10)}, "too large")
    wrong("too many", {"type": "object", "additionalProperties": {"anyOf": [{"const": i} for i in range(4097)]}}, "too large")
    wrong("a bound with 16 digits", {"type": "integer", "minimum": 10 ** 15}, "15 digits")
    wrong("a bound with 16 digits", {"type": "integer", "minimum": 10 ** 15, "maximum": 2 * 10 ** 15}, "15 digits")
    wrong("a bound with 16 digits", {"type": "number", "maximum": -1e15}, "15 digits")
    wrong("a bound with 16 digits", {"type": "number", "exclusiveMinimum": 0, "maximum": 1e-15}, "15 digits")
    b.schema({"type": "null"})
    b.text("null", True, "and a schema behind them")
    # a whole vocabulary behind a text
    s = obj(name={"type": "string"}, names={"type": "array", "items": {"type": "string", "maxLength": 3}}, kind={"enum": ["ab", "ac", "b", 12]}, n={"type": "integer", "minimum": 5, "maximum": 1200}, any={})
    for s, texts in ((s, ("", "{", '{"', '{"n', '{"name', '{"name"', '{"name": ', '{"name": "', '{"kind":', '{"kind": "', '{"kind": 1', '{"n": ', '{"n": 1', '{"n": 12 ', '{"names": ["ab', '{"any": {', '{"any": [1')),
                     ({"anyOf": [s, {"type": "array", "items": s}, {"type": "string"}]}, ("", "[", '[{"', '[{"kind": "a'))):
        b.schema(s)
        for t in texts:
            b.tokens(f"a vocabulary behind {t!r}", t)
            b.tokens(f"a vocabulary behind {t!r}, those of one byte last", t, 3)
    b.run(program)


def slow(program):
    """Schemas made to take long, each with a limit.  All of them together, with some answers, took minutes before what
    they do was counted, and before the names, the lists and the choices were made so that few of them are looked at
    for a byte."""
    b = Batch()
    ends = lambda a: check(a == "ok" or "too large" in a, "a schema made to take long", a)
    large = lambda a: check("too large" in a, "a schema that would take long is refused", a)
    refs = lambda n: "[" + ", ".join(['{"$ref": "#/d"}'] * n) + "]"
    names = [f"{i:02}" for i in range(62)]
    b.add('S{%s "type": "string"}' % ('"additionalItems": 0, ' * 11000), ends)
    b.add('S{"anyOf": %s, "d": {%s "type": "string"}}' % (refs(30), '"additionalItems": 0, ' * 11000), ends)
    for word in ("exclusiveMinimum", "exclusiveMaximum"):
        b.add('S{"anyOf": %s, "d": {%s "type": "string"}}' % (refs(250), f'"{word}": true, ' * 1200), ends)
        b.add('S{"anyOf": %s, "d": {%s "type": "string"}}' % (refs(30), f'"{word}": true, ' * 9000), ends)
    b.add('S{"properties": {%s}}' % ", ".join(['"a": {}'] * 25000), ends)
    b.add('S{"type": "object", "anyOf": [%s], "properties": {"b": {}, %s}}' % (", ".join(["{}"] * 64), ", ".join(['"a": {}'] * 7000)), ends)
    b.add('S{"allOf": %s, "d": {"properties": {%s}}}' % (refs(60), ", ".join(['"a": {}'] * 15000)), ends)
    b.add('S{"allOf": %s, "d": {"properties": {%s}}}' % (refs(60), ", ".join('"a": {"minLength": %d}' % i for i in range(8000))), ends)
    b.add('S{"properties": {"b": {}, %s}, "allOf": %s, "d": {"required": [%s]}}' % (", ".join(['"a": {}'] * 14000), refs(20), ", ".join(['"b"'] * 20000)), ends)
    b.add('S{"d": {"prefixItems": [%s]}, "anyOf": %s}' % (", ".join(["{}"] * 3900), refs(100)), large)
    b.add('S{"prefixItems": [%s]}' % ", ".join(["{}"] * 60000), large)
    b.add('S{"properties": {%s}, "allOf": [%s], "anyOf": [%s]}' % (", ".join(f'"p{i}": {{}}' for i in range(64)), ", ".join(['{"additionalProperties": {}}'] * 7000), ", ".join(["{}"] * 3900)), ends)
    b.add('S{"properties": {%s}, "allOf": [%s], "anyOf": [%s]}' % (", ".join(f'"p{i}": {{}}' for i in range(64)), ", ".join(['{"additionalProperties": {"minimum": 1}}'] * 4500), ", ".join(["{}"] * 3900)), large)
    b.add('S{"properties": {%s}, "d": {"additionalProperties": {"minimum": 1}}, "allOf": %s, "anyOf": [%s]}' % (", ".join(f'"p{i}": {{}}' for i in range(64)), refs(4500), ", ".join(["{}"] * 3900)), large)
    b.add('S{"type": "integer", "enum": [1.%s], "anyOf": [%s]}' % ("0" * 200000, ", ".join(["{}"] * 4000)), large)
    b.add('S{"enum": [%s]}' % ", ".join('"%s%d"' % ("a" * 2500, i % 7) for i in range(90)), ends)
    many = [{"minimum": 5}] * 3900 + [{"maximum": -5}]
    for what, s, t in (("many members that are numbers", {"type": "array", "anyOf": [{}] * 64, "items": {"anyOf": many}}, "[" + "-6, 7, " * 40 + "7]"),
                       ("many long values", {"anyOf": [{}] * 64, "enum": [f"{i:03}" + "a" * 240 for i in range(500)]}, '"499' + "a" * 240 + '"'),
                       ("long names", {"type": "object", "anyOf": [{}] * 64, "properties": {k + "a" * 1800: {} for k in names}}, '{"61' + "a" * 1800 + '": 1}')):
        b.schema(s)
        b.text(t, True, what)
    b.add('S{"properties": {%s}, "d": {"additionalProperties": {%s "minLength": 1}}, "allOf": %s, "anyOf": [%s]}' % (", ".join(f'"p{i}": {{}}' for i in range(64)), " " * 40000, refs(60), ", ".join(["{}"] * 2000)), ends)
    b.add('S{"d": {"patternProperties": {"x": {%s}}}, "properties": {%s}, "allOf": %s, "anyOf": [%s]}' % (" " * 40000, ", ".join(f'"p{i}": {{}}' for i in range(64)), refs(60), ", ".join(["{}"] * 2000)), ends)
    b.add('S{"properties": {%s}, "d": {"allOf": [%s]}, "allOf": %s, "anyOf": [%s]}' % (", ".join(f'"p{i}": {{}}' for i in range(32)), ", ".join('{"additionalProperties": {"minLength": %d}}' % i for i in range(1, 64)), refs(160), ", ".join(["{}"] * 74)), ends)
    b.add('S{"allOf": %s, "d": {%s "type": "string"}}' % (refs(400), '"minItems": 1e-400, ' * 1150), ends)
    # a place where few tokens fit, so that the sampler asks about them all, and each takes long
    many = {"anyOf": [{}] * 64}
    letters = " ._aieo(-ucrspltACSm0123456789BDEFGHIJKLMNOPQRTUVWXYZbdfghjknqv"
    b.schema({"type": "array", "anyOf": [{"minItems": i} for i in range(1, 65)], "items": {"anyOf": [{"enum": [1]}] * 3900 + [{"type": "boolean"}, {"type": "null"}]}})
    b.tokens("many lists of one", "[", 0, least=10 ** 7)
    b.schema({"type": "array", "items": {"anyOf": [{"type": "integer", "minimum": 10 ** 11 + i, "maximum": 10 ** 12 - 1 - i} for i in range(64)]}})
    b.tokens("many bounds", "[1", 0, least=4 * 10 ** 6)
    names = {c + str(i): {} for c in "abcdefgh" for i in range(7)}
    b.schema({"type": "object", "anyOf": [{"properties": names, "required": ["a1"]}] * 64})
    b.tokens("many names in many objects", "{", 0, least=11 * 10 ** 6)
    b.add('S{"$defs": {"o": {%s}}, "prefixItems": [%s]}' % (",".join(['"":0'] * 40000), ", ".join(['{"$ref": "#/$defs/o"}'] * 20)), lambda a: check("too large" in a, "each key of a schema is counted", a))
    for what, s, t in (("many names", {"type": "object", "properties": {c + "\1": {} for c in letters}, "anyOf": [{"allOf": [{"$ref": "#/d"}]}] * 64, "d": {"properties": {c + "\1": {} for c in letters}}}, '{"'),
                       ("many names that begin alike", {"type": "object", "properties": {c + d + "\1": {} for c in letters[:21] for d in "abc"}, **many}, '{"'),
                       ("many values", {"type": "array", "anyOf": [{"minItems": i, "items": {"$ref": "#/d"}} for i in range(1, 65)], "d": {"enum": [a + b + "\1" for a in letters for b in letters[:8]]}}, '["')):
        b.schema(s)
        b.tokens(what, t, 0, over=True)
        b.tokens(what + ", those of one byte last", t, 1, over=True)
    b.schema({"type": "object", "anyOf": [{"allOf": [{"$ref": "#/d"}]}] * 64, "d": {"properties": {c + "\1": {} for c in letters[-20:]}}})
    b.tokens("some names and no token of one byte", '{"', 5)
    most = 0
    starts = [i for i, line in enumerate(b.lines) if line.startswith("S")] + [len(b.lines)]
    for i, k in zip(starts, starts[1:]):
        one = Batch()
        one.lines, one.asked = b.lines[i:k], b.asked[i:k]
        limit = 5 if any(line.startswith("P") for line in one.lines) else 0.7    # (there each token is asked about 13 times)
        for ways in ("answers", "arguments"):
            took = float("inf")
            for _ in range(6):                  # (beside other programs the same steps take up to three times as long: the least counts)
                one.took = 0
                one.run(program, ways)
                took = min(took, one.took)
                if took < limit:
                    break
            if os.environ.get("SCHEMA_TIMES"):
                print(f"{took:.3f} {ways} {b.lines[i][:100]}")
            check(took < limit, f"a schema made to take long does not: {b.lines[i][:200]}", (ways, took))
            most = max(most, took)
    return most


# ---- at random ----

NAMES = ["a", "ab", "abc", "b", "k\"", "ğ", "x y", "type", "", "n\n", "\u0001", "\u0001a", "\u001f"]
BOUNDS = [-1000, -20, -3, -0.5, 0, 0.25, 1, 7, 99.5, 12345]
FINE = [1e-6, 1e-7, 0.3, 0.1, 1e-14, -1e-14, 123456.789, 1e14, 5e14, -5e14, 999999999999999, 2e15, 0.999999999999995, 1.5e-14]


def scalar(r):
    return r.choice([None, True, False, 0, 1, -3, 12, 120, 2.5, -0.25, 0.5, 7.125, "", "a", "ab", "é", "a\"b", "x\ny", "😀z", "long text"])


def some_schema(r, depth, refs):
    n = r.random()
    if refs and n < 0.12:
        return {"$ref": f"#/$defs/{r.choice(refs)}"}
    if depth <= 0:
        n = 0.2 + n * 0.45
    if n < 0.16:
        return r.choice([True, {}, {"description": "any"}])
    if n < 0.26:
        return {"enum": [scalar(r) for _ in range(r.randint(1, 5))]}
    if n < 0.30:
        return {"const": r.choice([scalar(r), [1, "a"], {"k": [None]}])}
    if n < 0.42:
        s = {"type": r.choice(["integer", "number"])}
        if r.random() < 0.6:
            a, b = sorted((r.choice(BOUNDS if r.random() < 0.8 else FINE) for _ in range(2)))
            if r.random() < 0.8:
                s[r.choice(["minimum", "exclusiveMinimum"])] = a
            if r.random() < 0.8:
                s[r.choice(["maximum", "exclusiveMaximum"])] = b
        return s
    if n < 0.52:
        s = {"type": "string"}
        if r.random() < 0.5:
            s["minLength"] = r.randint(0, 3)
        if r.random() < 0.5:
            s["maxLength"] = r.randint(1, 5)
        return s
    if n < 0.65:
        return {"type": r.choice(["boolean", "null", ["string", "null"], ["integer", "string"], ["array", "null"], ["object", "boolean"]])}
    if n < 0.75:
        s = {"type": "array"}
        if r.random() < 0.8:
            s["items"] = some_schema(r, depth - 1, refs)
        if r.random() < 0.3:
            s["prefixItems"] = [some_schema(r, depth - 1, refs) for _ in range(r.randint(1, 2))]
        if r.random() < 0.4:
            s["minItems"] = r.randint(0, 2)
        if r.random() < 0.4:
            s["maxItems"] = r.randint(1, 4)
        return s
    if n < 0.92:
        return some_object(r, depth, refs)
    if n < 0.93:
        return {"type": "array", "items": some_schema(r, depth - 1, refs), "allOf": [{"items": some_schema(r, depth - 1, refs)}, {"minItems": 1}]}
    if n < 0.97:
        return {r.choice(["anyOf", "oneOf"]): [some_schema(r, depth - 1, refs) for _ in range(r.randint(1, 4))]}
    return {"allOf": [some_object(r, depth, refs) for _ in range(r.randint(2, 3))]}


def some_object(r, depth, refs):
    names = r.sample(NAMES, r.randint(0, 4))
    s = {"type": "object", "properties": {k: some_schema(r, depth - 1, refs) for k in names}}
    s["required"] = [k for k in names if r.random() < 0.5]
    if r.random() < 0.15:
        s["required"].append(r.choice(NAMES))
    if r.random() < 0.4:
        s["additionalProperties"] = r.choice([True, False, False, some_schema(r, depth - 1, refs)])
    if r.random() < 0.1:
        s["patternProperties"] = {k: some_schema(r, depth - 1, refs) for k in r.sample(("^x", "a$"), r.randint(1, 2))}
    if r.random() < 0.1:
        s["anyOf"] = [{"required": [k]} for k in r.sample(NAMES, 2)]
    elif depth > 0 and r.random() < 0.15:           # what is described here, again
        s["anyOf"] = [some_object(r, depth - 1, refs) for _ in range(2)]
        for t in s["anyOf"]:
            t["properties"].update((k, r.choice(({"minimum": 3}, {"maximum": -3}, {"type": ["integer", "string"]}, {"maxLength": 2}))) for k in names if r.random() < 0.5)
            if r.random() < 0.5:
                del t["type"]
    return s


def some_value(r, root, s, depth=0):
    """A value that may fit the schema s."""
    parts = r.choice(ways(root, s))
    one = {}
    for p in parts:
        for k, v in p.items():
            if k == "properties":
                one[k] = {**one.get(k, {}), **v}
            elif k == "required":
                one[k] = one.get(k, []) + v
            else:
                one[k] = v
    if "enum" in one:
        return r.choice(one["enum"])
    if "const" in one:
        return one["const"]
    t = one.get("type") or r.choice(["null", "integer", "string", "array", "object"])
    t = r.choice(t) if isinstance(t, list) else t
    if depth > 6 and t in ("array", "object"):
        return [] if t == "array" else {}
    if t in ("integer", "number"):
        low = one.get("minimum", one.get("exclusiveMinimum", -50))
        high = one.get("maximum", one.get("exclusiveMaximum", low + 100))
        v = r.choice([low, high, r.uniform(low, max(low, high)), (low + high) / 2])
        return int(v) if t == "integer" or r.random() < 0.3 else round(v, r.randint(1, 6))
    if t == "string":
        low = one.get("minLength", 0)
        return "".join(r.choice("ab é\n\"ğ😀/\\") for _ in range(r.randint(low, max(low, min(6, one.get("maxLength", 6))))))
    if t == "array":
        first = one.get("prefixItems", [])
        low = one.get("minItems", 0)
        n = r.randint(low, max(low, min(4, one.get("maxItems", 4))))
        return [some_value(r, root, first[i] if i < len(first) else one.get("items", {}), depth + 1) for i in range(n)]
    if t == "object":
        out = {}
        names = list(one.get("properties", {}))
        r.shuffle(names)
        for k in names:
            if k in one.get("required", []) or r.random() < 0.5:
                out[k] = some_value(r, root, one["properties"][k], depth + 1)
        for k in one.get("required", []):
            if k not in out:
                more = one.get("additionalProperties", {})
                out[k] = some_value(r, root, more, depth + 1)
        return out
    return {"null": None, "boolean": r.random() < 0.5}[t]


def changed(r, v):
    """v with something changed somewhere."""
    if isinstance(v, dict) and v and r.random() < 0.8:
        k = r.choice(list(v))
        n = r.random()
        if n < 0.2:
            return {a: b for a, b in v.items() if a != k}
        if n < 0.35:
            return {**v, r.choice(NAMES): scalar(r)}
        return {a: changed(r, b) if a == k else b for a, b in v.items()}
    if isinstance(v, list) and v and r.random() < 0.8:
        i = r.randrange(len(v))
        n = r.random()
        if n < 0.2:
            return v[:i] + v[i + 1:]
        if n < 0.35:
            return v + [v[i]]
        return v[:i] + [changed(r, v[i])] + v[i + 1:]
    if isinstance(v, (int, float)) and not isinstance(v, bool) and r.random() < 0.6:
        return r.choice([v + 1, v - 1, -v, v * 10])
    if isinstance(v, str) and r.random() < 0.6:
        return r.choice([v + "a", v[1:], v * 2])
    return scalar(r)


def circle(root):
    """Does a reference lead back to itself without a value between?  Then the schema is refused, used or not."""
    try:
        for name in root.get("$defs", ()):
            ways(root, {"$ref": f"#/$defs/{name}"})
    except RecursionError:
        return True
    return False


def plain(v):
    """Is v written without an exponent, and with no more digits than a number with bounds may have?"""
    t = json.dumps(v)
    return not any(isinstance(x, float) and ("e" in repr(x) or "inf" in repr(x) or len(repr(x)) > 14) or isinstance(x, int) and abs(x) >= 10 ** 15 for x in numbers(v)) and len(t) < 4000


def numbers(v):
    if isinstance(v, dict):
        v = list(v.values())
    return [x for y in v for x in numbers(y)] if isinstance(v, list) else [v]


def every(pairs):
    """An object with all it has: a name that is there again gets a mark (names that no schema describes may be)."""
    d = {}
    for k, v in pairs:
        while k in d:
            k += AGAIN
        d[k] = v
    return d


def at_random(program, count, seed):
    r = random.Random(seed)
    b = Batch()
    kinds_ = {"schemas": 0, "refused": 0, "drawn": 0, "long": 0, "fit": 0, "do not fit": 0}

    def one(i):
        refs = ["d0", "d1"] if r.random() < 0.5 else []
        s = some_schema(r, 3, refs)
        if not isinstance(s, dict):
            s = {"type": "array", "items": s}
        if refs:
            s = {**s, "$defs": {k: some_schema(r, 2, refs) for k in refs}}
        try:
            made = [some_value(r, s, s) for _ in range(6)]
            values = made + [changed(r, v) for v in made for _ in range(3)]
            known = [(v, fits(s, [s], v)) for v in values if plain(v)]
        except RecursionError:
            known = None                            # a circle: the program has to say so
        state = {}

        def opened(a):
            state["ok"] = a == "ok"
            kinds_["schemas" if a == "ok" else "refused"] += 1
            if a != "ok":
                check(known is None or "nothing fits" in a and not any(g for _, g in known) or "twice" in a or "without an end" in a and circle(s), "a schema at random is refused with a reason", (s, a, known))
            else:
                # (what is inside an object is not looked at where none can be: in a property that may not be there or that
                # another part says is something else; nor is what others are, beside patterns)
                check(known is not None or '"additionalProperties"' in json.dumps(s) or "patternProperties" in json.dumps(s), "a circle at random is refused", s)
        b.schema(s, opened)
        for v, good in known or ():
            t = json.dumps(v, ensure_ascii=False, separators=r.choice([(", ", ": "), (", ", ": "), None]))

            def tried(a, v=v, good=good, t=t):
                if state["ok"]:
                    kinds_["fit" if good else "do not fit"] += 1
                    taken = a == f"{len(t.encode())} 1"
                    if good and not taken and "\\u00" in t:
                        return                      # (a name that is not described and has a control character: limits)
                    if good and not taken and "$ref" in str(s) and "Of" in str(s):
                        LOST.append((json.dumps(s, ensure_ascii=False), t, a))
                        return                      # (more than 64 readings: see main)
                    check(taken == good, "a value at random: " + ("it fits" if good else "it does not fit"), (json.dumps(s, ensure_ascii=False), t, a))
            b.add(r.choice(("T", f"P{r.getrandbits(40) | 1} ")) + t.encode().hex(), tried)
        for _ in range(6):
            def drawn(a):
                if not state["ok"]:
                    return
                how, _, text = a.partition(" ")
                kinds_["drawn" if how == "end" else "long"] += 1
                raw = bytes.fromhex(text)
                check(how in ("end", "long"), "an answer at random never finds itself without a byte", (json.dumps(s), how, raw))
                if how == "end":
                    try:
                        v = json.loads(raw, object_pairs_hook=every)
                        good = fits(s, [s], v)
                    except (ValueError, TypeError) as e:
                        good, v = False, repr(e)
                    check(good, "an answer at random fits", (json.dumps(s, ensure_ascii=False), raw))
            b.add(f"R{r.getrandbits(62) | 1} 300", drawn)

    for i in range(count):
        one(i)
    b.run(program)
    return kinds_


def which_are_held(program):
    """Which parameters of a call in XML are held to their schema (D163), and which to their types only."""
    says = {'{"type": "integer"}': "ok json", '{"type": ["null", "integer"]}': "ok json", '{"type": "number", "minimum": 1}': "ok json", '{"enum": ["a", "b"]}': "ok text",
            '{"enum": ["a", null]}': "ok null", '{"$ref": "#/properties/b"}': "ok json", '{"type": "string", "maxLength": 3}': "ok text",
            # the reader holds a value to a type itself
            '{"type": "string"}': "no ", '{"type": ["number", "null"], "description": "integer", "title": "t", "default": 1}': "no ", "{}": "no ", "true": "no ",
            # which type a text has is known at its end only
            '{"enum": [1, "x"]}': "no ", '{"type": ["string", "integer"]}': "no ", '{"type": "string", "$ref": "#/nowhere"}': "no "}
    for text in ("</param", "</parameter>", "a]]>b", "<\\/param>", "\\u003c/x", "\\u003C/x", "<\\u002fparam", "<\\u002Fparam", "</\\u0070aram", "</p\\u0061ram", "</pa\\u0072am", "</para\\u006d", "</para\\u006D", "]\\u005d>", "]\\u005D>", "]]\\u003e", "]]\\u003E"):
        says['{"enum": ["%s", "b"]}' % text] = "no "                    # (none of these could be ended)
    says['{"enum": ["</p", "]]", "\\u0041", "b"]}'] = "ok text"
    lines = ['X{"type": "object", "properties": {"a": %s, "b": {"type": "array", "minItems": 1}}}' % k for k in says]
    for (schema, want), a in zip(says.items(), Batch().answers(program, [x.encode() for x in lines])):
        check(a == want, "which parameters are held to their schema", (schema, a, want))
    # A text that cannot end yet does not have the end in it, but what begins like it; and one that can has both.  null, and one byte more.
    six, listed, null = '{"type": "string", "minLength": 6}', '{"enum": ["a\\n</par>", "b]] >", "]]"]}', '{"enum": ["zq", null]}'
    asked = [(b"X", six, b"ab\n</param", "9 0"), (b"X", six, b"\n</parameter>\n", "7 0"), (b"X", six, b"ab\n</p>d", "8 1"), (b"X", six, b"</parameter>", "12 1"), (b"X", six, b"abcdef\n</parameter> g", "21 1"),
             (b"Y", six, b"ab</param", "8 0"), (b"Y", six, b"abcdef</param>", "14 1"), (b"Z", six, b"</param", "6 0"), (b"Z", six, b"ab</pa>", "7 1"), (b"W", six, b"ab]]>", "4 0"), (b"W", six, b"ab]] >", "6 1"), (b"W", six, b"abcdef]]>", "9 1"),
             *((w, listed, t, f"{len(t)} 1") for w in (b"X", b"Y", b"Z", b"W") for t in (b"a\n</par>", b"b]] >", b"]]")),
             *((w, null, b"null" + more, f"4 {int(not more)}") for w in (b"X", b"Y", b"Z") for more in (b"", b"\0", b"\0\0\0\0null", b"l", b"n"))]
    lines = [x for w, schema, text, _ in asked for x in (w + b'{"type": "object", "properties": {"a": %s}}' % schema.encode(), b"T" + text.hex().encode())]
    for (*what, want), a in zip(asked, Batch().answers(program, lines)[1::2]):
        check(a == want, "a text and what ends it", (what, a, want))


def main():
    count = int(sys.argv[2]) if len(sys.argv) > 2 else 1200
    seed = int(sys.argv[3]) if len(sys.argv) > 3 else 1
    sys.setrecursionlimit(600)
    with tempfile.TemporaryDirectory() as tmp:
        program = driver(sys.argv[1], Path(tmp))
        by_hand(program)
        which_are_held(program)
        took = slow(program)
        jobs = min(8, os.cpu_count() or 1)
        with ThreadPoolExecutor(jobs) as pool:
            made = list(pool.map(lambda k: at_random(program, count // jobs, seed * 1000 + k), range(jobs)))
    total = {k: sum(m[k] for m in made) for k in made[0]}
    check(all(total[k] > count // 20 for k in ("schemas", "drawn", "fit", "do not fit")), "each kind occurs", total)
    check(all(HOWS.get(k, 0) > count // 50 for k in ("ok json", "ok text", "ok null", "no ")), "a value of a call in XML is read in each way", HOWS)
    check(len(LOST) <= total["fit"] // 5000, "values that need more than 64 readings are few", LOST[:3])
    print("T-SCHEMA: " + ", ".join(f"{k} {v}" for k, v in total.items()) + f", with too many readings {len(LOST)}, made to take long at most {took:.2f} s")
    print(f"T-SCHEMA: {COUNT} checks, {len(FAILED)} failed")
    sys.exit(1 if FAILED else 0)


if __name__ == "__main__":
    main()
