#!/usr/bin/env python3
"""T-CHAT: the chat template and the tool-call reader of inferasm, without running the model.

    chat_check.py <inferasm> <split 1> <split 2>          (needs jinja2)

The requests and the values are those of T-PROMPT (tests/prompt_check.py), which needs no model.
Part 1: `inferasm render` against the chat template stored in the model file, rendered by
jinja2 the way the Hugging Face tokenizer does (the reasoning effort inferasm takes from the
request, off when the request names none; generation prompt added,
tojson = json.dumps without ASCII escaping).  As llama.cpp does before it applies the
template, tool-call arguments sent as a string are parsed first.
Then the rules of T-PROMPT, which are the template's written a second time, against the template, on 20,000 requests made at
random: that needs the template and not the program.
Part 2: `inferasm toolcall` on tool-call texts: which parameter values become JSON and which
stay strings (docs/decisions.md D11), and that the arguments are always valid JSON.
"""
import json
import os
import random
import re
import struct
import subprocess
import sys
import tempfile

import jinja2

import prompt_check
from prompt_check import RENDER, STR, TOOL, VALUES, effort_of

exe, files = sys.argv[1], sys.argv[2:4]
bad = 0


def gguf_string(path, wanted):
    """The value of one string key of a GGUF file."""
    with open(path, "rb") as f:
        data = f.read(64 << 20)          # the metadata comes first; the template is early
    size = {0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 1, 10: 8, 11: 8, 12: 8}
    pos = 4 + 4 + 8
    (n_kv,) = struct.unpack_from("<Q", data, pos)
    pos += 8

    def string():
        nonlocal pos
        (n,) = struct.unpack_from("<Q", data, pos)
        pos += 8 + n
        return data[pos - n:pos]

    def skip(t):
        nonlocal pos
        if t == 8:
            string()
        elif t == 9:
            et, n = struct.unpack_from("<IQ", data, pos)
            pos += 12
            if et in size:
                pos += size[et] * n
            else:
                for _ in range(n):
                    skip(et)
        else:
            pos += size[t]

    for _ in range(n_kv):
        key = string().decode()
        (t,) = struct.unpack_from("<I", data, pos)
        pos += 4
        if key == wanted:
            return string().decode()
        skip(t)
    raise SystemExit("no key %s in %s" % (wanted, path))


def inferasm(*args):
    out = subprocess.run([exe] + list(args) + files, capture_output=True, timeout=300)
    if out.returncode != 0:
        raise SystemExit("inferasm failed: " + out.stderr.decode()[-300:])
    return out.stdout.decode("utf-8", "surrogateescape")


def tmpfile(text):
    f = tempfile.NamedTemporaryFile("wb", suffix=".txt", delete=False)
    f.write(text if isinstance(text, bytes) else text.encode())
    f.close()
    return f.name


def report(ok, name, note=""):
    global bad
    print(("PASS " if ok else "FAIL ") + name + ((" : " + note) if note and not ok else ""))
    bad += 0 if ok else 1


# ---- part 1: the template --------------------------------------------------------------------
source = gguf_string(files[0], "tokenizer.chat_template")
source = re.sub(r"\{%-?\s*(end)?generation\s*-?%\}", "", source)


def raise_exception(message):
    raise jinja2.TemplateError(message)


env = jinja2.Environment(trim_blocks=True, lstrip_blocks=True)
env.filters["tojson"] = lambda x, **kw: json.dumps(x, ensure_ascii=False)
env.globals["raise_exception"] = raise_exception
template = env.from_string(source)


def expected(request):
    messages = json.loads(json.dumps(request["messages"]))
    for m in messages:
        for call in m.get("tool_calls") or []:
            fn = call.get("function", call)
            if isinstance(fn.get("arguments"), str):
                fn["arguments"] = json.loads(fn["arguments"])
    return template.render(messages=messages, tools=request.get("tools"), reasoning_effort=effort_of(request),
                           add_generation_prompt=True)


# The same requests as a client that escapes everything it can would send them.
ESCAPED = ["tools of three shapes", "argument values of every kind"]

for name, request in RENDER:
    want = expected(request)
    bodies = [("", json.dumps(request, ensure_ascii=False))]
    if name in ESCAPED:
        bodies.append((" (\\u escapes, compact)", json.dumps(request, ensure_ascii=True, separators=(",", ":"))))
        bodies.append((" (indented)", json.dumps(request, ensure_ascii=False, indent=3).replace("/", "\\/")))
    for label, text in bodies:
        path = tmpfile(text)
        got = inferasm("render", path)
        os.unlink(path)
        where = next((i for i, (a, b) in enumerate(zip(got, want)) if a != b), min(len(got), len(want)))
        report(got == want, "render: " + name + label,
               "differs at %d: got %r, template %r" % (where, got[max(0, where - 30):where + 40], want[max(0, where - 30):where + 40]))

# The rules that T-PROMPT holds the program to, against the template: what both take.
make, differ = prompt_check.Maker(random.Random(1), odd=False), []
for i in range(20000):
    request = json.loads(prompt_check.written(make.request(), make.r, True))
    out = prompt_check.prompt(request)
    for name, mark in prompt_check.CONTROL.items():
        out = out.replace(mark, name)
    if out != expected(request):
        differ.append(json.dumps(request, ensure_ascii=False))
report(not differ, "render: the rules of T-PROMPT are the template's, 20,000 requests", f"{len(differ)} differ, one is {differ[:1]}")

# The byte 0xff marks a special token inside the rendered prompt: 0xff, then the id.  Sent
# in a message it must vanish, or text could put any control token into the prompt.  Here
# it is followed by 'A' and three zero bytes, which would read as token 65.
request = {"messages": [{"role": "user", "content": "before @@A\u0000\u0000\u0000 after"}],
           "tools": [{"type": "function", "function": {"name": "f", "description": "x @@A\u0000\u0000\u0000 y"}}]}
want = expected(json.loads(json.dumps(request).replace("@@", "")))
path = tmpfile(json.dumps(request).encode().replace(b"@@", b"\xff"))
got = inferasm("render", path)
os.unlink(path)
report(got == want, "render: the special-token marker in request text is dropped", repr(got[:300]))

# ---- part 2: tool calls of the model -----------------------------------------------------------
TOOLREQ = {"messages": [], "tools": [TOOL]}
for i, (param, text, want) in enumerate(VALUES):
    body = "\n<function=t>\n<parameter=%s>\n%s\n</parameter>\n</function>\n" % (param, text)
    p1, p2 = tmpfile(json.dumps(TOOLREQ)), tmpfile(body)
    got = inferasm("toolcall", p1, p2)
    os.unlink(p1)
    os.unlink(p2)
    name = "toolcall: %s = %r" % (param, text)
    try:
        element = json.loads(got)
        args = json.loads(element["function"]["arguments"])
    except (ValueError, KeyError) as e:
        report(False, name, "not JSON (%s): %r" % (e, got[:200]))
        continue
    value = args.get(param, "<missing>")
    target = text if want is STR else want
    ok = element["function"]["name"] == "t" and element["type"] == "function" and value == target \
        and type(value) is type(target)
    report(ok, name, "got %r" % (value,))

# Several parameters, a multi-line value, an unclosed call, and text that is not a call.
body = ("\n<function=t>\n<parameter=s>\ndef f():\n    return \"x\"\n\n</parameter>\n<parameter=i>\n3\n</parameter>\n"
        "<parameter=a>\n[\"p\", \"q\"]\n</parameter>\n</function>\n")
p1, p2 = tmpfile(json.dumps(TOOLREQ)), tmpfile(body)
args = json.loads(json.loads(inferasm("toolcall", p1, p2))["function"]["arguments"])
report(args == {"s": "def f():\n    return \"x\"\n", "i": 3, "a": ["p", "q"]}, "toolcall: three parameters", repr(args))
os.unlink(p2)
p2 = tmpfile("\n<function=t>\n<parameter=s>\nnever closed")
args = json.loads(json.loads(inferasm("toolcall", p1, p2))["function"]["arguments"])
report(args == {"s": "never closed"}, "toolcall: cut off inside a value", repr(args))
os.unlink(p2)
p2 = tmpfile("just some text")
report(inferasm("toolcall", p1, p2).strip() == "", "toolcall: text that is not a call gives no call")
os.unlink(p1)
os.unlink(p2)

print("T-CHAT: %d failed" % bad)
sys.exit(1 if bad else 0)
