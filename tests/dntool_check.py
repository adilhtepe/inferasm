#!/usr/bin/env python3
"""T-DNTOOL: tools with the small models (src/zztool.s, src/zzcall.s, docs/decisions.md D129 to D133, D137, D147, D149, D151): the form of
Qwen2.5 and Qwen3, Granite 4's, Llama 3.1's and 3.2's (src/zzllama.s), the three of Mistral's (src/zzmtool.s), and the three whose calls are those of the big model, Qwen3.5's, Granite 4.2's and
Qwen3-Coder's (src/zzcoder.s); and plain templates (src/zzplain.s) whose calls are Qwen3's, Llama 3's, Qwen3.5's,
MiMo's or MiniCPM5's (src/zzxcall.s).

    python3 tests/dntool_check.py ./inferasm

1. The prompt of conversations with tools, calls and what the tools gave, against jinja2 with the
   template: the text, and its tokens, with a vocabulary that has <tool_response> and one that has not.
2. Answers that a small model is made to say (spoken() here): the calls that a client
   gets, in one document and in a stream, also cut by max_tokens, and what is no call after all; and
   that the grammar of the tools holds the calls, whatever the model likes.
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
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import dense_check as dc
import dnchat_check as D
import schema_check
from spm_check import characters
from dnchat_check import ID, MARKS, Server, check, joined, model, said, system, user

KNOWN = True        # False: jinja_serve_check.py hides the templates from the server, which runs them then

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
FREE = {"type": "function", "function": {"name": "a \"b\""}}       # with such a name the calls are held to nothing
ODD_TOOL = {"type": "function", "function": {"name": "f", "description": 'say "x"\n', "return": {"type": "string"}, "none": None}, "more": 1}      # what the templates of Mistral treat each in its way
KITS = {"no tools": None, "one tool": [WEATHER], "two tools": [WEATHER, NOW], "four tools": [NOW, later(True), WEATHER, later(False)]}
# What Qwen3-Coder's templates show of a schema: they write it out key by key, and what is no text as Python's str() does.
QUOTED = ["it's", 'say "x"', "it's \"x\"", "\n\r\t\\ \x01\x7f", "\x80\x85\xa0\xad\xae \u200b\u2010\u2028\u1680\u202f\u2030\u205f\u3000\ue000\ufeff\ufffd ş🌊", "",
          "\u0915\u0916 \u0e01", "\u200c\u200d\u200e\u200f\u2060\u2066a\u2069\u206f\uf8ff\uf900", "\x01" * 8, "\x7f" * 6, "\x1f"]     # (what grows most is moved up before it is written)
KINDS_OF = function("every_kind", path={"type": "string", "description": " a \"path\" \n", "default": "it's", "examples": QUOTED},
                    mode={"type": ["string", "null"], "enum": ["a`b", "c d", 3, None, 1.5, True, ["it's"], {"k": "v"}], "default": None, "x-kind of-key": True, "$comment": [False, {"a'b": [1, {}]}]},
                    opts={"type": "object", "properties": {"x": {"type": "number"}}, "required": ["x"], "additionalProperties": False, "description": None},
                    nothing={}, listed={"type": None, "enum": [], "required": [], "items": {"$ref": "#/$defs/d"}, "name": "n", "description": ""}, **{"a \"b\" <c>": {"type": "integer", "minimum": -1}},
                    usual={"title": "T", "format": "date", "pattern": "^a$", "anyOf": [{"type": "string"}, {"type": "null"}], "$ref": "#/$defs/d", "minLength": 1, "maxItems": 2, "const": 1, "nullable": True, "strict": False, "x.y/z": 1})
KINDS_OF["function"] |= {"title": "F", "cache_control": {"type": "ephemeral"}, "strict": False, "return": {"type": "array", "items": ["ş", "'"]}, "description": " \n It does\nevery kind. "}
KINDS_OF["function"]["parameters"] = {"$schema": "http://json-schema.org/draft-07/schema#", "title": "P", **KINDS_OF["function"]["parameters"], "definitions": {}, "additionalProperties": False, "$defs": {"d": {"type": "string"}}, "x list": ["a", 'b"', None], "description": "all \n"}
SCHEMAS = {"every kind of schema": [KINDS_OF, NOW, function("quiet") | {"function": {"name": "quiet", "description": None, "return": ["a text"], "parameters": {"type": "object", "properties": {}, "required": []}}}]}
# What is no object has no keys, though the document goes on behind it.  Qwen's own templates show such a tool as shown()
# says; Unsloth's and the short ones here fail.
NO_FUNCTIONS = {"functions that are none": [{"function": "", "description": "abc"}, {"function": ["x", "y"], "type": "function"}, {"function": "name", ",": {":": 1}}, NOW],
                "odd functions": [{"type": "function", "name": "bare", "description": "e", "parameters": {"type": "object", "properties": {}}}, {"type": "function", "function": {"name": "alone", "description": "d"}},
                                  {"function": {"name": "f", "parameters": {"properties": ["a"]}}}, {"function": {"name": "g", "parameters": {"properties": {"a": ["x"], "b": "y", "c": {"type": "string"}}}}},
                                  {"function": {"name": "h", "parameters": ["a"]}}]}
NO_NAME = {"a function without a name": [{"type": "function", "function": {"description": "d", "parameters": {"type": "object", "properties": {}}}}, NOW]}


def shown(t):
    """The tool that the short templates show as Qwen's own show t."""
    a = lambda x: x if isinstance(x, dict) else {}
    f = a(t.get("function", t))
    p = a(f.get("parameters"))
    return {"function": {**f, "parameters": {**p, "properties": {k: a(v) for k, v in a(p.get("properties")).items()}}}}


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
    "a result behind the system text": [system("s"), tool("1"), user("a")],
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
    "each sign in a value of its own": [user("a"), said("", tool_calls=[call("f", {"a": "a<b", "b": "a&b", "c": "a\nb", "d": "<", "e": "&b", "f": "\n", "g": "a>'b\" ]]"})]), tool("1"), user("b")],
    "white space around everything": [user("a"), said(" \n x\n ", reasoning_content=" \n r ", tool_calls=[call("now", "{}"), call("now", "{}")]), tool(" \n1\t"), tool("\n"), user(" b\n")],
    "marks of the reasoning in the text of a call": [user("a"), said("x<think>y", tool_calls=[call("now", "{}")]), tool("1"), said("x</think>y</think> z", tool_calls=[call("now", "{}")]), tool("2"), user("b"),
                                                     said(" <think>y", tool_calls=[call("now", "{}")]), tool("3"), said("x</think>", tool_calls=[call("now", "{}")]), tool("4")],
    "a user between": [user("a"), said("", tool_calls=[call("now", "{}")]), tool("1"), user("b"), tool("2"), said("c"), user("d")],
}


IT, GAVE = said("", tool_calls=[call("now", "{}")]), tool("1")
TURNS = {           # for Mistral's: the places of the tools (many templates of others refuse some of these)
    "an answer, then a call": [user("a"), said("b"), IT, GAVE], "an answer, a question, then a call": [user("a"), said("b"), user("c"), IT, GAVE], "two questions, then a call": [user("a"), said("b"), user("c"), user("d"), IT, GAVE],
    "calls before and behind an answer": [user("a"), IT, GAVE, said("b"), user("c"), IT, GAVE], "it ends with an answer": [user("a"), said("b"), user("c"), said("d")],
    "an answer first": [said("hi"), user("a")], "a system text and an answer first": [system("s"), said("hi"), user("a"), IT, GAVE], "an answer first, then a call": [said("hi"), IT, GAVE], "an answer first, two questions, then a call": [said("hi"), user("a"), user("b"), IT, GAVE], "an answer first and last": [said("hi"), user("a"), said("b")],
    "an answer alone": [said("hi")], "a system text and an answer": [system("s"), said("hi")], "an answer first, a system text last": [said("hi"), user("a"), said("b"), system("s")], "a call first": [IT, GAVE, user("a")], "an answer and no question": [GAVE, said("b"), IT, GAVE], "a system text, an answer and no question": [system("s"), GAVE, said("b"), GAVE], "a call first, behind a system text": [system("s"), IT, GAVE, user("a")],
}
LONG_ID = {"a longer id": [user("a"), said("", tool_calls=[call("now", "{}", "call_ab12CD34ef")]), tool("1", "call_ab12CD34ef"), said("b"), user("c")]}


def nine(talks):
    """The conversations with ids of nine characters, as the templates of Mistral ask for them."""
    talks = json.loads(json.dumps(talks))
    for messages in talks.values():
        for m in messages:
            for x, key in [(m, "tool_call_id"), *((c, "id") for c in m.get("tool_calls") or [])]:
                if key in x:
                    x[key] = (x[key] + "00000000")[:9]
    return talks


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
EACH = "{%- for k, v in c.function.arguments|items %}{{- 'BEFORE' + k + 'BEHIND' + VALUE + 'END' }}{%- endfor %}"
JSON_VALUE = "(v if v is string else v | tojson)"
MIMO_CALLS = ("{%- for c in message.tool_calls or [] %}{{- '<tool_call><function=' + c.function.name + '>' }}"
              + EACH.replace("BEFORE", "<parameter=").replace("BEHIND", ">").replace("VALUE", JSON_VALUE).replace("END", "</parameter>") + "{{- '</function></tool_call>' }}{%- endfor %}")
CPM_CALLS = ("{%- for c in message.tool_calls or [] %}{%- if not loop.first or content %}{{- '\\n' }}{%- endif %}{{- '<function name=\"' + c.function.name + '\">' }}"
             + EACH.replace("BEFORE", '<param name="').replace("BEHIND", '">').replace("VALUE", "('<![CDATA[' + v + ']]>' if v is string and ('<' in v or '&' in v or '\\n' in v) else v | string)").replace("END", "</param>") + "{{- '</function>' }}{%- endfor %}")
LINE_CALLS = ("{%- for c in message.tool_calls or [] %}{%- if not loop.first or content %}{{- '\\n' if not loop.first else '\\n\\n' }}{%- endif %}{{- '<tool_call>\\n<function=' + c.function.name + '>\\n' }}"
              + EACH.replace("BEFORE", "<parameter=").replace("BEHIND", ">\\n").replace("VALUE", JSON_VALUE).replace("END", "\\n</parameter>\\n") + "{{- '</function>\\n</tool_call>' }}{%- endfor %}")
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


def coder(way, own="You are Qwen, a helpful AI assistant that can interact with a computer to solve tasks."):
    """Qwen3-Coder's: way is dh_way of src/zzcoder.s; own: the system text that stands there with tools alone."""
    show = "(v | tojson if v is mapping%s else v | string)" % (" or (v is sequence and v is not string)" if way == 3 else "")
    key = "k | replace('-', '_') | replace(' ', '_') | replace('$', '')" if way == 1 else "k"
    def rest(of, *but):
        return r"{%- for k, v in OF|items if k not in BUT %}{%- set k = KEY %}{{- '\n<' ~ k ~ '>' ~ SHOW ~ '</' ~ k ~ '>' }}{%- endfor %}".replace("OF", of).replace("BUT", repr(list(but))).replace("KEY", key).replace("SHOW", show)
    def names(of, tag):
        return (r"{%- if OF %}{{- '\n<TAG>[' }}{%- for x in OF %}{{- ', ' if not loop.first else '' }}{{- '`' ~ x ~ '`' if x is string else x | string }}{%- endfor %}{{- ']</TAG>' }}{%- endif %}"
                .replace("OF", of).replace("TAG", tag))
    about = r"{%- if OF.description is defined %}{{- '\n<description>' ~ (OF.description | trim) ~ '</description>' }}{%- endif %}"
    parameter = (names("p.enum", "enum") + rest("p", "type", "description", "enum", "required") + names("p.required", "required")) if way < 2 else rest("p", "name", "type", "description")
    behind = names("f.parameters.required", "required") if way < 2 else rest("f.parameters", "type", "properties")
    last = r"{%- if f.return is defined %}{%- set v = f.return %}{{- '\n<return>' ~ SHOW ~ '</return>' }}{%- endif %}".replace("SHOW", show) if way < 2 else rest("f", "type", "name", "description", "parameters")
    return (r"""{%- set first = messages[0].role == 'system' %}{%- if first or tools %}{{- '<|im_start|>system\n' + (messages[0].content if first else 'DEFAULT') }}{%- endif %}
{%- if tools %}{{- '\n\nHEAD' }}{%- for t in tools %}{%- set f = t.function %}{{- '\n<function>\n<name>' ~ f.name ~ '</name>' }}ABOUT{{- '\n<parameters>' }}
{%- for name, p in f.parameters.properties|items %}{{- '\n<parameter>\n<name>' ~ name ~ '</name>' }}{%- if p.type is defined %}{{- '\n<type>' ~ (p.type | string) ~ '</type>' }}{%- endif %}OFP
PARAMETER{{- '\n</parameter>' }}{%- endfor %}BEHIND{{- '\n</parameters>' }}LAST{{- '\n</function>' }}{%- endfor %}{{- 'TAIL' }}{%- endif %}{%- if first or tools %}{{- '<|im_end|>\n' }}{%- endif %}
{%- for message in (messages[1:] if first else messages) %}{%- if message.role == 'assistant' and message.tool_calls %}{{- '<|im_start|>assistant' }}{%- if message.content | trim %}{{- '\n' + message.content | trim + '\n' }}{%- endif %}
{%- for c in message.tool_calls %}{{- '\n' }}CALL{%- endfor %}{{- '<|im_end|>\n' }}
{%- elif message.role == 'tool' %}{%- if loop.previtem and loop.previtem.role != 'tool' %}{{- '<|im_start|>user\n' }}{%- endif %}
{{- '<tool_response>\n' + message.content + '\n</tool_response>\n' }}{%- if loop.last or loop.nextitem.role != 'tool' %}{{- '<|im_end|>\n' }}{%- endif %}
{%- else %}{{- '<|im_start|>' + message.role + '\n' + message.content + '<|im_end|>\n' }}{%- endif %}{%- endfor %}{%- if add_generation_prompt %}{{- '<|im_start|>assistant\n' }}{%- endif %}"""
            .replace("DEFAULT", own).replace("HEAD", D.XHEAD if way == 3 else D.XHEAD.removeprefix(r"# Tools\n\n")).replace("TAIL", D.XTAIL).replace("OFP", about.replace("OF", "p"))
            .replace("ABOUT", about.replace("OF", "f") if way > 1 else r"{{- '\n<description>' ~ (f.description | trim) ~ '</description>' }}").replace("PARAMETER", parameter).replace("BEHIND", behind).replace("LAST", last)
            .replace("CALL", D.XCALL.replace("VALUE", D.XVALUE if way == 3 else "value | tojson if value is mapping else value | string" if way == 2 else "value | string")))


# With <tool_response> as a token, as Qwen3's vocabulary has it; w298 and w299 give their places.
TOKENS = [*D.TOKENS[:298], b"<tool_response>", b"</tool_response>", *MARKS]
KINDS = np.array([1] * 298 + [4] * 2 + [3] * 3 + [4] * 4 + [3] * (len(MARKS) - 7), dtype=np.int32)


def rich(m, names_of={}):
    """The marks of the tools are tokens of the kind 4 (defined by the user), as in the real files; names_of: other names of marks."""
    m.names = [names_of.get(t, t) for t in TOKENS]
    m.keys["tokenizer.ggml.tokens"] = (dc.ARR, [D.mapped(t) for t in TOKENS[:298]] + m.names[298:])
    m.keys["tokenizer.ggml.token_type"] = (dc.ARR, KINDS)
    return m


L3ABOUT = (r"""{%- if tools %}{%- if messages | length != 0 %}{%- set begun = messages[0]['content']|trim %}{%- set messages = messages[1:] %}
{%- else %}{{- raise_exception("Cannot put tools in the first user message when there's no first user message!") }}{%- endif %}
{{- '<|start_header_id|>user<|end_header_id|>\n\n' -}}
{{- "Given the following functions, please respond with a JSON for a function call " }}{{- "with its proper arguments that best answers the given prompt.\n\n" }}
{{- 'Respond in the format {"name": function name, "parameters": dictionary of argument name and its value}.' }}{{- "Do not use variables.\n\n" }}
{%- for t in tools %}{{- t | tojson(indent=4) }}{{- "\n\n" }}{%- endfor %}{{- begun + "<|eot_id|>"}}{%- endif %}""")
L3TURNS = r"""{%- for message in messages %}{%- if message.role != 'tool' and 'tool_calls' not in message %}PLAIN
{%- elif 'tool_calls' in message %}{%- if not message.tool_calls|length == 1 %}{{- raise_exception("This model only supports single tool-calls at once!") }}{%- endif %}
{%- set c = message.tool_calls[0].function %}{{- '<|start_header_id|>assistant<|end_header_id|>\n\n' -}}{{- '{"name": "' + c.name + '", ' }}{{- '"parameters": ' }}{{- c.arguments | tojson }}{{- "}" }}{{- "<|eot_id|>" }}
{%- else %}{{- "<|start_header_id|>ipython<|end_header_id|>\n\n" }}{%- if message.content is mapping or message.content is iterable %}{{- message.content | tojson }}{%- else %}{{- message.content }}{%- endif %}{{- "<|eot_id|>" }}
{%- endif %}{%- endfor %}"""


def llama(t):
    """Llama 3.1's and 3.2's."""
    head, begun, turn = r'''{{- "<|start_header_id|>system<|end_header_id|>\n\n" }}''', '''{{- first }}{{- "<|eot_id|>" }}''', r"""{{- '<|start_header_id|>' + message['role'] + '<|end_header_id|>\n\n'+ message['content'] | trim + '<|eot_id|>' }}"""
    return changed(t, (head, head + r'''{%- if tools %}{{- "Environment: ipython\n" }}{%- endif %}'''), (begun, begun + L3ABOUT), ("{%- for message in messages %}" + turn + "{%- endfor %}", L3TURNS.replace("PLAIN", turn)))


SAYS_HOW = ("""\n\nIf you choose to call any of the tools made available to you, use only this exact format: """
            """[TOOL_CALLS]function_name[ARGS]{"arg1": "value1", "arg2": "value2"}[TOOL_CALLS]function_name2[ARGS]{"arg1": "value1"}...""",
            """\n\n<TOOL_CALL_FORMAT>\nWhen calling tools, use the following format: [TOOL_CALLS]function_name[ARGS]{"arg1": "value1", "arg2": "value2"}[TOOL_CALLS]function_name2[ARGS]{"arg1": "value1"}...
For example: [TOOL_CALLS]bash[ARGS]{"command": "ls -la"}[TOOL_CALLS]str_replace_editor[ARGS]{"command": "view", "path": "file.py"}\n</TOOL_CALL_FORMAT>""")


def mistral(kind, own=None):
    """Mistral's, with the tools in the way MT_* of src/zzmtool.s: once, before the last question or behind the system text.  own: the default text."""
    nemo, ids = kind > 5, kind > 2
    head = r"""{%- set first = 1 if messages[0]['role'] == 'system' else 0 %}{%- set at = namespace(user=-1, said=-1) %}{%- for m in messages %}{%- if m.role == 'user' %}{%- set at.user = loop.index0 %}
{%- elif m.role == 'assistant' and not m.tool_calls and loop.index0 > first %}{%- set at.said = loop.index0 %}{%- endif %}{%- endfor %}{%- set last = messages[-1]['role'] %}{%- set place = PLACE %}
""".replace("PLACE", "first" if kind < 3 else "at.user" if kind != 5 else "at.user if last == 'user' or last == 'tool' and at.said < 0 and at.user >= 0 else at.said + 1 if last == 'tool' and at.said >= 0 else first + 1 if messages | length > first and messages[first].role == 'assistant' and not messages[first].tool_calls else -1")
    kit = "{{- '[AVAILABLE_TOOLS]' }}" + (r"""{{- '[' }}{%- for t in tools %}{{- '{"type": "function", "function": {' }}{%- set ns = namespace(more=false) %}{%- for k, v in t.function|items if k != 'return' %}
{{- (', ' if not loop.first else '') + '"' + k + '": ' }}{{- '"' + v + '"' if v is string else v | tojson }}{%- endfor %}{{- '}}' + (', ' if not loop.last else ']') }}{%- endfor %}""" if nemo else
            "{%- for t in tools %}{{- t | tojson }}{%- endfor %}" if kind in (1, 2) else "{{- tools | tojson }}") + "{{- '[/AVAILABLE_TOOLS]' }}"
    i = "[-9:]" if kind in (3, 4, 6) else ""
    if kind in (3, 6, 8):                  # (they refuse another length)
        head += "{%- for m in messages %}{%- for x in [m.tool_call_id if m.role == 'tool' else '123456789'] + (m.tool_calls | map(attribute='id') | list if m.tool_calls else []) %}{%- if x | length != 9 %}{{- raise_exception('nine') }}{%- endif %}{%- endfor %}{%- endfor %}\n"
    calls = (r"""{{- '[TOOL_CALLS][' }}{%- for c in message.tool_calls %}{{- '{"name": ' + (c.function.name | tojson) + ', "arguments": ' + (c.function.arguments | tojson) + ', "id": "' + c.idNINE + '"}' + (', ' if not loop.last else ']') }}{%- endfor %}{{- eos_token }}"""
             if nemo else ("{{- message.content }}" if kind in (0, 1, 2, 5) else "") + "{%- for c in message.tool_calls %}{{- '[TOOL_CALLS]' + c.function.name" + (" + '[CALL_ID]' + c.idNINE" if ids else "")
             + " + '[ARGS]' + (c.function.arguments | tojson) }}{%- endfor %}" + ("{{- '' if not tools and loop.index0 == first else eos_token }}" if kind == 5 else "{{- eos_token }}"))
    gave = (r"""{{- '[TOOL_RESULTS]{"content": ' + message.content + ', "call_id": "' + message.tool_call_idNINE + '"}[/TOOL_RESULTS]' }}""" if nemo else
            "{{- '[TOOL_RESULTS]' + " + ("message.tool_call_idNINE + '[TOOL_CONTENT]' + " if ids else "") + "message.content + '[/TOOL_RESULTS]' }}")
    t = D.mistral(kind < 6, own=own, unended=kind == 5, end="eos_token", spaced=kind == 8)
    if kind == 8:                       # Mistral Small 2409's (D152), a plain one: an answer is trimmed, a later system text is a question here; and a blank behind each mark that opens
        t = changed(t, ("{%- for m in messages %}{%- if m['role'] == 'system' %}{%- set ns.text = ns.text + m['content'] + '\\n\\n' %}{%- endif %}{%- endfor %}", "{%- if messages[0]['role'] == 'system' %}{%- set ns.text = messages[0]['content'] + '\\n\\n' %}{%- endif %}"),
                    ("' ' + message['content'] + eos_token", "' ' + message['content']|trim + eos_token"))
        kit, calls, gave = kit.replace("[AVAILABLE_TOOLS]'", "[AVAILABLE_TOOLS] '"), calls.replace("[TOOL_CALLS][", "[TOOL_CALLS] ["), gave.replace("[TOOL_RESULTS]{", "[TOOL_RESULTS] {")
    t = changed(t, ("{%- for message in messages %}{%- if message['role'] == 'user' %}", "{%- for message in messages %}{%- if tools and loop.index0 == place %}" + kit + "{%- endif %}{%- if message.tool_calls %}" + calls
                    + "{%- elif message['role'] == 'tool' %}" + gave + "{%- elif message['role'] == 'user' %}"))
    if kind == 8:
        t = changed(t, ("{%- elif message['role'] == 'user' %}", "{%- elif message['role'] == 'user' or message['role'] == 'system' and not loop.first %}"))
    if kind == 5:
        t = changed(t, ("('' if loop.index0", "('' if not tools and loop.index0"))
    if kind in (1, 2):
        more = " + (" + json.dumps(SAYS_HOW[kind - 1]) + " if tools%s else '')"
        t = changed(t, ("message['content'] + '[/SYSTEM_PROMPT]'", "message['content']" + more % " and loop.first" + " + '[/SYSTEM_PROMPT]'"))
        if own:
            t = changed(t, ("default_system_message + '[/SYSTEM_PROMPT]'", "default_system_message" + more % "" + " + '[/SYSTEM_PROMPT]'"))
    assert t.endswith("{%- endif %}{%- endfor %}")
    return (head + t + ("{%- if tools and place == messages | length %}" + kit + "{%- endif %}" if kind < 3 or kind == 5 else "")).replace("NINE", i)


FEW = [{b"[CALL_ID]": b"<|unused_5|>", b"[ARGS]": b"<|unused_6|>", b"[TOOL_CONTENT]": b"<|unused_7|>", b"[THINK]": b"<|unused_8|>"}.get(t, t) for t in D.TOKENS]    # as many files have it: these marks are text
OWN_TEXT = "'You are a small model of ' + today + '.\\n'"


def mistrals():
    def one(kind, own=None, tokens=D.TOKENS):
        return model("llama", mistral(kind, own), b"</s>", pre="tekken", bos=False, context=8192, tokens=tokens)
    return {"Mistral, A": one(0), "Mistral, A, a text of its own": one(0, OWN_TEXT), "Mistral, says how": one(1, OWN_TEXT), "Mistral, tells how": one(2, tokens=FEW), "Mistral, nine": one(3, OWN_TEXT),
            "Mistral, last nine": one(4, tokens=FEW), "Mistral, Unsloth": one(5, OWN_TEXT), "Nemo": one(6, tokens=D.UNMARKED), "Nemo, any id": one(7), "plain tools, Mistral": one(8, tokens=D.UNMARKED), "plain tools, Mistral, SPM": D.spm(one(8, tokens=D.UNMARKED), prefix=False, scheme="never")}      # (the published files have SPM)


NEMOS = {"plain tools, Mistral": mistral(8)}


# Plain templates with tools (D147): what tools/plain_templates.py finds in them is in the table of src/zzplain.s, with eight texts of which no two are alike.
def with_tools(some="content", think="", begin="", closed=None, ahead=False, trim="", cut=False, gave="", next_="", end_="", list_=LIST, call=CALLS, result="message.content", end="", bared="[/B]", first=""):
    """some: what a line feed before the first call depends on; think: what stands before the text of an answer; begin, closed: behind "bot", with reasoning and without; cut: a text loses its reasoning."""
    own = "messages[0].content" + trim
    offer = ("{{ '<|im_start|>tools\\n[' }}" + list_ + "{{ '\\n]<|im_end|>\\n<|im_start|>system\\n' + " + own + " + '[/S]<|im_end|>\\n' }}") if ahead else (
        "{{ '<|im_start|>system\\n(' + " + own + " + ')\\n[S]' }}" + list_ + "{{ '\\n[/S]<|im_end|>\\n' }}")
    out = "{%- if tools %}{%- if messages[0].role == 'system' %}" + offer + "{%- else %}{{ '<|im_start|>system\\nThe tools: [B]' }}" + list_ + "{{ '\\n" + bared + "<|im_end|>\\n' }}{%- endif %}"
    out += "{%- elif messages[0].role == 'system' %}{{ '<|im_start|>system\\n' + " + own + " + '<|im_end|>\\n' }}{%- endif %}" + first + "{%- for message in messages %}"
    out += GAVE.replace("BEGIN", "<|im_start|>tool" + gave).replace("'\\n</tool_response>' }}", "'\\n</tool_response>' }}{%- if not loop.last and messages[loop.index0 + 1].role == 'tool' %}{{ '" + next_ + "' }}{%- endif %}").replace("END", end_ + "[/G]<|im_end|>\\n").replace("message.content", result)
    out += "{%- elif message.role == 'user' or not loop.first and message.role == 'system' %}{{ '<|im_start|>' + message.role + '\\n' + message.content + '<|im_end|>\\n' }}{%- elif message.role == 'assistant' %}{%- set content = message.content" + trim + " %}"
    if cut:
        out += "{%- set why = '' %}{%- if message.reasoning_content is string %}{%- set why = message.reasoning_content %}{%- elif '</think>' in content %}{%- set why = content.split('</think>')[0].rstrip('\\n').split('<think>')[-1].lstrip('\\n') %}{%- set content = content.split('</think>')[-1].lstrip('\\n') %}{%- endif %}"
    out += "{{ '<|im_start|>bot\\n' + " + (think or "content") + " }}" + call.replace("or content", "or " + some) + "{{ '" + end + "<|im_end|>\\n' }}{%- endif %}{%- endfor %}{%- if add_generation_prompt %}{{ '<|im_start|>bot\\n' }}"
    return out + ("{{ '" + begin + "' }}" if closed is None else "{%- if enable_thinking is defined and enable_thinking %}{{ '" + begin + "' }}{%- else %}{{ '" + closed + "' }}{%- endif %}") + "{%- endif %}"


PLAIN = {
    "plain tools": with_tools(trim="|trim", gave="[G]", next_="[N]"),                    # the line feed stands behind a text as it is written,
    "plain tools, cut": with_tools(think="'<think>\\n' + why.strip('\\n') + '\\n</think>\\n\\n' + content.lstrip('\\n')", begin="<think>\\n", closed="<think>\\n\\n</think>\\n\\n", cut=True, gave="[G]", next_="[N]"),    # without its reasoning,
    "plain tools, sent": with_tools(some="message.content", think="message.content.split('</think>')[-1].lstrip('\\n')", begin="<think>\\n", next_="[N]"),       # and as it came
    "plain tools, ahead": with_tools(ahead=True, gave="[G]' + eos_token + '"),
    # A text trimmed behind its reasoning, or left as it is where it has a mark and no reasoning; and a first question that begins in its own way where nothing stands before it.
    "plain tools, shown": with_tools(some="shown", think="shown", cut=True, gave="[G]", next_="[N]").replace("{{ '<|im_start|>bot\\n' + shown }}",
        "{%- set shown = content if not why and ('<think>' in content or '</think>' in content) else content|trim %}{{ '<|im_start|>bot\\n' + ('<think>\\n' + why.strip('\\n') + '\\n</think>\\n\\n' if why else '') + shown }}").replace(
        "{{ '<|im_start|>' + message.role + '\\n' + message.content", "{{ '<|im_start|>' + message.role + '\\n' + ('First: ' if loop.first and not tools else '') + message.content"),
}
PLAIN |= {          # the other calls (D149): MiMo's, MiniCPM5's, whose template ends the text of a call at a word, and Qwen3.5's, where what a tool gave first opens no turn
    "plain tools, MiMo": with_tools(ahead=True, call=MIMO_CALLS, gave="[G]", next_="[N]"),
    "plain tools, MiniCPM": with_tools(think="'<think>\\n' + why.strip('\\n') + '\\n</think>\\n\\n' + content.lstrip('\\n')", begin="<think>\\n", closed="<think>\\n\\n</think>\\n\\n", cut=True, gave="[G]", next_="[N]", call=CPM_CALLS).replace(
        "{{ '<|im_start|>bot", "{%- if message.tool_calls and '<tool_sep>' in content %}{%- set content = content.split('<tool_sep>')[0] %}{%- endif %}{{ '<|im_start|>bot", 1),
    "plain tools, lines": changed(with_tools(gave="[G]", call=LINE_CALLS), ("loop.first or messages[loop.index0 - 1].role != \"tool\"", "not loop.first and messages[loop.index0 - 1].role != \"tool\"")),
}
# What the model says for a call of now, by the form, and how a prompt opens one: (the mark, the text, the mark), what stands behind the mark for a named function.
FN, EFN, PARAM, EPARAM = b"[TOOL_CALLS]", b"[TOOL_RESULTS]", b"[CALL_ID]", b"[ARGS]"       # four marks that ChatML has none of get MiniCPM5's names
CPM_NAMES = {FN: b"<function", EFN: b"</function>", PARAM: b"<param", EPARAM: b"</param>"}
SAYS = {"plain tools, MiMo": ("<tool_call>", "<function=now></function>", "</tool_call>", "<function=now>"), "plain tools, MiniCPM": ("<function", ' name="now">', "</function>", ' name="now">'),
        "plain tools, lines": ("<tool_call>", "\n<function=now>\n</function>\n", "</tool_call>", "\n<function=now>\n")}
HEAVY = {"heavy results": with_tools(next_="y" * 4000), "a heavy list": with_tools(bared="z" * 4050).replace("The tools: [B]", "b" * 4050), "a heavy result": with_tools(gave="g" * 1000, end_="e" * 1000),
         "results of some weight": with_tools(gave="g" * 100, next_="y" * 200, end_="e" * 100)}       # (for `waits`)


# And with Llama 3's calls (D151): texts that are not trimmed and another date; and texts of their own for a conversation without a system text and around what tools gave.
L3TRIM = "messages[0]['content']|trim"
LLAMAS = {
    "plain tools, Llama": changed(llama(D.LLAMA31).replace(L3TRIM, "messages[0]['content']"), ('"26 Jul 2024"', '"26 July 2024"'), ("message['content'] | trim", "message['content']")),
    "plain tools, Llama, more texts": changed(llama(D.LLAMA31), ('{%- set first = "" %}', '{%- set first = "Nobody said anything." %}'), ('"Today Date: " + date_string + "\\n\\n"', '"[S]"'), ("{{- first }}", "{{- first }}{{- '[/S]' }}"),
                                              ("{%- else %}{{- \"<|start_header_id|>ipython", "{%- else %}{%- if not loop.first and messages[loop.index0 - 1].role == 'tool' %}{{- '[N]' }}{%- endif %}{{- \"<|start_header_id|>ipython"),
                                              ("{{- message.content }}{%- endif %}{{- \"<|eot_id|>\" }}", "{{- message.content }}{%- endif %}{{- \"<|eot_id|>\" }}{%- if loop.last or messages[loop.index0 + 1].role != 'tool' %}{{- '[G]' }}{%- endif %}")),
}
def reasoned(t, late=False):
    """Llama's with the reasoning of an answer behind the last question, and an end of an answer of its own; late: that question is looked for behind the one in the turn of the tools."""
    back = "{%- set ns = namespace(back=0) %}{%- for m in messages %}{%- if m.role == 'user' %}{%- set ns.back = loop.revindex0 %}{%- endif %}{%- endfor %}"
    turns = "{%- for message in messages %}{%- if message.role != 'tool'"
    t = changed(t, (turns, back * late + turns), ("+ '<|end_header_id|>\\n\\n'+ message['content'] | trim + '<|eot_id|>'",
        "+ '<|end_header_id|>\\n\\n' + ('<think>\\n' + message.reasoning_content + '\\n</think>\\n\\n' if message.role == 'assistant' and message.reasoning_content and loop.revindex0 < ns.back else '') + message['content'] | trim + ('[A]' if message.role == 'assistant' else '') + '<|eot_id|>'"),
        ("""{{- "}" }}{{- "<|eot_id|>" }}""", """{{- "}" }}{{- "[A]<|eot_id|>" }}"""))
    return t if late else back + t


LLAMAS["plain tools, Llama, reasoned"] = reasoned(llama(D.LLAMA31))


def short_turns(t):
    """Llama's with 44 letters around an answer, as many as sv_fits counts for any message and 8 more than it has over for the least call; and next to no other texts, whose room would hide it."""
    head, asst = r"<|start_header_id|>' + message['role'] + '<|end_header_id|>\n\n'", r"<|start_header_id|>assistant<|end_header_id|>\n\n"
    assert t.count(head) == 1 and t.count(asst) == 2
    t = t.replace(asst, asst + "c" * 21).replace(head, head + " + ('" + "c" * 21 + "' if message['role'] == 'assistant' else '')")
    for text in (r'''"Cutting Knowledge Date: December 2023\n"''', r'''"Today Date: " + date_string + "\n\n"''', r'''"Given the following functions, please respond with a JSON for a function call "''', r'''"with its proper arguments that best answers the given prompt.\n\n"''',
                 r"""'Respond in the format {"name": function name, "parameters": dictionary of argument name and its value}.'""", r'''"Do not use variables.\n\n"'''):
        t = changed(t, ("{{- " + text + " }}", ""))
    return t.replace("<|start_header_id|>", "[").replace("<|end_header_id|>", "]").replace("<|eot_id|>", "[/eeeeeee]")


HEAVY |= {"short calls": short_turns(llama(D.LLAMA31))}


TOOLED = {
    **mistrals(),
    **{name: rich(model("llama", t, b"<|eot_id|>", pre="llama-bpe", bos=False, context=8192)) for name, t in LLAMAS.items()},
    **{name: rich(model("qwen3", t, b"<|im_end|>", pre="minicpm5" if name == "plain tools, MiniCPM" else "qwen2", KL=32, qknorm=True, bos=False, context=4096), CPM_NAMES if name == "plain tools, MiniCPM" else {}) for name, t in PLAIN.items()},
    "Qwen2.5": model("qwen2", hermes(), b"<|im_end|>", bias="qkv", bos=False),
    "Qwen2.5, SPM": D.spm(model("qwen2", hermes(), b"<|im_end|>", bias="qkv", bos=False)),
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
    "Coder": rich(model("qwen3", coder(0), b"<|im_end|>", KL=32, qknorm=True, bos=False, context=8192)),
    "Coder, other keys": model("qwen3", coder(1), b"<|im_end|>", KL=32, qknorm=True, bos=False, context=8192),
    "Coder, every key": rich(model("qwen3", coder(2, "You are a helpful AI assistant that can interact with a computer to solve tasks."), b"<|im_end|>", KL=32, qknorm=True, bos=False, context=8192)),
    "Coder, JSON lists": rich(model("qwen3", coder(3, "You are another coder."), b"<|im_end|>", KL=32, qknorm=True, bos=False, context=8192)),
    "Llama 3.1": model("llama", llama(D.LLAMA31), b"<|eot_id|>", pre="llama-bpe", bos=False, context=8192),
    "Llama 3.2": rich(model("llama", llama(D.LLAMA32), b"<|eot_id|>", pre="llama-bpe", freqs=True, context=8192)),
    "Granite 4": rich(model("granite", granite4(), b"<|end_of_text|>", pre="dbrx", bos=False, scales=D.GS)),
}
# (their text about the tools is long, and here a token is a letter: a context of 4,096)
XML = ("Qwen3.5", "Qwen3.5, kept and merged", "Qwen3.8", "Qwen3.8, merged", "Qwen3.5, JSON values", "Granite 4.2", "Coder", "Coder, other keys", "Coder, every key", "Coder, JSON lists")     # those with calls as the big model's
MISTRAL = {name: kind for name, kind in zip(mistrals(), (0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 8))}
LLAMA = "Llama 3.1", "Llama 3.2", *LLAMAS    # a call is an answer of its own, without marks
OWN = "Hermes, a text of its own", "Coder, JSON lists"      # their rows have the bit: a request with tools needs a system text


def one_each(messages):
    """The templates of Llama 3 refuse a message with more than one call; the server gives each a turn."""
    return [x for m in messages for x in ([m | {"tool_calls": [c]} for c in m["tool_calls"]] if m.get("tool_calls") else [m])]


def pieces(binary, path, m, text):
    ids, marks = [], [t for t in m.names[298:] if t[:1] in b"<["]
    while text:
        at, mark = min(((text.find(t.decode()), t) for t in marks if t.decode() in text), default=(len(text), b""))
        if at:
            ids += D.pieces(binary, path, text[:at], ())
        if mark:
            ids.append(m.names.index(mark))
        text = text[at + len(mark):]
    return ids


def waits(binary, folder):
    """In the queue a schema is not promised a place for more than it can grow to: repr() makes four bytes of one."""
    D.in_queue(binary, folder, "queue3.gguf", coder(0), 3, [{"tools": [WEATHER]}], {"a schema that grows": {"tools": [function("f", a={"type": "string", "examples": ["\x7f" * 9900]})]}})


def waits_nested(binary, folder):
    """The same with Llama 3's templates: a bracket or a comma of a schema brings a line as wide as it lies deep.  An ordinary tool has its
    place, and so have calls that are none, which would be a turn each."""
    deep = [0] * 200
    for _ in range(50):
        deep = [deep]
    D.in_queue(binary, folder, "queue4.gguf", lambda path: write(path, llama(D.LLAMA31), [b"a"], (b"\n\n",), again=True, context=40960, names_of=NAMES), 3,
               [{"tools": [WEATHER, NOW]}, {"messages": [user("a"), said("", tool_calls=[1] * 850), user("go")]}], {"a list that grows": {"tools": [function("f", a={"type": "string", "x": deep})]}})


def mistral_ids(s, m, form):
    """Ids of other lengths, calls that are none, a tool with a return value, and equal questions, before which the tools stand once."""
    kind, n = MISTRAL[form], 0
    gap = " " * (kind == 8)
    def text(messages, **more):
        status, r = s.chat(messages, max_tokens=1, **more)
        return D.text_of(m, s.ids()).decode() if status == 200 else r
    for given, short in (("abcdefghi", "abcdefghi"), ("call_ab12CD34ef", "12CD34ef"), ("ş" * 12, "ş" * 9), ("xşçabcdefğh", "çabcdefğh"), ("abc", "abc"), ("", ""), ('a"b\\c', 'a"b\\c'), (None, None), (7, None)):
        given_id = {"id": given} if given is not None else {}
        wanted = given if kind in (5, 7) and isinstance(given, str) else ("b" + short)[-9:] if given == "call_ab12CD34ef" else short
        at = {"tool_call_id": given} if given is not None else {}
        have = text([user("a"), {"role": "assistant", "content": None, "tool_calls": [{"function": {"arguments": "{}", "name": "now"}, **given_id}]}, {"role": "tool", "content": "1", **at}])
        if kind > 5:
            want = f'[TOOL_CALLS]{gap}[{{"name": "now", "arguments": {{}}, "id": "{wanted or ""}"}}]</s>[TOOL_RESULTS]{gap}{{"content": 1, "call_id": "{wanted or ""}"}}[/TOOL_RESULTS]'
        elif kind > 2:
            want = "[TOOL_CALLS]now" + (f"[CALL_ID]{wanted}" if wanted is not None else "") + f"[ARGS]{{}}</s>[TOOL_RESULTS]{wanted or ''}[TOOL_CONTENT]1[/TOOL_RESULTS]"
        else:
            want = "[TOOL_CALLS]now[ARGS]{}</s>[TOOL_RESULTS]1[/TOOL_RESULTS]"
        n += 1
        if not KNOWN and kind in (3, 6, 8) and len(wanted or "") < 9:     # (what such a template says of it)
            check(have == {"error": {"message": "nine", "type": "invalid_request_error"}}, f"{form}: the id {given!r} is refused", have)
            continue
        if not KNOWN and kind in (4, 5) and wanted is None:             # (it writes the id that is not there, which is an empty text)
            want = want.replace("now[ARGS]", "now[CALL_ID][ARGS]")
        check(isinstance(have, str) and have.endswith(f"[INST]{gap}a[/INST]" + want), f"{form}: the id {given!r}", (have, want))
    here = f"[INST]{gap}a[/INST]"
    for function in ({"arguments": "{}"}, {"name": 7, "arguments": "{}"}, {"name": None, "arguments": "{}"}, {}, None, "now"):        # a call without a name: a client can send it
        have = text([user("a"), {"role": "assistant", "content": None, "tool_calls": [{"id": "123456789"} | ({"function": function} if function is not None else {})]}, tool("1", "123456789")])
        gave = gap + '{"content": 1, "call_id": "123456789"}' if kind > 5 else "123456789[TOOL_CONTENT]1" if kind > 2 else "1"
        name = function.get("name", "") if isinstance(function, dict) else ""      # (a number is its text)
        if not KNOWN:
            name = name if isinstance(name, str) else ""
        want = f'{gap}[{{"name": {json.dumps(name)}, "arguments": {{}}, "id": "123456789"}}]' if kind > 5 else f"{name or ''}[CALL_ID]123456789[ARGS]{{}}" if kind > 2 else f"{name or ''}[ARGS]{{}}"
        n += 1
        check(isinstance(have, str) and have.endswith(f"{here}[TOOL_CALLS]{want}</s>[TOOL_RESULTS]{gave}[/TOOL_RESULTS]"), f"{form}: a call without a name: {function}", have)
    it = call("now", "{}", "123456789")
    for calls in ([1], [1, it], [it, "x"], [None, it, [], it]):
        have = [text([user("a"), said("so", **more), user("b")], tools=[NOW]) for more in ({"tool_calls": calls}, {"tool_calls": [c for c in calls if c == it]} if it in calls else {})]
        n += 1
        check(have[0] == have[1] and isinstance(have[0], str), f"{form}: calls that are none: {calls}", have)
    have = text([user("a"), said("b"), user("a"), said("b"), user("a")], tools=[NOW])
    n += 2
    check(have.count("[AVAILABLE_TOOLS]") == 1 and (kind < 3 or have.endswith("[/AVAILABLE_TOOLS]" + here)), f"{form}: equal questions", have)
    have = text([user("a")], tools=[ODD_TOOL])
    check(('{"type": "function", "function": {"name": "f", "description": "say "x"\n", "none": null}}]' if kind > 5 else json.dumps(ODD_TOOL)) in have, f"{form}: a tool with a return value", have)
    return n


def spelled(m, text):
    """A rendered prompt as its tokens spell it (the form with SPM leaves the marks of a reasoning text)."""
    return D.seen(m, text, [t for t in MARKS if t in m.names and b"think" not in t])


def prompts(binary, folder, form):
    m, path, n = TOOLED[form], folder / "tools.gguf", 0
    m.write(path)
    with Server(binary, path) as s:
        for kit, tools in (KITS | (SCHEMAS if form.startswith("Coder") or form in LLAMA else {}) | (NO_NAME if form.startswith("Coder") else {}) | (NO_FUNCTIONS if KNOWN and form in ("Coder, every key", "Coder, JSON lists") else {})).items():
            for talk, messages in (nine(TALKS | TURNS) | LONG_ID if form in MISTRAL else TALKS).items():
                if form in MISTRAL and talk == "a longer id" and MISTRAL[form] in (3, 6, 8):
                    continue            # (the template refuses it; below)
                for think in (True, False) if form.startswith("Qwen3") or form in ("Granite 4.2", "plain tools, cut", "plain tools, shown", "plain tools, MiniCPM") else (None,):
                    what = f"{form}: {talk}, {kit}" + ("" if think is None else f", enable_thinking {think}")
                    status, r = s.chat(messages, max_tokens=1, **({"tools": tools} if tools else {}), **({} if think is None else {"enable_thinking": think}))
                    n += 1
                    if KNOWN and form in OWN and tools and messages[0]["role"] != "system":
                        check(status == 400 and "system message" in r["error"]["message"], f"{what}: refused", (status, r))
                        continue
                    if form in LLAMA and tools and talk == "only a system text":
                        check(status == 400 and "message behind its system message" in r["error"]["message"], f"{what}: refused", (status, r))
                        continue
                    want = D.rendered(m.template, one_each(plain(messages)) if form in LLAMA else plain(messages), tools=[shown(t) for t in tools] if kit in NO_FUNCTIONS else tools, enable_thinking=bool(think))
                    have = s.ids() if status == 200 else []
                    if D.text_of(m, have).decode(errors="replace") != spelled(m, want):
                        check(False, f"{what}: the text", (status, D.text_of(m, have).decode(errors="replace"), want))
                    elif not any("think>" in (x["content"] or "") for x in messages):       # (there marks of a message are letters)
                        check(have == pieces(binary, path, m, want), f"{what}: the tokens", (have, pieces(binary, path, m, want)))
                    else:
                        check(True, what)
        if form in LLAMA:               # white space in an empty object, a call that the prompt opens, and what is no object is no call
            have = []
            for old, new in ((b"", b""), (b"{}", b"{ \n }"), (b"[]", b"[ ]")):
                body = json.dumps({"messages": [user("a")], "max_tokens": 1, "tools": [function("f", a={}, b={"enum": []})]}).encode()
                assert old in body
                have.append((s.ask("POST", "/v1/chat/completions", body.replace(old, new) if old else body)[0], s.ids()))
            check(have[0] == have[1] == have[2] and have[0][0] == 200, f"{form}: white space in an empty object", have)
            s.chat([user("a")], max_tokens=1, tools=[NOW], tool_choice={"type": "function", "function": {"name": "now"}})
            have = D.text_of(m, s.ids()).decode()
            check(have.endswith('<|eot_id|><|start_header_id|>assistant<|end_header_id|>\n\n{"name": "now", "parameters":'), f"{form}: the prompt opens a call", have[-120:])
            it = call("now", "{}")
            for calls in ([1], [1, it], [it, "x"], [None, it, [], it]):
                have = [(s.chat([user("a"), said("so", **more), user("b")], max_tokens=1, tools=[NOW])[0], s.ids()) for more in ({"tool_calls": calls}, {"tool_calls": [c for c in calls if c == it]} if it in calls else {})]
                n += 1
                check(have[0] == have[1] and have[0][0] == 200, f"{form}: calls that are none: {calls}", have)
        if form.startswith("Qwen3.8") or form == "Granite 4.2":     # those that say how much effort is asked for
            for effort, talk, system_text in itertools.product(("low", "medium", "high", "xhigh"), ("a question", "with an answer"), (True, False)):
                messages = [system("s")] * system_text + TALKS[talk]
                status, _ = s.chat(messages, max_tokens=1, tools=KITS["two tools"], reasoning_effort=effort)
                want = D.rendered(m.template, plain(messages), tools=KITS["two tools"], enable_thinking=True, reasoning_effort="xhigh" if effort == "high" else effort)
                check(status == 200 and D.text_of(m, s.ids()).decode() == want, f"{form}: {talk}, effort {effort}", (D.text_of(m, s.ids()), want))
        if form in MISTRAL:
            n += mistral_ids(s, m, form)
        def text(messages, **more):
            status, r = s.chat([system("s"), *messages], max_tokens=1, **more)
            return D.text_of(m, s.ids()).decode() if status == 200 else r
        # Other ways to say the same, and what is no JSON.
        q = [user("a")]
        one = text(q, tools=[WEATHER])
        check(one == text(q, tools=[WEATHER["function"]]) == text(q, tools=["x", WEATHER, 7]) == text(q, tools=[{"function": WEATHER["function"]}]) == text(q, tools=[WEATHER | {"type": "x"}]), f"{form}: a bare function is a tool")
        kind = {"type": "function", "function": {"name": "f"}}
        speaker = "<|im_start|>bot" if form in PLAIN else "assistant"
        asks = [text(q, tools=[WEATHER], response_format={"type": "json_object"}, **more) for more in ({}, {"tool_choice": "required"}, {"tool_choice": kind})]
        check(all(x == asks[0] and (x == one if form in MISTRAL else x.startswith(one[:one.rindex(speaker)]) and SAYS.get(form, ["<tool_call>"])[0] not in x[x.rindex(speaker):]) for x in asks), f"{form}: a JSON answer has the tools in its prompt, and no call is opened", asks)
        check(text(q, tools=[WEATHER], tool_choice="auto") == one and text(q, tools=[WEATHER], tool_choice="none") == text(q) == text(q, tools=[]), f"{form}: tool_choice auto and none")
        around = {"plain tools, MiMo": ("<tool_call><function=f>", "<parameter=%s>%s</parameter>", "</function></tool_call>", ""), "plain tools, MiniCPM": ('<function name="f">', '<param name="%s">%s</param>', "</function>", "\n")}.get(
            form, ("<tool_call>\n<function=f>\n", "<parameter=%s>\n%s\n</parameter>\n", "</function>\n</tool_call>", "\n"))
        in_xml = form in XML or form in SAYS
        for arguments, wanted in (("", ()), (None, ()), ("  ", ()), ("{}", ()), ("x y", ()), ("[1,2]", ()), ('{"a":', ()), ('{"a":1}\0 b', ()), ('"x"', ()), (' {"a":1e3,"b": "\\u0130\\n" } ', (("a", "1e3"), ("b", "<![CDATA[İ\n]]>" if "MiniCPM" in form else "İ\n"))),
                                  ({"a": [1, 2.0]}, (("a", "[1, 2.0]"),))) if in_xml else ():
            have = text([*q, said("", tool_calls=[call("f", arguments)]), tool("1")])
            check(isinstance(have, str) and around[0] + "".join(around[1] % x for x in wanted) + around[2] in have, f"{form}: arguments {arguments!r}", have)
        gap = " " * (MISTRAL.get(form) == 8)
        over = "[A]<|eot_id|>" if form.endswith("reasoned") else "<|eot_id|>"        # (Llama's: behind an answer)
        key, end = ("parameters", "}" + over) if form in LLAMA else ("arguments", "}\n</tool_call>")
        ident = "c1" if KNOWN else "c12345678"      # (some templates refuse another length)
        begun, end = (f'{{"name": "f", "{key}": ', end) if form not in MISTRAL else ('[TOOL_CALLS]' + gap + '[{"name": "f", "arguments": ', f', "id": "{ident}"}}]</s>') if MISTRAL[form] > 5 else (
            "[TOOL_CALLS]f" + f"[CALL_ID]{ident}" * (MISTRAL[form] > 2) + "[ARGS]", "</s>")
        for arguments, wanted in () if in_xml else (("", "{}"), (None, "{}"), ("  ", "{}"), ("x y", "x y"), ("  x y", "  x y"), ("[1,2]", "[1,2]"), ('{"a":', '{"a":'), ('{"a":1}\0 b', '{"a":1}\0 b'), ('{"a":1e3,"a":2}', '{"a": 1e3, "a": 2}'), ('"x"', '"x"')):
            if not KNOWN and (arguments or "").strip() not in ("", "{}"):   # (a template writes what is no object as JSON does, or refuses it)
                wanted = json.dumps(arguments) if arguments[-1:] != "}" else json.dumps(json.loads(arguments)) if "\0" not in arguments else None
                if wanted is None or form == "plain tools, lines":
                    continue
            have = text([*q, said("", tool_calls=[call("f", arguments, ident)]), tool("1", ident)])
            check(isinstance(have, str) and f"{begun}{wanted}{end}" in have, f"{form}: arguments {arguments!r}", have)
        have = text([*q, said("", tool_calls=[{"name": "f", "arguments": {}}, {"function": {"name": "g"}}]), tool("1")])
        wanted = (around[0] + around[2] + around[3] + around[0].replace("f\"", "g\"").replace("=f", "=g") + around[2] if in_xml else
                  f'{{"name": "f", "parameters": {{}}}}{over}<|start_header_id|>assistant<|end_header_id|>\n\n{{"name": "g", "parameters": {{}}}}{over}' if form in LLAMA else
                  '[TOOL_CALLS]' + gap + '[{"name": "f", "arguments": {}, "id": ""}, {"name": "g", "arguments": {}, "id": ""}]</s>' if MISTRAL.get(form, 0) > 5 else
                  "[TOOL_CALLS]f[ARGS]{}[TOOL_CALLS]g[ARGS]{}</s>".replace("[ARGS]", "[ARGS]" if KNOWN or MISTRAL[form] not in (4, 5) else "[CALL_ID][ARGS]") if form in MISTRAL else
                  spelled(m, '<tool_call>\n{"name": "f", "arguments": {}}\n</tool_call>\n<tool_call>\n{"name": "g", "arguments": {}}\n'))
        refused = not KNOWN and MISTRAL.get(form) in (3, 6, 8)      # (by the template, which wants an id of nine)
        check(have == {"error": {"message": "nine", "type": "invalid_request_error"}} if refused else isinstance(have, str) and wanted in have, f"{form}: a bare call, and one without arguments", have)
        # Texts in parts, for the templates that put something between them, and the other name of a system text.
        def cut(m):
            return m | {"content": [{"type": "text", "text": t} for t in ("one", "two\n", "three")]}
        whole = ("\n" if form == "Granite 4" and KNOWN else "").join(("one", "two\n", "three"))
        talk = nine({0: [system(whole), user(whole), said(whole, tool_calls=[call("now", "{}")]), tool(whole), tool("2"), tool(whole)]})["0"]
        for first in ("system", "developer"):
            asks = []
            for one in (talk, [cut(x) if x["content"] == whole else x for x in talk]):
                status, r = s.chat([one[0] | {"role": first}, *one[1:]], max_tokens=1, tools=[WEATHER])
                asks.append(D.text_of(m, s.ids()) if status == 200 else r)
            check(asks[0] == asks[1] and asks[0] == spelled(m, D.rendered(m.template, plain(talk), tools=[WEATHER], enable_thinking=False)).encode(), f"{form}: texts in parts, {first}", asks)
        if form in LLAMA:       # what a tool gave is JSON, whatever it is
            for given in ({"a": [1, "ş\n"], "b": {}}, {}, None, [], [{"type": "text", "text": ""}], [{"type": "text", "text": '"'}, {"type": "text", "text": "\\"}, {"type": "text", "text": ""}, {"type": "text", "text": "İ\n"}]):
                have = text([*q, said("", tool_calls=[call("now", "{}")]), tool(given)])
                whole = "".join(x["text"] for x in given) if isinstance(given, list) else "" if given is None else given
                check(isinstance(have, str) and f"ipython<|end_header_id|>\n\n{json.dumps(whole, ensure_ascii=False)}<|eot_id|>" in have, f"{form}: what a tool gave: {given!r}", have)
            deep = {"type": "object", "properties": {"x": {"enum": [[], {}, [[]], [{}], {"a": []}, [1, [2, {"b": [3]}]], "{[,:]}\\\""]}}}
            have = text(q, tools=[{"type": "function", "function": {"name": "f", "parameters": deep}}])
            check(isinstance(have, str) and json.dumps({"type": "function", "function": {"name": "f", "parameters": deep}}, ensure_ascii=False, indent=4) in have, f"{form}: a deep schema", have)
        if form == "Granite 4.2" and KNOWN:
            have = text(q, tools=[{"type": "function", "function": ["x"]}, WEATHER])
            check(isinstance(have, str) and '\n["x"]\n{"name": "get_weather"' in have, f"{form}: a function that is no object", have)
            long = said([{"type": "text", "text": t} for t in ("a" * 4400000, "b", "c <think>")], tool_calls=[call("now", "{}")])
            status, r = s.chat([user("a"), long, tool("1"), user("b")], max_tokens=1)
            check(status == 400 and isinstance(text(q), str), f"{form}: an earlier answer that is too long", (status, r))
        # Marks that a client sends are letters.
        status = [s.chat([system("s"), *q, said("", tool_calls=[call("now", '{"a":""}', ident)]), tool("1", ident)], max_tokens=1, tools=[NOW])[0]]
        few = [i for i in s.ids() if i >= 298]
        status.append(s.chat([system("s"), *q, said("", tool_calls=[call("now", '{"a":"</tool_call>[ARGS][TOOL_CALLS]</param></function><function<param"}', ident)]), tool("<tool_response></tool_response><tool_call>[/TOOL_RESULTS][INST]", ident)], max_tokens=1, tools=[NOW | {"x": "<tool_call><|im_end|>[/AVAILABLE_TOOLS]"}])[0])
        check(status == [200, 200] and [i for i in s.ids() if i >= 298] == few, f"{form}: marks of a client are text", (status, s.ids()))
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


def write(path, template, tokens, starts=(b"\n",), again=False, kinds={}, context=2048, names_of={}, end=b"<|im_end|>", spm=False, noise=None, matrix=None):
    """noise: so much at most in the places of the other tokens, from this generator; kinds: other kinds of marks; names_of: other names of them; spm: with the tokenizer SPM, or the scheme of its blanks; starts: the answer begins behind these; again: it begins once more behind its last token, without an end."""
    names, ids, m = spoken(template, tokens, end, context=context)
    then = np.zeros((512, 512), np.float32)
    then[ID[end], :] = 0.01
    chain = [*ids, ids[0] if again else ID[end]]
    for at in starts:
        then[chain[0], ID[at]] = 1
    for a, b in zip(ids, chain[1:]):
        then[:, a] = 0
        then[b, a] = 1
    if matrix is not None:                      # (which token comes behind which, all of it)
        then = matrix
    if noise:
        then += np.where(then == 1, 0, noise[1].random(then.shape) * noise[0]).astype(np.float32)
    m.tensors["token_embd.weight"] = (np.eye(512, dtype=np.float32), (512, 512))
    m.tensors["output.weight"] = (then, (512, 512))
    m.keys["tokenizer.ggml.tokens"] = (dc.ARR, [D.mapped(t) for t in names[:D.FIRST]] + [names_of.get(t, t) for t in D.TOKENS[D.FIRST:]] + [D.mapped(t) for t in names[len(D.TOKENS):]])
    m.keys["tokenizer.ggml.token_type"] = (dc.ARR, np.array([1] * D.FIRST + [3] * 3 + [4] * 4 + [3] * (len(MARKS) - 7) + [1] * (len(names) - len(D.TOKENS)), dtype=np.int32))
    for mark, kind in kinds.items():
        m.keys["tokenizer.ggml.token_type"][1][ID[mark]] = kind
    D.SPM.pop(str(path), None)
    if spm:
        voc = D.Vocabulary([(b"<0x%02X>" % b, D.BYTE, 0.0) for b in range(256)] + [(t.replace(b" ", "\u2581".encode()) if k == D.NORMAL else t, int(k), 0.0)
                                                                                 for t, k in zip(names[256:], m.keys["tokenizer.ggml.token_type"][1][256:])] + [("\u2581".encode(), D.NORMAL, 0.0)],
                           scheme=None if spm is True else spm)
        voc.own = m.keys.get("tokenizer.ggml.add_bos_token", (D.BOOL, True))[1]
        D.SPM[str(path)] = voc
        m.keys |= voc.keys()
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
    q, kit = [user("go")], {"tools": [*KITS["two tools"], FREE]}       # (what a model says without the grammar)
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
    # The same with the tokenizer SPM: the text behind the mark begins with a blank, as every text there, but with the scheme "first",
    # and one that goes on behind a text has none (Llama's calls have no mark).
    for scheme in (True, "first"):
        write(path, plain_one, [b" {", b'"a": 1}', b"}", b"\n", ETC, b"so"], starts=(b"\n", b":", TC), spm=scheme)
        with Server(binary, path) as s:
            asked(s, f"SPM, {scheme}: a function that must be called", "so", [made('né"w', '{"a": 1}')], "tool_calls", tool_choice=named)
            tail = [ID[TC], *D.SPM[str(path)].encode('\n{"name": "né\\"w", "arguments":', begins=False)]
            check(s.ids()[-len(tail):] == tail and (D.SPM[str(path)].raw[tail[1]] == b" ") == (scheme is True), f"SPM, {scheme}: the prompt opens the call", (s.ids()[-len(tail):], tail))
    write(path, llama(D.LLAMA31), [b"a"], starts=(b"\n\n", b":"), context=8192, names_of=NAMES, spm=True)
    with Server(binary, path) as s:
        s.chat([user("a")], max_tokens=1, tools=[NOW], tool_choice={"type": "function", "function": {"name": "now"}})
        voc = D.SPM[str(path)]
        tail = [ID[b"<|end_header_id|>"], *voc.encode("\n\n"), *voc.ids(voc.queued(characters(b'{"name": "now", "parameters":')))]
        check(s.ids()[-len(tail):] == tail, "SPM: the prompt opens a call of Llama's", (s.ids()[-len(tail):], tail))
    for scheme in (True, "first"):      # and Mistral's, whose name stands between two marks
        write(path, TOOLED["Mistral, A"].template, [b"{}"], end=b"</s>", spm=scheme)
        with Server(binary, path) as s:
            s.chat([user("a")], max_tokens=1, tools=[NOW], tool_choice={"type": "function", "function": {"name": "now"}})
            tail = [ID[b"[TOOL_CALLS]"], *D.SPM[str(path)].encode("now", begins=False), ID[b"[ARGS]"]]
            check(s.ids()[-len(tail):] == tail, f"SPM, {scheme}: the prompt opens a call of Mistral's", (s.ids()[-len(tail):], tail))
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


# ---- the grammar of calls in JSON ----

def of(name, parameters=None):
    return {"type": "function", "function": {"name": name, **({} if parameters is None else {"parameters": parameters})}}


RULED = [
    function("get_weather", city={"type": "string"}, days={"type": "integer"}),
    of("get", {"type": "object", "properties": {"a": {"type": ["string", "null"]}, "ab": {"type": "boolean"}, "abc": {"enum": [1, "x"]}, "ğ": {"type": "array"}, "o": {"type": "object"}, "n": {}}, "required": ["ab", "ğ"], "additionalProperties": True}),
    of("any", {"type": "object"}),
    of("none"),
    {"name": "bare", "parameters": {"properties": {"x": {"type": "number"}, "x y": {"const": None}}, "additionalProperties": False}},
    of("set", {"type": "object", "properties": {"u": {"$ref": "#/$defs/unit"}, "at": {"type": "object", "properties": {"h": {"type": "integer", "minimum": 5, "maximum": 23}, "u": {"$ref": "#/$defs/unit"}}, "required": ["h"]},
                                                "t": {"type": "array", "items": {"type": "string", "maxLength": 3}, "minItems": 1, "maxItems": 2}}, "required": ["u"], "$defs": {"unit": {"enum": ["C", "CF", None]}}}),
]
WIDE = of("wide", {"type": "object", "properties": {f"p{k}": {"type": "number"} for k in range(64)}, "required": ["p0", "p63"]})
JSON_KINDS = {"string": str, "integer": (int, float), "number": (int, float), "boolean": bool, "array": list, "object": dict, "null": type(None)}


def fits(name, arguments, in_xml=False):
    """Is this a call of RULED?  The arguments as sent.  in_xml: of a parameter that may be a text and something else than null
    only the type is held there."""
    ways = {f["name"]: f for f in (t.get("function", t) for t in [*RULED, WIDE])}
    if name not in ways:
        return False
    twice = []

    def once(pairs):
        twice.append(len({k for k, _ in pairs}) != len(pairs))
        return dict(pairs)
    a = json.loads(arguments, object_pairs_hook=once)
    p = ways[name].get("parameters") or {"properties": {}}
    known = p.get("properties", {})
    if not isinstance(a, dict) or not set(p.get("required", [])) <= set(a):
        return False
    if any(k not in known for k in a) and not p.get("additionalProperties", "properties" not in p) or twice[-1] and set(a) <= set(known):
        return False
    for k, v in a.items():
        t = known.get(k, {})
        want = [*([t["type"]] if isinstance(t.get("type"), str) else t.get("type", []))] or [n for x in t.get("enum", [t["const"]] if "const" in t else []) for n, c in JSON_KINDS.items() if isinstance(x, c)]
        if want and not any(isinstance(v, JSON_KINDS[n]) and (n not in ("integer", "number") or not isinstance(v, bool)) for n in want):
            return False
    if in_xml:
        p = p | {"properties": {k: {} if k == "abc" else t for k, t in known.items()}}
    return schema_check.fits(p, [p], json.loads(arguments, object_pairs_hook=schema_check.every))


def raw_chat(s, raw, **more):
    """The first choice for a request in which some bytes are replaced: what json.dumps does not write."""
    body = json.dumps({"messages": [user("go")], "temperature": 0, "max_tokens": 80, **more}).encode()
    for old, new in raw.items():
        assert old in body, (old, body)
        body = body.replace(old, new)
    status, text = s.ask("POST", "/v1/chat/completions", body)
    check(status == 200, "a request with other bytes", (body, text))
    return json.loads(text)["choices"][0]


SOME = ", ".join(f'"p{k}": {k}' for k in (63, 5, 0))
RIGHT = [           # the text of a call, and what the client gets: the name and the arguments as written
    ("get_weather", '{"city": "Ankara"}'), ("get_weather", '{"days":-350,"city":""}'), ("get_weather", '{ "city" : "İzmir \\u0130 \\"}{ 🌊" , "days" : 0 }'),
    ("get", '{"ab": true, "ğ": []}'), ("get", '{"ğ": [1, {"ab": [{}]}, "]"], "abc": 1, "a": null, "ab": false, "o": {"ab": 1, "ab": {"x": []}}, "n": {}}'),
    ("get", '{"abcd": 1, "zz\\"": [], "ab": false, "": {"q": 1}, "ğğ": 1, "ğ": [], "b\\\\A\\n": null}'), ("any", "{}"), ("any", '{"x": {"y": [1, 2]}, "ş": "t"}'), ("none", "{}"), ("none", "{ \n }"),
    ("bare", "{}"), ("bare", '{"x y": null, "x": -3.5e+2}'), ("bare", '{"x": 12}'),
    ("set", '{"u": "C"}'), ("set", '{"at": {"u": null, "h": 23}, "t": ["ab\\n", ""], "u": "CF"}'), ("set", '{"t":[ "x" ] ,"u":null,"at":{"h":5}}'), ("wide", "{" + SOME + "}"), ("wide", "{" + ", ".join(f'"p{k}": {k}' for k in range(64)) + "}"),
]
WRONG = ['{"name": "nobody", "arguments": {}}', '{"name": "get_weathe", "arguments": {}}', '{"name": "get_weather", "arguments": {}}', '{"name": "get_weather", "arguments": {"days": 1}}', '{"name": "get_weather", "arguments": {"city": 1}}',
         '{"name": "get_weather", "arguments": {"city": "a", "city": "b"}}', '{"name": "get_weather", "arguments": {"city": "a", "town": "b"}}', '{"name": "get_weather", "arguments": {"city": "a", "day": 1}}', '{"name": "get_weather", "arguments": {"city": "a", "days": "1"}}',
         '{"name": "get_weather", "arguments": {"city": "a",}}', '{"name": "get_weather", "arguments": {"city": "a"}, "id": 1}', '{"arguments": {"city": "a"}, "name": "get_weather"}', '{"name": "none"}', '{"name": "none", "arguments": null}', '{"name": "none", "arguments": []}',
         '{"name": "none", "arguments": "{}"}', '{"name": "none", "arguments": {"a": 1}}', '{"name": "none", "arguments": {}, "arguments": {}}', '{"name": "none", "name": "any", "arguments": {}}', '{"name": ["none"], "arguments": {}}', '{{"name": "none", "arguments": {}}}',
         '{"name": "none", "arguments": {}}}', '{"name": "none", "arguments": {}} x', '{"name": {"a": 1}, "arguments": {}}', '{"name": 7, "arguments": {}}', '{"name": "get_weather", "arguments": {"city": "a", "days": 1, "z": 1}}', "[]", '{"nam": "none", "arguments": {}}', '{"name": "get", "arguments": {"ab": true}}', '{"name": "get", "arguments": {"ab": true, "ğ": [], "ab": true}}', '{"name": "get", "arguments": {"ab": null, "ğ": []}}',
         '{"name": "get", "arguments": {"abc": {}, "ab": true, "ğ": []}}', '{"name": "bare", "arguments": {"x": "1"}}', '{"name": "bare", "arguments": {"x y": 1}}', '{"name": "wide", "arguments": {"p0": 1}}', '{"name": "wide", "arguments": {"p0": 1, "p63": 1, "p64": 1}}',
         '{"name": "get", "arguments": {"ab": true, "ğ": [], "\\u0061b": 1}}', '{"name": "get", "arguments": {"\\u0061b": 1, "ab": true, "ğ": []}}', '{"name": "any", "arguments": {"a": 01}}', '{"name": "any", "arguments": {"a": tru}}', '{"name": "any", "arguments": {"a": "\\x"}}',
         '{"name": "get_weather", "arguments": {"city": "a", "days": 1.5}}', '{"name": "set", "arguments": {"u": "F"}}', '{"name": "set", "arguments": {"u": "CC"}}', '{"name": "set", "arguments": {"u": 1}}', '{"name": "set", "arguments": {"u": "C", "at": {}}}', '{"name": "set", "arguments": {"u": "C", "at": {"h": 24}}}', '{"name": "set", "arguments": {"u": "C", "at": {"h": 4}}}', '{"name": "set", "arguments": {"u": "C", "at": {"h": 7, "m": 1}}}', '{"name": "set", "arguments": {"u": "C", "at": {"h": 7, "u": "D"}}}', '{"name": "set", "arguments": {"u": "C", "t": []}}', '{"name": "set", "arguments": {"u": "C", "t": ["a", "b", "c"]}}', '{"name": "set", "arguments": {"u": "C", "t": ["abcd"]}}', '{"name": "set", "arguments": {"at": {"h": 7}}}']


def seeds(binary, path, form, template, texts, weights, names_of={}, mark="<tool_call>", begins=None):
    """Nearly any token, as the sampler takes them: whatever comes out fits, with the short cuts of the sampler and without."""
    q, kit = [user("go")], {"tools": RULED}
    names, ids, m = spoken(template, texts, context=4096)
    then = np.zeros((512, 512), np.float32)
    then[len(names):, :] = -30
    then[ids, :] = 3
    for t, w in weights:
        then[ID[t] if t in MARKS else ids[texts.index(t)] if t in texts else t[0], :] = w
    then[0] = -30                   # (a byte 0 comes where none may come, and else nowhere)
    then /= np.sqrt(512)                # (the norm before it makes a one of a row this large)
    m.tensors["token_embd.weight"], m.tensors["output.weight"] = (np.eye(512, dtype=np.float32), (512, 512)), (then, (512, 512))
    m.keys["tokenizer.ggml.tokens"] = (dc.ARR, [D.mapped(t) for t in names[:D.FIRST]] + [names_of.get(t, t) for t in D.TOKENS[D.FIRST:]] + [D.mapped(t) for t in names[len(D.TOKENS):]])
    m.keys["tokenizer.ggml.token_type"] = (dc.ARR, np.array([1] * D.FIRST + [3] * 3 + [4] * 4 + [3] * (len(MARKS) - 7) + [1] * (len(names) - len(D.TOKENS)), dtype=np.int32))
    m.write(path)
    said_so = []
    for options in ((), ("-G",)):
        seen, texts = {}, []
        with Server(binary, path, *options) as s:
            for seed in range(60):
                more = {} if seed % 3 else {"tool_choice": "required"} if seed % 2 else {"tool_choice": {"type": "function", "function": {"name": ("get", "bare", "none", "any")[seed % 4]}}}
                status, r = s.chat(q, max_tokens=400, seed=seed, temperature=1.0, top_k=(0, 40)[seed % 2], top_p=1.0, min_p=0.0, **more, **kit)
                c = r["choices"][0]
                calls = [x["function"] for x in c["message"].get("tool_calls", [])]
                texts.append((c["message"]["content"], calls))
                for x in calls:
                    seen[x["name"]] = seen.get(x["name"], 0) + 1
                    check(fits(x["name"], x["arguments"], begins is not None), f"{form}: a call of seed {seed} {options}", x)
                cut = c["finish_reason"] == "length" or r["usage"]["completion_tokens"] == 400   # (a call that was cut behind a whole one is text)
                check(status == 200 and (cut or mark not in (c["message"]["content"] or "")) and ("\0" not in (c["message"]["content"] or "") if begins is None else mark not in (c["message"]["content"] or "") or begins(c["message"]["content"].split(mark, 1)[1])) and (not more or calls or cut), f"{form}: what seed {seed} says {options}", (c["finish_reason"], r["usage"], r))
        check(len(seen) == len(RULED) and sum(seen.values()) >= 60, f"{form}: the seeds make calls", seen)
        said_so.append(texts)
    check(said_so[0] == said_so[1], f"{form}: the short cuts change nothing", [k for k, (a, b) in enumerate(zip(*said_so)) if a != b])


NOWHERE, FLOAT = {"$ref": "#/nowhere"}, {"type": "float"}
FALLS = b"inferasm: the calls of this answer are held to the types only, not to the schema, for "


def falls(tools, xml, quoted=False):
    """The line on stderr about tools (in XML: parameters) whose schema cannot be kept to, or none: (how many, the parameter, its tool, why)."""
    out = []
    for n, t in enumerate(tools, 1):
        p = t.get("function", t).get("parameters") or {}
        parameters = list(p.get("properties", {}).values())
        if not xml:
            why = b"leads nowhere" if NOWHERE in parameters else b"names a type that JSON does not have" if FLOAT in parameters else b"nothing fits the schema" if p.get("enum") == [] else b"nothing that may stand there fits the schema" if p.get("type") == "string" else None
            out += [(0, n, why)] if why else []
            continue
        for k, x in enumerate(parameters, 1):
            why = b"leads nowhere" if x == NOWHERE else b"names a type that JSON does not have" if x == FLOAT else b"nothing fits the schema" if x is False or x is not True and x.get("enum") == [] else None
            if why is None and isinstance(x, dict):
                why = b"not told apart before its end" if x.get("enum") == [1, "x"] else None if x.get("maxLength") is None else b"in quotation marks" if quoted else b"could not be ended" if "/param" in json.dumps(p) else None
            out += [(k, n, why)] if why else []
    return (len(out), *out[0]) if out else None


def falling(binary, path, form, xml, quoted=False):
    """The log says once a request which tools are held to their types only (rq_types), and nothing where none is.  path: a file whose model says anything."""
    def tool(name, **p):
        return of(name, {"type": "object", "properties": p})
    text, most = {"type": "string"}, {"type": "number", "maximum": 3}
    lists = [[NOW], [tool("f", a=text, b=most)], [tool("f", a=text, b=NOWHERE)], [NOW, tool("f", a=most, b=NOWHERE, c=NOWHERE), tool("g", a=most), tool("h", a=NOWHERE)],
             [{"type": "function", "function": {"description": "no name"}}, NOW, tool("f", a=text, b=most, c=NOWHERE)], [of("f", {"type": "object", "enum": []}), tool("g", a={"enum": []}, b=most)],
             [tool("f", a=most, b={"enum": [1, "x"]})], [tool("f", a=text | {"maxLength": 3})], [tool("f", b=most, a=text | {"maxLength": 3, "description": "not </param"})],
             [tool("f", a=FLOAT, b=True)], [tool("f", a={"type": ["string", "number"]}, b=most, c={}, d=True)], [tool("f", b=most, a=False)], [NOW, of("f", {"type": "string"})], *([] if quoted else [RULED])]        # (RULED has a text behind a $ref)
    with Server(binary, path) as s:
        for k, tools in enumerate(lists):
            before = len(s.said())
            s.chat([user(f"go {k}")], max_tokens=2, tools=tools)
            lines = [x for x in s.said()[before:].splitlines() if x.startswith(FALLS)]
            want = falls(tools, xml, quoted)
            if want is None:
                check(not lines, f"{form}: list {k}: no line, all are held", lines)
                continue
            count, parameter, n, why = want
            text_of = b"%d of the parameters of the tools (the first is parameter %d of tool %d): " % (count, parameter, n) if xml else b"%d of the tools (the first is tool %d): " % (count, n)
            check(len(lines) == 1 and lines[0].startswith(FALLS + text_of) and why in lines[0], f"{form}: list {k}: the line on stderr", (lines, want))


def held(binary, folder, form):
    """Calls in JSON under the grammar of the tools of the request (src/zzcall.s)."""
    path, dice = folder / "held.gguf", random.Random(131)
    q, kit = [user("go")], {"tools": RULED}
    template = TOOLED[form].template
    here = (b"\n", b"\n\n", b"</think>", b"<|end_of_role|>")
    around = ('\n{"name": "%s", "arguments": %s}\n', '{"name":"%s","arguments":%s}', ' \n\t{ "name"\n: "%s" ,\r\n"arguments" :  %s }  ')
    for k, (name, arguments) in enumerate(RIGHT):
        check(fits(name, arguments), f"the test itself: {name} {arguments}")
        for text in around if k % 3 == 0 else around[:1]:
            raw = (text % (name, arguments)).encode()
            for cut in ([], [c for c in range(1, len(raw))][:90], sorted(dice.sample(range(1, len(raw)), 3))):
                parts = [raw[a:b] for a, b in zip([0, *cut], [*cut, len(raw)])]
                write(path, template, [TC, *parts, ETC], here, context=4096)
                with Server(binary, path) as s:
                    asked(s, q, f"{form}: {raw.decode()!r}, cut at {cut[:9]}", "", [made(name, arguments)], "tool_calls", tools=[NOW, WIDE] if name == "wide" else RULED)
    # White space: 32 bytes in a row at most, and a carriage return is some.
    bare_one = '{"name":"none","arguments":{}}'
    for text, may in ((" " * 32 + bare_one, True), (" " * 20 + bare_one + " " * 20, True), (f"\r\n{bare_one}\r\n", True), ("\n" * 30 + bare_one + "\n" * 30, True), (" " * 33 + bare_one, False), (" " * 40 + bare_one, False)):
        write(path, template, [TC, *[c.encode() for c in re.findall(r"\w+|\W", text)], ETC], here, context=4096)
        with Server(binary, path) as s:
            r = s.chat(q, max_tokens=120, **kit)[1]["choices"][0]
            check("\0" not in json.dumps(r, ensure_ascii=False).replace("\\u0000", "\0") and (bare(r["message"].get("tool_calls", [])) == [made("none", "{}")]) == may, f"{form}: {text!r}", r)
    # What it does not let through comes out as a call that fits, or not at all; and some token may always come
    # (else the sampler gives token 0, a byte 0, to the end).
    for text in WRONG:
        write(path, template, [TC, *[c.encode() for c in re.findall(r"\w+|\W", text)], ETC, b"more"], here, context=4096)
        with Server(binary, path) as s:
            for more in ({"tools": [NOW, WIDE] if '"wide"' in text else RULED}, {"parallel_tool_calls": False}):
                status, r = s.chat(q, max_tokens=300, **{**kit, **more})
                c = r["choices"][0]
                calls = [x["function"] for x in c["message"].get("tool_calls", [])]
                check(status == 200 and all(fits(x["name"], x["arguments"]) for x in calls) and (c["finish_reason"] == "length" or calls and not c["message"]["content"]),
                      f"{form}: a call that is not allowed: {text!r}", r)
                check("\0" not in (c["message"]["content"] or "") + "".join(x["name"] + json.dumps(json.loads(x["arguments"]), ensure_ascii=False).replace("\\u0000", "\0") for x in calls), f"{form}: {text!r}: some token may always come", r)
    seeds(binary, path, form, template, [b'{"', b'": ', b'", "', b'"}', b"}}\n", b"}}", b'{"name": "', b'", "arguments": {', b'arguments', b"ab", b"abc", b"get", b"_weather", b"city", b"days", b"none", b"any", b"bare", b"set", b"x", b"x y", b"true", b"null", b"[]", b"[1", b"-1", b".5", b" \n", b'\\"', "ğ".encode()],
          ((b'"', 8), (b"}", 5), (b",", 2), (b":", 2), (TC, 5), (ETC, 9), (b"<|im_end|>", 2), *((t.encode(), 7) for t in ("_weather", "city", "ğ", "ab")), (b"true", 5), (b"[]", 5)))     # (behind the marks: what two of the tools must have)
    # A named function: the prompt opens the call, and what follows is held to that tool.
    named = {"tool_choice": {"type": "function", "function": {"name": "get"}}}
    write(path, template, [b' {"', b'ab": tr', b'ue, "', "ğ".encode(), b'": [] }', b"}", b"\n", ETC], (*here, b":"), context=4096)
    with Server(binary, path) as s:
        asked(s, q, f"{form}: a function that must be called", "", [made("get", '{"ab": true, "ğ": [] }')], "tool_calls", **named, **kit)
    write(path, template, [b' {"', b'ab": tr', b"ue}", b"}", b"\n", ETC], (*here, b":"), context=4096)
    with Server(binary, path) as s:
        r = s.chat(q, max_tokens=60, **named, **kit)[1]["choices"][0]
        check(all(fits(x["function"]["name"], x["function"]["arguments"]) for x in r["message"].get("tool_calls", [])), f"{form}: a function that must be called, without what it must have", r)
    # Marks at the lowest ids are none in a call; a list that does not fit holds nothing, and the log says so.
    write(path, template, [TC, b'\n{"name": "get_weather", "arguments": {"city": "', b"<think>"], here, context=4096)
    with Server(binary, path) as s:
        r = s.chat(q, max_tokens=12, **kit)[1]["choices"][0]
        check(r["finish_reason"] == "length" and "think>" not in json.dumps(r), f"{form}: no mark in a call", r)
    write(path, template, [TC, b'\n{"name": "nobody", "arguments": {}}\n', ETC], here, context=4096)
    with Server(binary, path) as s:
        many = of("f", {"type": "object", "properties": {f"p{k}": {} for k in range(65)}})
        asked(s, q, f"{form}: a list that does not fit", "", [made("nobody", "{}")], "tool_calls", tools=[*RULED[:2], many])
        check(b"does not fit" in s.said(), f"{form}: and the log says so", s.said())
        check(FALLS not in s.said(), f"{form}: and nothing of types", s.said())
    falling(binary, path, form, False)
    # Names the list cannot be held to: written with an escape, half a character that the next name of the list would
    # complete, one of UTF-16, one that is too long for its number.
    half = [of("x@", {"type": "object", "properties": {"\1y": {}}})]
    for what, tools, raw in (("a name that is written in another way", [*RULED[:2], FREE], {}), ("a backslash in a name", [of("a\\n"), *RULED[:2]], {}), ("an empty name", [of(""), *RULED[:2]], {}), ("a parameter that is written in another way", [of("f", {"type": "object", "properties": {"a\\b": {}}})], {}),
                             ("half a character", half, {b"@": b"\xc3", b"\\u0001": b"\xa9"}), ("half a surrogate", half, {b"@": b"\xed\xa0\x80", b"\\u0001": b""}),
                             ("a character written too long", half, {b"@": b"\xc1\x81", b"\\u0001": b""})):
        with Server(binary, path) as s:
            r = raw_chat(s, raw, tools=tools)
            check(bare(r["message"].get("tool_calls", [])) == [made("nobody", "{}")] and r["finish_reason"] == "tool_calls", f"{form}: {what}", r)
            check(s.said().count(b"are not held to the list") == 1, f"{form}: {what}: the log says so once", s.said())
    # What the list says of other keys goes to the tool it says it of, and a parameter it has twice is one.
    null = {"type": "null"}
    x, more = {"properties": {"x": null}}, {"additionalProperties": True}
    twice, given = {"type": "object", "properties": {"a": {"type": "string"}, "@": null, "b": null}, "required": ["a", "b"]}, {b"@": b"a"}
    for what, tools, kept, text, name, arguments, choice, raw in (
            ("a tool that is left out before it", [of("@", x | more), of("ab", x)], False, ' {"q": 1}}', "ab", {"q": 1}, "ab", {b"@": b"\\u0061b"}),
            ("the same without that tool's keys", [of("@", x | more), of("ab", x)], True, ' {"x": null}}', "ab", {"x": None}, "ab", {b"@": b"\\u0061b"}),
            ("a null for other keys", [of("b", x | {"additionalProperties": None})], False, '{"name": "b", "arguments": {"zz": 1}}', "b", {"zz": 1}, None, {}),
            ("a text for other keys", [of("b", x | {"additionalProperties": "yes"})], False, '{"name": "b", "arguments": {"zz": 1}}', "b", {"zz": 1}, None, {}),
            ("no schema", [of("b", {})], False, '{"name": "b", "arguments": {"zz": 1}}', "b", {"zz": 1}, None, {}),
            ("no schema, and no key", [of("b", {})], True, '{"name": "b", "arguments": {}}', "b", {}, None, {}),
            ("the other keys of a named function", RULED, True, ' {"ab": true, "zz": 1, "ğ": []}}', "get", {"ab": True, "zz": 1, "ğ": []}, "get", {}),
            ("a named function with any key behind one with none", [of("none"), of("b", {"type": "object"})], True, ' {"zz": 1}}', "b", {"zz": 1}, "b", {}),
            ("a schema for other keys", [of("b", x | {"additionalProperties": {}})], True, '{"name": "b", "arguments": {"zz": 1}}', "b", {"zz": 1}, None, {}),
            ("a schema with a type for other keys", [of("b", x | {"additionalProperties": {"type": "integer"}})], True, '{"name": "b", "arguments": {"zz": 1, "x": null}}', "b", {"zz": 1, "x": None}, None, {}),
            ("a value of another type there", [of("b", x | {"additionalProperties": {"type": "string"}})], False, '{"name": "b", "arguments": {"zz": 1}}', "b", {"zz": 1}, None, {}),
            ("a key with a stroke, written in two ways", [of("b", {"properties": {"a/b": null}} | more)], False, '{"name": "b", "arguments": {"a\\/b": 1}}', "b", {"a/b": 1}, None, {}),
            ("a parameter twice", [of("b", twice)], True, '{"name": "b", "arguments": {"a": null, "b": null}}', "b", {"a": None, "b": None}, None, given),
            ("a parameter twice, and other keys", [of("b", twice | more)], True, '{"name": "b", "arguments": {"a": null, "b": null}}', "b", {"a": None, "b": None}, None, given),
            ("a parameter twice, with the type of the first", [of("b", twice)], False, '{"name": "b", "arguments": {"a": "s", "b": null}}', "b", {"a": "s", "b": None}, None, given),
            ("a parameter twice, without the one behind it", [of("b", twice)], False, '{"name": "b", "arguments": {"a": null}}', "b", {"a": None}, None, given)):
        write(path, template, [*([] if choice else [TC]), *[c.encode() for c in re.findall(r"\w+|\W", text)], ETC, b"more"], (*here, b":"), context=4096)
        with Server(binary, path) as s:
            r = raw_chat(s, raw, tools=tools, **({"tool_choice": {"type": "function", "function": {"name": choice}}} if choice else {}))
            calls = [(c["function"]["name"], json.loads(c["function"]["arguments"])) for c in r["message"].get("tool_calls", [])]
            check((calls[:1] == [(name, arguments)]) if kept else (name, arguments) not in calls, f"{form}: {what}", r)


# ---- Llama 3's calls: an answer that is one from its first byte on ----

TAG, EOM = b"<|fim_pad|>", b"<|start_of_role|>"     # two marks that Llama 3 has none of get these names
NAMES = {TAG: b"<|python_tag|>", EOM: b"<|eom_id|>"}
A_CALL = re.compile(r'\s*\{\s*("type"\s*:\s*"function"\s*,\s*)?"name"\s*:\s*"')


def cuts(raw, dice, most=60):
    """The text as one token, as a token for each byte, and cut at a few places."""
    for cut in ([], range(1, len(raw)) if len(raw) <= most + 1 else [*range(1, most)], sorted(dice.sample(range(1, len(raw)), min(3, len(raw) - 1)))):
        yield [raw[a:b] for a, b in zip([0, *cut], [*cut, len(raw)])]


def unmarked(binary, folder):
    """Without the grammar (a name in the list holds the calls to nothing): what is a call and what is text."""
    path, dice, template = folder / "says.gguf", random.Random(133), llama(D.LLAMA31)
    q, kit, here = [user("go")], {"tools": [*KITS["two tools"], FREE]}, (b"\n\n",)
    now = '{"name": "now", "parameters": {}}'
    cases = {
        '{"name": "get_weather", "parameters": {"city": "Ankara", "days": 3}}': made("get_weather", '{"city": "Ankara", "days": 3}'), now: made("now", "{}"), now + " \n": made("now", "{}"), '{"name": "now", "parameters": null}': made("now", "{}"),
        '{ "type"\n: "function" ,"name" :"now","parameters":{"a":"}{"}}': made("now", '{"a":"}{"}'), '{"name": "now", "parameters": {"a": 1}, "type": "function"}': made("now", '{"a": 1}'),
        '{"name": "now", "parameters": "{\\"a\\": 1}"}': made("now", '{"a": 1}'), '{"name": "now", "id": 7, "parameters": {"name": "x"}}': made("now", '{"name": "x"}'), '{"name": "nobody", "parameters": {"dünya": "🌊"}}': made("nobody", '{"dünya": "🌊"}'),
        **{text: None for text in ('{"name": "now"}', '{"name": "now", "arguments": {}}', '{"name": "now", "parameters": [1]}', '{"name": "", "parameters": {}}', '{"name": 7, "parameters": {}}', '{"parameters": {}, "name": "now"}',
                                   '{"type": "object", "name": "now", "parameters": {}}', '{"type": "function"}', '{"type": "functions", "name": "now", "parameters": {}}', '{"type": "function", "type": "function", "name": "now", "parameters": {}}', '{"a": 1, "b": [{}, "ş🌊"]}', "{", "{}", "{ ", '{"', '{"n', '{"name', '{"name" ', '{"name":',
                                   '{"name": "', '{"name": "now', '{"name": "now", "parameters": {}', now + " more", now + now, now + "\n" + now, "[" + now + "]", "x" + now, "Look: " + now, "{" + now + "}", "{it is a set}", "no call", '{"t', '{"type', '{"type": "fun', '{"type": "function", ', '{"names": 1}', '{"typed": 1}')},
    }
    # Behind the mark of a call these are calls, too: it is plain that one was meant, and they are read as with the other forms.
    loose = ['{"parameters": {}, "name": "now"}', "{" + now + "}", *('{"type": %s, "name": "now", "parameters": {}}' % t for t in ('"object"', '"functions"', '"function", "type": "function"'))]
    assert all(text in cases for text in loose)
    for text, wanted in cases.items():
        for parts in cuts(text.encode(), dice):
            for tag in (False, True):
                wanted = made("now", "{}") if tag and text in loose else cases[text]
                if tag and (len(parts) > 5 or not text.startswith("{")):
                    continue
                write(path, template, [*[TAG] * tag, *parts], here, names_of=NAMES)
                with Server(binary, path) as s:
                    what = f"Llama: {'the tag and ' * tag}{text!r} in {len(parts)} tokens"
                    asked(s, q, what, "" if wanted else "<|python_tag|>" * tag + text, [wanted] if wanted else [], "tool_calls" if wanted else "stop", **kit)
                    if not tag:         # without tools it is text, whatever it is, and so it is for a JSON answer that has them in its prompt
                        for more in ({}, {**kit, "tool_choice": "none"}):
                            asked(s, q, f"{what}, without tools", text, [], "stop", **more)
                        for most in range(1, len(parts)) if 1 < len(parts) <= 5 else ():
                            got = b"".join(parts[:most]).decode("utf-8", "ignore")
                            is_one = bool(wanted) and is_whole(got)
                            asked(s, q, f"{what}, cut behind {most}", "" if is_one else got, [wanted] if is_one else [], "tool_calls" if is_one else "length", **{**kit, "max_tokens": most})
    # A text before the mark of a call, white space before a brace, another token that ends the answer, and nothing behind the call.
    for tokens, content, calls in (([b"Look", b". ", TAG, now.encode()], "Look. ", [made("now", "{}")]), ([b" ", b"\n ", now.encode()], None, [made("now", "{}")]), ([b" \n" + now.encode()], None, [made("now", "{}")]),
                                   ([b" ", b"{x}"], " {x}", []), ([now.encode(), EOM, b"more"], "", [made("now", "{}")]), ([b"{x", EOM, b"more"], "{x", []),
                                   # The mark behind a brace that was held back: it is text itself when no call follows it.
                                   ([b"{", TAG, b"print", b"(1)"], "{<|python_tag|>print(1)", []), ([b"{", TAG, now.encode()], "{", [made("now", "{}")]), ([b'{"na', TAG, b'{"a"', b": 1}"], '{"na<|python_tag|>{"a": 1}', [])):
        write(path, template, tokens, here, names_of=NAMES)
        with Server(binary, path) as s:
            status, r = s.chat(q, **kit)
            c = r["choices"][0]
            check(status == 200 and bare(c["message"].get("tool_calls", [])) == calls and ((c["message"]["content"] or "").strip() == "" if content is None else (c["message"]["content"] or "") == content), f"Llama: {tokens}", r)
            got = streamed(s.stream(q, **kit))
            check(got[2] == calls and (got[0].strip() == "" if content is None else got[0] == content), f"Llama: {tokens}, in a stream", got)
    # Text stays text behind it, too; no second call is begun; without tools the mark is not said.
    for what, tokens, wanted, more in (("the mark in a text that began with a brace", [b"{x", TAG, b"y"], ("{x<|python_tag|>y", [], "stop"), {}), ("a second call", [now.encode(), TAG, b'{"name": "get_weather", "parameters": {}}'], ("", [made("now", "{}")], "tool_calls"), {}),
                                       ("a text where a call must be made", [b"hello"], ("hello", [], "stop"), {"tool_choice": "required"})):
        write(path, template, tokens, here, names_of=NAMES)
        with Server(binary, path) as s:
            asked(s, q, f"Llama: {what}", *wanted, **kit, **more)
    write(path, template, [b"x", TAG, b"y"], here, names_of=NAMES)
    with Server(binary, path) as s:
        status, r = s.chat(q, max_tokens=6, tool_choice="none", **kit)
        c = r["choices"][0]
        check(status == 200 and c["message"]["content"].startswith("x") and "python_tag" not in c["message"]["content"] and "tool_calls" not in c["message"], "Llama: no mark of a call with tool_choice none", r)
    # What cannot be a call any more is given at once, token by token.
    for parts, wanted in (([b'{"', b"na", b"mes", b'": ', b"[1", b", 2", b"]}"], ['{"names', '": ', "[1", ", 2", "]}"]), ([b'{"', b"name", b'": ', b"[1", b", 2", b"]}"], ['{"name": [1', ", 2", "]}"]), ([b'{"name"', b" x", b" y", b" z"], ['{"name" x', " y", " z"])):
        write(path, template, parts, here, names_of=NAMES)
        with Server(binary, path) as s:
            got = [x["choices"][0]["delta"]["content"] for x in s.stream(q, **kit) if x["choices"] and x["choices"][0]["delta"].get("content")]
            check(got == wanted, f"Llama: the pieces of a stream: {parts}", got)
    # Other JSON is not held up in a stream: each token of it comes by itself, but for what might have been a call.
    parts = [b'{"', b"na", b"mes", b'": ', b"[1", b", 2", b", 3", b"]}"]
    write(path, template, parts, here, names_of=NAMES)
    with Server(binary, path) as s:
        got = [x["choices"][0]["delta"]["content"] for x in s.stream(q, **kit) if x["choices"] and x["choices"][0]["delta"].get("content")]
        check("".join(got) == b"".join(parts).decode() and len(got) >= len(parts) - 3, "Llama: other JSON in a stream", got)
        for stop, wanted in (("[1", '{"names": '), ("2", '{"names": [1, '), ('{"n', ""), ('mes": [', '{"na')):
            for more in ({}, kit):
                asked(s, q, f"Llama: stop {stop!r}{' with tools' * bool(more)}", wanted, [], "stop", stop=stop, **more)
    # A file without the mark, and one in which it is none.
    for what, more in (("no such token", {"names_of": {}}), ("a token that is no mark", {"names_of": NAMES, "kinds": {TAG: 1}})):
        write(path, template, [now.encode()], here, **more)
        with Server(binary, path) as s:
            asked(s, q, f"Llama: {what}", "", [made("now", "{}")], "tool_calls", **kit)
    write(path, template, [TAG, now.encode()], here, names_of=NAMES, kinds={TAG: 1})
    with Server(binary, path) as s:
        asked(s, q, "Llama: a token that is no mark before a call", "<|python_tag|>" + now, [], "stop", **kit)
    # A call that must be made, without the grammar.
    write(path, template, [b' {"a"', b": 1}", b"}"], (*here, b":"), names_of=NAMES)
    with Server(binary, path) as s:
        asked(s, q, "Llama: a function that must be called", "", [made('a "b"', '{"a": 1}')], "tool_calls", tool_choice={"type": "function", "function": {"name": 'a "b"'}}, **kit)


def unmarked_held(binary, folder):
    """The same under the grammar of the tools of the request."""
    path, dice, template = folder / "held.gguf", random.Random(134), llama(D.LLAMA32)
    q, kit, here = [user("go")], {"tools": RULED}, (b"\n\n",)
    around = ('{"name": "%s", "parameters": %s}', '{"type": "function", "name": "%s", "parameters": %s}', '{ "type"\n:"function" ,\t"name"\n: "%s" ,\r\n"parameters" :  %s }  ')
    for k, (name, arguments) in enumerate(RIGHT):
        for n, text in enumerate(around if k % 3 == 0 else around[:1]):
            for parts in cuts((text % (name, arguments)).encode(), dice, 90):
                tag = [TAG] * ((k + n + len(parts)) % 2)
                write(path, template, [*tag, *parts], here, context=8192, names_of=NAMES)
                with Server(binary, path) as s:
                    for more in ({}, {"tool_choice": "required"}) if not tag else ({},):
                        asked(s, q, f"Llama, held: {tag} {text % (name, arguments)!r} in {len(parts)} tokens {more}", "", [made(name, arguments)], "tool_calls", **{"tools": [NOW, WIDE] if name == "wide" else RULED, **more})
    # What is no call comes as it was said; what has begun as one becomes one that fits, or none is made.
    for text in [*WRONG, '{"type": "function", "id": 1}', '{"type": "object", "name": "none", "arguments": {}}', '{"type": "function", "type": "function", "name": "none", "arguments": {}}', '{"type": "function", "name": "nobody", "arguments": {}}', '{"name": "none", "type": "function", "arguments": {}}', "{", "{ x", "text", '{"name']:
        text = text.replace('"arguments"', '"parameters"')
        write(path, template, [*[c.encode() for c in re.findall(r"\w+|\W", text)], b"more"], here, context=8192, names_of=NAMES)
        with Server(binary, path) as s:
            tools = [NOW, WIDE] if '"wide"' in text else RULED
            if A_CALL.match(text):
                status, r = s.chat(q, max_tokens=80, tools=tools)
                c = r["choices"][0]
                calls = [x["function"] for x in c["message"].get("tool_calls", [])]
                check(status == 200 and all(fits(x["name"], x["arguments"]) for x in calls) and len(calls) < 2 and (c["finish_reason"] == "length" or calls and not c["message"]["content"]), f"Llama: a call that is not allowed: {text!r}", r)
            else:
                asked(s, q, f"Llama: no call: {text!r}", text + "more", [], "stop", tools=tools)
            status, r = s.chat(q, max_tokens=80, tools=tools, tool_choice="required")
            c = r["choices"][0]
            check(status == 200 and all(fits(x["function"]["name"], x["function"]["arguments"]) for x in c["message"].get("tool_calls", [])) and (c["finish_reason"] == "length" or c["message"].get("tool_calls")), f"Llama: a call must be made: {text!r}", r)
    # Nearly any token, with the short cuts of the sampler and without.
    names, ids, m = spoken(template, [b'{"', b'": ', b'", "', b'"}', b"}}\n", b"}}", b'{"name": "', b'", "parameters": {', b"parameters", b"type", b"function", b"name", b"ab", b"abc", b"get", b"_weather", b"city", b"days", b"none", b"any", b"bare", b"set", b"x", b"x y", b"true", b"null", b"[]", b"[1", b"-1", b".5", b" \n", b'\\"', "ğ".encode()], context=8192)
    then = np.zeros((512, 512), np.float32)
    then[len(names):, :] = -30
    for t, w in ((b'"', 5), (b"}", 4), (b",", 2), (b":", 2), (TAG, 3), (b"<|im_end|>", 2), (EOM, 2)):
        then[ID[t] if t in MARKS else t[0], :] = w
    then[ids, :] = 3
    then[ids[names[len(D.TOKENS):].index(b'{"name": "')], ID[b"\n\n"]] = 7
    then[0] = -30                   # (a byte 0 comes where none may come, and else nowhere)
    then /= np.sqrt(512)
    m.tensors["token_embd.weight"], m.tensors["output.weight"] = (np.eye(512, dtype=np.float32), (512, 512)), (then, (512, 512))
    m.keys["tokenizer.ggml.tokens"] = (dc.ARR, [D.mapped(t) for t in names[:D.FIRST]] + [NAMES.get(t, t) for t in D.TOKENS[D.FIRST:]] + [D.mapped(t) for t in names[len(D.TOKENS):]])
    m.keys["tokenizer.ggml.token_type"] = (dc.ARR, np.array([1] * D.FIRST + [3] * 3 + [4] * 4 + [3] * (len(MARKS) - 7) + [1] * (len(names) - len(D.TOKENS)), dtype=np.int32))
    m.write(path)
    said_so = []
    for options in ((), ("-G",)):
        seen, texts, free = {}, [], 0
        with Server(binary, path, *options) as s:
            for seed in range(90):
                more = {} if seed % 3 else {"tool_choice": "required"} if seed % 2 else {"tool_choice": {"type": "function", "function": {"name": ("get_weather", "bare", "none", "any")[seed // 6 % 4]}}}
                status, r = s.chat(q, max_tokens=400, seed=seed, temperature=1.0, top_k=(0, 40)[seed % 2], top_p=1.0, min_p=0.0, **more, **kit)
                c = r["choices"][0]
                calls, content = [x["function"] for x in c["message"].get("tool_calls", [])], c["message"]["content"] or ""
                texts.append((content, calls))
                free += not calls
                for x in calls:
                    seen[x["name"]] = seen.get(x["name"], 0) + 1
                    check(fits(x["name"], x["arguments"]), f"Llama: a call of seed {seed} {options}", x)
                cut = c["finish_reason"] == "length" or r["usage"]["completion_tokens"] == 400
                check(status == 200 and len(calls) < 2 and (cut or not A_CALL.match(content)) and (not more or calls or cut), f"Llama: what seed {seed} says {options}", (c["finish_reason"], r["usage"], r))
        check({"get_weather", "any", "none", "bare"} <= set(seen) and sum(seen.values()) >= 40 and free, "Llama: the seeds make calls, and texts", (seen, free))
        said_so.append(texts)
    check(said_so[0] == said_so[1], "Llama: the short cuts change nothing", [k for k, (a, b) in enumerate(zip(*said_so)) if a != b])
    # A named function: the prompt opens the call, and what follows is held to that tool.
    named = {"tool_choice": {"type": "function", "function": {"name": "get"}}}
    for parts, whole in (([b' {"', b'ab": tr', b'ue, "', "ğ".encode(), b'": [] }', b"}"], True), ([b' {"', b'ab": tr', b"ue}", b"}"], False)):
        write(path, template, parts, (*here, b":"), context=8192, names_of=NAMES)
        with Server(binary, path) as s:
            if whole:
                asked(s, q, "Llama: a function that must be called, held", "", [made("get", '{"ab": true, "ğ": [] }')], "tool_calls", **named, **kit)
            r = s.chat(q, max_tokens=60, **named, **kit)[1]["choices"][0]
            check(all(fits(x["function"]["name"], x["function"]["arguments"]) for x in r["message"].get("tool_calls", [])), "Llama: a function that must be called, whatever the model says", r)
    # An answer may end before a call has begun, and white space may stand before one; more of it than a call has makes it a text.
    odd = "{" + " " * 33 + '"name": "nobody", "parameters": {"a": 1}}'
    for parts, content in (([b" "], " "), ([b"{"], "{"), ([b"{", *[b" "] * 33, b'"name": "', b'nobody", "parameters": {"a": 1}}'], odd)):
        write(path, template, parts, here, context=8192, names_of=NAMES)
        with Server(binary, path) as s:
            asked(s, q, f"Llama, held: {parts}", content, [], "stop", **kit)
    for parts in ([b"\n", b'{"name": "none", "parameters": {}}'], [b'{"type": "function", "name": "none", "parameters": {}', b",", b"}"]):
        write(path, template, parts, here, context=8192, names_of=NAMES)
        with Server(binary, path) as s:
            c = s.chat(q, max_tokens=60, **kit)[1]["choices"][0]
            check(bare(c["message"].get("tool_calls", [])) == [made("none", "{}")] and not (c["message"]["content"] or "").strip(), f"Llama, held: a call: {parts}", c)
    write(path, template, [b'{"name": "none", "parameters": {}}', EOM, b"x"], here, context=8192, names_of=NAMES)
    with Server(binary, path) as s:
        status, r = s.chat(q, **kit)
        check(bare(r["choices"][0]["message"].get("tool_calls", [])) == [made("none", "{}")] and r["usage"]["completion_tokens"] == 1, "Llama, held: the other token that ends an answer, behind a call", r)
    # Behind a brace that may still be any text a call can begin with its mark.
    for parts, content, calls in (([b'{"type": "function"', b" x", TAG, b'{"type": "function", "name": "none", "parameters": {}}'], '{"type": "function" x', [made("none", "{}")]), ([b"{", TAG, b'{"name": "none", "parameters": {}}'], "{", [made("none", "{}")]), ([b'{"x', TAG, b'{"name": "none", "parameters": {}}'], '{"x', [made("none", "{}")])):
        write(path, template, parts, here, context=8192, names_of=NAMES)
        with Server(binary, path) as s:
            asked(s, q, f"Llama, held: {parts}", content, calls, "tool_calls", **kit)
    # No mark comes in a call; a list that does not fit holds nothing, and the log says so.
    write(path, template, [b'{"name": "get_weather", "parameters": {"city": "', b"<think>"], here, context=8192, names_of=NAMES)
    with Server(binary, path) as s:
        r = s.chat(q, max_tokens=12, **kit)[1]["choices"][0]
        check(r["finish_reason"] == "length" and "think>" not in json.dumps(r), "Llama: no mark in a call", r)
    write(path, template, [b'{"name": "nobody", "parameters": {}}'], here, context=8192, names_of=NAMES)
    with Server(binary, path) as s:
        many = of("f", {"type": "object", "properties": {f"p{k}": {} for k in range(65)}})
        asked(s, q, "Llama: a list that does not fit", "", [made("nobody", "{}")], "tool_calls", tools=[*RULED[:2], many])
        check(b"does not fit" in s.said(), "Llama: and the log says so", s.said())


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
    write(path, TOOLED[form].template, [b"so"], starts=here)
    falling(binary, path, form, True)
    cases = {
        xml("get_weather", ("city", "Ankara"), ("days", "3")): made("get_weather", '{"city":"Ankara","days":3}'),
        xml("get_weather", ("city", " İzmir <&> \"x\"\n</para\\ 🌊\n")): made("get_weather", json.dumps({"city": " İzmir <&> \"x\"\n</para\\ 🌊\n"}, ensure_ascii=False, separators=(",", ":"))),
        xml("get_weather", ("city", "")): made("get_weather", '{"city":""}'),
        xml("get_weather", ("city", "12"), ("days", "40")): made("get_weather", '{"city":"12","days":40}'),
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
    # What the schema of a parameter says of its value.
    c = ("u", "C")
    for right, parameters in [(True, x) for x in ([c], [("u", "null"), ("at", '{"u": null, "h": 23}'), ("t", '["ab\\n", ""]')], [("u", "CF"), ("t", '[ "x" ]'), ("at", '{"h":5}')])] + [(False, x) for x in (
            [], [("u", "F")], [("u", "CC")], [("u", "")], [("u", "nul")], [("u", "C\n")], [c, ("at", "{}")], [c, ("at", '{"h": 4}')], [c, ("at", '{"h": 24}')], [c, ("at", '{"h": 5, "x": 1}')], [c, ("at", '{"h": 5, "u": "K"}')], [c, ("t", "[]")], [c, ("t", '["abcd"]')], [c, ("t", '["a", "b", "c"]')], [c, ("t", "[1]")])]:
        text = xml("set", *parameters)
        for pieces in (re.findall(r"\w+|\W+", text), list(text)):
            write(path, template, [TC, *[x.encode() for x in pieces], ETC, b"more"][:None if not right else -1], starts=here)
            with Server(binary, path) as s:
                r = s.chat(q, max_tokens=300, tools=RULED[5:])[1]["choices"][0]
                calls = [x["function"] for x in r["message"].get("tool_calls", [])]
                check(all(fits(x["name"], x["arguments"]) for x in calls) and (calls or not right and r["finish_reason"] == "length"), f"{form}: values and their schemas: {text!r}", r)
                if right and calls:
                    check(json.loads(calls[0]["arguments"]) == {k: v if k == "u" and v != "null" else json.loads(v) for k, v in parameters}, f"{form}: {text!r} as it was meant", r)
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
        if form == "Coder":             # (it has no reasoning: all of that is text)
            reason, content = "", b"".join(t for t in tokens[:tokens.index(TC)] if KNOWN or t != b"</think>").decode()
        write(path, template, tokens, starts=(b"\n",))
        with Server(binary, path) as s:
            asked(s, q, f"{form}: reasoning before a call: {tokens}", content, [made_now], "tool_calls", reason, enable_thinking=True, **kit)
    # A call that must be made.
    write(path, template, [b"<parameter=city>", b"\na\n</parameter>\n", b"</function>\n", ETC], starts=(b"\n",))
    with Server(binary, path) as s:
        asked(s, q, f"{form}: a function that must be called", "", [made("get_weather", '{"city":"a"}')], "tool_calls", tool_choice={"type": "function", "function": {"name": "get_weather"}}, **kit)
        at = D.text_of(type("", (), {"names": D.TOKENS}), s.ids()).decode()
        check(at.endswith(("assistant\n" if form == "Coder" else "</think>" if form == "Granite 4.2" else "</think>\n\n") + "<tool_call>\n<function=get_weather>\n"), f"{form}: the prompt opens the call", at[-90:])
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


def tight(form, name, *parameters, between=""):
    """The text of a call of MiMo's or MiniCPM5's between its marks."""
    if form == "plain tools, MiMo":
        return f"{between}<function={name}>{between}" + "".join(f"<parameter={k}>{v}</parameter>{between}" for k, v in parameters) + f"</function>{between}"
    return f' name="{name}">{between}' + "".join(f'<param name="{k}">{v}</param>{between}' for k, v in parameters)


NUMBER = r"-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?"
NUMBER_BEGINS = r"-?(?:(?:0|[1-9][0-9]*)(?:\.(?:[0-9]+(?:[eE][+-]?[0-9]*)?)?|[eE][+-]?[0-9]*)?)?"


def json_end(text, at):
    """Where the JSON value that begins at this place ends.  Ends: the text ends before it does, or it could go on; ValueError: it is none."""
    def gap(at):
        n = len(text) - at - len(text[at:].lstrip(" \t\r\n"))
        if n > 32:
            raise ValueError
        if at + n == len(text):
            raise Ends
        return at + n
    c = text[at]
    if c == '"':
        behind = re.compile(r'"(?:[^"\\\x00-\x1f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*').match(text, at).end()
        if text[behind:behind + 1] == '"':
            return behind + 1
        raise Ends if re.fullmatch(r"(?:\\(?:u[0-9a-fA-F]{0,3})?)?", text[behind:]) else ValueError
    if c in "[{":
        at, shut = gap(at + 1), "]" if c == "[" else "}"
        while text[at] != shut or c == ",":
            if shut == "}":
                if text[at] != '"':
                    raise ValueError
                at = gap(json_end(text, at))
                if text[at] != ":":
                    raise ValueError
                at = gap(at + 1)
            at = gap(json_end(text, at))
            c = text[at]
            if c == ",":
                at = gap(at + 1)
            elif c != shut:
                raise ValueError
        return at + 1
    for word in ("true", "false", "null"):
        if text.startswith(word, at):
            return at + len(word)
        if word.startswith(text[at:]):
            raise Ends
    if re.fullmatch(NUMBER_BEGINS, text[at:]):
        raise Ends
    m = re.compile(NUMBER).match(text, at)
    if not m:
        raise ValueError
    return m.end()


def tight_begins(form, text, tools):
    """Is this what may stand behind the mark of a call: one that the tools allow (without the mark at its end), or the beginning of one?"""
    at, cpm = 0, form == "plain tools, MiniCPM"
    def one_of(*words):
        nonlocal at
        for w in words:
            if text.startswith(w, at):
                at += len(w)
                return w
        if any(w.startswith(text[at:]) for w in words):
            raise Ends
        return None

    def blank():
        nonlocal at
        n = len(text) - at - len(text[at:].lstrip(" \t\r\n"))
        at += n
        if n > 32:
            raise ValueError
        if at == len(text):
            raise Ends
    ways = {f["name"]: (f.get("parameters") or {}) for f in (t.get("function", t) for t in tools)}
    end, endp = ('">', "</param>") if cpm else (">", "</parameter>")
    try:
        if not cpm:
            blank()
        if not one_of(' name="' if cpm else "<function="):
            return False
        name = one_of(*(n + end for n in ways))
        if not name:
            return False
        about, given = ways[name.removesuffix(end)], set()
        while True:
            blank()
            kinds = about.get("properties", {})
            k = one_of(*([] if set(kinds) <= given else ['<param name="' if cpm else "<parameter="]), *([] if cpm or set(about.get("required", [])) - given else ["</function>"]))
            if k == "</function>":
                blank()
                return False                # (not even a blank more)
            k = k and one_of(*(x + end for x in kinds if x not in given))
            if not k:
                return False
            k = k.removesuffix(end)
            given.add(k)
            t = kinds[k]
            want = [*([t["type"]] if isinstance(t.get("type"), str) else t.get("type", []))] or [n for x in t.get("enum", [t["const"]] if "const" in t else []) for n, c in JSON_KINDS.items() if isinstance(x, c)]
            if not want or "string" in want:
                marked = cpm and one_of("<![CDATA[")
                stop = "]]>" * bool(marked) + endp
                if text.find(stop, at) < 0:
                    return True
                at = text.find(stop, at) + len(stop)
                continue
            blank()
            if text[at] not in "".join({"integer": "-0123456789", "number": "-0123456789", "boolean": "tf", "array": "[", "object": "{", "null": "n"}[x] for x in want):
                return False
            at = json_end(text, at)
            blank()
            if not one_of(endp):
                return False
    except Ends:
        return True
    except ValueError:
        return False


def tight_held(binary, folder, form):
    """MiMo's and MiniCPM5's calls (src/zzxcall.s): what the client gets, and that the grammar holds them."""
    path, dice, cpm = folder / "tight.gguf", random.Random(148), form == "plain tools, MiniCPM"
    q, template = [user("go")], TOOLED[form].template
    first, last = (FN, EFN) if cpm else (TC, ETC)
    names_of = CPM_NAMES if cpm else {}
    opens, closes = (names_of.get(x, x).decode() for x in (first, last))
    more = {"starts": (b"\n", b"\n\n"), "names_of": names_of, "context": 4096}
    one = lambda name, *parameters, **x: tight(form, name, *parameters, **x)
    text = lambda t: json.dumps(t, ensure_ascii=False)

    def cut(raw, at, marks=True):
        """The tokens of a call, cut at these places; marks: the first "<param" and the first "</param>" are tokens of their own (each mark may come once)."""
        out, places = [], {0, *at, len(raw)}
        if marks and cpm:
            for mark, word in (PARAM, b"<param"), (EPARAM, b"</param>"):
                k = raw.find(word)
                if k >= 0:
                    places = {x for x in places if not k < x < k + len(word)} | {k, k + len(word)}
        places = sorted(places)
        for a, b in zip(places, places[1:]):
            x = raw[a:b]
            mark = {b"<param": PARAM, b"</param>": EPARAM}.get(x) if cpm else None
            out += [x] if mark is None else [mark] if marks and mark not in out else [x[:3], x[3:]]
        return out

    def words(t):
        return [c.encode() for c in re.findall(r"\w+|\W", t)]
    odd = " İzmir <&> \"x\" it's\n</para\\ 🌊\n"
    right = [
        ("get_weather", (("city", "Ankara"), ("days", "3")), '{"city":"Ankara","days":3}'),
        ("get_weather", (("days", "-35"), ("city", "")), '{"days":-35,"city":""}'), ("bare", (("x", "-3.5e+2"),), '{"x":-3.5e+2}'),
        ("get_weather", (("city", "12"),), '{"city":"12"}'),
        ("get_weather", (("city", odd),), '{"city":' + text(odd) + "}"),
        ("get_weather", (("city", "a</parameter</param]]"), ("days", "0")), '{"city":"a</parameter</param]]","days":0}'),
        ("get", (("ab", "true"), ("ğ", '[1, {"ab": "</param></parameter>\\n"}, []]'), ("a", "null"), ("abc", "x"), ("o", '{"ab": {"x": "}<"}}'), ("n", "[]")), '{"ab":true,"ğ":[1, {"ab": "</param></parameter>\\n"}, []],"a":null,"abc":"x","o":{"ab": {"x": "}<"}},"n":[]}'),
        ("get", (("n", "so"), ("abc", "1"), ("ğ", "[]"), ("ab", "false"), ("a", "nul")), '{"n":"so","abc":1,"ğ":[],"ab":false,"a":"nul"}'),
        *(("get", (("ab", "true"), ("ğ", "[]"), ("n", t)), '{"ab":true,"ğ":[],"n":' + text(t) + "}") for t in ("12\0x", "12\0", "{}\0", '"a"\0"', "\0")),       # (JSON up to a byte 0 is none)
        *(("get", (("ab", "true"), ("ğ", "[]"), ("a", "q"), ("n", t)), '{"ab":true,"ğ":[],"a":"q","n":' + text(t) + "}") for t in ('\0 name="', "\0<function=")),        # (what stands in the table behind the end of a text)
        ("get", (("ab", "true"), ("ğ", "[]"), ("n", '{"a":"'), ("a", 'x"}')), '{"ab":true,"ğ":[],"n":' + text('{"a":"') + ',"a":' + text('x"}') + "}"),        # (where a text may stand the first end counts, though an object would end behind it)
        ("none", (), "{}"), ("any", (), "{}"), ("bare", (), "{}"), ("bare", (("x y", "null"), ("x", "0")), '{"x y":null,"x":0}'),
        ("set", (("u", "C"),), '{"u":"C"}'), ("set", (("u", "null"), ("at", ' {"u": null, "h": 23}'), ("t", '["ab\\n", ""]')), '{"u":null,"at": {"u": null, "h": 23},"t":["ab\\n", ""]}'), ("set", (("u", "CF"), ("t", "[ \"x\" ]"), ("at", '{"h":5}')), '{"u":"CF","t":[ "x" ],"at":{"h":5}}'),
        ("wide", tuple((f"p{k}", k) for k in (63, 5, 0)), '{"p63":63,"p5":5,"p0":0}'), ("wide", tuple((f"p{k}", k) for k in range(64)), "{" + ",".join(f'"p{k}":{k}' for k in range(64)) + "}"),
    ]
    if not cpm:         # (MiniCPM5's mark is a text like any other)
        right += [("get_weather", (("city", t), ("days", "1")), '{"city":' + text(t) + ',"days":1}') for t in ("<![CDATA[x", "<![CDATA[x]]>")]
    if cpm:
        marked = "a<b&c\n", "", "a]", "]]>", "a]]>b", "</param>", "x]]></param", "<![CDATA[x", '"'
        right += [("get_weather", (("city", f"<![CDATA[{t}]]>"), ("days", "1")), '{"city":' + text(t) + ',"days":1}') for t in marked]
        right += [("get_weather", (("city", t), ("days", "1")), '{"city":' + text(t) + ',"days":1}') for t in ("<![CDATAx", "<![CDATA", " <![CDATA[a]]>", "<")]
        right += [("get", (("ab", "true"), ("ğ", "[]"), ("a", "<![CDATA[x</param>y]]>"), ("n", "<![CDATA[</param>z]]>")), '{"ab":true,"ğ":[],"a":"x</param>y","n":"</param>z"}')]
        right += [("set", (("u", "<![CDATA[CF]]>"),), '{"u":"CF"}')]
        right += [("get", (("ab", "true"), ("ğ", "[]"), ("n", "<![CDATA[1]]>")), '{"ab":true,"ğ":[],"n":"1"}')]       # (what is marked is a text)
    for name, parameters, wanted in right:
        raw = one(name, *parameters)
        for n in range(len(raw)):
            check(tight_begins(form, raw[:n], [WIDE] if name == "wide" else RULED), f"the test itself: {raw[:n]!r}")
    write(path, template, [b"so"], **more)
    falling(binary, path, form, True)
    # A parameter that the list has twice is one, and the last of them holds; those behind it keep their own schemas.
    string, listed = {"type": "string"}, {"enum": ["hello", "w"]}
    for what, properties, names in (("the first is a text", {"c": string, "@": {"enum": ["x"]}, "b": string}, {b"@": b"c"}), ("the last is a text", {"c": {"enum": ["q"]}, "b": listed, "@": string}, {b"@": b"c"}),
                                    ("three of them", {"@": {"type": "number"}, "c": {"enum": ["q"]}, "#": {"enum": ["x"]}, "b": listed}, {b"@": b"c", b"#": b"\\u0063"})):
        for b, may in (("hello", True), ("other", properties["b"] is string)):
            raw = one("g", ("c", "x"), ("b", b)).encode()
            write(path, template, [first, *cut(raw, [raw.rfind(b.encode())]), last], **more)
            with Server(binary, path) as s:
                r = raw_chat(s, names, tools=[of("g", {"type": "object", "properties": properties, "required": ["c", "b"]})])
                got = [json.loads(x["function"]["arguments"]) for x in r["message"].get("tool_calls") or []]
                check(len(got) == 1 and got[0]["c"] == "x" and (got[0]["b"] == b) == may and (may or got[0]["b"] in ("hello", "w")), f"{form}: a parameter twice, {what}, {b}", r)
                check(FALLS not in s.said(), f"{form}: a parameter twice, {what}: all are held", s.said())
    with Server(binary, path) as s:
        raw_chat(s, {b"@": b"c"}, tools=[NOW, of("g", {"type": "object", "properties": {"c": NOWHERE, "@": string, "b": NOWHERE}})], max_tokens=2)
        check(FALLS + b"1 of the parameters of the tools (the first is parameter 3 of tool 2): " in s.said(), f"{form}: a parameter twice: its place in the request", s.said())
    with ThreadPoolExecutor(4) as pool:
        def try_one(k, name, parameters, wanted):
            here = folder / f"tight{k}.gguf"
            json.loads(wanted)
            check(fits(name, wanted), f"the test itself: {name} {wanted}")
            for between in ("", "\n", " \r\n\t") if k % 3 == 0 else ("",):
                raw = one(name, *parameters, between=between).encode()
                for at in ([], range(1, len(raw)) if len(raw) < 90 else range(1, 80), sorted(dice.sample(range(1, len(raw)), 3)), [raw.find(b">") + 1]):
                    for marks in (True, False)[:1 + cpm]:
                        write(here, template, [first, *cut(raw, at, marks), last], **more)
                        with Server(binary, here) as s:
                            asked(s, q, f"{form}: {raw.decode()!r}, cut at {list(at)[:9]}, marks {marks}", "", [made(name, wanted)], "tool_calls", tools=[NOW, WIDE] if name == "wide" else RULED)
        for done in [pool.submit(try_one, k, *x) for k, x in enumerate(right)]:
            done.result()
    # White space between two parts: 32 bytes at most; around a value that is no text it goes to the client as it is.
    for blanks, may in ((" " * 32, True), ("\r\n" * 16, True), (" " * 33, False)):
        for raw in (one("get_weather", ("city", "a"), ("days", f"{blanks}5{blanks}")), one("get_weather", ("city", "a"), ("days", "5"), between=blanks)):
            write(path, template, [first, *cut(raw.encode(), [m.end() for m in re.finditer(r"\w+|\s{1,7}|\W", raw)]), last], **more)
            with Server(binary, path) as s:
                r = s.chat(q, max_tokens=400, tools=RULED)[1]["choices"][0]
                calls = [json.loads(x["function"]["arguments"]) for x in r["message"].get("tool_calls", [])]
                check((calls == [{"city": "a", "days": 5}]) == may and (calls or tight_begins(form, r["message"]["content"].removeprefix(opens), RULED)), f"{form}: {len(blanks)} blanks: {raw!r}", r)
    # What the grammar does not let through comes out as a call that fits, or not at all, and some token may always come.
    ok = ("ab", "true"), ("ğ", "[]")
    wrong = [one("nobody"), one("get_weathe"), one("get_weather"), one("get_weather", ("days", "1")), one("get_weather", ("city", "a"), ("city", "b")), one("get_weather", ("city", "a"), ("town", "b")), one("get_weather", ("city", "a"), ("day", "1")),
             one("get_weather", ("city", "a"), ("days", "x")), one("get_weather", ("city", "a"), ("days", '"1"')), one("get_weather", ("city", "a"), ("days", "1,2")), one("get_weather", ("city", "a"), ("days", "1}")), one("get_weather", ("city", "a"), ("days", "")), one("get_weather", ("city", "a"), ("days", "-")),
             one("get_weather", ("city", "a"), ("days", "01")), one("none", ("a", "1")), one("any", ("a", "1")), one("get", *ok[:1]), one("get", *ok, ok[0]), one("get", ("ab", "null"), ok[1]), one("get", ("ab", "tru"), ok[1]), one("get", ok[0], ("ğ", "[")), one("get", ok[0], ("ğ", "[1,]")), one("get", ok[0], ("ğ", "{}")), one("get", *ok, ("zz", "1")), one("get", *ok, ("", "1")),
             one("bare", ("x", "true")), one("bare", ("x y", "1")), one("none") + "x", one("none") + "<", one("none") + one("none"), "x", '\n{"name": "none", "arguments": {}}\n', one("get_weather", ("city", "a")).replace("<param", "<x"), one("get_weather", ("city", "a")).replace("param", "Param"), one("none").replace("none", ' none'), one("wide", ("p0", "1")), one("wide", ("p0", "1"), ("p63", "1"), ("p64", "1"))]
    c = ("u", "C")
    inside = [one("get_weather", ("city", "a"), ("days", "1.5")), one("set"), one("set", ("u", "F")), one("set", ("u", "CC")), one("set", ("u", "")), one("set", ("u", "nul")), one("set", ("u", "C\n")), one("set", ("u", "NULL")), one("set", c, ("at", "{}")), one("set", c, ("at", '{"h": 4}')), one("set", c, ("at", '{"h": 24}')),
              one("set", c, ("at", '{"h": 5, "x": 1}')), one("set", c, ("at", '{"h": 5, "u": "K"}')), one("set", c, ("t", "[]")), one("set", c, ("t", '["abcd"]')), one("set", c, ("t", '["a", "b", "c"]')), one("set", c, ("t", "[1]")), *(one("set", ("u", f"<![CDATA[{x}]]>")) for x in ("F", "", "null", "CC") * cpm)]     # (what only the schema does not let through)
    begun = {one("get_weather"), one("get_weather", ("days", "1")), one("get", *ok[:1]), one("wide", ("p0", "1"))} if cpm else set()       # (where the end is a mark, these are the beginning of a call)
    for raw in wrong + inside:
        check(raw in inside or tight_begins(form, raw, [WIDE] if "wide" in raw else RULED) == (raw in begun), f"the test itself: {raw!r} is no beginning")
        write(path, template, [first, *cut(raw.encode(), [m.end() for m in re.finditer(r"\w+|\W", raw)]), last, b"more"], **more)
        with Server(binary, path) as s:
            for body in ({"tools": [NOW, WIDE] if "wide" in raw else RULED}, {"parallel_tool_calls": False}):
                status, r = s.chat(q, max_tokens=300, **{"tools": RULED, **body})
                c = r["choices"][0]
                calls = [x["function"] for x in c["message"].get("tool_calls", [])]
                check(status == 200 and all(fits(x["name"], x["arguments"], True) for x in calls) and (c["finish_reason"] == "length" or calls and not c["message"]["content"]), f"{form}: a call that is not allowed: {raw!r}", r)
                check(calls or c["message"]["content"].startswith(opens) and tight_begins(form, c["message"]["content"].removeprefix(opens), body.get("tools", RULED)), f"{form}: {raw!r}: what was cut is the beginning of a call", r)
    seeds(binary, path, form, template, [*((b'<param name="', b"</par", b"am>", b'">', b"<![CDATA[", b"]]>", b' name="') if cpm else (b"</parameter>", b"<parameter=", b"</function>", b"<function=")), b"ab", b"abc", b"get", b"_weather", b"city", b"days", b"none", b"any", b"bare", b"set", b"x", b"x y", b"true", b"null", b"[]", b"[1", b"-1", b".5", b" \n", "ğ".encode()],
          ((b">", 4), (b"<", 4), (b"/", 4), (b'"', 2), (b"]", 2), (first, 5), (last, 9), (b"<|im_end|>", 2), *(((PARAM, 5), (EPARAM, 6)) if cpm else ((b"p", 2),))), names_of, opens, lambda t: tight_begins(form, t, RULED))
    # Cut by max_tokens: a call that is whole but for its mark is one with MiMo's, whose text says that it ends.
    raw = one("get_weather", ("city", "a"), ("days", "5")).encode()
    parts = [first, *cut(raw, range(1, len(raw))), last]
    letters = lambda some: b"".join(names_of.get(x, x) for x in some).decode()
    write(path, template, parts, **more)
    with Server(binary, path) as s:
        for most in range(1, len(parts) + 1):
            whole = most >= len(parts) - (not cpm)
            asked(s, q, f"{form}: {most} tokens of a call", "" if whole else letters(parts[:most]), [made("get_weather", '{"city":"a","days":5}')] if whole else [], "tool_calls" if whole else "length", max_tokens=most, tools=RULED)
    # Several calls, one alone, and a text before them.
    now, made_now = one("now").encode(), made("now", "{}")
    kit = {"tools": KITS["two tools"]}
    write(path, template, [first, now, last, b"\n"], again=True, **more)
    with Server(binary, path) as s:
        for most, n in ((3, 1), (4, 1), (7, 2), (11, 3), (40, 10)):
            asked(s, q, f"{form}: {n} calls", "", [made_now] * n, "tool_calls", max_tokens=most, **kit)
            asked(s, q, f"{form}: {n} calls, with the sampler", "", [made_now] * n, "tool_calls", max_tokens=most, temperature=0.01, top_k=40, **kit)
            asked(s, q, f"{form}: one call of {n}", "", [made_now], "tool_calls", max_tokens=most, parallel_tool_calls=False, **kit)
        asked(s, q, f"{form}: a call that is cut behind another", opens, [made_now], "tool_calls", max_tokens=5, **kit)
    write(path, template, [b"Let me", b" look.\n", first, now, last, b"\n"], **more)
    with Server(binary, path) as s:
        whole = f"Let me look.\n{opens}{now.decode()}{closes}\n"
        r = s.chat(q)[1]["choices"][0]
        check(r["message"] == {"role": "assistant", "content": whole} and r["finish_reason"] == "stop", f"{form}: without tools the marks are text", r)
        asked(s, q, f"{form}: a text before a call", "Let me look.\n", [made_now], "tool_calls", **kit)
        asked(s, q, f"{form}: a stop string before a call", "Let me", [], "stop", stop=[" look"], **kit)
        asked(s, q, f"{form}: a stop string is not looked for in a call", "Let me look.\n", [made_now], "tool_calls", stop=["now"], **kit)
        r = s.chat(q, **kit, tool_choice="none")[1]["choices"][0]
        check(opens not in r["message"]["content"] and "tool_calls" not in r["message"], f"{form}: tool_choice none: no call is opened", r)
    # A named function: the prompt opens the call.
    named = {"tool_choice": {"type": "function", "function": {"name": "get"}}}
    behind = one("get", *ok).split(">", 1)[1].encode()
    write(path, template, [*cut(behind, range(4, len(behind), 5)), last], **more | {"starts": (b">",)})
    with Server(binary, path) as s:
        asked(s, q, f"{form}: a function that must be called", "", [made("get", '{"ab":true,"ğ":[]}')], "tool_calls", **named, tools=RULED)
    # Marks are none in a call, but for the two inside MiniCPM5's, which are letters in a text, too.
    for mark in (b"<think>", b"<|start_header_id|>", b"<|im_end|>", *([] if cpm else [b"[CALL_ID]"])):
        write(path, template, [first, one("get_weather", ("city", "")).split("</")[0].encode(), mark, b"after"][:3 if mark == b"<|im_end|>" else 4], **more, kinds={b"<|im_end|>": 1} if mark == b"<|im_end|>" else {})
        with Server(binary, path) as s:
            r = s.chat(q, max_tokens=12, tools=RULED)[1]["choices"][0]
            check(r["finish_reason"] == "length" and mark.decode() not in json.dumps(r) and "after" not in json.dumps(r), f"{form}: no mark in a call: {mark}", r)
    if cpm:
        for t, tokens in (("how <param to", [b"how ", PARAM, b" to", b"</par", b"am>"]), ("<![CDATA[x</param>y]]>", [b"<![CDATA[x", EPARAM, b"y]]>", b"</par", b"am>"])):
            write(path, template, [first, b' name="get_weather"><par', b'am name="city">', *tokens, last], **more)
            with Server(binary, path) as s:
                asked(s, q, f"{form}: a mark in a text: {t}", "", [made("get_weather", '{"city":' + text(t.removeprefix("<![CDATA[").removesuffix("]]>")) + "}")], "tool_calls", tools=RULED)
        write(path, template, [first, *cut(raw, [], False), last], **more | {"names_of": {FN: b"<function", EFN: b"</function>"}})       # (a vocabulary without the two)
        with Server(binary, path) as s:
            asked(s, q, f"{form}: a vocabulary without the marks of a parameter", "", [made("get_weather", '{"city":"a","days":5}')], "tool_calls", tools=RULED)
    # A name that ends before its end, and a list that does not fit: the server says so, and the calls are read as they come.
    many, held_to = [function("much", **{f"p{i}": {"type": "string"} for i in range(70)})], b"are not held to the list"
    lists = [(many, b"does not fit"), ([of("x"), of("a>b" if not cpm else 'a"b')], held_to), ([of("f", {"type": "object", "properties": {"a>b" if not cpm else 'a"b': {}}})], held_to)]
    for tools, message in lists:
        for raw, wanted in ((one("nobody", ("a", "x"), ("n", "1"), ("a b", ""), between="\n"), made("nobody", '{"a":"x","n":1,"a b":""}')), (one("f"), made("f", "{}")), (one(""), None), (one("f") + "x", None), (one("f")[:-3] if not cpm else one("f")[:-1], None), (one("f", ("a", "1")).replace("</param", "</Param"), None),
                            (one("f", ("a", "1")).replace("param", "Param"), None), ("", None), ("x", None), (one("f", ("a" * 6000, "1")), made("f", json.dumps({"a" * 6000: 1}, separators=(",", ":"))))):
            write(path, template, [first, *([raw.encode()] if raw else []), last], **more)
            with Server(binary, path) as s:
                asked(s, q, f"{form}: a list that holds nothing: {raw[:90]!r}", "" if wanted else f"{opens}{raw}{closes}", [wanted] if wanted else [], "tool_calls" if wanted else "stop", tools=tools)
                check(message in s.said(), f"{form}: the server says that the calls are not held", s.said()[-300:])
    write(path, template, [first, one("f").encode()], **more)       # (the mark at the end is missing)
    with Server(binary, path) as s:
        asked(s, q, f"{form}: an answer that ends inside a call", f"{opens}{one('f')}" if cpm else "", [] if cpm else [made("f", "{}")], "stop" if cpm else "tool_calls", tools=many)
    if cpm:             # in the queue: Python's repr() makes four bytes of one, also in a call of before
        grown = [user("a"), said("", tool_calls=[call("now", {"a": ["\x7f" * 9900]})]), tool("1"), user("go")]
        D.in_queue(binary, folder, "queue5.gguf", lambda path: write(path, template, [b"a"], (b"\n", b"\n\n"), again=True, context=40960, names_of=names_of), 3, [{"tools": [WEATHER, NOW]}], {"a call that grows": {"messages": grown}})


CALL_MARK, ARGS, CALL_ID = b"[TOOL_CALLS]", b"[ARGS]", b"[CALL_ID]"
NAMED = {CALL_ID: b"<|unused_5|>", ARGS: b"<|unused_6|>"}        # these marks are text


def cut_at(text, letters, *at):
    """The tokens of a call of Mistral's: its marks, or their letters, and the text between them, cut at these places."""
    out = []
    for part in [text] if letters else re.split(r"(\[ARGS\]|\[CALL_ID\])", text):
        raw = part.encode()
        if raw in (ARGS, CALL_ID) and not letters:
            out.append(raw)
        elif raw:
            cuts = [0, *sorted({k % len(raw) for k in at} - {0}), len(raw)]
            for x in (raw[a:b] for a, b in zip(cuts, cuts[1:])):
                out += [x[:3], x[3:]] if x in (ARGS, CALL_ID) else [x]      # (a token of its own would be the mark)
    return out


def mistral_answers(binary, folder, form):
    """What a client gets of the calls of Mistral's models, and that the grammar holds them."""
    kind, template, path = MISTRAL[form], TOOLED[form].template, folder / "mistral.gguf"
    q, free, kit = [user("go")], {"tools": [*KITS["two tools"], FREE]}, {"tools": KITS["two tools"]}
    nemo, ids, dice, gap = kind > 5, 2 < kind < 6, random.Random(137), " " * (kind == 8)
    here = {"starts": (b"[/INST]",), "end": b"</s>"}
    now, NINE = made("now", "{}"), "abcDEF123"
    def one(name, arguments, id=NINE):
        return (f'{{"name": "{name}", "arguments": {arguments}' + (f', "id": "{id}"' if id else "") + "}" if nemo else
                name + (f"[CALL_ID]{id}" if ids and id else "") + f"[ARGS]{arguments}")
    def several(*x):
        return gap + "[" + ", ".join(x) + "]" if nemo else "".join(x)
    def has_ids(s, what, *wanted, **more):
        """Every id has nine letters or digits and is another; the model's own where it wrote one."""
        r = s.chat(q, **more)[1]["choices"][0]["message"].get("tool_calls", [])
        have = [c["id"] for c in r]
        check(len(set(have)) == len(have) == len(wanted) and all(re.fullmatch("[A-Za-z0-9]{9}", i) for i in have) and all(w in (None, h) for h, w in zip(have, wanted))
              and all((w is None) == (h not in (NINE, "ZYX987wvu")) for h, w in zip(have, wanted)), f"{form}: the ids, {what}", (have, wanted))
        have = [c["id"] for x in s.stream(q, **more) if x["choices"] for c in x["choices"][0]["delta"].get("tool_calls", [])]
        check(len(have) == len(wanted) and all(w in (None, h) for h, w in zip(have, wanted)), f"{form}: the ids in a stream, {what}", (have, wanted))

    odd = '{ "a" :"\\u0130 \\/ }{\\"[ARGS\\"" ,"b":[1.0, {"c": null}]}'
    weather = '{"city": "İzmir 🌊", "days": 3}'
    own = NINE if nemo or ids else None
    cases = {       # what stands behind the mark -> the text of the answer, the calls, their ids
        several(one("now", "{}")): ("", [now], [own]), several(one("get_weather", weather)): ("", [made("get_weather", weather)], [own]),
        several(one("nobody", odd)): ("", [made("nobody", odd)], [own]), several(one("now", "{}", None)): ("", [now], [None]),
        several(one("now", "{}")) + " \n": ("", [now], [own]), several(one("now", "{}")) + " So.": (" So.", [now], [own]),
        "": ("[TOOL_CALLS]", [], []), "now": ("[TOOL_CALLS]now", [], []), "now()": ("[TOOL_CALLS]now()", [], []), " \n": ("[TOOL_CALLS] \n", [], []), "[]": ("[TOOL_CALLS][]", [], []), "[ ] x": ("[TOOL_CALLS][ ] x", [], []),
        several(one("now", "[1]")): (None, [], []), several(one("now", '{"a": tru}')): (None, [], []), several(one("", "{}")): (None, [], []), several(one("now", '{"a": 1'))[:-1]: (None, [], []),
    }
    if nemo:
        two = several(one("now", "{}"), one("get_weather", weather, "ZYX987wvu"))
        cases |= {two: ("", [now, made("get_weather", weather)], [NINE, "ZYX987wvu"]), several(one("now", "{}"), one("now", "{}")): ("", [now] * 2, [NINE, None]), several(*[one("now", "{}", "abc")] * 3): ("", [now] * 3, [None] * 3),
                  several(one("now", "{}"))[:-1]: ("", [now], [NINE]), several(one("now", "{}"))[:-1] + ",": (None, None, None), two[:-9]: (None, None, None), several(one("now", "{}"), "7"): ("[TOOL_CALLS]7]", [now], [NINE]),
                  several(one("now", "{}"), '{"x": 1}', one("now", "{}")): ('[TOOL_CALLS]{"x": 1}, ' + one("now", "{}") + "]", [now], [NINE]),
                  ' [ {"arguments": "{\\"a\\": 1}", "name": "n\\u00e9w"} , {"name": "now"} ] ': ("", [made("néw", '{"a": 1}'), now], [None, None]), several('{"arguments": {}}'): (None, [], []), several('{"name": 7}'): (None, [], [])}
        cut = two[:-9]
        cases[cut] = ("[TOOL_CALLS]" + cut[cut.index('{"name": "get'):], [now], [NINE])
        cases[several(one("now", "{}"))[:-1] + ","] = ("[TOOL_CALLS]", [now], [NINE])
    else:
        cases |= {" now [ARGS] {\"a\": 1}": ("", [made("now", '{"a": 1}')], [None]), "now[ARGS]": (None, [], []), "now{}": (None, [], []), "now[ARGS]{} {}": (" {}", [now], [None])}
    if ids:
        cases |= {"now[CALL_ID]abc[ARGS]{}": ("", [now], [None]), "now[CALL_ID]abc-EF123[ARGS]{}": ("", [now], [None]), "now[CALL_ID]abcDEF123": (None, [], [])}
    for letters in (False,) if nemo else (False, True):
        for text, (content, calls, wanted) in cases.items():
            content = (f"[TOOL_CALLS]{text}" if content is None else content).removeprefix(gap)      # (a blank before an answer is of the template)
            for at in ((), range(1, 90), [dice.randrange(1, 99) for _ in range(3)]):
                write(path, template, [CALL_MARK, *cut_at(text, letters, *at)], names_of=NAMED if letters else {}, **here)
                what = f"a call: {text!r}, cut at {[*at][:5]}, letters {letters}"
                with Server(binary, path) as s:
                    asked(s, q, f"{form}: {what}", content, calls, "tool_calls" if calls else "stop", **free)
                    if calls:
                        has_ids(s, what, *wanted, **free)
                        asked(s, q, f"{form}: {what}, one call", "", calls[:1], "tool_calls", parallel_tool_calls=False, **free) if len(calls) > 1 or content else None
        # Under the grammar: the same calls, whole and cut.
        for text, name, arguments in ((several(one("now", "{}")), "now", "{}"), (several(one("get_weather", weather)), "get_weather", weather), (several(one("get_weather", '{"city":"a"}')), "get_weather", '{"city":"a"}')):
            wanted = made(name, arguments)
            for at in ((), range(1, 90), [dice.randrange(1, 99) for _ in range(3)]):
                parts = cut_at(text, letters, *at)
                write(path, template, [CALL_MARK, *parts], names_of=NAMED if letters else {}, **here)
                what = f"{form}: held: {text!r}, cut at {[*at][:5]}, letters {letters}"
                with Server(binary, path) as s:
                    asked(s, q, what, "", [wanted], "tool_calls", **kit)
                    asked(s, q, f"{what}, one call", "", [wanted], "tool_calls", parallel_tool_calls=False, **kit)
                    has_ids(s, what, own, **kit)
                    for most in range(1, len(parts) + 2) if len(parts) < 12 else ():
                        got = b"".join(parts[:most - 1]).decode("utf-8", "ignore")
                        is_one = most > len(parts) or nemo and got == text[:-1]
                        asked(s, q, f"{what}, {most} tokens", "" if is_one else f"[TOOL_CALLS]{got}", [wanted] if is_one else [], "tool_calls" if is_one else "length", max_tokens=most, **kit)
        # What may not be: another name, no name, arguments that the tool does not have or that lack one, an id of another length, text behind a call.
        bad = [one("nobody", "{}"), one("now", '{"a": 1}'), one("get_weather", "{}"), one("get_weather", '{"days": 3}'), one("get_weather", '{"city": 7}'), one("no", "{}"), one("now ", "{}"), one("now", "[]"), one("now", "{}") + " So.", "So."]
        no_id = [one("now", "{}", id) for id in ("abc", "abcDEF1234", *(f"abc{c}EF123" for c in "-/:@[`{"))] if own else []
        bad += no_id or [one("now", "{}").replace("[ARGS]", "[CALL_ID]abcDEF123[ARGS]")]
        bad += [one("now", "{}", None), "{}", one("now", "{}").replace('"id"', '"ix"')] if nemo else []
        for text in bad:
            write(path, template, [CALL_MARK, *cut_at(several(text), letters, *range(1, 90)), b"more"], names_of=NAMED if letters else {}, **here)
            with Server(binary, path) as s:
                for choice in ("auto", "required", {"type": "function", "function": {"name": "get_weather"}}):
                    status, r = s.chat(q, max_tokens=70, tool_choice=choice, **kit)
                    c = r["choices"][0]
                    content = c["message"]["content"] or ""
                    ok = status == 200 and "more" not in content and "So" not in content and c["finish_reason"] in ("length", "tool_calls")
                    if ok and content:
                        ok = c["finish_reason"] == "length" and content.startswith("[TOOL_CALLS]")
                        rest = content.removeprefix("[TOOL_CALLS]")
                        if nemo:
                            head = [f'[{{"name":"{n}","arguments":{{' for n in ("now", "get_weather")]
                            rest = re.sub(r"\s", "", rest)
                        else:
                            head = [f"{n}{i}[ARGS]" for n in ("now", "get_weather") for i in ([""] if not ids else ["", "[CALL_ID]" + (re.search(r"\[CALL_ID\]([A-Za-z0-9]{9})", rest) or [0, "123456789"])[1]])]
                        ok = ok and (any(h.startswith(rest) or rest.startswith(h) for h in head) or ids and re.fullmatch(r"(now|get_weather)\[CALL_ID\][A-Za-z0-9]{0,9}", rest))
                    for x in c["message"].get("tool_calls", []):
                        f, a = x["function"]["name"], json.loads(x["function"]["arguments"])
                        ok = ok and (f == "now" and not a and not isinstance(choice, dict) or f == "get_weather" and isinstance(a.pop("city", None), str) and isinstance(a.pop("days", 1), (int, float)) and not a)
                    if text in no_id:   # (the server gives a call without a right id one of its own: only that there is none shows that the grammar held)
                        ok = ok and not any(x["function"]["name"] == "now" for x in c["message"].get("tool_calls", [])) and not re.search(r'(\[CALL_ID\]|"id": ?")[A-Za-z0-9]{10}', content)
                    check(ok, f"{form}: a call that is not allowed: {text!r}, tool_choice {choice}, letters {letters}", r)
        # A call that must be made, and a function that must be called.
        named = {"tool_choice": {"type": "function", "function": {"name": "now"}}}
        first = [b"{}"] if not nemo and not ids else [NINE.encode(), *([b"[ARGS]", b"{}"] if not letters else [b"[AR", b"GS]{}"])] if ids else [b" {}", f', "id": "{NINE}"'.encode(), b"}]"]
        write(path, template, first, starts=(b":",) if nemo else (b"]",) if letters else (CALL_ID,) if ids else (ARGS,), end=b"</s>", names_of=NAMED if letters else {})
        with Server(binary, path) as s:
            asked(s, q, f"{form}: a function that must be called, letters {letters}", "", [now], "tool_calls", **named, **kit)
            asked(s, q, f"{form}: a function that must be called, held to nothing, letters {letters}", "", [now], "tool_calls", **named, **free)
            has_ids(s, "a function that must be called", own, **named, **kit)
            asked(s, q, f"{form}: a function with a quotation mark in its name that must be called, letters {letters}", "", [made('a "b"', "{}")], "tool_calls", tool_choice={"type": "function", "function": {"name": 'a "b"'}}, **free)
            s.chat(q, max_tokens=1, **named, **kit)
            names = [NAMED.get(t, t) if letters else t for t in D.TOKENS]
            have = D.text_of(type("", (), {"names": names}), s.ids()).decode()
            check(have.endswith(f"[INST]{gap}go[/INST][TOOL_CALLS]" + (gap + '[{"name": "now", "arguments":' if nemo else "now[CALL_ID]" if ids else "now[ARGS]")), f"{form}: the prompt opens the call", have[-90:])
            check(nemo or (s.ids()[-1] in (ID[ARGS], ID[CALL_ID])) != letters, f"{form}: the mark is a token where the vocabulary has it", s.ids()[-9:])
        text = several(one("now", "{}"))
        write(path, template, cut_at(text, letters, 2), starts=(CALL_MARK,), end=b"</s>", names_of=NAMED if letters else {})
        with Server(binary, path) as s:
            asked(s, q, f"{form}: a call that must be made", "", [now], "tool_calls", tool_choice="required", **kit)
        # Without tools the marks are text; a text before a call; an answer that goes on calling.
        write(path, template, [b"Let me", b" look.", CALL_MARK, *cut_at(text, letters)], names_of=NAMED if letters else {}, **here)
        with Server(binary, path) as s:
            for _ in range(2):
                r = s.chat(q)[1]["choices"][0]
                check(r["message"] == {"role": "assistant", "content": f"Let me look.[TOOL_CALLS]{text}"} and r["finish_reason"] == "stop", f"{form}: without tools the marks are text", r)
                asked(s, q, f"{form}: a text before a call", "Let me look.", [now], "tool_calls", **kit)
                asked(s, q, f"{form}: a stop string is not looked for in a call", "Let me look.", [now], "tool_calls", stop=["now"], **kit)
                asked(s, q, f"{form}: a stop string before a call", "Let me", [], "stop", stop=[" look"], **kit)
                r = s.chat(q, **kit, tool_choice="none")[1]["choices"][0]
                check("[TOOL_CALLS]" not in r["message"]["content"] and "tool_calls" not in r["message"], f"{form}: tool_choice none", r)
        write(path, template, [CALL_MARK, *cut_at(text, letters)], names_of=NAMED if letters else {}, again=True, **here)
        size = 1 + len(cut_at(text, letters))
        with Server(binary, path) as s:
            if nemo:                    # (its calls stand in one array: behind it comes the end)
                asked(s, q, f"{form}: one array", "", [now], "tool_calls", max_tokens=40, **kit)
            for n in (1, 2, 5) if not nemo else ():
                for more in ({}, {"temperature": 0.01, "top_k": 40}):
                    asked(s, q, f"{form}: {n} calls", "", [now] * n, "tool_calls", max_tokens=size * n, **more, **kit)
                asked(s, q, f"{form}: one call of {n}", "", [now], "tool_calls", max_tokens=size * n, parallel_tool_calls=False, **kit)
                asked(s, q, f"{form}: {n} calls, and one that is cut", "[TOOL_CALLS]", [now] * n, "tool_calls", max_tokens=size * n + 1, **kit)
                has_ids(s, f"{n} calls", own, *[None] * (n - 1), max_tokens=size * n, **kit)
        # The next request goes on where the answer ended.
        write(path, template, [CALL_MARK, *cut_at(text, letters)], names_of=NAMED if letters else {}, **here)
        with Server(binary, path) as s:
            long = [user("go " * 50)]
            r = s.chat(long, **kit)[1]
            names = type("", (), {"names": [NAMED.get(t, t) if letters else t for t in D.TOKENS]})
            before, m = D.text_of(names, s.ids()).decode(), r["choices"][0]["message"]
            again = s.chat([*long, m, tool("20", m["tool_calls"][0]["id"])], **kit)[1]["usage"]
            behind = D.text_of(names, s.ids()).decode().removeprefix(before)
            check(again["prompt_tokens_details"]["cached_tokens"] >= r["usage"]["prompt_tokens"] and behind.startswith(f"[TOOL_CALLS]{text}</s>[TOOL_RESULTS]"), f"{form}: a call goes on in its conversation", (again, behind))
    if not ids:                         # a mark as a token is no text of a string
        begun, ended = ('[{"name": "get_weather", "arguments": {"city": "', '"}, "id": "abcDEF123"}]') if nemo else ('get_weather[ARGS]{"city": "', '"}')
        for mark in (CALL_ID, b"[TOOL_CONTENT]", b"[INST]"):
            write(path, template, [CALL_MARK, *cut_at(begun, False), mark, *cut_at(ended, False)], **here)
            with Server(binary, path) as s:
                c = s.chat(q, max_tokens=90, **kit)[1]["choices"][0]
                said_it = (c["message"]["content"] or "") + "".join(x["function"]["arguments"] for x in c["message"].get("tool_calls", []))
                check(mark.decode() not in said_it and (c["message"].get("tool_calls") or said_it.startswith("[TOOL_CALLS]" + begun)), f"{form}: {mark} in a string of the arguments", c)
    write(path, template, [b"So."], names_of={CALL_MARK: b"<|unused_9|>"}, **here)
    with Server(binary, path) as s:     # without the mark of the calls there are no tools
        check(s.chat(q)[0] == 200 and s.chat(q, **kit)[0] == 400, f"{form}: a vocabulary without the mark of the calls", s.chat(q, **kit))
    write(path, template, [b"[THINK]", b"hm", b" So."], names_of={b"[/THINK]": b"<|unused_9|>"}, **here)
    with Server(binary, path) as s:     # nor is there reasoning without its second mark
        asked(s, q, f"{form}: a vocabulary without the end of the reasoning", "[THINK]hm So.", [], "stop", **kit)
    if kind == 8 or not KNOWN:          # (the marks of the reasoning are of later models, and nothing to a template that is run)
        return
    # The reasoning between its marks, at the beginning of an answer; elsewhere they are left out, as those of the other models.
    text = several(one("now", "{}"))
    for tokens, reason, content, calls in (([b"[THINK]", b"hm", b"[/THINK]", b"So."], "hm", "So.", []), ([b"[THINK]", b"hm", b"[/THINK]", CALL_MARK, *cut_at(text, False)], "hm", "", [now]), ([b"So.", b"[THINK]", b"hm", b"[/THINK]"], "", "So.hm", [])):
        write(path, template, tokens, **here)
        with Server(binary, path) as s:
            for more in ({}, {"enable_thinking": True}, {"enable_thinking": False}):
                asked(s, q, f"{form}: reasoning: {tokens}, {more}", content, calls, "tool_calls" if calls else "stop", reason, **more, **kit)
            if not calls:
                asked(s, q, f"{form}: reasoning without tools: {tokens}", content, [], "stop", reason)


def mistral_held(binary, folder, form):
    """The calls of Mistral's models under the grammar of the tools of the request (src/zzmtool.s), as held() for those between marks: every kind
    of arguments, two calls in one array, white space, tokens that come by chance, and names that no grammar can be made of."""
    kind, template, path, dice = MISTRAL[form], TOOLED[form].template, folder / "mheld.gguf", random.Random(1137)
    q, kit, nemo, ids = [user("go")], {"tools": RULED}, kind > 5, 2 < kind < 6
    here, NINE = {"starts": (b"[/INST]",), "end": b"</s>", "context": 4096}, "abcDEF123"
    def one(name, arguments, id=NINE):
        return f'{{"name": "{name}", "arguments": {arguments}, "id": "{id}"}}' if nemo else name + f"[CALL_ID]{id}" * ids + f"[ARGS]{arguments}"
    def array(*x):
        return "[" + ", ".join(x) + "]" if nemo else "".join(x)
    def said_with(parts, letters=False):
        write(path, template, [CALL_MARK, *parts], names_of=NAMED if letters else {}, **here)
        return Server(binary, path)
    for k, (name, arguments) in enumerate(RIGHT):
        for letters in (False,) if nemo or k % 3 else (False, True):
            text = array(one(name, arguments))
            for at in ((), range(1, 90), sorted(dice.sample(range(1, 200), 3))):
                with said_with(cut_at(text, letters, *at), letters) as s:
                    asked(s, q, f"{form}: {text!r}, cut at {[*at][:9]}, letters {letters}", "", [made(name, arguments)], "tool_calls", tools=[NOW, WIDE] if name == "wide" else RULED)
    if nemo:                            # two calls in the array, and that parallel_tool_calls false leaves one, with nothing written behind it
        far = '{"city": "a town with a rather long name by the sea", "days": 3}'
        first, second = one("none", "{}"), one("get_weather", far, "ZYX987wvu")
        for text in (array(first, second), f" [ {first} ,\n{second}\t]\r\n", f"[{first},{second}]"):
            for at in ((), range(1, 150)):
                with said_with(cut_at(text, False, *at)) as s:
                    asked(s, q, f"{form}: two calls, {text!r}, cut at {[*at][:3]}", "", [made("none", "{}"), made("get_weather", far)], "tool_calls", **kit)
                    if at:              # (in one token it cannot come)
                        asked(s, q, f"{form}: one call of two, {text!r}", "", [made("none", "{}")], "tool_calls", parallel_tool_calls=False, **kit)
                        n = s.chat(q, parallel_tool_calls=False, **kit)[1]["usage"]["completion_tokens"]
                        check(n < len(first) + 45, f"{form}: the array ends behind its first call", (n, len(first), len(text)))
        for text, may in ((" " * 32 + array(first), True), ("[" + " " * 32 + first + "\n" * 32 + "]", True), ("[" + first + "," + "\t" * 32 + first + " ]", True), ("[" + first + " " * 20 + "]" + " " * 20, True), (" " * 20 + "[" + " " * 20 + first + "]", True), (" " * 33 + array(first), False), ("[" + " " * 33 + first + "]", False), ("[" + first + " " * 33 + "]", False)):
            parts = [c.encode() for c in re.findall(r"\w+|\W", text)]
            with said_with(parts) as s:
                r = s.chat(q, max_tokens=60 + len(parts), **kit)[1]
                c, n = r["choices"][0], r["usage"]["completion_tokens"]
                check("\0" not in (c["message"]["content"] or "") and (n == 1 + len(parts) and bare(c["message"].get("tool_calls", [])) == [made("none", "{}")] * text.count("none")) == may, f"{form}: white space: {text!r}", (len(parts), r))
    if ids:                             # the id stands once
        for letters in (False, True):
            with said_with([b"none", *([b"[CALL", b"_ID]"] if letters else [CALL_ID]), NINE.encode(), b"[CALL_", b"ID]", b"ZYX987wvu", *([b"[AR", b"GS]"] if letters else [ARGS]), b"{}", b"more"], letters) as s:
                r = s.chat(q, max_tokens=60, **kit)[1]["choices"][0]
                calls = r["message"].get("tool_calls")      # (the reader would take both for one, and no id has that length)
                check(calls and calls[0]["id"] == NINE or not calls and r["finish_reason"] == "length" and r["message"]["content"].count("[CALL_ID]") < 2 and "more" not in r["message"]["content"], f"{form}: a second id, letters {letters}", r)
    # Nearly any token, as the sampler takes them: whatever comes out fits, with the short cuts of the sampler and without, and there is always one that may come.
    say = [b'{"', b'": ', b'", "', b'"}', b"}}\n", b"}}", b'{"name": "', b'", "arguments": {', b"arguments", b"ab", b"abc", b"get", b"_weather", b"city", b"days", b"none", b"any", b"bare", b"set", b"x", b"x y", b"true", b"null", b"[]", b"[1", b"-1", b".5", b" \n",
           b'\\"', "ğ".encode(), b"[AR", b"GS]", b"[CALL", b"_ID]", b"[ARGS]{", b"abcDEF12", b"12345", b', "id": "', b'"id"', b"[{", b"}, {", b"}]", b"get[ARGS]{", b"none[CALL_ID]", b"3[ARGS]", b'{"city": "a"}', b"{}", b"[TOOL_CALLS"]
    for letters in (False,) if nemo else (False, True):
        names, ours, m = spoken(template, say, b"</s>", context=4096)
        then = np.zeros((512, 512), np.float32)
        then[len(names):, :] = -30
        for t, w in ((b'"', 5), (b"}", 4), (b",", 2), (b":", 2), (b"[", 2), (b"]", 4), (CALL_MARK, 5), (b"</s>", 3), (ARGS, 5), (CALL_ID, 4)):
            then[ID[t] if t in MARKS else t[0], :] = w
        then[ours, :] = 3
        then[:len(names)] += np.random.RandomState(137).normal(0, 1.2, (len(names), 512)).astype(np.float32)
        then[0] = -30               # (a byte 0 comes where none may come, and else nowhere)
        then /= np.sqrt(512)
        m.tensors["token_embd.weight"], m.tensors["output.weight"] = (np.eye(512, dtype=np.float32), (512, 512)), (then, (512, 512))
        m.keys["tokenizer.ggml.tokens"] = (dc.ARR, [D.mapped(t) for t in names[:D.FIRST]] + [NAMED.get(t, t) if letters else t for t in D.TOKENS[D.FIRST:]] + [D.mapped(t) for t in names[len(D.TOKENS):]])
        m.keys["tokenizer.ggml.token_type"] = (dc.ARR, np.array([1] * D.FIRST + [3] * 3 + [4] * 4 + [3] * (len(MARKS) - 7) + [1] * (len(names) - len(D.TOKENS)), dtype=np.int32))
        m.write(path)
        said_so = []
        for options in ((), ("-G",)):
            seen, texts = {}, []
            with Server(binary, path, *options) as s:
                for seed in range(90):
                    name = ("get", "bare", "none", "any", "get_weather")[seed // 3 % 5]
                    more = ({"tool_choice": "required"}, {"tool_choice": {"type": "function", "function": {"name": name}}}, {})[seed % 3] | ({"parallel_tool_calls": False} if seed % 4 == 0 else {})
                    most = (400, 400, 60, 20, 7, 3)[seed % 6]
                    status, r = s.chat(q, max_tokens=most, seed=seed + 1, temperature=1.0, top_k=(0, 40)[seed % 2], top_p=1.0, min_p=0.0, **more, **kit)
                    c = r["choices"][0]
                    calls, content, cut = c["message"].get("tool_calls", []), c["message"]["content"] or "", r["usage"]["completion_tokens"] == most
                    texts.append((content, bare(calls), c["finish_reason"]))
                    for x in calls:
                        seen[x["function"]["name"]] = seen.get(x["function"]["name"], 0) + 1
                    check(status == 200 and all(fits(x["function"]["name"], x["function"]["arguments"]) and re.fullmatch("[A-Za-z0-9]{9}", x["id"]) for x in calls) and len({x["id"] for x in calls}) == len(calls)
                          and (cut or "[TOOL_CALLS]" not in content) and "\0" not in content and (calls or cut or seed % 3 == 2) and (seed % 3 != 1 or not calls or calls[0]["function"]["name"] == name) and (seed % 4 or len(calls) < 2),
                          f"{form}: what seed {seed} says {options}, letters {letters}", (more, most, r))
            check(len(seen) >= len(RULED) - 1 and sum(seen.values()) >= 30, f"{form}: the seeds make calls, letters {letters}", seen)
            said_so.append(texts)
        check(said_so[0] == said_so[1], f"{form}: the short cuts change nothing, letters {letters}", [k for k, (a, b) in enumerate(zip(*said_so)) if a != b])
    # A name up to a mark: one with a bracket or with a blank at an end cannot be told from another, and the calls are held to nothing.
    for name, may in ((" now", nemo), ("now ", nemo), ("a[", nemo), ("[", nemo), ("a b", True), ("a]", True), ("_", True)):
        with said_with(cut_at(array(one("nobody", "{}")), False)) as s:
            r = s.chat(q, max_tokens=60, tools=[NOW, of(name)])[1]["choices"][0]
            check((b"are not held to the list" in s.said()) != may and (bare(r["message"].get("tool_calls", [])) == [made("nobody", "{}")]) != may, f"{form}: a tool with the name {name!r}", (r, s.said()[-300:]))


def kept(binary, folder):
    """The next request with the call and what the tool gave goes on where the answer ended."""
    path = folder / "kept.gguf"
    for form, template in {"Qwen2.5": hermes(), **PLAIN}.items():
        mark, text, _, _ = SAYS.get(form, ("", '\n{"name": "now", "arguments": {}}\n', "", ""))
        first, last = (FN, EFN) if mark == "<function" else (TC, ETC)
        write(path, template, [first, text.encode(), last], (b"\n", b"\n\n"), names_of=CPM_NAMES if first == FN else {})
        with Server(binary, path) as s:
            q, kit = [user("go " * 50)], {"tools": KITS["two tools"]}
            r = s.chat(q, **kit)[1]
            m = r["choices"][0]["message"]
            again = s.chat([*q, m, tool("20", m["tool_calls"][0]["id"])], **kit)[1]["usage"]
            less = 30 if form == "plain tools, sent" else 4         # (its prompt has a reasoning that is not there when the answer comes back)
            check(again["prompt_tokens_details"]["cached_tokens"] >= r["usage"]["prompt_tokens"] - less, f"{form}: a call goes on in its conversation", (r["usage"], again))


def plain_llama(binary, folder):
    """The calls of the plain templates that have Llama 3's: in an answer and a stream, those that must be made, what is none, and that the next request goes on behind one."""
    path, now = folder / "plain-llama.gguf", made("now", "{}")
    q, kit = [user("go " * 50)], {"tools": KITS["two tools"]}
    for form, template in LLAMAS.items():
        TOOLED[form].write(path)
        with Server(binary, path) as s:         # answers with reasoning behind the last question, which may be the message with the tools, and before it
            why = said("b") | {"reasoning_content": "why"}
            for first, more in itertools.product(([], [system("s")]), ([], [why], [user("c")], [user("c"), why], [said("", tool_calls=[call("now", "{}")]), tool("1"), why])):
                talk = [*first, user("a"), why, *more]
                have = s.chat(talk, max_tokens=1, **kit)
                want = D.rendered(TOOLED[form].template, plain(talk), **kit)
                check(have[0] == 200 and D.text_of(TOOLED[form], s.ids()).decode() == spelled(TOOLED[form], want), f"{form}: reasoning in {[m['role'] for m in talk]}", (have, D.text_of(TOOLED[form], s.ids()), want))
        write(path, template, [b'{"name": "now", "parameters": {}}'], (b"\n\n",), context=4096)
        with Server(binary, path) as s:
            for more in {}, {"tool_choice": "required"}, {"tools": [*KITS["two tools"], FREE]}:
                asked(s, q, f"{form}: a call, {more}", "", [now], "tool_calls", **{**kit, **more})
            r = s.chat(q, **kit)[1]
            m = r["choices"][0]["message"]
            again = s.chat([*q, m, tool("20", m["tool_calls"][0]["id"])], **kit)[1]["usage"]
            check(again["prompt_tokens_details"]["cached_tokens"] >= r["usage"]["prompt_tokens"], f"{form}: a call goes on in its conversation", (r["usage"], again))
            r = s.chat(q, response_format={"type": "json_object"}, max_tokens=9, **kit)
            check(r[0] == 200 and not r[1]["choices"][0]["message"].get("tool_calls"), f"{form}: a JSON answer has no call", r)
            asked(s, q, f"{form}: without tools it is text", '{"name": "now", "parameters": {}}', [], "stop")
        write(path, template, [b" {}", b"}"], (b":",), context=4096)
        with Server(binary, path) as s:
            asked(s, q, f"{form}: a function that must be called", "", [now], "tool_calls", tool_choice={"type": "function", "function": {"name": "now"}}, **kit)


def refusals(binary, folder):
    """No tools without the form, and none without the marks as tokens."""
    q, kit = [user("a")], {"tools": KITS["one tool"]}
    path = folder / "none.gguf"
    names = [{TC: b"<|unused_1|>"}.get(t, t) for t in D.TOKENS]
    kinds = model("qwen2", hermes(), b"<|im_end|>", bias="qkv", bos=False)
    kinds.keys["tokenizer.ggml.token_type"] = (dc.ARR, np.array([1] * D.FIRST + [1 if t == ETC else 3 for t in MARKS], dtype=np.int32))
    no_kinds = model("qwen2", hermes(), b"<|im_end|>", bias="qkv", bos=False)
    no_kinds.keys.pop("tokenizer.ggml.token_type", None)
    for what, m in (("no kinds of tokens", no_kinds), ("a plain form without tools", model("qwen2", D.LATER, b"<|im_end|>", bias="qkv", bos=False)), ("another form", model("qwen2", D.CHATML, b"<|im_end|>", bias="qkv", bos=False)), ("no such token", model("qwen2", hermes(), b"<|im_end|>", bias="qkv", bos=False, tokens=names)),
                    ("a token that is no mark", kinds), ("DeepSeek-R1", model("qwen2", D.deep(), D.DEEP_END, bias="qkv", bos=False)),
                    ("DeepSeek-R1-0528", model("qwen3", D.deep(True), D.DEEP_END, KL=32, qknorm=True, bos=False)),
                    ("Mistral", model("llama", D.mistral(), b"</s>", bos=False)), ("Nemo", model("llama", D.mistral(False), b"</s>", bos=False))):
        m.write(path)
        with Server(binary, path) as s:
            for body in ({"messages": q, **kit}, {"messages": q, **kit, "tool_choice": "required"}, {"messages": [*q, said("", tool_calls=[call("f", "{}")])]}, {"messages": [*q, tool("x")]}):
                status, r = s.chat(**{"max_tokens": 1, **body})
                check(status == 400 and ("tools" in r["error"]["message"] or "role" in r["error"]["message"]), f"{what}: refused", (status, r))
            check(s.chat(q, max_tokens=1, **kit, tool_choice="none")[0] == 200, f"{what}: tools that must not be used")


def plain_calls(binary, folder):
    """The calls of the plain templates: behind reasoning, with a prompt that opens it or one that does not, and calls that must be made."""
    path, now = folder / "plain.gguf", made("now", "{}")
    q, kit = [user("go")], {"tools": KITS["two tools"]}
    for form, template in PLAIN.items():
        mark, text, end, named = SAYS.get(form, ("<tool_call>", '\n{"name": "now", "arguments": {}}\n', "</tool_call>", '\n{"name": "now", "arguments":'))
        first, last = (FN, EFN) if mark == "<function" else (TC, ETC)
        it = [first, text.encode(), last]
        here = {"starts": (b"\n", b"\n\n"), "context": 4096, "names_of": CPM_NAMES if first == FN else {}}
        opened = form in ("plain tools, cut", "plain tools, sent", "plain tools, MiniCPM")
        write(path, template, it, **here)
        shut = "<think>\n\n</think>\n\n" * opened
        for more, begin in (({"enable_thinking": False}, shut if form != "plain tools, sent" else "<think>\n"), ({"tool_choice": "required"}, shut + mark),
                            ({"tool_choice": {"type": "function", "function": {"name": "now"}}}, shut + mark + named)):
            if begin.endswith(named):       # (the model says what is behind it)
                write(path, template, [b" {}", b"}\n", ETC] if form not in SAYS else [x for x in (text.removeprefix(named).encode(), last) if x], **here | {"starts": (named[-1:].encode(),)})
            with Server(binary, path) as s:
                asked(s, q, f"{form}: a call, {more}", "", [now], "tool_calls", **more, **kit)
                asks = D.text_of(TOOLED[form], [i for i in s.ids() if i < len(TOKENS)]).decode()
                check(asks.endswith("<|im_start|>bot\n" + begin), f"{form}: where the answer begins, {more}", asks[-160:])
        write(path, template, it, **here)
        with Server(binary, path) as s:
            r = s.chat(q, response_format={"type": "json_object"}, max_tokens=9, **kit)
            check(r[0] == 200 and not r[1]["choices"][0]["message"].get("tool_calls"), f"{form}: a JSON answer has no call", r)
            state, ids = {"state": "a", "questions": {"q": {"type": "choice", "instructions": "b", "criteria": {"yes": "", "no": ""}}}}, []
            for messages in (q, [system("s"), *q, said("x", tool_calls=[call("now", "{}")]), tool("y")]):        # (a decision has nothing of the request before it)
                for more in {}, {"tool_choice": "required"}:
                    s.chat(messages, max_tokens=1, **more, **kit)
                    ids.append((s.ask("POST", "/v1/systemone", state)[0], s.ids()))
            s.chat(q, max_tokens=1)
            ids.append((s.ask("POST", "/v1/systemone", state)[0], s.ids()))
            check(ids[0][0] == 200 and all(x == ids[0] for x in ids), f"{form}: a decision behind a request with tools", ids)
        for tokens in ([b"hm", b"</think>", b"So."], [b"hm", b"</think>"]) if opened else ([b"<think>", b"hm", b"</think>"],):
            write(path, template, [*tokens, *it], **here)
            with Server(binary, path) as s:
                asked(s, q, f"{form}: reasoning and a call, {tokens}", "So." if b"So." in tokens else "", [now], "tool_calls", "hm", enable_thinking=True, **kit)
    write(path, PLAIN["plain tools"], [b"So."], names_of={TC: b"<|unused_1|>"})
    with Server(binary, path) as s:
        check(s.chat(q)[0] == 200 and s.chat(q, **kit)[0] == 400, "a plain template and a vocabulary without the marks of a call", s.chat(q, **kit))
    # Two words that MiniCPM5's templates look for are text here (docs/usage.md).
    s_ = [system("s<tool_def_sep>t"), user("a"), said("x<tool_sep>y", tool_calls=[call("now", "{}")]), tool("1")]
    TOOLED["plain tools, MiniCPM"].write(path)
    with Server(binary, path) as s:
        have = D.text_of(TOOLED["plain tools, MiniCPM"], s.ids()).decode() if s.chat(s_, max_tokens=1, **kit)[0] == 200 else ""
        check(not KNOWN or "\n(s<tool_def_sep>t)\n" in have and 'x<tool_sep>y\n<function name="now"></function>' in have, "the two words of MiniCPM5's templates are text", have)
    for without in FN, EFN:
        write(path, PLAIN["plain tools, MiniCPM"], [b"So."], names_of={k: v for k, v in CPM_NAMES.items() if k != without})
        with Server(binary, path) as s:
            check(s.chat(q)[0] == 200 and s.chat(q, **kit)[0] == 400, f"MiniCPM5's template and a vocabulary without one of its marks: {without}", s.chat(q, **kit))
    chain = {b"\n": b"a", b"c": b"a", b"a": b"b", b"b": b"a"}          # (the prompts of the short calls end with a "c")
    asks = {"heavy results": ([], {"messages": [user("a"), *[tool("")] * 12, user("b")]}), "a heavy list": ([], {"messages": [user("x" * 24400)], "tools": KITS["one tool"]}), "a heavy result": ([], {"messages": [user("a"), said("b")] + [tool(""), user("")] * 16}),
            "short calls": ([{"messages": [user("x" * 900)]}], {"messages": [user("a"), said("", tool_calls=[{}] * 450), user("b")]}),
            "results of some weight": ([{"messages": [user("x" * 2800)]}], {"messages": [user("a"), *[tool("")] * 250]})}      # (no result has all three of its texts, so a question has more room)
    with ThreadPoolExecutor(len(asks)) as pool:         # (side by side: each waits for ten seconds)
        for done in [pool.submit(D.in_queue, binary, folder, f"tools{k}.gguf", lambda path, what=what: D.listed(chain, HEAVY[what]).write(path), 3, good, {f"a prompt that is too long with {what}": body})
                     for k, (what, (good, body)) in enumerate(asks.items())]:
            done.result()


def plain_table(binary, folder):
    """What tools/plain_templates.py finds in templates with tools: the forms here, and in others that are plain but for them, nothing."""
    import plain_templates as pt
    known = pt.load()
    used, forms, texts = set(), set(), []
    for name, t in (PLAIN | HEAVY).items():         # (that of the short calls is Llama's)
        have = pt.form(t)
        check(have and have[0][2] and have == known[pt.key(t.encode())][0], f"{name}: the table is of now")
        used.add(have[0][2][1] & 15)
        forms.add(have[0][2][1] // pt.FORM)
        texts.append(have[0][2][0])
    for name, t in LLAMAS.items():
        have = pt.form(t)
        check(have and have[0][2] and have == known[pt.key(t.encode())][0] and have[0][2][1] == pt.LLAMA * pt.FORM and len(set(have[0][2][0])) == 7, f"{name}: the table is of now", have and have[0][2])
    for name, t in NEMOS.items():
        have = pt.form(t)
        check(have and have == known[pt.key(t.encode())][0] and have[0][2] == (("",) * len(pt.OFFER), pt.NEMO * pt.FORM), f"{name}: the table is of now", have and have[0][2])
    check(used == {0, pt.CUT, pt.SENT, pt.AHEAD, pt.UNOPENED} and forms == {*pt.CALLS, pt.LLAMA}, "every flag of the tools and every form of a call is one of these forms'", (used, forms))
    check(len(set(texts[0])) == len(pt.OFFER) and len(set(texts[3])) == len(pt.OFFER), "no two texts are alike", texts)
    odd = CALLS.replace("(c.function.arguments | tojson)", "ARGS")
    own, nemo = LLAMAS["plain tools, Llama"], NEMOS["plain tools, Mistral"]
    for what, t in {
            "Mistral's calls without the blank": changed(nemo, ("[TOOL_CALLS] [", "[TOOL_CALLS][")),
            "Mistral's list without the blank": changed(nemo, ("[AVAILABLE_TOOLS] '", "[AVAILABLE_TOOLS]'")),
            "Mistral's results without the blank": changed(nemo, ("[TOOL_RESULTS] {", "[TOOL_RESULTS]{")),
            "Mistral's calls with the text": changed(nemo, ("{{- '[TOOL_CALLS]", "{{- message.content }}{{- '[TOOL_CALLS]")),
            "Mistral's calls without the end": changed(nemo, ("', ' if not loop.last else ']') }}{%- endfor %}{{- eos_token }}", "', ' if not loop.last else ']') }}{%- endfor %}")),
            "Mistral's results as JSON": changed(nemo, ("message.content + ', \"call_id\"", "(message.content | tojson) + ', \"call_id\"")),
            "Mistral's results, the old ones cut": changed(nemo, ("message.content + ', \"call_id\"", "('[old]' if loop.index0 + 10 < messages | length else message.content) + ', \"call_id\"")),
            "Mistral's tools as JSON": changed(nemo, ("'\"' + v + '\"' if v is string else v | tojson", "v | tojson")),
            "Mistral's tools with the return value": changed(nemo, (" if k != 'return'", "")),
            "Mistral's tools before the first question": changed(nemo, ("{%- set at.user = loop.index0 %}", "{%- if at.user < 0 %}{%- set at.user = loop.index0 %}{%- endif %}")),
            "Mistral's tools before every question": changed(nemo, ("loop.index0 == place", "message.role == 'user'")).replace("[AVAILABLE_TOOLS]", "[AVAILABLE_' + 'TOOLS]").replace("[/AVAILABLE_TOOLS]", "[/AVAILABLE_' + 'TOOLS]"),
            "another list of Mistral's before the earlier questions": changed(nemo, ("{%- if tools and loop.index0 == place %}", "{%- if tools and message.role == 'user' and loop.index0 < place %}{{- '[AVAILABLE_TOOLS] older[/AVAILABLE_TOOLS]' }}{%- endif %}{%- if tools and loop.index0 == place %}")),
            "Mistral's ids of any length": changed(nemo, ("x | length != 9", "x | length == 0")),
            "Mistral's ids of any length in a call": changed(nemo, ("for x in [m.tool_call_id if m.role == 'tool' else '123456789'] + (m.tool_calls | map(attribute='id') | list if m.tool_calls else [])", "for x in [m.tool_call_id if m.role == 'tool' else '123456789']")),
            "Mistral's ids of any length in a result": changed(nemo, ("for x in [m.tool_call_id if m.role == 'tool' else '123456789'] + (", "for x in (")),
            "Mistral's tools without the question": changed(nemo, ("{%- if tools and loop.index0 == place %}", "{%- if tools and loop.index0 == place and loop.last %}")),
            "Llama's results, the old ones cut": changed(own, ("{{- message.content | tojson }}", "{{- ('[old]' if loop.index0 + 10 < messages | length else message.content) | tojson }}")),
            "Llama's reasoning behind a last question that is not the one with the tools": reasoned(llama(D.LLAMA31), late=True),
            "Llama's calls with arguments": changed(own, ('"parameters": \' }}', '"arguments": \' }}')),
            "Llama's calls behind a mark": changed(own, ("{{- '{\"name\": \"' + c.name", "{{- '<|python_tag|>{\"name\": \"' + c.name")),
            "Llama's calls behind the text": changed(own, ("{{- '{\"name\": \"' + c.name", "{{- (message.content or '') + '{\"name\": \"' + c.name")),
            "Llama's list with an indent of 2": changed(own, ("tojson(indent=4)", "tojson(indent=2)")),
            "Llama's list with a line feed behind each": changed(own, ('tojson(indent=4) }}{{- "\\n\\n" }}', 'tojson(indent=4) }}{{- "\\n" }}')),
            "Llama's tools behind the question": changed(own, ("{{- begun + \"<|eot_id|>\"}}", "{{- \"<|eot_id|>\"}}"), ("{%- for t in tools %}", "{{- begun }}{%- for t in tools %}")),
            "what a tool of Llama's gave as it is": changed(own, ("{{- message.content | tojson }}", "{{- message.content }}")),
            "a list with room in it": with_tools(list_=LIST.replace("tojson", "tojson(indent=2)")),
            "a list of the functions alone": with_tools(list_=LIST.replace("tool | tojson", "tool.function | tojson")),
            "a list of names": with_tools(list_=LIST.replace("tool | tojson", "tool.function.name")),
            "at most two tools": with_tools(list_=LIST.replace("in tools", "in tools[:2]")),
            "the number of the tools": with_tools(first="{%- if tools and tools|length > 120 %}{{ 'MANY' }}{%- endif %}"),
            "a tool with a certain name": with_tools(first="{%- for t in tools or [] if t.function.name == 'python' %}{{ 'P' }}{%- endfor %}"),
            "a parameter that must be there": with_tools(first="{%- for t in tools or [] if 'path' in t.function.parameters.required|default([]) %}{{ 'P' }}{%- endfor %}"),
            "a call of a certain tool": with_tools(end="' + ('x' if message.tool_calls and message.tool_calls[0].function.name == 'final_answer' else '') + '"),
            "a middling effort": with_tools(first="{%- if tools and reasoning_effort is defined and reasoning_effort == 'medium' %}{{ 'M' }}{%- endif %}"),
            "what a tool gave without the end token": with_tools(result="message.content.replace(eos_token, '')"),
            "a question right behind a call": with_tools(end="' + ('x' if message.tool_calls and not loop.last and messages[loop.index0 + 1].role == 'user' else '') + '"),
            "two answers with calls in a row": with_tools(end="' + ('x' if message.tool_calls and not loop.last and messages[loop.index0 + 1].tool_calls else '') + '"),
            "a call at the end of a long conversation": with_tools(end="' + ('x' if message.tool_calls and loop.last and messages|length > 6 else '') + '"),
            "a system text in the last question": changed(with_tools(), ("{%- elif messages[0].role == 'system' %}", "{%- elif false %}"), ("'\\n' + message.content + '<|im_end|>", "'\\n' + (messages[0].content + '\\n\\n' if loop.last and message.role == 'user' and not tools and messages[0].role == 'system' else '') + message.content + '<|im_end|>")),
            "a list that depends on the reasoning": with_tools(closed="").replace("The tools: [B]", "The tools: [B]' + ('T' if enable_thinking is defined and enable_thinking else '') + '", 1),
            "a word in a tool": with_tools(first="{%- if tools and 'secret' in tools[0].function.description|default('') %}{{ 'S' }}{%- endif %}"),
            "the first result of all opens no turn, nor one behind a system text": changed(PLAIN["plain tools, lines"], ("not loop.first and messages[loop.index0 - 1].role != \"tool\"", "not loop.first and messages[loop.index0 - 1].role not in [\"tool\", \"system\"]")),
            "MiMo's calls on lines of their own": with_tools(call=MIMO_CALLS.replace("{{- '<tool_call>", "{%- if not loop.first %}{{- '\\n' }}{%- endif %}{{- '<tool_call>")),
            "MiMo's calls with a line feed behind a value": with_tools(call=MIMO_CALLS.replace("'</parameter>'", "'\\n</parameter>'")),
            "MiMo's calls with values as Python has them": with_tools(call=MIMO_CALLS.replace("v | tojson", "v | string")),
            "MiniCPM5's calls with JSON values": with_tools(call=CPM_CALLS.replace("v | string", "(v if v is string else v | tojson)")),
            "MiniCPM5's calls with an & as it is": with_tools(call=CPM_CALLS.replace("or '&' in v ", "")),
            "MiniCPM5's calls with a < as it is": with_tools(call=CPM_CALLS.replace("'<' in v or ", "")),
            "MiniCPM5's calls with a line feed as it is": with_tools(call=CPM_CALLS.replace(" or '\\n' in v", "")),
            "MiniCPM5's calls with every text marked": with_tools(call=CPM_CALLS.replace("if v is string and ('<' in v or '&' in v or '\\n' in v)", "if v is string")),
            "Qwen3.5's calls with one line feed before them": with_tools(call=LINE_CALLS.replace("else '\\n\\n'", "else '\\n'")),
            "parameters in another order": with_tools(call=LINE_CALLS.replace("c.function.arguments|items", "c.function.arguments|dictsort")),
            "calls with the id": with_tools(call=CALLS.replace("{\"name\"", "{\"id\": 1, \"name\"")),
            "calls with parameters": with_tools(call=CALLS.replace('"arguments"', '"parameters"')),
            "calls without a line feed at their end": with_tools(call=CALLS.replace("}\\n</tool_call>", "}</tool_call>")),
            "arguments that are left out when there are none": with_tools(call=odd.replace("ARGS", "(c.function.arguments | tojson if c.function.arguments else '')")),
            "arguments in another order": with_tools(call=odd.replace("ARGS", "(c.function.arguments | tojson(sort_keys=true))")),
            "arguments as a string": with_tools(call=odd.replace("ARGS", "(c.function.arguments | tojson | tojson)")),
            "two calls at most": with_tools(call=CALLS.replace("message.tool_calls or []", "(message.tool_calls or [])[:2]")),
            "a word behind the calls": with_tools(end="{{ 'x' if message.tool_calls }}".replace("{{ ", "' + (").replace(" }}", " else '') + '")),
            "what a tool gave, trimmed": with_tools(result="message.content|trim"),
            "what a tool gave, with its name": with_tools(result="(message.name or '') + message.content"),
            "what a tool gave, as JSON": with_tools(result="(message.content | tojson)"),
            "what a tool gave, cut": with_tools(result="message.content[:3000]"),
            "a day with the tools": with_tools(first="{%- if tools %}{{ strftime_now('%d') }}{%- endif %}"),
            "an effort with the tools": with_tools(first="{%- if tools and reasoning_effort is defined %}{{ reasoning_effort }}{%- endif %}"),
            "the reasoning before a call alone": with_tools(call=CALLS + "{%- if message.tool_calls and message.reasoning_content %}{{ message.reasoning_content }}{%- endif %}")}.items():
        have = pt.form(t)
        check(have and have[0][2] is None and have[1][2] is None, f"plain, but not its tools: {what}", have and (have[0][1:], have[1][1:]))


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    binary = os.path.abspath(sys.argv[1])
    with tempfile.TemporaryDirectory() as folder:
        folder = Path(folder)
        c, b, n = D.side_by_side([*((prompts, binary, folder, form) for form in TOOLED), *((mistral_answers, binary, folder, form) for form in ("Mistral, A", "Mistral, last nine", "Nemo", *NEMOS)), *((mistral_held, binary, folder, form) for form in ("Mistral, A", "Mistral, last nine", "Nemo", *NEMOS)), (answers, binary, folder), (waits, binary, folder), (waits_nested, binary, folder), (unmarked, binary, folder), (unmarked_held, binary, folder), (written, binary, folder, "Qwen3.5"), (written, binary, folder, "Granite 4.2"), (written, binary, folder, "Coder"), *((held, binary, folder, form) for form in ("Qwen2.5", "Qwen3", "Granite 4")), (kept, binary, folder), (refusals, binary, folder), (plain_calls, binary, folder), (plain_llama, binary, folder), *((tight_held, binary, folder, form) for form in ("plain tools, MiMo", "plain tools, MiniCPM")), (plain_table, binary, folder)])
    if b:
        sys.exit(f"T-DNTOOL: {b} of {c} checks failed")
    print(f"T-DNTOOL: {c} checks passed: {n} prompts of {len(TOOLED)} templates with tools as jinja2 writes them, calls in answers and streams, calls that must be made, what is refused")


if __name__ == "__main__":
    main()
