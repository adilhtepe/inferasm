#!/usr/bin/env python3
"""T-DNTOOL: tools with the small models (src/zztool.s, docs/decisions.md D129, D130): the form of
Qwen2.5 and Qwen3, Granite 4's, and the two whose calls are those of the big model, Qwen3.5's and Granite 4.2's.

    python3 tests/dntool_check.py ./inferasm

1. The prompt of conversations with tools, calls and what the tools gave, against jinja2 with the
   template: the text, and its tokens, with a vocabulary that has <tool_response> and one that has not.
2. Answers that a small model is made to say (spoken() here): the calls that a client
   gets, in one document and in a stream, also cut by max_tokens, and what is no call after all.
3. tool_choice, parallel_tool_calls, JSON answers, and what is refused.

Needs NumPy and jinja2, as tests/dnchat_check.py.
"""
import itertools
import json
import os
import random
import re
import sys
import tempfile
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import dense_check as dc
import dnchat_check as D
from dnchat_check import ID, MARKS, Server, check, joined, model, said, system, user

# ---- what is asked ----


def function(name, **properties):
    return {"type": "function", "function": {"name": name, "description": f"It does {name}.", "parameters": {"type": "object", "properties": properties, "required": list(properties)[:1]}}}


def call(name, arguments, id="c1"):
    return {"id": id, "type": "function", "function": {"name": name, "arguments": arguments}}


def tool(content, id="c1", **more):
    return {"role": "tool", "tool_call_id": id, "content": content, **more}


WEATHER = function("get_weather", city={"type": "string", "description": "a city, \"İzmir\" <or> 'Ağrı' & so\ton"}, days={"type": "integer", "minimum": 1})
def later(is_so):
    """A tool with what one of the templates looks at: is it to be loaded later?"""
    f = function("g", x={"enum": [1, "a"]})
    return f | {"function": f["function"] | {"defer_loading": is_so}}


NOW = {"type": "function", "function": {"name": "now", "strict": True, "parameters": {"type": "object", "properties": {}, "x": [1.5, -2, None, True, {"a": []}]}}}
KITS = {"no tools": None, "one tool": [WEATHER], "two tools": [WEATHER, NOW], "four tools": [NOW, later(True), WEATHER, later(False)]}
ODD = {"city": "İzmir <&> \"x\" it's\n\\ 🌊", "n": 1.25, "b": True, "z": None, "l": [1, [], {}], "o": {"k": "v"}}
TALKS = {
    "a question": [user("a")],
    "a system text": [system("Speak of the sea."), user("a")],
    "an empty system text": [system(""), user("a")],
    "a white system text": [system(" \n"), user("a")],
    "a system text with white space": [system(" \n s \n"), user("a")],
    "only a system text": [system("s")],
    "three system texts": [system("s"), system(" t\n"), system("u"), user("a")],
    "two system texts": [system("s"), system("t"), user("a")],
    "a call and what it gave": [user("a"), said("", tool_calls=[call("get_weather", '{"city":"Ankara","days":3}')]), tool("20")],
    "with an answer": [user("a"), said("", tool_calls=[call("get_weather", '{ "city" : "Ankara" }')]), tool("20"), said("It is 20."), user("b")],
    "a text before a call": [system("s"), user("a"), said("Let me look.", tool_calls=[call("now", "{}")]), tool("20")],
    "a text with line feeds before a call": [user("a"), said("\n look\n", tool_calls=[call("now", "{}")]), tool("20"), said("\n", tool_calls=[call("now", "{}")]), tool("")],
    "three calls, three gifts": [user("a"), said("so", tool_calls=[call("now", "{}", "x"), call("get_weather", json.dumps(ODD), "y"), call("now", json.dumps(ODD, ensure_ascii=False), "z")]),
                                 tool("1", "z"), tool("", "y"), tool(" \n3 ", "x"), user("b")],
    "four calls, with names in what they gave": [user("a"), said("x \n\t ", tool_calls=[call("now", "{}", x) for x in "xyzw"]), *(tool(x * 2, x, name="now") for x in "xyzw")],
    "white space around the text of a call": [user("a"), said("  x  ", tool_calls=[call("now", "{}")]), tool("  1  ", name="now")],
    "no text at all": [user("a"), said(None, tool_calls=[call("now", "{}")]), tool("x")],
    "arguments that are an object": [user("a"), said("", tool_calls=[call("now", ODD), call("now", {})]), tool("x")],
    "arguments with white space around": [user("a"), said("", tool_calls=[call("now", ' \n{"a":\t[1,2 , "\\u0130\\/"]}\n ')]), tool("x")],
    "reasoning before a call": [user("a"), said("", reasoning_content="r1", tool_calls=[call("now", "{}")]), tool("1"), said("t", reasoning_content="\nr2\n", tool_calls=[call("now", "{}")]), tool("2")],
    "reasoning before a line feed and a call": [user("a"), said("\n", reasoning_content="r1", tool_calls=[call("now", "{}")]), tool("1")],
    "reasoning before a call whose text has marks": [user("a"), *(x for r in ("why", " \n", "") for x in (said("a<think>b", reasoning_content=r, tool_calls=[call("now", "{}")]), tool("1"))), user("b")],
    "reasoning in the text of a call": [user("a"), said("<think>\nr\n</think>\n\n", tool_calls=[call("now", "{}")]), tool("1"), said("<think>r</think>\n\nx\n", tool_calls=[call("now", "{}")]), tool("2")],
    "reasoning before the last question": [user("a"), said("", reasoning_content="r1", tool_calls=[call("now", "{}")]), tool("1"), said("b", reasoning_content="r2"), user("c")],
    "it ends with a call": [user("a"), said("", reasoning_content="r", tool_calls=[call("now", "{}")])],
    "it begins with what a tool gave": [tool("x"), user("a")],
    "nothing but tools": [said("", tool_calls=[call("now", "{}")]), tool("1"), tool("2")],
    "every kind of value": [user("a"), said("x", tool_calls=[call("f", {"a": True, "b": False, "c": None, "d": -7, "e": [], "f": {}, "g": "", "h": " \n<x> ", "i": [True, None, "ş", {"k": False}], "ğ \"k\"": {"l": [1, 2]}})]), tool("1"), user("b")],
    "white space around everything": [user("a"), said(" \n x\n ", reasoning_content=" \n r ", tool_calls=[call("now", "{}"), call("now", "{}")]), tool(" \n1\t"), tool("\n"), user(" b\n")],
    "marks of the reasoning in the text of a call": [user("a"), said("x<think>y", tool_calls=[call("now", "{}")]), tool("1"), said("x</think>y</think> z", tool_calls=[call("now", "{}")]), tool("2"), user("b"),
                                                     said(" <think>y", tool_calls=[call("now", "{}")]), tool("3"), said("x</think>", tool_calls=[call("now", "{}")]), tool("4")],
    "a user between": [user("a"), said("", tool_calls=[call("now", "{}")]), tool("1"), user("b"), tool("2"), said("c"), user("d")],
}


def plain(messages):
    """As llama.cpp hands them to a template: no content is an empty one, and arguments are objects."""
    out = json.loads(json.dumps(messages))
    for m in out:
        m["content"] = m.get("content") or ""
        for c in m.get("tool_calls") or []:
            a = c["function"]["arguments"]
            c["function"]["arguments"] = json.loads(a) if isinstance(a, str) else a
    return out


# ---- the templates, as the published ones say it ----

ABOUT = r"""# Tools\n\nYou may call one or more functions to assist with the user query.\n\nYou are provided with function signatures within <tools></tools> XML tags:\n<tools>"""
BEHIND = (r"""\n</tools>\n\nFor each function call, return a json object with function name and arguments within <tool_call></tool_call> XML tags:\n<tool_call>\n"""
          r"""{\"name\": <function-name>, \"arguments\": <args-json-object>}\n</tool_call>""")
LIST = '{%- for tool in tools %}{{- "\\n" }}{{- tool | tojson }}{%- endfor %}'
GAVE = r"""{%- if message.role == "tool" %}{%- if loop.first or messages[loop.index0 - 1].role != "tool" %}{{- 'BEGIN' }}{%- endif %}
{{- '\n<tool_response>\n' + message.content + '\n</tool_response>' }}{%- if loop.last or messages[loop.index0 + 1].role != "tool" %}{{- 'END' }}{%- endif %}"""
CALLS = r"""{%- for c in message.tool_calls or [] %}{%- if not loop.first or content %}{{- '\n' }}{%- endif %}
{{- '<tool_call>\n{"name": "' + c.function.name + '", "arguments": ' + (c.function.arguments | tojson) + '}\n</tool_call>' }}{%- endfor %}"""
CHAT_GAVE = GAVE.replace("BEGIN", "<|im_start|>user").replace("END", r"<|im_end|>\n")
DEFAULT = "You are a small model with tools."


def hermes(default=DEFAULT, other=None, behind=BEHIND):
    """Qwen2.5's; other: the default text of the branch for tools."""
    return (r"""{%- if tools %}{{- '<|im_start|>system\n' }}{%- if messages[0]['role'] == 'system' %}{{- messages[0]['content'] + '\n\n' }}{%- else %}{{- 'OTHER\n\n' }}{%- endif %}
{{- "ABOUT" }}LIST{{- "BEHIND<|im_end|>\n" }}
{%- else %}{%- if messages[0]['role'] == 'system' %}{{- '<|im_start|>system\n' + messages[0]['content'] + '<|im_end|>\n' }}{%- else %}{{- '<|im_start|>system\nDEFAULT<|im_end|>\n' }}{%- endif %}{%- endif %}
{%- for message in messages %}{%- set content = message.content %}
GAVE{%- elif message.role != "system" or not loop.first %}{{- '<|im_start|>' + message.role + '\n' + content }}CALLS{{- '<|im_end|>\n' }}{%- endif %}{%- endfor %}
{%- if add_generation_prompt %}{{- '<|im_start|>assistant\n' }}{%- endif %}""".replace("ABOUT", ABOUT).replace("BEHIND", behind).replace("LIST", LIST).replace("GAVE", CHAT_GAVE)
            .replace("CALLS", CALLS).replace("DEFAULT", default).replace("OTHER", other or default))


def changed(t, *pairs):
    for a, b in pairs:
        assert t.count(a) == 1, a
        t = t.replace(a, b)
    return t


def qwen3(template):
    return (r"""{%- if tools %}{{- '<|im_start|>system\n' }}{%- if messages[0].role == 'system' %}{{- messages[0].content + '\n\n' }}{%- endif %}{{- "ABOUT" }}LIST{{- "BEHIND<|im_end|>\n" }}{%- endif %}
""".replace("ABOUT", ABOUT).replace("BEHIND", BEHIND).replace("LIST", LIST)
            + changed(template, ("""{%- if message.role != "assistant" %}""", CHAT_GAVE + """{%- elif message.role == "system" and loop.first and tools %}{%- elif message.role != "assistant" %}"""),
                      ("""{%- endif %}{{- '<|im_end|>\\n' }}{%- endif %}{%- endfor %}""", """{%- endif %}""" + CALLS + """{{- '<|im_end|>\\n' }}{%- endif %}{%- endfor %}""")))


def granite4():
    head = "You are a helpful assistant with access to the following tools. " + ABOUT.removeprefix(r"# Tools\n\n").replace("functions to", "tools to")
    behind = BEHIND.replace("function call,", "tool call,") + ". If a tool does not exist in the provided list of tools, notify the user that you do not have the ability to fulfill the request."
    return changed(D.granite(4, empty=True), ("{%- set ns = namespace(all=[]) %}{%- for m in messages %}", (r"""{%- set about = namespace(all='') %}{%- if tools %}
{%- set about.all = (joined(messages[0].content) + '\n\n' if messages[0].role == 'system' else '') + "HEAD" %}{%- for tool in tools %}{%- set about.all = about.all + '\n' + (tool | tojson) %}{%- endfor %}
{%- set about.all = about.all + "BEHIND" %}{%- set messages = [{'role': 'system', 'content': about.all}] + (messages[1:] if messages[0].role == 'system' else messages) %}{%- endif %}
""").replace("HEAD", head).replace("BEHIND", behind) + "{%- set ns = namespace(all=[]) %}{%- for m in messages %}"),
                   ("'content': joined(m['content'])}]", "'content': joined(m['content']), 'tool_calls': m.tool_calls}]"),
                   ("{%- for message in messages %}{{- '<|start_of_role|>'", "{%- for message in messages %}{%- set content = message.content %}" + GAVE.replace(
                       "BEGIN", "<|start_of_role|>user<|end_of_role|>").replace("END", r"<|end_of_text|>\n") + "{%- else %}{{- '<|start_of_role|>'"),
                   ("message['content'] + '<|end_of_text|>\\n' }}{%- endfor %}", "message['content'] }}" + CALLS + "{{- '<|end_of_text|>\\n' }}{%- endif %}{%- endfor %}"))


def granite42():
    head = """{%- if tools %}{%- set about = namespace(all='HEAD') %}{%- for tool in tools if not tool.function.defer_loading %}{%- set f = namespace(all='') %}{%- for k, v in tool.function|items %}
{%- if k not in ('strict', 'defer_loading') %}{%- set f.all = f.all + (', ' if f.all else '') + (k | tojson) + ': ' + (v | tojson) %}{%- endif %}{%- endfor %}{%- set about.all = about.all + '\\n{' + f.all + '}' %}{%- endfor %}
{%- set first = first + ('\\n\\n' if first else '') + about.all + 'TAIL' %}{%- endif %}
""".replace("HEAD", D.XHEAD).replace("TAIL", D.XTAIL)
    calls = r"""{%- if message.tool_calls %}
{%- if loop.index0 < ns.last %}{%- set content = "<think></think>" ~ ((content.split('</think>')[-1] if '</think>' in content else content.split('<think>')[0]) | trim) %}{%- endif %}
{{- '<|im_start|>assistant\n' ~ content | trim ~ '\n' }}{%- for c in message.tool_calls %}CALL{{- '\n' }}{%- endfor %}{{- '<|im_end|>\n' }}
{%- else %}""".replace("CALL", D.XCALL.replace("VALUE", D.XVALUE))
    gave = r"""{%- elif message.role == "tool" %}{%- if loop.previtem and loop.previtem.role != "tool" %}{{- '<|im_start|>user\n' }}{%- endif %}
{{- '<tool_response>\n' + message.content + '\n</tool_response>\n' }}{%- if loop.last or loop.nextitem.role != "tool" %}{{- '<|im_end|>\n' }}{%- endif %}
"""
    return changed(D.GRANITE42, ("""{{- "<|im_start|>system\\n" + first""", head + """{{- "<|im_start|>system\\n" + first"""),
                   ("""{%- if loop.index0 < ns.last and '<think>' in content""", calls + """{%- if loop.index0 < ns.last and '<think>' in content"""),
                   ("""{{- '<|im_start|>assistant\\n' ~ content | trim ~ '<|im_end|>\\n' }}\n""", """{{- '<|im_start|>assistant\\n' ~ content | trim ~ '<|im_end|>\\n' }}{%- endif %}\n""" + gave))


# With <tool_response> as a token, as Qwen3's vocabulary has it; w298 and w299 give their places.
TOKENS = [*D.TOKENS[:298], b"<tool_response>", b"</tool_response>", *MARKS]
KINDS = np.array([1] * 298 + [4] * 2 + [3] * 3 + [4] * 4 + [3] * (len(MARKS) - 7), dtype=np.int32)


def rich(m):
    """The marks of the tools are tokens of the kind 4 (defined by the user), as in the real files."""
    m.names = TOKENS
    m.keys["tokenizer.ggml.tokens"] = (dc.ARR, [D.mapped(t) for t in TOKENS[:298]] + TOKENS[298:])
    m.keys["tokenizer.ggml.token_type"] = (dc.ARR, KINDS)
    return m


TOOLED = {
    "Qwen2.5": model("qwen2", hermes(), b"<|im_end|>", bias="qkv", bos=False),
    "Qwen2.5, doubled braces": model("qwen2", hermes(behind=BEHIND.replace("{", "{{").replace("}", "}}")), b"<|im_end|>", bias="qkv", bos=False),
    "Hermes, a text of its own": rich(model("qwen2", hermes(other="You are another model."), b"<|im_end|>", bias="qkv", bos=False)),
    "Qwen3": rich(model("qwen3", qwen3(D.QWEN3), b"<|im_end|>", KL=32, qknorm=True, bos=False)),
    "Qwen3, held marks": rich(model("qwen3", qwen3(D.QWEN3H), b"<|im_end|>", KL=32, qknorm=True, bos=False)),
    "Qwen3, opened": rich(model("qwen3", qwen3(D.QWEN3O), b"<|im_end|>", KL=32, qknorm=True, bos=False)),
    "Qwen3.5": rich(model("qwen3", D.qwen35(tools=True), b"<|im_end|>", pre="qwen35", KL=32, qknorm=True, bos=False, context=4096)),
    "Qwen3.5, kept and merged": model("qwen3", D.qwen35(keeps=True, merges=True, tools=True), b"<|im_end|>", pre="qwen35", KL=32, qknorm=True, bos=False, context=4096),
    "Qwen3.8": rich(model("qwen3", D.qwen35(keeps=True, says=True, tools=True, plain=True), b"<|im_end|>", pre="qwen35", KL=32, qknorm=True, bos=False, context=4096)),
    "Qwen3.8, merged": model("qwen3", D.qwen35(keeps=True, merges=True, says=True, tools=True, plain=True), b"<|im_end|>", pre="qwen35", KL=32, qknorm=True, bos=False, context=4096),
    "Qwen3.5, JSON values": model("qwen3", D.qwen35(tools=True, plain=True), b"<|im_end|>", pre="qwen35", KL=32, qknorm=True, bos=False, context=4096),
    "Granite 4.2": rich(model("granite", granite42(), b"<|im_end|>", pre="granite-docling", bos=False, context=4096, scales=D.GS)),
    "Granite 4": rich(model("granite", granite4(), b"<|end_of_text|>", pre="dbrx", bos=False, scales=D.GS)),
}
# (their text about the tools is long, and here a token is a letter: a context of 4,096)
XML = ("Qwen3.5", "Qwen3.5, kept and merged", "Qwen3.8", "Qwen3.8, merged", "Qwen3.5, JSON values", "Granite 4.2")     # those with calls as the big model's
OWN = "Hermes, a text of its own"           # its row has the bit: a request with tools needs a system text


def pieces(binary, path, m, text):
    ids, marks = [], [t for t in m.names[298:] if t[:1] == b"<"]
    while text:
        at, mark = min(((text.find(t.decode()), t) for t in marks if t.decode() in text), default=(len(text), b""))
        if at:
            ids += D.pieces(binary, path, text[:at], ())
        if mark:
            ids.append(m.names.index(mark))
        text = text[at + len(mark):]
    return ids


def prompts(binary, folder, form):
    m, path, n = TOOLED[form], folder / "tools.gguf", 0
    m.write(path)
    with Server(binary, path) as s:
        for kit, tools in KITS.items():
            for talk, messages in TALKS.items():
                for think in (True, False) if form.startswith("Qwen3") or form == "Granite 4.2" else (None,):
                    what = f"{form}: {talk}, {kit}" + ("" if think is None else f", enable_thinking {think}")
                    status, r = s.chat(messages, max_tokens=1, **({"tools": tools} if tools else {}), **({} if think is None else {"enable_thinking": think}))
                    n += 1
                    if form == OWN and tools and messages[0]["role"] != "system":
                        check(status == 400 and "system message" in r["error"]["message"], f"{what}: refused", (status, r))
                        continue
                    want = D.rendered(m.template, plain(messages), tools=tools, enable_thinking=bool(think))
                    have = s.ids() if status == 200 else []
                    if D.text_of(m, have).decode(errors="replace") != want:
                        check(False, f"{what}: the text", (status, D.text_of(m, have).decode(errors="replace"), want))
                    elif not any("think>" in (x["content"] or "") for x in messages):       # (there marks of a message are letters)
                        check(have == pieces(binary, path, m, want), f"{what}: the tokens", (have, pieces(binary, path, m, want)))
                    else:
                        check(True, what)
        if form.startswith("Qwen3.8") or form == "Granite 4.2":     # those that say how much effort is asked for
            for effort, talk, system_text in itertools.product(("low", "medium", "high", "xhigh"), ("a question", "with an answer"), (True, False)):
                messages = [system("s")] * system_text + TALKS[talk]
                status, _ = s.chat(messages, max_tokens=1, tools=KITS["two tools"], reasoning_effort=effort)
                want = D.rendered(m.template, plain(messages), tools=KITS["two tools"], enable_thinking=True, reasoning_effort="xhigh" if effort == "high" else effort)
                check(status == 200 and D.text_of(m, s.ids()).decode() == want, f"{form}: {talk}, effort {effort}", (D.text_of(m, s.ids()), want))
        def text(messages, **more):
            status, r = s.chat([system("s"), *messages], max_tokens=1, **more)
            return D.text_of(m, s.ids()).decode() if status == 200 else r
        # Other ways to say the same, and what is no JSON.
        q = [user("a")]
        one = text(q, tools=[WEATHER])
        check(one == text(q, tools=[WEATHER["function"]]) == text(q, tools=["x", WEATHER, 7]) == text(q, tools=[{"function": WEATHER["function"]}]) == text(q, tools=[WEATHER | {"type": "x"}]), f"{form}: a bare function is a tool")
        kind = {"type": "function", "function": {"name": "f"}}
        asks = [text(q, tools=[WEATHER], response_format={"type": "json_object"}, **more) for more in ({}, {"tool_choice": "required"}, {"tool_choice": kind})]
        check(all(x == asks[0] and x.startswith(one[:one.rindex("assistant")]) and "<tool_call>" not in x[x.rindex("assistant"):] for x in asks), f"{form}: a JSON answer has the tools in its prompt, and no call is opened", asks)
        check(text(q, tools=[WEATHER], tool_choice="auto") == one and text(q, tools=[WEATHER], tool_choice="none") == text(q) == text(q, tools=[]), f"{form}: tool_choice auto and none")
        for arguments, wanted in (("", ""), (None, ""), ("  ", ""), ("{}", ""), ("x y", ""), ("[1,2]", ""), ('{"a":', ""), ('{"a":1}\0 b', ""), ('"x"', ""), (' {"a":1e3,"b": "\\u0130\\n" } ', "<parameter=a>\n1e3\n</parameter>\n<parameter=b>\nİ\n\n</parameter>\n"),
                                  ({"a": [1, 2.0]}, "<parameter=a>\n[1, 2.0]\n</parameter>\n")) if form in XML else ():
            have = text([*q, said("", tool_calls=[call("f", arguments)]), tool("1")])
            check(isinstance(have, str) and f"<tool_call>\n<function=f>\n{wanted}</function>\n</tool_call>" in have, f"{form}: arguments {arguments!r}", have)
        for arguments, wanted in () if form in XML else (("", "{}"), (None, "{}"), ("  ", "{}"), ("x y", "x y"), ("  x y", "  x y"), ("[1,2]", "[1,2]"), ('{"a":', '{"a":'), ('{"a":1}\0 b', '{"a":1}\0 b'), ('{"a":1e3,"a":2}', '{"a": 1e3, "a": 2}'), ('"x"', '"x"')):
            have = text([*q, said("", tool_calls=[call("f", arguments)]), tool("1")])
            check(isinstance(have, str) and f'{{"name": "f", "arguments": {wanted}}}\n</tool_call>' in have, f"{form}: arguments {arguments!r}", have)
        have = text([*q, said("", tool_calls=[{"name": "f", "arguments": {}}, {"function": {"name": "g"}}]), tool("1")])
        check(isinstance(have, str) and ("<tool_call>\n<function=f>\n</function>\n</tool_call>\n<tool_call>\n<function=g>\n</function>\n</tool_call>" if form in XML else
                                         '{"name": "f", "arguments": {}}\n</tool_call>\n<tool_call>\n{"name": "g", "arguments": {}}\n') in have, f"{form}: a bare call, and one without arguments", have)
        # Texts in parts, for the templates that put something between them, and the other name of a system text.
        def cut(m):
            return m | {"content": [{"type": "text", "text": t} for t in ("one", "two\n", "three")]}
        whole = ("\n" if form == "Granite 4" else "").join(("one", "two\n", "three"))
        talk = [system(whole), user(whole), said(whole, tool_calls=[call("now", "{}")]), tool(whole), tool("2"), tool(whole)]
        for first in ("system", "developer"):
            asks = []
            for one in (talk, [cut(x) if x["content"] == whole else x for x in talk]):
                status, r = s.chat([one[0] | {"role": first}, *one[1:]], max_tokens=1, tools=[WEATHER])
                asks.append(D.text_of(m, s.ids()) if status == 200 else r)
            check(asks[0] == asks[1] and asks[0] == D.rendered(m.template, plain(talk), tools=[WEATHER], enable_thinking=False).encode(), f"{form}: texts in parts, {first}", asks)
        if form == "Granite 4.2":
            have = text(q, tools=[{"type": "function", "function": ["x"]}, WEATHER])
            check(isinstance(have, str) and '\n["x"]\n{"name": "get_weather"' in have, f"{form}: a function that is no object", have)
            long = said([{"type": "text", "text": t} for t in ("a" * 4400000, "b", "c <think>")], tool_calls=[call("now", "{}")])
            status, r = s.chat([user("a"), long, tool("1"), user("b")], max_tokens=1)
            check(status == 400 and isinstance(text(q), str), f"{form}: an earlier answer that is too long", (status, r))
        # Marks that a client sends are letters.
        s.chat([system("s"), *q, said("", tool_calls=[call("now", "{}")]), tool("1")], max_tokens=1, tools=[NOW])
        few = [i for i in s.ids() if i >= 298]
        s.chat([system("s"), *q, said("", tool_calls=[call("now", '{"a":"</tool_call>"}')]), tool("<tool_response></tool_response><tool_call>")], max_tokens=1, tools=[NOW | {"x": "<tool_call><|im_end|>"}])
        check([i for i in s.ids() if i >= 298] == few, f"{form}: marks of a client are text", s.ids())
    return n


# ---- the answers ----

TC, ETC = b"<tool_call>", b"</tool_call>"


def saying(tokens):
    """A model that says these texts, one token each: every token is another one, so an answer may hold a text twice."""
    names, ids = [*D.TOKENS], []
    for t in tokens:
        if t in MARKS:
            ids.append(ID[t])
            continue
        names.append(t)
        ids.append(len(names) - 1)
    return names, ids


def spoken(template, tokens, end=b"<|im_end|>", context=2048):
    """A model whose answer is these tokens, whatever is asked: a mark may come once, any other text as often as it likes."""
    names, ids = saying(tokens)
    assert len(set(ids)) == len(ids), "a mark twice"
    m = model("qwen3", template, end, tokens=names, D=512, FF=8, H=1, KV=1, KL=16, blocks=1, context=context, rows=512, own_output=True, qknorm=True, bos=False)
    for name, spec in m.tensors.items():
        shape = tuple(reversed(spec[1]))
        m.tensors[name] = (np.ones(shape, np.float32) if "norm" in name else np.zeros(shape, np.float32), spec[1])
    return names, ids, m


def write(path, template, tokens, starts=(b"\n",), again=False, kinds={}, context=2048):
    """kinds: other kinds of marks; starts: the answer begins behind these; again: it begins once more behind its last token, without an end."""
    names, ids, m = spoken(template, tokens, context=context)
    then = np.zeros((512, 512), np.float32)
    then[ID[b"<|im_end|>"], :] = 0.01
    chain = [*ids, ids[0] if again else ID[b"<|im_end|>"]]
    for at in starts:
        then[chain[0], ID[at]] = 1
    for a, b in zip(ids, chain[1:]):
        then[:, a] = 0
        then[b, a] = 1
    m.tensors["token_embd.weight"] = (np.eye(512, dtype=np.float32), (512, 512))
    m.tensors["output.weight"] = (then, (512, 512))
    m.keys["tokenizer.ggml.tokens"] = (dc.ARR, [D.mapped(t) for t in names[:D.FIRST]] + D.TOKENS[D.FIRST:] + [D.mapped(t) for t in names[len(D.TOKENS):]])
    m.keys["tokenizer.ggml.token_type"] = (dc.ARR, np.array([1] * D.FIRST + [3] * 3 + [4] * 4 + [3] * (len(MARKS) - 7) + [1] * (len(names) - len(D.TOKENS)), dtype=np.int32))
    for mark, kind in kinds.items():
        m.keys["tokenizer.ggml.token_type"][1][ID[mark]] = kind
    m.write(path)


def bare(calls):
    return [{k: v for k, v in c.items() if k not in ("id", "index")} for c in calls]


def streamed(chunks):
    """-> content, reasoning, calls, finish_reason of a stream."""
    calls = [c for x in chunks if x["choices"] for c in x["choices"][0]["delta"].get("tool_calls", [])]
    check([c["index"] for c in calls] == list(range(len(calls))) and len({c["id"] for c in calls}) == len(calls), "the calls of a stream are counted", calls)
    return joined(chunks), joined(chunks, "reasoning_content"), bare(calls), [x["choices"][0]["finish_reason"] for x in chunks if x["choices"]][-1]


def made(name, arguments):
    return {"type": "function", "function": {"name": name, "arguments": arguments}}


def is_whole(text):
    """Is this text of a call an object, with the second braces of some templates or without?"""
    text = text.strip()
    for one in (text, text[1:], text[1:-1]) if text.startswith("{{") else (text,):
        try:
            return isinstance(json.loads(one), dict)
        except ValueError:
            pass
    return False


def answers(binary, folder):
    path = folder / "says.gguf"
    q, kit = [user("go")], {"tools": KITS["two tools"]}
    plain_one, thinks = hermes(), qwen3(D.QWEN3)

    def asked(s, what, content, calls, finish, reason="", **more):
        for _ in range(2):
            status, r = s.chat(q, **{**kit, **more})
            c = r["choices"][0] if status == 200 else {}
            m = c.get("message", {})
            check(status == 200 and (m["content"] or "", m.get("reasoning_content", ""), bare(m.get("tool_calls", [])), c["finish_reason"]) == (content, reason, calls, finish)
                  and (m["content"] is None) == (bool(calls) and not content), what, (status, r))
        got = streamed(s.stream(q, **{**kit, **more}))
        check(got == (content, reason, calls, finish), f"{what}, in a stream", got)

    def decided(s, what):
        """A decision has the same prompt after any request, whatever keys of a chat it has."""
        body = {"state": "a", "questions": {"q": {"type": "choice", "instructions": "b", "criteria": {"yes": "", "no": ""}}}}
        ids = []
        for more in ({"tool_choice": "required"}, {"tool_choice": {"type": "function", "function": {"name": "now"}}}, {}):
            s.chat(q, **kit, max_tokens=1)
            status, raw = s.ask("POST", "/v1/systemone", {**body, **more})
            ids.append(s.ids())
            check(status == 200 and ids[-1][-1] != ID[TC], f"a decision {what}, {more}", (status, raw[:300]))
        check(ids[0] == ids[1] == ids[2], f"a decision {what}: the prompt", ids)

    dice = random.Random(129)
    cases = {       # the text of the call -> the call, or None: it is text
        '\n{"name": "get_weather", "arguments": {"city": "Ankara", "days": 3}}\n': made("get_weather", '{"city": "Ankara", "days": 3}'),
        '\n{"name": "now", "arguments": {}}\n': made("now", "{}"),
        '{"name":"now"}': made("now", "{}"),
        '\n{"name": "now", "arguments": null}\n': made("now", "{}"),
        '\n{"arguments": { "a" :"\\u0130 \\/ }{" ,"b":1.0}, "name": "n\\u00e9w \\"q\\""}\n': made('néw "q"', '{ "a" :"\\u0130 \\/ }{" ,"b":1.0}'),
        '\n{"name": "now", "arguments": "{\\"a\\": \\"\\\\u0041}\\"}"}\n': made("now", '{"a": "\\u0041}"}'),
        '\n{"name": "nobody", "arguments": {"dünya": "世界 🌊"}, "more": 1}\n': made("nobody", '{"dünya": "世界 🌊"}'),
        '\n{{"name": "now", "arguments": {"a": "}"}}\n': made("now", '{"a": "}"}'), '\n{{"name": "now", "arguments": {"a": 1}}}\n': made("now", '{"a": 1}'), '{{"name": "now"}': made("now", "{}"), '{{"name": "now", "arguments": {"a": 2}}} \n ': made("now", '{"a": 2}'),
        '{"name": "now", "arguments": "{\\"a\\":"}': None, '{"name": "now", "arguments": " {\\"a\\":1}"}': made("now", '{"a":1}'),
        '{{"name": "now", "arguments": {"a": 1}': None, '{{"name": "", "arguments": {}}} \n': None, '{{': None, '{{}}': None, '{{}': None, '{ {"name": "now"}}': None, '{{{"name": "now"}}}': None,
        '{"name": "now"}\x00 rest': None, '{"name": "now", "arguments": "{\\"a\\": 1}\\u0000 and more"}': None, '{"name": "now", "arguments": {"a": "\\u0000"}}': made("now", '{"a": "\\u0000"}'),
        '{{"name": "now"}}}}': None, '}': None, '{': None, '\n{"name": "now", "arguments": {"a": 1}\n': None, "": None, "\n": None, "now()": None, "[]": None, '{"name": "", "arguments": {}}': None, '{"name": 7}': None, '{"name": "now", "arguments": [1]}': None,
        '{"name": "now", "arguments": "x"}': None, '{"arguments": {}}': None, '{"name": "now"} {"name": "now"}': None, '[{"name": "now", "arguments": {}}]': None,
    }
    for text, wanted in cases.items():
        raw = text.encode()
        for cut in ([], [k for k in range(1, len(raw))][:60], sorted(dice.sample(range(1, max(len(raw), 2)), min(3, max(len(raw) - 1, 0))))):
            cut = [k for k in cut if k < len(raw)]
            parts = [raw[a:b] for a, b in zip([0, *cut], [*cut, len(raw)]) if b > a]
            write(path, plain_one, [TC, *parts, ETC])
            with Server(binary, path) as s:
                asked(s, f"a call: {text!r}, cut at {cut[:9]}", "" if wanted else f"<tool_call>{text}</tool_call>", [wanted] if wanted else [], "tool_calls" if wanted else "stop")
                if cut and wanted and len(cut) < 5:         # ended before its mark: whole it is a call, else it is text
                    for most in range(1, len(parts) + 2):
                        got = b"".join(parts[:most - 1]).decode("utf-8", "ignore")
                        is_one = most > 1 and is_whole(got)     # (the object may be whole before the mark)
                        asked(s, f"a call: {text!r}, {most} tokens", "" if is_one else f"<tool_call>{got}", [wanted] if is_one else [], "tool_calls" if is_one else "length", max_tokens=most)
    # Without tools the marks are text, and so they are for the next request; a request with tools between changes nothing.
    now = '\n{"name": "now", "arguments": {}}\n'
    write(path, plain_one, [b"Let me", b" look.\n", TC, now.encode(), ETC, b"\n", b" more"])
    with Server(binary, path) as s:         # (the first request of a server)
        r = s.chat(q, **kit, tool_choice="none")[1]["choices"][0]
        check(TC.decode() not in r["message"]["content"] and "tool_calls" not in r["message"], "tool_choice none in the first request: no call is opened", r)
    with Server(binary, path) as s:
        for _ in range(2):
            whole = f"Let me look.\n<tool_call>{now}</tool_call>\n more"
            r = s.chat(q)[1]["choices"][0]
            check(r["message"] == {"role": "assistant", "content": whole} and r["finish_reason"] == "stop", "without tools the marks are text", r)
            check(joined(s.stream(q)) == whole, "and in a stream")
            asked(s, "a text around a call", "Let me look.\n more", [made("now", "{}")], "tool_calls")
            asked(s, "only one call", "Let me look.\n", [made("now", "{}")], "tool_calls", parallel_tool_calls=False)
            asked(s, "more calls, if it likes", "Let me look.\n more", [made("now", "{}")], "tool_calls", parallel_tool_calls=True)
            asked(s, "more calls, if it likes (null)", "Let me look.\n more", [made("now", "{}")], "tool_calls", parallel_tool_calls=None)
            r = s.chat(q, **kit, tool_choice="none")[1]["choices"][0]
            check(TC.decode() not in r["message"]["content"] and "tool_calls" not in r["message"], "tool_choice none: no call is opened", r)
            for more in ({}, {"tools": []}):
                check(s.chat(q, tool_choice="none", **more)[1]["choices"][0]["message"]["content"] == whole, f"tool_choice none, {more}: without tools the marks are text")
            decided(s, "behind a request with tools")
            asked(s, "a stop string before a call", "Let me", [], "stop", stop=[" look"])
            asked(s, "a stop string is not looked for in a call", "Let me look.\n more", [made("now", "{}")], "tool_calls", stop=["arguments"])
        r = s.chat(q, **kit, response_format={"type": "json_object"}, max_tokens=30)[1]["choices"][0]
        check("tool_calls" not in r["message"] and "<tool_call>" not in (r["message"]["content"] or ""), "a JSON answer calls nothing", r)
    # The text of a call that is none is content, and a stop string in it counts.
    write(path, plain_one, [b"abE", TC, b"ND of", b" it", ETC, b"more"])
    with Server(binary, path) as s:
        asked(s, "a call that is none", "abE<tool_call>ND of it</tool_call>more", [], "stop", stop=["q"])
        for stop, content in (("END", "abE<tool_call>ND of it</tool_call>more"), ("E<", "ab"), ("l>N", "abE<tool_cal"), ("it</", "abE<tool_call>ND of "), ("of it", "abE<tool_call>ND "), (">m", "abE<tool_call>ND of it</tool_call")):
            asked(s, f"a call that is none, with the stop string {stop}", content, [], "stop", stop=["zz", stop])
        asked(s, "a call that is none and is cut", "abE<tool_call>ND", [], "stop", stop=[" of"], max_tokens=3)
    # A call that is opened inside another: what stood there is a call, or text.
    one, seen = made("now", "{}"), "<tool_call>look."
    write(path, plain_one, [TC, now.encode()], again=True)
    with Server(binary, path) as s:
        for most, n in ((2, 1), (4, 2), (6, 3), (40, 20)):
            asked(s, f"{n} calls, none of them closed", "", [one] * n, "tool_calls", max_tokens=most)
        asked(s, "a call that is opened behind one that is not closed, and the end", "<tool_call>", [one], "tool_calls", max_tokens=3)
        asked(s, "one call where more would come, none of them closed", "", [one], "tool_calls", max_tokens=40, parallel_tool_calls=False)
    write(path, plain_one, [TC, b"look."], again=True)
    with Server(binary, path) as s:
        for most, content in ((1, "<tool_call>"), (2, seen), (3, seen + "<tool_call>"), (4, seen * 2), (7, seen * 3 + "<tool_call>")):
            asked(s, f"calls that are none and not closed, {most} tokens", content, [], "length", max_tokens=most)
        asked(s, "the same, where one call is allowed", seen * 2, [], "length", max_tokens=4, parallel_tool_calls=False)
        for stop, content in (("_call", "<tool"), ("look.<", "<tool_call>"), (">l", "<tool_call"), (".<tool_call>look.<", "<tool_call>look")):
            asked(s, f"the same, with the stop string {stop}", content, [], "stop", stop=["zz", stop], max_tokens=40)
    write(path, plain_one, [TC], again=True)
    with Server(binary, path) as s:
        asked(s, "nothing but opened calls", "<tool_call>" * 5, [], "length", max_tokens=5)
    write(path, plain_one, [TC, now.encode(), ETC, b"so"], starts=(b":",))
    with Server(binary, path) as s:
        asked(s, "a call of its own in the one that the prompt opened", '<tool_call>\n{"name": "f", "arguments":so', [one], "tool_calls", tool_choice={"type": "function", "function": {"name": "f"}})
    # A text of arguments behind a longer one, which leaves nothing in it.
    write(path, plain_one, [TC, b'{"name": "a", "arguments": "{\\"long\\": \\"' + b"x" * 40 + b'\\"}"}', ETC, b".", b'{"name": "b", "arguments": "{}"}'], again=True)
    with Server(binary, path) as s:
        r = s.chat(q, **kit, max_tokens=3)[1]["choices"][0]["message"]
        check(bare(r["tool_calls"]) == [made("a", '{"long": "' + "x" * 40 + '"}')], "arguments that are a text", r)
    # Many calls.
    write(path, plain_one, [TC, now.encode(), ETC, b"\n"], again=True)
    with Server(binary, path) as s:
        for most, n in ((3, 1), (4, 1), (7, 2), (11, 3), (40, 10)):
            asked(s, f"{n} calls", "", [made("now", "{}")] * n, "tool_calls", max_tokens=most)
        asked(s, "one call where more would come", "", [made("now", "{}")], "tool_calls", max_tokens=40, parallel_tool_calls=False)
        asked(s, "a call that is cut behind another", "<tool_call>", [made("now", "{}")], "tool_calls", max_tokens=5)
    write(path, plain_one, [TC, now.encode(), ETC, b"\n", b"\n<", b"tool_call>"])
    with Server(binary, path) as s:
        asked(s, "white space behind a call is left out, letters are text", "\n<tool_call>", [made("now", "{}")], "tool_calls")
    # Reasoning before a call, and a call that ends it.
    for tokens, reason, content in (([b"<think>", b"\n", b"hm", b"\n", b"</think>", b"\n\n", TC, now.encode(), ETC], "hm", ""), ([b"<think>", b"hm", TC, now.encode(), ETC], "hm", ""),
                                    ([b"<think>", b"hm", b"</think>", b"\n\n", b"So:", TC, now.encode(), ETC], "hm", "So:")):
        write(path, thinks, tokens)
        with Server(binary, path) as s:
            asked(s, f"reasoning before a call: {tokens}", content, [made("now", "{}")], "tool_calls", reason, enable_thinking=True)
    # A call that must be made: the prompt opens it, for a named function up to its arguments.
    write(path, plain_one, [b" {", b'"a": 1}', b"}", b"\n", ETC, b"so"], starts=(b"\n", b":", TC))
    named = {"type": "function", "function": {"name": "né\"w"}}
    with Server(binary, path) as s:
        asked(s, "a function that must be called", "so", [made('né"w', '{"a": 1}')], "tool_calls", tool_choice=named)
        at = D.text_of(type("", (), {"names": D.TOKENS}), s.ids()).decode()
        check(at.endswith('<|im_start|>assistant\n<tool_call>\n{"name": "né\\"w", "arguments":') and s.ids().count(ID[TC]) == 3, "the prompt opens the call", at[-90:])
        r = s.chat(q, **kit, tool_choice="required")[1]["choices"][0]
        check(r["message"]["content"] == '<tool_call> {"a": 1}}\n</tool_call>so' and s.ids()[-1] == ID[TC], "a call that must be made, and is none", r)
        for n in (28, 197, 198):                # (199 letters with the quotes are the longest that is opened)
            s.chat(q, **kit, tool_choice={"type": "function", "function": {"name": "x" * n}}, max_tokens=1)
            at = D.text_of(type("", (), {"names": D.TOKENS}), s.ids()).decode()
            check(at.endswith("<tool_call>\n{\"name\": \"" + "x" * n + "\", \"arguments\":" if n < 198 else "<tool_call>"), f"a named function of {n} letters", at[-240:])
        for choice in ({"type": "function"}, {"type": "function", "function": {}}, {"type": "function", "function": {"name": 7}}, {"type": "function", "function": {"name": "x" * 300}}):
            s.chat(q, **kit, tool_choice=choice, max_tokens=1)
            decided(s, f"behind a call that must be made, {str(choice)[:60]}")
            s.chat(q, **kit, tool_choice=choice, max_tokens=1)
            check(s.ids()[-1] == ID[TC], f"a named function without a name: {str(choice)[:60]}", s.ids()[-9:])
        for choice in ("required", named):
            r = s.chat(q, tool_choice=choice, max_tokens=1)
            check(r[0] == 200 and s.ids()[-1] != ID[TC] and ID[TC] not in s.ids()[-20:], "without tools nothing is forced", s.ids()[-9:])
    write(path, plain_one, [now.encode(), ETC], starts=(TC, b"\n"))
    with Server(binary, path) as s:
        asked(s, "a call that must be made", "", [made("now", "{}")], "tool_calls", tool_choice="required")
        long = [user("x" * 1000)]
        used = s.chat(long, **kit, tool_choice="required", max_tokens=1)[1]["usage"]["prompt_tokens"]
        for room, status in ((1, 200), (0, 400)):
            have, r = s.chat([user("x" * (1000 + 2048 - room - used))], **kit, tool_choice="required", max_tokens=1)
            check(have == status, f"a call that must be made in a context with room for {room}", (have, r))
    for template, tail in ((qwen3(D.QWEN3), "<think>\n\n</think>\n\n<tool_call>"), (qwen3(D.QWEN3O), "<think>\n\n</think>\n\n<tool_call>")):
        write(path, template, [now.encode(), ETC], starts=(TC,))
        with Server(binary, path) as s:
            asked(s, "a call that must be made has no reasoning", "", [made("now", "{}")], "tool_calls", tool_choice="required", enable_thinking=True)
            check(D.text_of(type("", (), {"names": D.TOKENS}), s.ids()).decode().endswith(tail), "and the prompt closes it", s.ids()[-9:])
    write(path, qwen3(D.QWEN3O), [b"hm", b"</think>", b"\n\n", b"Ok"])
    with Server(binary, path) as s:
        for more in ({}, {"tool_choice": "required"}):
            r = s.chat(q, **more, enable_thinking=True)[1]["choices"][0]["message"]
            check((r.get("reasoning_content"), r["content"]) == ("hm", "Ok"), f"without tools it reasons, {more}", r)


def xml(name, *parameters):
    return f"\n<function={name}>\n" + "".join(f"<parameter={k}>\n{v}\n</parameter>\n" for k, v in parameters) + "</function>\n"


def asked(s, q, what, content, calls, finish, reason="", **more):
    """The answer in one document, twice, and in a stream."""
    for _ in range(2):
        status, r = s.chat(q, **more)
        c = r["choices"][0] if status == 200 else {}
        m = c.get("message", {})
        check(status == 200 and (m["content"] or "", m.get("reasoning_content", ""), bare(m.get("tool_calls", [])), c["finish_reason"]) == (content, reason, calls, finish)
              and (m["content"] is None) == (bool(calls) and not content), what, (status, r))
    got = streamed(s.stream(q, **more))
    check(got == (content, reason, calls, finish), f"{what}, in a stream", got)


class Ends(Exception):
    pass


def begins(text, tools):
    """Is this text of a call one that the tools allow, or the beginning of one?  The grammar of the calls in XML said once
    more: a required parameter once, before the others, a text to the first "\\n</parameter>\\n", a number."""
    at = 0

    def one_of(*words):
        nonlocal at
        for w in words:
            if text.startswith(w, at):
                at += len(w)
                return w
        if any(w.startswith(text[at:]) for w in words):
            raise Ends
        return None
    try:
        f = one_of(*(f"\n<function={t['function']['name']}>\n" for t in tools))
        if not f:
            return False
        about = next(t["function"]["parameters"] for t in tools if f"={t['function']['name']}>" in f)
        kinds, given = about["properties"], set()
        while True:
            missing = [k for k in about.get("required", []) if k not in given]
            k = one_of(*(f"<parameter={k}>\n" for k in missing or kinds if missing or k not in about.get("required", [])), *([] if missing else ["</function>\n"]))
            if not k:
                return False
            if k == "</function>\n":
                return at == len(text)
            k = k[11:-2]
            given.add(k)
            end = text.find("\n</parameter>\n", at)
            value = text[at:] if end < 0 else text[at:end]
            if kinds[k]["type"] != "string" and not re.fullmatch(r"\s*-?\d+(\.\d+)?([eE][-+]?\d+)?\s*" if end >= 0 else r"\s*-?[-+.eE\d]*\s*(<[/a-z]*>?)?", value):
                return False
            if end < 0:
                return True
            at = end + 14
    except Ends:
        return True


def written(binary, folder, form):
    """The answers of the forms whose calls are the big model's: under the grammar of the tools of the request."""
    path, dice = folder / "writes.gguf", random.Random(130)
    q, kit = [user("go")], {"tools": KITS["two tools"]}
    here = (b"\n", b"\n\n", b"</think>")
    now = xml("now").encode()
    made_now = made("now", "{}")
    cases = {
        xml("get_weather", ("city", "Ankara"), ("days", "3")): made("get_weather", '{"city":"Ankara","days":3}'),
        xml("get_weather", ("city", " İzmir <&> \"x\"\n</para\\ 🌊\n")): made("get_weather", json.dumps({"city": " İzmir <&> \"x\"\n</para\\ 🌊\n"}, ensure_ascii=False, separators=(",", ":"))),
        xml("get_weather", ("city", "")): made("get_weather", '{"city":""}'),
        xml("get_weather", ("city", "12"), ("days", "-4")): made("get_weather", '{"city":"12","days":-4}'),
        xml("now"): made_now,
        # The marks of the form in a text are text, but for the one that ends it.
        **{xml("get_weather", ("city", v)): made("get_weather", json.dumps({"city": v}, separators=(",", ":")))
           for v in ("a</parameter>b", "</parameter>", "<p></parameter><parameter=evil>\n1</parameter>z", "how to: <function=x></function>", "</parameter></function>\n")},
    }
    assert all(begins(text[:n], KITS["two tools"]) for text in cases for n in range(len(text) + 1))
    template = TOOLED[form].template
    for text, wanted in cases.items():
        raw = text.encode()
        for cut in ([], [k for k in range(1, len(raw))][:90], sorted(dice.sample(range(1, len(raw)), 3))):
            parts = [raw[a:b] for a, b in zip([0, *cut], [*cut, len(raw)])]
            write(path, template, [TC, *parts, ETC], starts=here)
            with Server(binary, path) as s:
                asked(s, q, f"{form}: {text!r}, cut at {cut[:9]}", "", [wanted], "tool_calls", **kit)
                if cut and len(cut) < 5:
                    for most in range(1, len(parts) + 2):
                        got = b"".join(parts[:most - 1]).decode("utf-8", "ignore")
                        is_one = sum(map(len, parts[:most - 1])) >= len(raw) - 1        # (all but its last line feed)
                        asked(s, q, f"{form}: {text!r}, {most} tokens", "" if is_one else f"<tool_call>{got}", [wanted] if is_one else [], "tool_calls" if is_one else "length", max_tokens=most, **kit)
    # What the grammar does not let through: no other name, no call without what it must have, nothing behind a call.
    # White space behind a value that is no text: 32 bytes at most, and the last of them must be a line feed.
    for blanks in (" " * 31 + "\n", " " * 32 + "\n", " " * 40):
        write(path, template, [TC, b"\n<function=get_weather>\n<parameter=city>\na\n</parameter>\n<parameter=days>\n5", *[c.encode() for c in blanks], b"</parameter>\n</function>\n", ETC], starts=here)
        with Server(binary, path) as s:
            r = s.chat(q, max_tokens=80, **kit)[1]["choices"][0]
            ok = "\0" not in (r["message"]["content"] or "") and (len(blanks) > 32 or [json.loads(x["function"]["arguments"]) for x in r["message"].get("tool_calls", [])] == [{"city": "a", "days": 5}])
            check(ok, f"{form}: {len(blanks)} blanks behind a number", r)
    # An answer that max_tokens ended is the beginning of a call that may be.
    for text in (xml("now", ("tz", "UTC")), xml("get_weather", ("city", "a"), ("city", "b")), xml("get_weather", ("city", "a"), ("evil", "b")), xml("nobody"), xml("get_weather"), xml("get_weather", ("days", "3")), xml("get_weather", ("town", "a")), xml("get_weather", ("city", "a"), ("days", "b")), '\n{"name": "now", "arguments": {}}\n', "x"):
        write(path, template, [TC, *[c.encode() for c in re.findall(r"\w+|\W+", text)], ETC, b"more"], starts=here)
        with Server(binary, path) as s:
            for choice in ("auto", "required", {"type": "function", "function": {"name": "get_weather"}}):
                status, r = s.chat(q, max_tokens=60, tool_choice=choice, **kit)
                c = r["choices"][0]
                said_so = c["message"]["content"] or ""
                ok = status == 200 and c["finish_reason"] in ("length", "tool_calls") and "more" not in said_so
                if ok and said_so:
                    ok = c["finish_reason"] == "length" and said_so.startswith("<tool_call>") and begins(said_so.removeprefix("<tool_call>"), KITS["two tools"])
                for one in c["message"].get("tool_calls", []) if ok else ():
                    f, a = one["function"]["name"], json.loads(one["function"]["arguments"])
                    ok = f == "now" and not a and not isinstance(choice, dict) or f == "get_weather" and isinstance(a.pop("city", None), str) and isinstance(a.pop("days", 1), (int, float)) and not a
                check(ok, f"{form}: a call that is not allowed: {text!r}, tool_choice {choice}", r)
    write(path, template, [b"Let me", b" look.\n", TC, now, ETC, b"\n"], starts=here)
    with Server(binary, path) as s:
        for _ in range(2):
            whole = f"Let me look.\n<tool_call>{now.decode()}</tool_call>\n"
            r = s.chat(q)[1]["choices"][0]
            check(r["message"] == {"role": "assistant", "content": whole} and r["finish_reason"] == "stop", f"{form}: without tools the marks are text", r)
            asked(s, q, f"{form}: a text before a call", "Let me look.\n", [made_now], "tool_calls", **kit)
            asked(s, q, f"{form}: only one call", "Let me look.\n", [made_now], "tool_calls", parallel_tool_calls=False, **kit)
            asked(s, q, f"{form}: a stop string before a call", "Let me", [], "stop", stop=[" look"], **kit)
            asked(s, q, f"{form}: a stop string is not looked for in a call", "Let me look.\n", [made_now], "tool_calls", stop=["function"], **kit)
            r = s.chat(q, **kit, tool_choice="none")[1]["choices"][0]
            check("<tool_call>" not in r["message"]["content"] and "tool_calls" not in r["message"], f"{form}: tool_choice none: no call is opened", r)
        r = s.chat(q, **kit, response_format={"type": "json_object"}, max_tokens=30)[1]["choices"][0]
        check("tool_calls" not in r["message"] and "<tool_call>" not in (r["message"]["content"] or ""), f"{form}: a JSON answer calls nothing", r)
    write(path, template, [TC, now, ETC, b"\n"], again=True, starts=here)
    with Server(binary, path) as s:
        for most, n in ((3, 1), (4, 1), (7, 2), (11, 3), (40, 10)):
            asked(s, q, f"{form}: {n} calls", "", [made_now] * n, "tool_calls", max_tokens=most, **kit)
            asked(s, q, f"{form}: {n} calls, with the sampler", "", [made_now] * n, "tool_calls", max_tokens=most, temperature=0.01, top_k=40, **kit)
            asked(s, q, f"{form}: one call of {n}", "", [made_now], "tool_calls", max_tokens=most, parallel_tool_calls=False, **kit)
        asked(s, q, f"{form}: a call that is cut behind another", "<tool_call>", [made_now], "tool_calls", max_tokens=5, **kit)
    for tokens, reason, content in (([b"hm", b"\n", b"</think>", b"\n\n", TC, now, ETC], "hm", ""), ([b"hm", TC, now, ETC], "hm", ""), ([b"hm", b"</think>", b"\n\n", b"So:", TC, now, ETC], "hm", "So:")):
        write(path, template, tokens, starts=(b"\n",))
        with Server(binary, path) as s:
            asked(s, q, f"{form}: reasoning before a call: {tokens}", content, [made_now], "tool_calls", reason, enable_thinking=True, **kit)
    # A call that must be made.
    write(path, template, [b"<parameter=city>", b"\na\n</parameter>\n", b"</function>\n", ETC], starts=(b"\n",))
    with Server(binary, path) as s:
        asked(s, q, f"{form}: a function that must be called", "", [made("get_weather", '{"city":"a"}')], "tool_calls", tool_choice={"type": "function", "function": {"name": "get_weather"}}, **kit)
        at = D.text_of(type("", (), {"names": D.TOKENS}), s.ids()).decode()
        check(at.endswith("</think>" + ("" if form == "Granite 4.2" else "\n\n") + "<tool_call>\n<function=get_weather>\n"), f"{form}: the prompt opens the call", at[-90:])
    write(path, template, [now, ETC], starts=(TC, b"\n"))
    with Server(binary, path) as s:
        for more in ({}, {"enable_thinking": True}):
            asked(s, q, f"{form}: a call that must be made", "", [made_now], "tool_calls", tool_choice="required", **more, **kit)
    # Marks, here at the lowest ids of a vocabulary, are none in a call, whatever the model likes: those of the kinds 3 and 4,
    # and one that ends an answer and has the kind of a text.
    for mark in (b"<think>", b"<|start_header_id|>", b"<|fim_pad|>", b"<|im_end|>"):
        write(path, template, [TC, b"\n<function=get_weather>\n<parameter=city>\n", mark, b"after"][:3 if mark == b"<|im_end|>" else 4], starts=here, kinds={b"<|im_end|>": 1} if mark == b"<|im_end|>" else {})
        with Server(binary, path) as s:
            r = s.chat(q, max_tokens=12, **kit)[1]["choices"][0]
            check(r["finish_reason"] == "length" and mark.decode() not in json.dumps(r) and "after" not in json.dumps(r), f"{form}: no mark in a call: {mark}", r)
    write(path, template, [TC, b"\n<function=get_weather>\n<parameter=city>\n<s>old", b"</s>", b" new"], starts=here)     # (dm_ends knows this one by its name)
    with Server(binary, path) as s:
        r = s.chat(q, max_tokens=12, **kit)[1]["choices"][0]
        check(r["finish_reason"] == "length" and "</s>" not in json.dumps(r), f"{form}: no end in a call", r)
    write(path, template, [TC, now, ETC], starts=here, kinds={b"<|im_end|>": 1})
    with Server(binary, path) as s:
        r = s.chat(q, **kit)[1]
        check(bare(r["choices"][0]["message"].get("tool_calls", [])) == [made_now] and r["usage"]["completion_tokens"] <= 4, f"{form}: an end of the kind of a text", r)
    # Names that the request writes with escapes, and values for them that are no text if one does not find them.
    odd = [function("yaz", **{"şehir": {"type": "string"}, 'q"q\\': {"type": "string"}, "n": {"type": "integer"}})]
    write(path, template, [TC, xml("yaz", ("şehir", "12"), ('q"q\\', "true"), ("n", "7")).encode(), ETC], starts=here)
    with Server(binary, path) as s:
        asked(s, q, f"{form}: names with escapes", "", [made("yaz", '{"şehir":"12","q\\"q\\\\":"true","n":7}')], "tool_calls", tools=odd)
    # A list that does not fit the grammar: the server says so, and the calls are read as they come.
    many = [function("much", **{f"p{i}": {"type": "string"} for i in range(70)})]
    for text, wanted in ((xml("nobody", ("a", "x")), made("nobody", '{"a":"x"}')), ("\n<function=>\n</function>\n", None), ("<function=f</function>", None), ("<function=f>/function>", None)):
        write(path, template, [TC, text.encode(), ETC], starts=here, context=8192)
        with Server(binary, path) as s:
            asked(s, q, f"{form}: a list that does not fit: {text!r}", "" if wanted else f"<tool_call>{text}</tool_call>", [wanted] if wanted else [], "tool_calls" if wanted else "stop", tools=many)
            check(b"does not fit" in s.said(), f"{form}: the server says that the list does not fit", s.said()[-300:])


def kept(binary, folder):
    """The next request with the call and what the tool gave goes on where the answer ended."""
    path = folder / "kept.gguf"
    write(path, hermes(), [TC, b'\n{"name": "now", "arguments": {}}\n', ETC])
    with Server(binary, path) as s:
        q, kit = [user("go " * 50)], {"tools": KITS["two tools"]}
        r = s.chat(q, **kit)[1]
        m = r["choices"][0]["message"]
        again = s.chat([*q, m, tool("20", m["tool_calls"][0]["id"])], **kit)[1]["usage"]
        check(again["prompt_tokens_details"]["cached_tokens"] >= r["usage"]["prompt_tokens"] - 4, "a call goes on in its conversation", (r["usage"], again))


def refusals(binary, folder):
    """No tools without the form, and none without the marks as tokens."""
    q, kit = [user("a")], {"tools": KITS["one tool"]}
    path = folder / "none.gguf"
    names = [{TC: b"<|unused_1|>"}.get(t, t) for t in D.TOKENS]
    kinds = model("qwen2", hermes(), b"<|im_end|>", bias="qkv", bos=False)
    kinds.keys["tokenizer.ggml.token_type"] = (dc.ARR, np.array([1] * D.FIRST + [1 if t == ETC else 3 for t in MARKS], dtype=np.int32))
    no_kinds = model("qwen2", hermes(), b"<|im_end|>", bias="qkv", bos=False)
    no_kinds.keys.pop("tokenizer.ggml.token_type", None)
    for what, m in (("no kinds of tokens", no_kinds), ("another form", model("qwen2", D.CHATML, b"<|im_end|>", bias="qkv", bos=False)), ("no such token", model("qwen2", hermes(), b"<|im_end|>", bias="qkv", bos=False, tokens=names)),
                    ("a token that is no mark", kinds)):
        m.write(path)
        with Server(binary, path) as s:
            for body in ({"messages": q, **kit}, {"messages": q, **kit, "tool_choice": "required"}, {"messages": [*q, said("", tool_calls=[call("f", "{}")])]}, {"messages": [*q, tool("x")]}):
                status, r = s.chat(**{"max_tokens": 1, **body})
                check(status == 400 and ("tools" in r["error"]["message"] or "role" in r["error"]["message"]), f"{what}: refused", (status, r))
            check(s.chat(q, max_tokens=1, **kit, tool_choice="none")[0] == 200, f"{what}: tools that must not be used")


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    binary = os.path.abspath(sys.argv[1])
    with tempfile.TemporaryDirectory() as folder:
        folder = Path(folder)
        c, b, n = D.side_by_side([*((prompts, binary, folder, form) for form in TOOLED), (answers, binary, folder), (written, binary, folder, "Qwen3.5"), (written, binary, folder, "Granite 4.2"), (kept, binary, folder), (refusals, binary, folder)])
    if b:
        sys.exit(f"T-DNTOOL: {b} of {c} checks failed")
    print(f"T-DNTOOL: {c} checks passed: {n} prompts of {len(TOOLED)} templates with tools as jinja2 writes them, calls in answers and streams, calls that must be made, what is refused")


if __name__ == "__main__":
    main()
