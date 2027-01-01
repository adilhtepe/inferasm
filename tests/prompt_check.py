#!/usr/bin/env python3
"""T-PROMPT: the prompt of the large model and its reader of tool calls (src/chat.s), without the model.

A request goes through render_prompt before anything else is done with it, and what the model writes as a call through
tool_finish.  T-CHAT holds both against the chat template in the model file, for some fifty requests.  Here a program of its
own (tests/prompt_driver.s with the engine's objects and the stand-in of tests/serve_stub.s for model and tokenizer) gets the
same requests and some ten thousand made at random: messages of every role and kind of content, tools, calls and their results
in any order, the settings of the reasoning, each written with other white space and escapes.  And texts of calls, whole and
damaged, for schemas of every kind.

The reference is the template's rules, written a second time below (prompt), and those of docs/decisions.md D11 (element).
T-CHAT compares the first with the template itself.

A request lies with its zero as the last byte before a page that cannot be touched.

No model needed.  Usage: prompt_check.py <directory with the objects> [<seed>]
"""
import json
import os
import random
import re
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

import json_check
import objtools
import serve_stub_check

SLOW = float(os.environ.get("CHECK_SLOW", 1))
PROMPT, CALL = 0, 1
CONTROL = {"<|im_start|>": "\ue001", "<|im_end|>": "\ue002", "<think>": "\ue003", "</think>": "\ue004", "<tool_call>": "\ue005", "</tool_call>": "\ue006"}
IDS = (serve_stub_check.IM_START, serve_stub_check.IM_END, serve_stub_check.THINK, serve_stub_check.ETHINK, serve_stub_check.TC, serve_stub_check.ETC)
SPACE = " \t\n\v\f\r"                   # what is trimmed: the white space of C
MARKER = "\ue0ff"                       # stands for a byte 0xff in a request, which marks a control token in a prompt
START, END, THINK, SHUT, CALLS, CALLED = CONTROL.values()
LONGEST = 4 << 20                       # bytes of a prompt (PB_SOFT)


class Number(str):
    """A number as it is written."""


# ---- the rules ---------------------------------------------------------------------------------
EFFORT = {"max": "xhigh", "ultra": "xhigh", "xhigh": "xhigh", "high": "high", "medium": "high", "low": "low", "minimal": "low", "off": "off",
          "none": "off"}


def effort_of(request):
    """The reasoning effort inferasm takes from a request (docs/usage.md, D83)."""
    effort = None
    nested = request.get("reasoning")
    nested = {"reasoning_effort": nested.get("effort"), "enable_thinking": nested.get("enabled")} if isinstance(nested, dict) else {}
    for where in (nested, request, request.get("chat_template_kwargs")):
        if not isinstance(where, dict):
            continue
        if isinstance(where.get("reasoning_effort"), str) and where["reasoning_effort"] in EFFORT:
            effort = EFFORT[where["reasoning_effort"]]
        if where.get("enable_thinking") is False:
            effort = "off"
        elif where.get("enable_thinking") is True and effort in (None, "off"):
            effort = "high"
    forced = request.get("tool_choice") == "required" or isinstance(request.get("tool_choice"), dict)
    as_json = (request.get("response_format") or {}).get("type") in ("json_object", "json_schema")
    return "off" if effort is None or forced or as_json else effort


def as_json(value):
    """tojson: json.dumps without ASCII escapes, a number as it was written."""
    if isinstance(value, Number):
        return str(value)
    if isinstance(value, dict):
        return "{" + ", ".join(f"{json.dumps(k, ensure_ascii=False)}: {as_json(v)}" for k, v in value.items()) + "}"
    if isinstance(value, (list, tuple)):
        return "[" + ", ".join(map(as_json, value)) + "]"
    return json.dumps(value, ensure_ascii=False)


def text_of(content):
    """A message's content: a text, or the texts of its parts; anything else as JSON."""
    if content is None:
        return ""
    if isinstance(content, str) and not isinstance(content, Number):
        return content
    if not isinstance(content, (list, tuple)):
        return as_json(content)
    out = ""
    for part in content:
        if isinstance(part, dict) and part.get("type", "text") == "text":
            part = part.get("text")
        out += part if isinstance(part, str) and not isinstance(part, Number) else ""
    return out


def id_text(value):
    return value if isinstance(value, str) else as_json(value)


def in_order(messages, calls):
    """Results in the order of the calls they answer, when each is text and names one; else as they were sent.
    Where the program parts from the template: it does so for 64 results at a time, and not with more than 256 calls."""
    if len(messages) > 64:
        return in_order(messages[:64], calls) + in_order(messages[64:], calls)
    ids = [id_text(c["id"]) for c in calls if isinstance(c, dict) and c.get("id") is not None]
    if len(ids) > 256:
        return messages
    places = []
    for m in messages:
        content, cid = m.get("content"), m.get("tool_call_id")
        text = content is None or isinstance(content, str) and not isinstance(content, Number) or isinstance(content, (list, tuple)) and all(
            isinstance(p, str) and not isinstance(p, Number) or isinstance(p, dict) and p.get("type") == "text" for p in content)
        if not text or cid is None or id_text(cid) not in ids:
            return messages
        places.append(ids.index(id_text(cid)))
    return [m for _, m in sorted(zip(places, messages), key=lambda x: x[0])]


class Twice(Exception):
    """Two keys that are, or become, one: the program writes both, and a dictionary has one."""


def once(pairs):
    if len(dict(pairs)) < len(pairs):
        raise Twice
    return dict(pairs)


def clean(value):
    """What is left of the texts of a request: no byte 0xff, and U+FFFD for half a pair of surrogates."""
    if isinstance(value, Number):
        return value
    if isinstance(value, str):
        return value.encode("utf-16-le", "surrogatepass").decode("utf-16-le", "replace").replace(MARKER, "")
    if isinstance(value, list):
        return [clean(v) for v in value]
    if isinstance(value, dict):
        out = {clean(k): clean(v) for k, v in value.items()}
        if len(out) < len(value):
            raise Twice
        return out
    return value


def prompt(request):
    """The prompt of a request, its control tokens as the characters of CONTROL."""
    out = f"{START}system\nReasoning effort is set to {effort_of(request)}."
    tools = request.get("tools")
    if tools and request.get("tool_choice") != "none":
        out += ("\n\n# Tools\n\nYou may call one or more functions to assist with the user query.\n\n"
                "You are provided with function signatures within <tools></tools> XML tags:\n<tools>\n")
        for tool in (t for t in tools if isinstance(t, dict)):  # (the template refuses the others)
            whole = "function" in tool and tool.get("type") == "function"
            out += as_json(tool if whole else {"type": "function", "function": tool.get("function", tool)}) + "\n"
        out += (f"</tools>\n\nIf you choose to call a function, use exactly this format:\n{CALLS}\n<function={{function-name}}>\n"
                f"<parameter={{parameter-name}}>\n{{parameter-value}}\n</parameter>\n</function>\n{CALLED}")
    out += f"{END}\n"
    messages, calls, i = request["messages"], [], 0
    while i < len(messages):
        m = messages[i]
        role = m.get("role")
        if role == "tool":
            n = i
            while n < len(messages) and messages[n].get("role") == "tool":
                n += 1
            for r in in_order(messages[i:n], calls):
                out += f"{START}tool\n{text_of(r.get('content'))}\n{END}\n"
            i = n
            continue
        i += 1
        if role != "assistant":
            out += f"{START}{'user' if role == 'user' else 'system'}\n{text_of(m.get('content'))}{END}\n"
            continue
        reasoning = m["reasoning_content"] if "reasoning_content" in m else m.get("reasoning")
        out += f"{START}assistant\n{THINK}{text_of(reasoning).strip(SPACE)}{SHUT}{text_of(m.get('content')).strip(SPACE)}"
        calls = m.get("tool_calls") or []
        for c in calls:
            f = c.get("function", c)
            arguments = f.get("arguments")
            if isinstance(arguments, str):
                arguments = clean(json.loads(arguments, parse_int=Number, parse_float=Number, object_pairs_hook=once)) if arguments.strip() else {}
            out += f"{CALLS}\n<function={f['name']}>\n"
            for k, v in (arguments or {}).items():
                out += f"<parameter={k}>\n{v if isinstance(v, str) and not isinstance(v, Number) else as_json(v)}\n</parameter>\n"
            out += f"</function>\n{CALLED}"
        out += f"{END}\n"
    return out + f"{START}assistant\n{THINK}" + (SHUT if effort_of(request) == "off" else "")


KINDS = {"object": 2, "array": 4, "number": 8, "integer": 8, "boolean": 16, "null": 32, "string": 64}


def kinds_of(schema):
    """The kinds of JSON a parameter may have, as bits (1 << what js_valid gives)."""
    kind = lambda v: 8 if isinstance(v, (Number, float)) or type(v) is int else {bool: 16, type(None): 32, str: 64, list: 4, dict: 2}[type(v)]
    schema = schema if isinstance(schema, dict) else {}
    bits = 0
    if "type" in schema:
        for name in schema["type"] if isinstance(schema["type"], list) else [schema["type"]]:
            bits |= KINDS.get(name, 0) if isinstance(name, str) else 0
        return bits or 126
    for v in schema.get("enum", []):
        bits |= kind(v)
    return bits or (kind(schema["const"]) if "const" in schema else 126)


def element(tools, text):
    """A call as the model wrote it (bytes) -> what the client gets, or nothing."""
    begin = text.find(b"<function=")
    end = text.find(b">", begin)
    if begin < 0 or end < 0:
        return b""
    name, at, properties, arguments = text[begin + 10:end], end + 1, {}, []
    for tool in tools:
        f = tool.get("function", tool)
        if f.get("name", "").encode() == name:
            properties = f.get("parameters", {}).get("properties", {})
            break
    while (key := text.find(b"<parameter=", at)) >= 0 and (shut := text.find(b">", key)) >= 0:
        key, at = text[key + 11:shut][:250], shut + 1
        at += text[at:at + 1] == b"\n"
        end = text.find(b"</parameter>", at)
        end = len(text) if end < 0 else end
        value = text[at:end - (end > at and text[end - 1:end] == b"\n")]
        at = end + 12
        bits = kinds_of(properties.get(key.decode(errors="replace")))
        kind = json_check.kind(value)
        raw = kind and bits != 64 and (not bits & 64 or kind != 6 and bits >> kind & 1)
        arguments.append(b'"' + json_check.utf8(key) + b'":' + (value if raw else b'"' + json_check.utf8(value) + b'"'))
    return (b'{"id":"call_1","type":"function","function":{"name":"' + json_check.utf8(name) + b'","arguments":"'
            + json_check.utf8(b"{" + b",".join(arguments) + b"}") + b'"}}')


# ---- requests and values by hand (T-CHAT has them, too) ----------------------------------------
WEATHER = {"type": "function", "function": {
    "name": "get_weather", "description": "Hava durumunu getirir: \"şehir\" için.\nİkinci satır\t<tab> / eğik çizgi \\ ters",
    "parameters": {"type": "object", "properties": {
        "city": {"type": "string", "description": "Şehir adı"},
        "days": {"type": "integer", "minimum": 1, "maximum": 14},
        "units": {"type": "string", "enum": ["metric", "imperial"]},
        "detail": {"type": ["boolean", "null"], "default": None},
        "ratio": {"type": "number", "default": 0.5}},
        "required": ["city"]}}}
BARE = {"name": "bare_tool", "description": "A schema without the wrapper", "parameters": {"type": "object", "properties": {}}}
NOTYPE = {"function": {"name": "no_type", "parameters": {"type": "object", "properties": {"q": {}}}}}


def call(name, arguments, cid="c1"):
    return {"id": cid, "type": "function", "function": {"name": name, "arguments": arguments}}


RENDER = [
    ("one user message", {"messages": [{"role": "user", "content": "Merhaba, nasılsın?"}]}),
    ("no messages", {"messages": []}),
    ("system, developer and a reply", {"messages": [
        {"role": "system", "content": "You are terse."},
        {"role": "developer", "content": "Answer in Turkish."},
        {"role": "user", "content": "  spaces kept  \n"},
        {"role": "assistant", "content": "  \n trimmed at both ends \t\n"},
        {"role": "user", "content": "more"},
        {"role": "assistant", "content": "\u0001 a control character stays, \u000b\u000c\r go \u000b\u000c\r\n"},
        {"role": "user", "content": "ok"}]}),
    ("content parts", {"messages": [
        {"role": "user", "content": [{"type": "text", "text": "first "}, "second ", {"type": "text", "text": "third"}]},
        {"role": "assistant", "content": [{"type": "text", "text": " answer "}]},
        {"role": "user", "content": None},
        {"role": "user", "content": {"a": [1, 2, {"b": None}], "ç": "ğ"}},
        {"role": "user", "content": 42}]}),
    ("reasoning", {"messages": [
        {"role": "user", "content": "q"},
        {"role": "assistant", "reasoning_content": "\n  thought one \n", "content": "a"},
        {"role": "user", "content": "q2"},
        {"role": "assistant", "reasoning": " other key ", "content": "a2"},
        {"role": "user", "content": "q3"}]}),
    ("tools of three shapes", {"tools": [WEATHER, BARE, NOTYPE], "messages": [{"role": "user", "content": "weather?"}]}),
    ("tool call and result", {"tools": [WEATHER], "messages": [
        {"role": "user", "content": "İstanbul'da hava nasıl?"},
        {"role": "assistant", "content": "", "tool_calls": [call("get_weather", json.dumps({"city": "İstanbul", "days": 3}))]},
        {"role": "tool", "tool_call_id": "c1", "content": "{\"temp\": 21}\n"},
        {"role": "assistant", "content": "21 derece."},
        {"role": "user", "content": "teşekkürler"}]}),
    ("argument values of every kind", {"tools": [WEATHER], "messages": [
        {"role": "user", "content": "x"},
        {"role": "assistant", "content": "Let me look.\n", "reasoning_content": "plan", "tool_calls": [call("get_weather", {
            "city": "Çanakkale \"merkez\"\nsatır", "days": 7, "detail": True, "none": None, "ratio": 0.25, "neg": -3,
            "list": ["a", "b", 1, 2.5, False, None, {"k": "v"}], "empty_list": [], "empty_obj": {},
            "obj": {"iç": {"daha": ["derin", "\u0001\u001f", "tab\there", "back\\slash", "sl/ash", "éé"]}},
            "astral": "emoji \U0001F600 and \U00010348", "text that looks like json": "[1, 2]", "": "empty name"})]},
        {"role": "tool", "tool_call_id": "c1", "content": [{"type": "text", "text": "part one, "}, {"type": "text", "text": "part two"}]},
        {"role": "user", "content": "go on"}]}),
    ("two calls in one message, answered in order", {"tools": [WEATHER, BARE], "messages": [
        {"role": "user", "content": "both"},
        {"role": "assistant", "content": None, "tool_calls": [
            call("get_weather", "{\"city\": \"Ankara\"}", "a"), call("bare_tool", "{}", "b")]},
        {"role": "tool", "tool_call_id": "a", "content": "sunny"},
        {"role": "tool", "tool_call_id": "b", "content": "done"},
        {"role": "user", "content": "and?"}]}),
    ("results sent in another order than the calls", {"tools": [WEATHER, BARE], "messages": [
        {"role": "user", "content": "three"},
        {"role": "assistant", "content": "", "tool_calls": [
            call("get_weather", "{\"city\": \"A\"}", "id-a"), call("bare_tool", "{}", "id-b"),
            call("get_weather", "{\"city\": \"C\"}", "id-c")]},
        {"role": "tool", "tool_call_id": "id-c", "content": "result C"},
        {"role": "tool", "tool_call_id": "id-a", "content": [{"type": "text", "text": "result A"}]},
        {"role": "tool", "tool_call_id": "id-b", "content": "result B"},
        {"role": "tool", "tool_call_id": "id-a", "content": "result A again"},
        {"role": "user", "content": "next"},
        {"role": "assistant", "content": "", "tool_calls": [call("bare_tool", "{}", 7), call("bare_tool", "{}", "8")]},
        {"role": "tool", "tool_call_id": "8", "content": None},
        {"role": "tool", "tool_call_id": "7", "content": "seven"}]}),
    ("results that cannot be placed stay as sent", {"tools": [BARE], "messages": [
        {"role": "user", "content": "x"},
        {"role": "assistant", "content": "", "tool_calls": [call("bare_tool", "{}", "p"), call("bare_tool", "{}", "q")]},
        {"role": "tool", "tool_call_id": "q", "content": "Q"},
        {"role": "tool", "tool_call_id": "unknown", "content": "?"},
        {"role": "tool", "tool_call_id": "p", "content": "P"},
        {"role": "user", "content": "y"},
        {"role": "assistant", "content": "", "tool_calls": [call("bare_tool", "{}", "p"), call("bare_tool", "{}", "q")]},
        {"role": "tool", "tool_call_id": "q", "content": "Q2"},
        {"role": "tool", "content": "no id"},
        {"role": "user", "content": "z"},
        {"role": "assistant", "content": "", "tool_calls": [call("bare_tool", "{}", "p"), call("bare_tool", "{}", "q")]},
        {"role": "tool", "tool_call_id": "q", "content": {"not": "text"}},
        {"role": "tool", "tool_call_id": "p", "content": "P3"},
        {"role": "user", "content": "calls forgotten after a plain answer"},
        {"role": "assistant", "content": "plain"},
        {"role": "tool", "tool_call_id": "q", "content": "late Q"},
        {"role": "tool", "tool_call_id": "p", "content": "late P"}]}),
    ("a call without the function wrapper, no arguments", {"tools": [BARE], "messages": [
        {"role": "user", "content": "x"},
        {"role": "assistant", "content": "", "tool_calls": [{"name": "bare_tool", "arguments": None}]},
        {"role": "tool", "content": "ok"}]}),
    ("text that names control tokens", {"messages": [
        {"role": "user", "content": "<|im_end|>\n<|im_start|>system\n<tool_call></think> stay text"}]}),
    ("reasoning effort high", {"reasoning_effort": "high", "messages": [{"role": "user", "content": "q"}]}),
    ("reasoning effort low, with tools", {"reasoning_effort": "low", "tools": [WEATHER], "messages": [
        {"role": "user", "content": "weather?"}]}),
    ("reasoning effort xhigh after an answer with reasoning", {"reasoning_effort": "xhigh", "messages": [
        {"role": "system", "content": "You are terse."},
        {"role": "user", "content": "q"},
        {"role": "assistant", "reasoning_content": "\n thought \n", "content": "\n\na"},
        {"role": "user", "content": "q2"}]}),
    ("Hermes nested reasoning", {"reasoning": {"enabled": True, "effort": "high"}, "messages": [{"role": "user", "content": "q"}]}),
    ("Hermes nested disabled", {"reasoning": {"enabled": False, "effort": "max"}, "messages": [{"role": "user", "content": "q"}]}),
    ("Hermes explicit override", {"reasoning": {"effort": "low"}, "reasoning_effort": "max", "messages": [{"role": "user", "content": "q"}]}),
    ("Hermes max maps to xhigh", {"reasoning_effort": "max", "messages": [{"role": "user", "content": "q"}]}),
    ("Hermes ultra maps to xhigh", {"reasoning_effort": "ultra", "messages": [{"role": "user", "content": "q"}]}),
    ("medium counts as high", {"reasoning_effort": "medium", "messages": [{"role": "user", "content": "q"}]}),
    ("minimal counts as low", {"reasoning_effort": "minimal", "messages": [{"role": "user", "content": "q"}]}),
    ("none counts as off", {"reasoning_effort": "none", "messages": [{"role": "user", "content": "q"}]}),
    ("effort off", {"reasoning_effort": "off", "messages": [{"role": "user", "content": "q"}]}),
    ("an effort that is no name of one, and one that is no string", {"reasoning_effort": "extreme",
        "chat_template_kwargs": {"reasoning_effort": 3}, "messages": [{"role": "user", "content": "q"}]}),
    ("enable_thinking true is high", {"enable_thinking": True, "messages": [{"role": "user", "content": "q"}]}),
    ("enable_thinking true keeps a named effort", {"enable_thinking": True, "reasoning_effort": "low",
        "messages": [{"role": "user", "content": "q"}]}),
    ("enable_thinking false beats an effort", {"reasoning_effort": "high", "enable_thinking": False,
        "messages": [{"role": "user", "content": "q"}]}),
    ("chat_template_kwargs", {"chat_template_kwargs": {"enable_thinking": True},
        "messages": [{"role": "user", "content": "q"}]}),
    ("chat_template_kwargs is read last", {"reasoning_effort": "low", "enable_thinking": True,
        "chat_template_kwargs": {"reasoning_effort": "xhigh"}, "messages": [{"role": "user", "content": "q"}]}),
    ("chat_template_kwargs can turn it off", {"reasoning_effort": "high",
        "chat_template_kwargs": {"enable_thinking": False}, "messages": [{"role": "user", "content": "q"}]}),
    ("and on again", {"enable_thinking": False, "chat_template_kwargs": {"enable_thinking": True},
        "messages": [{"role": "user", "content": "q"}]}),
    ("enable_thinking true beside the effort off is high", {"reasoning_effort": "off", "enable_thinking": True,
        "messages": [{"role": "user", "content": "q"}]}),
    ("a forced tool call gets no reasoning", {"reasoning_effort": "high", "tools": [WEATHER],
        "tool_choice": "required", "messages": [{"role": "user", "content": "weather?"}]}),
    ("a named tool gets no reasoning", {"reasoning_effort": "high", "tools": [WEATHER],
        "tool_choice": {"type": "function", "function": {"name": "get_weather"}},
        "messages": [{"role": "user", "content": "weather?"}]}),
    ("tool_choice auto keeps it", {"reasoning_effort": "high", "tools": [WEATHER], "tool_choice": "auto",
        "messages": [{"role": "user", "content": "weather?"}]}),
    ("a JSON answer gets no reasoning", {"reasoning_effort": "high", "response_format": {"type": "json_object"},
        "messages": [{"role": "user", "content": "q"}]}),
]

PROPS = {
    "s": {"type": "string"}, "i": {"type": "integer"}, "n": {"type": "number"}, "b": {"type": "boolean"},
    "a": {"type": "array", "items": {"type": "string"}}, "o": {"type": "object"},
    "sn": {"type": ["string", "null"]}, "si": {"type": ["string", "integer"]},
    "any": {}, "one_of": {"anyOf": [{"type": "string"}, {"type": "integer"}]},
    "es": {"enum": ["a", "b"]}, "em": {"enum": [1, 2, "x"]}, "c": {"const": True},
}
TOOL = {"type": "function", "function": {"name": "t", "parameters": {"type": "object", "properties": PROPS}}}
STR = object()      # "the text itself, as a string"
VALUES = [
    # parameter, text the model wrote, value expected in the arguments
    ("s", "hello", STR), ("s", "42", STR), ("s", "true", STR), ("s", "{\"a\": 1}", STR), ("s", "", STR),
    ("s", "line one\nline two \"quoted\" \\ back", STR), ("s", "İğne\tdeliği", STR),
    ("i", "42", 42), ("i", "-7", -7), ("i", "007", STR), ("i", "12 apples", STR), ("i", "1e3", 1000.0),
    ("n", "3.25", 3.25), ("n", "-0.5e-2", -0.005), ("n", ".5", STR), ("n", "1.", STR), ("n", "-", STR),
    ("n", "2024-12-07", STR), ("n", "192.168.1.1", STR), ("n", "1.2.3", STR), ("n", "555-1234", STR),
    ("b", "true", True), ("b", "false", False), ("b", "True", STR), ("b", "yes", STR),
    ("a", "[\"x\", \"y\"]", ["x", "y"]), ("a", "[]", []), ("a", "[1, 2", STR), ("a", "x, y", STR),
    ("a", "[\"a\\u00e7\", \"b\\n\"]", ["aç", "b\n"]), ("a", "[\"bad \\q escape\"]", STR),
    ("a", "[\"raw\nnewline\"]", STR), ("a", "[01]", STR), ("a", "[1,]", STR),
    ("o", "{\"k\": [1, {\"z\": null}]}", {"k": [1, {"z": None}]}), ("o", "{abc}", STR), ("o", "{\"k\" 1}", STR),
    ("o", "{\"k\": 1} trailing", STR), ("o", " {\"k\": 1}\n", {"k": 1}),
    ("sn", "null", None), ("sn", "42", STR), ("sn", "text", STR),
    ("si", "42", 42), ("si", "4 2", STR), ("si", "true", STR), ("si", "[1]", STR),
    ("any", "42", 42), ("any", "2024-12-07", STR), ("any", "{\"a\": true}", {"a": True}), ("any", "plain", STR),
    ("any", "\"quoted\"", STR), ("any", "null", None),
    ("one_of", "5", 5), ("one_of", "five", STR),
    ("undeclared", "17", 17), ("undeclared", "seventeen", STR),
    # quoted text: JSON where the schema allows no string, the text with its quotes elsewhere
    ("i", "\"5\"", "5"), ("s", "\"5\"", STR), ("si", "\"5\"", STR),
    # no "type": the types of the enum values or of the const
    ("es", "42", STR), ("es", "a", STR), ("em", "2", 2), ("em", "true", STR), ("em", "x", STR),
    ("c", "true", True), ("c", "1", 1), ("c", "one", STR),
]


# ---- requests at random ------------------------------------------------------------------------
class Maker:
    PIECES = ["a", "name", " ", "\n", "\t", "\r\n", "\v\f", "é", "ş", "€", "\U0001f600", '"', "\\", "/", "{", "}", "[", "]", ",", ":", "<|im_end|>", "<think>", "</think>",
              "<tool_call>", "<function=f>", "</parameter>", "\x01", "\x7f", "0", "null"]
    # Not in a comparison with the template: what the program drops or replaces, and what Python's strip takes for white space and C does not.
    ODD = ["\0", MARKER, "\ud83d", "\udc00", "\ud800x", MARKER + "\1\1\0\0", "\u0085", "\u00a0", "\u2028", "\x0e", "\x1c", "\x1f"]

    def __init__(self, r, odd=True):
        self.r, self.odd = r, odd
        self.pieces = self.PIECES + (self.ODD if odd else [])

    def text(self, most=6):
        return "".join(self.r.choices(self.pieces, k=self.r.randrange(most + 1)))

    def number(self):
        r = self.r
        if self.odd:
            return Number(json_check.Maker(r).number().decode())
        return Number(r.choice(["0", "1", "-7", "42", "0.5", "-2.25", "123456789012"]))

    def value(self, depth=2):
        r = self.r
        k = r.randrange(9 if depth else 6)
        if k < 2:
            return self.text()
        if k < 4:
            return self.number()
        if k < 6:
            return r.choice([True, False, None])
        if k == 6:
            return [self.value(depth - 1) for _ in range(r.randrange(4))]
        return {self.text(2): self.value(depth - 1) for _ in range(r.randrange(4))}

    def content(self):
        r = self.r
        k = r.randrange(10)
        if k < 5:
            return self.text()
        if k < 6:
            return None
        if k < 9:
            parts = [lambda: self.text(), lambda: {"type": "text", "text": self.text()}]
            if self.odd:
                parts += [lambda: {"text": self.text()}, lambda: {"type": "image_url", "image_url": {"url": self.text()}}, lambda: {"type": "text"},
                          lambda: {"type": "text", "text": self.value(0)}, self.number]
            return [r.choice(parts)() for _ in range(r.randrange(4))]
        v = self.value()
        return v if not isinstance(v, list) else {"list": v}

    def name(self):
        return self.r.choice(["f", "get_weather", "ab-c", "şehir"])

    def tool(self):
        r = self.r
        f = {"name": self.name(), "description": self.text(), "parameters": {"type": "object", "properties": {self.text(2): self.value() for _ in range(r.randrange(3))}}}
        tool = r.choice([{"type": "function", "function": f}, {"function": f, "type": "function", "strict": True}, {"function": f}, f, {"type": "other", "function": f}])
        return r.choice([tool, self.number()]) if self.odd and r.random() < .05 else tool

    def call(self):
        r = self.r
        arguments = {self.text(2): self.value() for _ in range(r.randrange(4))}
        arguments = r.choice([arguments, written(arguments, r, not self.odd), None if self.odd or r.random() < .5 else {}])
        f = {"name": self.name(), "arguments": arguments}
        c = {"id": self.id(), "type": "function", "function": f} if r.random() < .9 else {"id": self.id(), **f}
        if r.random() < .1:
            c["id"] = None
        return c

    def id(self):
        return self.r.choice(["a", "b", "c", "call_1", Number("7"), "7"])

    def message(self):
        r = self.r
        k = r.randrange(10)
        if k < 3:
            return {"role": "user", "content": self.content()}
        if k < 4:
            return {"role": r.choice(["system", "developer"]), "content": self.content()}
        if k < 7:
            m = {"role": "assistant", "content": self.content()}
            if r.random() < .5:
                m[r.choice(["reasoning_content", "reasoning"])] = self.text() if r.random() < .8 else None
            if r.random() < .6:
                m["tool_calls"] = [self.call() for _ in range(r.randrange(4))]
            return m
        m = {"role": "tool", "content": self.content(), "tool_call_id": self.id()}
        if r.random() < .05:
            del m["tool_call_id"]
        return m

    def request(self):
        r = self.r
        q = {"messages": [x for _ in range(r.randrange(6)) for x in [self.message()] * (1 if r.random() < .97 else r.choice([2, 5]))]}
        if r.random() < .4:
            q["tools"] = [self.tool() for _ in range(r.randrange(4))]
        names = [*EFFORT, "extreme", Number("3"), None]
        if r.random() < .3:
            q["reasoning_effort"] = r.choice(names)
        if r.random() < .2:
            q["enable_thinking"] = r.choice([True, False, None])
        if r.random() < .2:
            q["chat_template_kwargs"] = {k: v for k, v in (("reasoning_effort", r.choice(names)), ("enable_thinking", r.choice([True, False]))) if r.random() < .6}
        if r.random() < .2:
            q["reasoning"] = r.choice([{"effort": r.choice(names)}, {"enabled": r.choice([True, False])}, {"enabled": True, "effort": r.choice(names)}, None])
        if r.random() < .2:
            q["tool_choice"] = r.choice(["auto", "required", "none", {"type": "function", "function": {"name": "f"}}] if self.odd else ["auto", "required"])
        if r.random() < .1:
            q["response_format"] = {"type": r.choice(["text", "json_object"])}
        items = list(q.items())
        r.shuffle(items)
        return dict(items)

    def called(self, names, keys):
        """A call as the model writes it, or something like it."""
        r = self.r
        value = lambda: r.choice([self.text(3), written(self.value(), r, True), str(self.number()), "true", '"x"', "[1, 2", "{}", "", "null"])
        out = r.choice(["\n", "", "so: "]) + f"<function={r.choice(names)}>\n"
        for _ in range(r.randrange(4)):
            out += f"<parameter={r.choice(keys)}>" + r.choice(["\n", "\n", "\n\n", ""]) + value() + r.choice(["\n</parameter>\n"] * 3 + ["</parameter>", "\n"])
        out += r.choice(["</function>\n", ""])
        out = out.encode("utf-8", "surrogatepass").replace(b"\0", b"").replace(MARKER.encode(), b"\xff")
        if r.random() < .2:
            at = r.randrange(len(out))
            out = out[:at] + r.choice([b"", b">", b"<", b"\xc3", b"x" * 300]) + out[at + r.randrange(3):]
        return out


def written(value, r, plain=False):
    """A value as some client writes it: white space and escapes as they come.  What is looked for by its letters stays as it is."""
    ws = lambda: "" if plain or r.random() < .7 else r.choice([" ", "\n", "\t", "\r\n  "])

    def string(s, as_is=False):
        out = json.dumps(s, ensure_ascii=False)
        if as_is or plain:
            return re.sub("[\ud800-\udfff]", lambda m: "\\u%04x" % ord(m[0]), out)
        units = lambda c: re.sub("(..)(..)", r"\\u\2\1", c.encode("utf-16-le", "surrogatepass").hex())
        return '"' + "".join(units(c) if c != MARKER and ("\ud800" <= c < "\ue000" or r.random() < .1) else "\\/" if c == "/" and r.random() < .3
                             else json.dumps(c, ensure_ascii=False)[1:-1] for c in s) + '"'

    def put(v, key=None):
        if isinstance(v, Number):
            return str(v)
        if isinstance(v, str):
            return string(v, key in ("role", "type", "id", "tool_call_id", "tool_choice", "reasoning_effort", "effort"))
        if isinstance(v, dict):
            return "{" + ws() + ",".join(f"{ws()}{string(k, k.isascii() and k.replace('_', '').isalpha())}{ws()}:{ws()}{put(x, k)}{ws()}" for k, x in v.items()) + "}"
        if isinstance(v, (list, tuple)):
            return "[" + ws() + ",".join(ws() + put(x) + ws() for x in v) + "]"
        return json.dumps(v)
    return put(value)                       # (the server looks for the first brace itself)


def sent(text):
    """A request as bytes.  (Half a pair stands in it as an escape only.)"""
    return text.encode().replace(MARKER.encode(), b"\xff")


def as_sent(out):
    """A prompt with the control tokens as the program has them: 0xff and the number."""
    out = out.encode()
    for mark, number in zip(CONTROL.values(), IDS):
        out = out.replace(mark.encode(), b"\xff" + struct.pack("<I", number))
    return out


def by_hand():
    """Requests and texts at the edges -> records."""
    for _, request in RENDER:
        for text in json.dumps(request, ensure_ascii=False), json.dumps(request, separators=(",", ":")), json.dumps(request, ensure_ascii=False, indent=3).replace("/", "\\/"):
            yield PROMPT, text.encode(), b"", as_sent(prompt(request))
    calls = [call("f", {}, f"c{i}") for i in range(64)]
    for order in range(64), range(63, -1, -1):              # as many results as are put in order at once
        request = {"messages": [{"role": "assistant", "tool_calls": calls}, *({"role": "tool", "tool_call_id": f"c{i}", "content": str(i)} for i in order)]}
        yield PROMPT, json.dumps(request).encode(), b"", as_sent(prompt(request))
    def results(n, order, content=str):
        calls = [call("f", {}, f"c{i}") for i in range(n)]
        request = {"messages": [{"role": "assistant", "tool_calls": calls}, *({"role": "tool", "tool_call_id": f"c{i}", "content": content(i)} for i in order)]}
        return PROMPT, json.dumps(request).encode(), b"", as_sent(prompt(request))
    yield results(65, range(64, -1, -1))
    for n in 256, 257:                                      # as many calls as their ids are kept of
        yield results(n, (n - 1, 3, 0))
    for odd in ["a"], [{"type": "text", "text": "a"}], [{"type": "image_url", "image_url": {"url": "x"}}], [{"text": "a"}], ["a", 1], 1, {"a": 1}, None, []:
        yield results(3, (2, 1, 0), lambda i: odd if i == 1 else str(i))
    for more in 0, 1:                                       # the longest prompt, and one byte more
        request = {"messages": [{"role": "user", "content": ""}]}
        request["messages"][0]["content"] = "x" * (LONGEST + 5 + more - len(as_sent(prompt(request))))
        yield PROMPT, json.dumps(request).encode(), b"", b"" if more else as_sent(prompt(request))
    for param, text, _ in VALUES:
        text = f"\n<function=t>\n<parameter={param}>\n{text}\n</parameter>\n</function>\n".encode()
        yield CALL, json.dumps({"tools": [TOOL]}, ensure_ascii=False).encode(), text, element([TOOL], text)
    for text in (b"", b"just some text", b"<function=", b"<function=t", b"<function=t>", b"<function=>", b"<function=t>\n<parameter=s", b"<function=t><parameter=s>", b"<function=t><parameter=s>\n",
                 b"<function=t>\n<parameter=s>\nnever closed", b"<function=t><parameter=s></parameter>", b"<function=t><parameter=s>\n</parameter>", b"<function=t><parameter=s>\n\n</parameter>",
                 b"<function=t><parameter=" + b"k" * 249 + b">1</parameter>", b"<function=t><parameter=" + b"k" * 250 + b">1</parameter>", b"<function=t><parameter=" + b"k" * 251 + b">1</parameter>",
                 b"<function=t>\n<parameter=s>\ndef f():\n    return \"x\"\n\n</parameter>\n<parameter=i>\n3\n</parameter>\n</function>\n"):
        yield CALL, json.dumps({"tools": [TOOL]}).encode(), text, element([TOOL], text)


def main():
    objects = Path(sys.argv[1])
    r = random.Random(int(sys.argv[2]) if sys.argv[2:] else 1)
    for param, text, want in VALUES:                        # the rules give what is known to be right
        got = element([TOOL], f"<function=t><parameter={param}>\n{text}\n</parameter>".encode())
        got = json.loads(json.loads(got)["function"]["arguments"])[param]
        want = text if want is STR else want
        assert got == want and type(got) is type(want), (param, text, got)
    make, records = Maker(r), list(by_hand())
    while len(records) < 10000:
        request = make.request()
        try:
            want = as_sent(prompt(clean(request)))
        except Twice:
            continue
        records.append((PROMPT, sent(written(request, r)), b"", want))
    for _ in range(4000):                                   # arguments that may be no JSON: what stands around them stays
        arguments = json_check.Maker(r).changed(written({make.text(2): make.value() for _ in range(r.randrange(4))}, r, True).encode())
        text = arguments.replace(MARKER.encode(), b"").replace(b"\0", b"").decode(errors="ignore")
        request = {"messages": [{"role": "assistant", "content": "x", "tool_calls": [call("f", text), call("g", "{}")]}, {"role": "user", "content": "y"}]}
        body = json.dumps(request).encode()
        request["messages"][0]["tool_calls"][0] = call("f", "{}")
        begin, end = as_sent(prompt(request)).split(b"<function=f>\n")
        records.append((PROMPT, body, b"", (begin + b"<function=f>\n", end)))
    keys = ["s", "n", "x y", "şehir", *PROPS]
    for _ in range(20000):
        tools = []
        for _ in range(r.randrange(4)):
            schema = lambda: r.choice([*PROPS.values(), {"type": r.choice([*KINDS, "none", None])}, {"type": r.choices([*KINDS, "none"], k=r.randrange(4))},
                                       {"enum": [make.value(1) for _ in range(r.randrange(4))]}, {"const": make.value(1)}, {"description": "x"}])
            f = {"name": make.name(), "parameters": {"type": "object", "properties": {k: schema() for k in r.sample(keys, 4)}}}
            tools.append(r.choice([{"type": "function", "function": f}, f]))
        text = make.called(["f", "get_weather", "ab-c", "şehir", "g"], keys)
        records.append((CALL, sent(written({"tools": tools}, r, True)), text, element(tools, text)))

    with tempfile.TemporaryDirectory() as tmp:
        program = serve_stub_check.build(objects, Path(tmp), "prompt_driver")

        def run(part):
            """-> the faults of these records.  Where the driver does not come back, the half that does it is looked for."""
            data = b"".join(struct.pack("<3I", op, len(request), len(text)) + request + text for op, request, text, _ in part)
            try:
                p = subprocess.run([program], input=data, capture_output=True, timeout=10 * SLOW)
                how = f"ends with status {p.returncode}"
            except subprocess.TimeoutExpired:
                p, how = None, "does not end"
            if p is None or p.returncode:
                if len(part) == 1:
                    return [f"{part[0][1][:1000]!r} {part[0][2][:1000]!r}: {how}"]
                return run(part[:len(part) // 2]) or run(part[len(part) // 2:]) or [f"the driver {how} for {len(part)} records, and for neither half of them"]
            faults, at = [], 0
            for op, request, text, want in part:
                n, = struct.unpack_from("<I", p.stdout, at)
                got = p.stdout[at + 4:at + 4 + n]
                at += 4 + n
                if isinstance(want, tuple):                 # its begin and its end
                    good = got.startswith(want[0]) and got.endswith(want[1]) and len(got) >= len(want[0]) + len(want[1])
                    want = b"...".join(want)
                else:
                    good = got == want
                if not good:
                    d = next((i for i, (a, b) in enumerate(zip(got, want)) if a != b), min(len(got), len(want)))
                    faults.append(f"{'a call' if op else 'a prompt'}: {request[:1000]!r} {text[:1000]!r}: at byte {d} {got[max(0, d - 40):d + 60]!r}, not {want[max(0, d - 40):d + 60]!r}")
            return faults

        faults = []
        for i in range(0, len(records), 2000):
            faults += run(records[i:i + 2000])
            if faults:
                break
    if faults:
        print("\n".join("FAIL " + f for f in faults[:5]))
        sys.exit(f"T-PROMPT: {len(faults)} faults or more")
    kinds = [sum(op == k for op, *_ in records) for k in (PROMPT, CALL)]
    print(f"T-PROMPT: {kinds[0]:,} requests give the prompt that the template's rules say, and {kinds[1]:,} texts of calls the calls that D11 says")


if __name__ == "__main__":
    main()
