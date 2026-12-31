#!/usr/bin/env python3
"""The chat templates that `inferasm serve` knows for the architectures of src/dense.inc
(docs/decisions.md, D113, D124, D126, D129, D130, D132, D133, D135, D136, D137): the table src/zztpl.inc.

    python3 tools/chat_templates.py fetch FILE             collect the templates of public GGUF files
    python3 tools/chat_templates.py table FILE...          write src/zztpl.inc: what it has, and those of the files
    python3 tools/chat_templates.py check PROGRAM FILE...  every one of them through the program

A template is a program in Jinja, and the engine has no interpreter for it: it writes eight forms
itself.  `table` runs every template with jinja2 on the conversations of tests/dnchat_check.py, and
one whose prompts all are those of a form comes into the table: its hash, and what the form needs to
know.  Those of ChatML, Granite, Qwen3.5, Mistral and Llama 3 with its two dates are compared once more with tools (src/zztool.s) on the
conversations of tests/dntool_check.py.  The default system text of a ChatML template is left out of the hash, since that is what most
fine-tuned models change; that of Mistral's too, which may be empty: then the template has a second row.  FILE is a JSON object {template: {"repos": [[name, downloads], ...]}}.

Needs jinja2; `check` also what tests/dnchat_check.py needs.
"""
import collections
import concurrent.futures
import datetime
import json
import re
import sys
import tempfile
import urllib.request
from pathlib import Path

import jinja2
import jinja2.ext
from jinja2.sandbox import ImmutableSandboxedEnvironment

ROOT = Path(__file__).resolve().parent.parent
TABLE = ROOT / "src" / "zztpl.inc"
LLAMA3, THINK, BLANK, DATE, TODAY, BOS, EOS, PLAIN, HOLDS, CLOSED, OPENED, SMOL, GRANITE, ALWAYS, BARE, TOOLS = (1 << n for n in range(16))
DOUBLED, OWN = DATE, TODAY       # with TOOLS and ChatML's form: doubled braces behind the tools; a default system text of the tools' branch alone
KEEPS, MERGES, SAYS, VALUES = BLANK, DATE, TODAY, PLAIN      # with OPENED: every earlier answer has the marks; system texts are joined; the effort is said; JSON in a call
DEEP = LLAMA3 | BARE             # DeepSeek-R1's: DATE: the mark of an answer stands behind the question, and the system texts are joined; TODAY: once more behind a later one
MISTRAL = LLAMA3 | SMOL          # Mistral's, with
MARKED, SPACED, NONEMPTY, UNSAID, UNENDED = BLANK, DATE, TODAY, PLAIN, HOLDS     # the system text between marks of its own; a blank behind the marks; an empty system text is none; the default text is not used; an answer before every question has no end (Unsloth's)
KIND = {k: TOOLS | (1 << 9) * (k & 3) | (1 << 13) * (k >> 2) for k in range(8)}      # with MISTRAL: its tools, one of eight ways (MT_* of src/zzmtool.s)
CODER, WAY, HELP = SMOL, 1 << 2, PLAIN       # without THINK: Qwen3-Coder's tools; the lowest of two bits, what of a schema is shown (src/zzcoder.s); another default text
TAGS, HEADS = 1 << 8, 1 << 9     # with GRANITE: asked to reason, the marks of 3.3 or the headings of 3.2
# With GRANITE: the lowest of three bits, the number of its system text; a blank behind a turn; an empty system text is none.
TEXT, SPACE, EMPTY = 1 << 1, 1 << 4, 1 << 7
SYSTEM, END = b"<|im_start|>system", b"<|im_end|>"
LONG, MUCH = 16, 4096                   # a default text of so many bytes is left out wherever it stands
MOST = 1 << 16                          # bytes of a template
TRIES = 64                              # marks that are looked at for a default text
BOS_TEXT = "<|begin_of_text|>"
ALONE = "only a system text", "only an empty system text"
ARCHITECTURES = "llama mistral3 qwen2 qwen3 qwen35 smollm3 granite granitemoe qwen2moe qwen3moe".split()
ROW = re.compile(r"\.quad 0x([0-9a-f]{12})([0-9a-f]{4})(?:  # (.*))?")


def default(raw):
    """The default system text of a template -> (from, to, is it in a literal), or None.  dc_default (src/zzchat.s) is the same."""
    at = -1
    for _ in range(TRIES):
        if (at := raw.find(SYSTEM, at + 1)) < 0:
            break
        a = at + len(SYSTEM)
        if raw[a:a + 2] == b"\\n":
            a += 2
        elif raw[a:a + 1] == b"\n":
            a += 1
        else:
            continue
        b = raw.find(END, a)
        if b < 0:
            return None
        if raw[a:b].translate(None, b'\0\r\xff') != raw[a:b]:
            continue
        quote, text = raw[at - 1:at] if at else b"", raw[a:b]
        if quote in (b"'", b'"'):       # a literal, which must not end before the mark, with escapes that are known
            n = 0
            while n < len(text):
                if text[n:n + 1] == quote or text[n:n + 1] == b"\\" and text[n + 1:n + 2] not in (b"n", b"'", b'"', b"\\"):
                    break
                n += 1 + (text[n] == 92)
            if n == len(text):
                return a, b, True
        elif not set(text) & set(b"'\"{}\\"):
            return a, b, False
    return None


DAYS = {b"today": 0, b"today_date": 0, b"yesterday": 1, b"yesterday_date": 1}      # the names of dates in Mistral's default texts
SAID = b"default_system_message = "


def taken(raw):
    """Has a template of Mistral's one of the bytes that stand for its default text, or 0?  Then it is none of those known."""
    return b"[INST]" in raw and bool(set(raw) & {0, 1, 2})


def spoken(raw):
    """The default system text of a template of Mistral's: literals with names of dates between them -> [(from, to, the name behind it or None), ...], or None.
    mi_default (src/zzmist.s) is the same."""
    at = raw.find(SAID)
    if at < 0 or b"[INST]" not in raw or taken(raw) or default(raw):
        return None
    at, out = at + len(SAID), []
    while True:
        quote = raw[at:at + 1]
        if quote not in (b"'", b'"') or not quote:
            return None
        at = a = at + 1
        while raw[at:at + 1] != quote:
            if at >= len(raw) or raw[at] in b"\r\xff" or raw[at] == 92 and raw[at + 1:at + 2] not in (b"n", b"'", b'"', b"\\"):
                return None
            at += 1 + (raw[at] == 92)
        more = re.compile(rb" \+ ([a-z_]+) \+ ").match(raw, at + 1)
        if not more:
            return [*out, (a, at, None)] if re.compile(rb" ?-?%}").match(raw, at + 1) else None
        if more[1] not in DAYS:
            return None
        out.append((a, at, more[1]))
        at = more.end()


def empty(parts):
    return len(parts) == 1 and parts[0][0] == parts[0][1]


def turned(template):
    """A template of Mistral's without its default text, or with one that has no date where its own is empty; None when it has none."""
    raw = template.encode()
    if parts := spoken(raw):
        return (raw[:parts[0][0] - 1] + (b"'Be brief.'" if empty(parts) else b"''") + raw[parts[-1][1] + 1:]).decode()


def literal(text):
    return re.sub(r"\\(.)", lambda m: "\n" if m[1] == "n" else m[1], text)


def key(raw):
    """The hash of a template: FNV-1a without the lowest 16 bits, a byte 1 in the place of the default system text; in Mistral's
    of each literal of it with its quotes, or a byte 2 when the text is empty, since a template may ask whether it is."""
    if taken(raw) and not default(raw):
        raw = b""
    elif parts := spoken(raw):
        ends = [0, *(x for a, b, _ in parts for x in (a - 1, b + 1)), len(raw)]
        raw = (b"\2" if empty(parts) else b"\1").join(raw[a:b] for a, b in zip(ends[::2], ends[1::2]))
    elif where := default(raw):
        text = raw[where[0]:where[1]]
        if LONG <= len(text) <= MUCH and not set(text) & set(b"'\""):
            raw = raw.replace(text, b"\1")
        else:
            raw = raw[:where[0]] + b"\1" + raw[where[1]:]
    h = 0xcbf29ce484222325
    for c in raw:
        h = (h ^ c) * 0x100000001b3 & (1 << 64) - 1
    return h >> 16


def said(raw):
    """The default system text itself, or None."""
    where = default(raw)
    if where is None:
        return None
    text = raw[where[0]:where[1]].decode()
    return literal(text) if where[2] else text


# ---- the forms, as src/zzchat.s writes them ----

def text(m):
    return m["content"] if isinstance(m["content"], str) else ""


ABOUT = ("You may call one or more functions to assist with the user query.\n\nYou are provided with function signatures within <tools></tools> XML tags:\n<tools>",
         "\n</tools>\n\nFor each function call, return a json object with function name and arguments within <tool_call></tool_call> XML tags:\n<tool_call>\n"
         "{\"name\": <function-name>, \"arguments\": <args-json-object>}\n</tool_call>")
GRANITES_ABOUT = ("You are a helpful assistant with access to the following tools. " + ABOUT[0].replace("functions to", "tools to"),
                  ABOUT[1].replace("function call,", "tool call,") + ". If a tool does not exist in the provided list of tools, notify the user that you do not have the ability to fulfill the request.")


def tojson(x):
    return json.dumps(x, ensure_ascii=False)


def called(m, body):
    """The calls of an answer, behind its text; body: whether that is empty decides on a line feed."""
    return "".join(("\n" if n or body else "") + '<tool_call>\n{"name": "' + c["function"]["name"] + '", "arguments": ' + tojson(c["function"]["arguments"]) + "}\n</tool_call>"
                   for n, c in enumerate(m.get("tool_calls") or []))


def gave(messages, n, begin, end):
    """What a tool gave, message n: those in a row are one turn of the user."""
    return ((begin if not n or messages[n - 1]["role"] != "tool" else "") + "\n<tool_response>\n" + text(messages[n]) + "\n</tool_response>"
            + (end if n == len(messages) - 1 or messages[n + 1]["role"] != "tool" else ""))


XML = ("# Tools\n\nYou have access to the following functions:\n\n<tools>",
       "\n</tools>\n\nIf you choose to call a function ONLY reply in the following format with NO suffix:\n\n<tool_call>\n<function=example_function_name>\n"
       "<parameter=example_parameter_1>\nvalue_1\n</parameter>\n<parameter=example_parameter_2>\nThis is the value for the second parameter\nthat can span\nmultiple lines\n"
       "</parameter>\n</function>\n</tool_call>\n\n<IMPORTANT>\nReminder:\n- Function calls MUST follow the specified format: an inner <function=...></function> block must be nested "
       "within <tool_call></tool_call> XML tags\n- Required parameters MUST be specified\n- You may provide optional reasoning for your function call in natural language BEFORE the "
       "function call, but NOT after\n- If there is no function call available, answer the question like normal with your current knowledge and do not tell the user about function calls\n</IMPORTANT>")
EFFORTS = {"xhigh": "Reasoning effort is set to xhigh. Please think carefully through the task, validate key assumptions, consider plausible alternatives, and prioritize correctness, "
                    "consistency, and clarity in the final answer.", "medium": "",
           "low": "Reasoning effort is set to low. Keep your thinking brief and focused, moving directly to the conclusion without unnecessary elaboration."}


def xml(c, plain=False):
    """A call as Qwen3.5 and Granite 4.2 write it; plain True: values are JSON where they are no texts; Qwen3-Coder's: None Python
    where they are no texts, 2 JSON where they are objects, 3 as Qwen3.5."""
    def value(v):
        return v if isinstance(v, str) else tojson(v) if plain is True or plain is not None and isinstance(v, dict) or plain in (False, 3) and isinstance(v, list) else str(v)
    return (f"<tool_call>\n<function={c['function']['name']}>\n" + "".join(f"<parameter={k}>\n{value(v)}\n</parameter>\n" for k, v in c["function"]["arguments"].items())
            + "</function>\n</tool_call>")


def qwen35(messages, flags, think, tools=None, effort="xhigh"):
    head = [EFFORTS[effort]] if flags & SAYS and think and EFFORTS[effort] else []
    if tools:
        head.append(XML[0] + "".join("\n" + tojson(t) for t in tools) + XML[1])
    first = messages[0]["role"] == "system"
    if first:
        own = text(messages[0]).strip()
        if flags & MERGES and len(messages) > 1 and messages[1]["role"] == "system":
            own, first = own + "\n" + text(messages[1]).strip(), 2
        if flags & MERGES and flags & SAYS:
            first = next((n for n, m in enumerate(messages) if m["role"] != "system"), len(messages))
            own = "\n".join(filter(None, (text(m).strip() for m in messages[:first])))
        head += [own] if own else []
    out = "<|im_start|>system\n" + "\n\n".join(head) + "<|im_end|>\n" if head or first and not flags & (MERGES | SAYS) else ""
    def given(t):                       # by a tool
        return t.startswith("<tool_response>") and t.endswith("</tool_response>")
    last = max((n for n, m in enumerate(messages) if m["role"] == "user" and not given(text(m).strip())), default=len(messages) - 1)
    for n, m in enumerate(messages):
        body = text(m).strip()
        if n < first or flags & MERGES and m["role"] == "system":
            continue
        if m["role"] == "tool":
            out += (("<|im_start|>user" if n and messages[n - 1]["role"] != "tool" else "") + f"\n<tool_response>\n{body}\n</tool_response>"
                    + ("<|im_end|>\n" if n == len(messages) - 1 or messages[n + 1]["role"] != "tool" else ""))
            continue
        out += f"<|im_start|>{m['role']}\n"
        if m["role"] == "assistant":
            reason = m.get("reasoning_content")
            if not isinstance(reason, str):
                reason = ""
                if "</think>" in body and not flags & SAYS:
                    reason = body.split("</think>")[0].rstrip("\n").split("<think>")[-1].lstrip("\n")
                    body = body.split("</think>")[-1].lstrip("\n")
            calls = "\n".join(xml(c, bool(flags & VALUES)) for c in m.get("tool_calls") or [])
            body = (f"<think>\n{reason.strip()}\n</think>\n\n" if n > last or flags & KEEPS else "") + body + ("\n\n" if body.strip() and calls else "") + calls
        out += f"{body}<|im_end|>\n"
    return out + "<|im_start|>assistant\n" + ("<think>\n" if think else "<think>\n\n</think>\n\n")


def chatml(messages, flags, system, think, tools=None):
    out = f"<|im_start|>system\n{system}<|im_end|>\n" if system is not None and messages[0]["role"] != "system" else ""
    first = 0
    if tools:
        first = messages[0]["role"] == "system"
        head = text(messages[0]) if first else system
        about = ABOUT[1].replace("{", "{{").replace("}", "}}") if flags & DOUBLED else ABOUT[1]
        out = "<|im_start|>system\n" + (head + "\n\n" if head is not None else "") + "# Tools\n\n" + ABOUT[0] + "".join("\n" + tojson(t) for t in tools) + about + "<|im_end|>\n"
    def given(t):                       # by a tool
        return "<tool_response>" in t and "</tool_response>" in t if flags & HOLDS else t.startswith("<tool_response>") and t.endswith("</tool_response>")
    asked = [n for n, m in enumerate(messages) if m["role"] == "user" and not given(text(m))]
    last = asked[-1] if asked else len(messages) - 1
    for n, m in enumerate(messages):
        if n < first:
            continue
        if m["role"] == "tool":
            out += gave(messages, n, "<|im_start|>user", "<|im_end|>\n")
            continue
        body = said_so = text(m)
        if flags & THINK and m["role"] == "assistant":
            reason = m.get("reasoning_content")
            if not isinstance(reason, str):
                reason = ""
                if "</think>" in body:
                    reason = body.split("</think>")[0].rstrip("\n").split("<think>")[-1].lstrip("\n")
                    body = said_so = body.split("</think>")[-1].lstrip("\n")
            if n > last and (n == len(messages) - 1 or (reason.strip() if flags & BLANK else reason)):
                body = "<think>\n" + reason.strip("\n") + "\n</think>\n\n" + body.lstrip("\n")
        out += f"<|im_start|>{m['role']}\n{body}{called(m, said_so) if m['role'] == 'assistant' else ''}<|im_end|>\n"
    return out + "<|im_start|>assistant\n" + ("<think>\n" if flags & ALWAYS else
                                              "<think>\n\n</think>\n\n" if flags & THINK and not flags & PLAIN and (flags & CLOSED or not think) else "")


def llama3(messages, flags, day, tools=None):
    def head(role):
        return f"<|start_header_id|>{role}<|end_header_id|>\n\n"
    out = ""
    if flags & DATE:
        out = head("system") + ("Environment: ipython\n" if tools else "") + "Cutting Knowledge Date: December 2023\nToday Date: " + (day if flags & TODAY else "26 Jul 2024") + "\n\n"
        if messages[0]["role"] == "system":
            out += text(messages[0]).strip()
            messages = messages[1:]
        out += "<|eot_id|>"
    if tools:                           # (they stand before the text of the first message, whoever sent it)
        out += (head("user") + "Given the following functions, please respond with a JSON for a function call with its proper arguments that best answers the given prompt.\n\n"
                'Respond in the format {"name": function name, "parameters": dictionary of argument name and its value}.Do not use variables.\n\n'
                + "".join(json.dumps(t, ensure_ascii=False, indent=4) + "\n\n" for t in tools) + text(messages[0]).strip() + "<|eot_id|>")
        messages = messages[1:]
    for m in messages:
        if m["role"] == "tool":
            out += head("ipython") + tojson(m["content"]) + "<|eot_id|>"
        elif m.get("tool_calls"):       # (a turn for each, where the templates take one call)
            out += "".join(head("assistant") + f'{{"name": "{c["function"]["name"]}", "parameters": {tojson(c["function"]["arguments"])}}}<|eot_id|>' for c in m["tool_calls"])
        else:
            out += head(m["role"]) + text(m).strip() + "<|eot_id|>"
    return out + head("assistant")


def deep(messages, flags):
    """DeepSeek-R1's.  Without tools: three of the four templates do not show them, and the server has no form for those of Unsloth's R1-0528."""
    texts = [text(m) for m in messages if m["role"] == "system"]
    out, asked = "\n\n".join(texts) if flags & DATE else "".join(texts[-1:]), False
    for m in messages:
        if m["role"] == "user":
            asked = bool(flags & DATE)
            out += "<｜User｜>" + text(m) + ("<｜Assistant｜>" if asked else "")
        elif m["role"] == "assistant":
            asked = False
            out += ("" if flags & DATE else "<｜Assistant｜>") + text(m).split("</think>")[-1] + "<｜end▁of▁sentence｜>"
        elif flags & TODAY:
            asked = False
    return out + ("" if asked else "<｜Assistant｜>") + ("<think>\n" if flags & ALWAYS else "")


def mistral(messages, flags, template, now, tools=None):
    """Mistral's.  Without marks for it the system text stands in the last question, when that is the last message.  The tools stand there
    once, where the server writes them: some templates write them again before an equal question (once() below)."""
    from dntool_check import SAYS_HOW
    kind = next((k for k, bits in KIND.items() if flags & KIND[7] == bits), None)
    nemo = kind is not None and kind > 5
    gap = " " if flags & SPACED else ""
    parts = None if flags & UNSAID else spoken(template.encode())
    head = [text(m) for m in messages if m["role"] == "system"]
    unended = messages[messages[0]["role"] == "system":][:1] if flags & UNENDED and not tools else []
    def last9(i):
        return i if kind in (5, 7) else i[-9:]
    def function(f):
        return '{"type": "function", "function": {' + ", ".join(f'"{k}": ' + (f'"{v}"' if isinstance(v, str) else tojson(v)) for k, v in f.items() if k != "return") + "}}"
    def called(m):
        calls = [(c["function"]["name"], tojson(c["function"]["arguments"]), last9(c["id"])) for c in m["tool_calls"]]
        if nemo:
            return "[TOOL_CALLS][" + ", ".join(f'{{"name": {tojson(n)}, "arguments": {a}, "id": "{i}"}}' for n, a, i in calls) + "]</s>"
        return (text(m) if kind in (0, 1, 2, 5) else "") + "".join(f"[TOOL_CALLS]{n}" + (f"[CALL_ID]{i}" if kind > 2 else "") + f"[ARGS]{a}" for n, a, i in calls) + ("" if unended and m is unended[0] else "</s>")
    def gave(m):
        i = last9(m["tool_call_id"])
        return "[TOOL_RESULTS]" + (f'{{"content": {text(m)}, "call_id": "{i}"}}' if nemo else (f"{i}[TOOL_CONTENT]" if kind > 2 else "") + text(m)) + "[/TOOL_RESULTS]"
    out = ""
    if flags & MARKED:
        if messages[0]["role"] != "system" and parts:
            raw = template.encode()
            messages = [{"role": "system", "content": "".join(literal(raw[a:b].decode()) + ((now - datetime.timedelta(DAYS[name])).strftime("%Y-%m-%d") if name else "") for a, b, name in parts)}, *messages]
    kit, at = "", None
    if tools:
        kit = "[AVAILABLE_TOOLS]" + ("[" + ", ".join(function(t["function"]) for t in tools) + "]" if nemo else "".join(map(tojson, tools)) if kind in (1, 2) else tojson(tools)) + "[/AVAILABLE_TOOLS]"
        asked = [n for n, m in enumerate(messages) if m["role"] == "user"]
        at = asked[-1] if asked else None
        if kind < 3:
            at = int(messages[0]["role"] == "system")
        elif kind == 5 and messages[-1]["role"] != "user":      # behind the last answer, or before the question; else behind the first message, if it is an answer
            first = int(messages[0]["role"] == "system")
            answers = [n + 1 for n, m in enumerate(messages) if m["role"] == "assistant" and not m.get("tool_calls") and n > first]
            at = None if messages[-1]["role"] != "tool" else answers[-1] if answers else at
            if at is None and messages[first:] and messages[first]["role"] == "assistant" and not messages[first].get("tool_calls"):
                at = first + 1
    for n, m in enumerate(messages):
        if n == at:
            out += kit
        if m.get("tool_calls"):
            out += called(m)
        elif m["role"] == "tool":
            out += gave(m)
        elif m["role"] == "user":
            own = "".join(t + "\n\n" for t in head) if not flags & MARKED and n == len(messages) - 1 else ""
            out += f"[INST]{gap}{own}{text(m)}[/INST]"
        elif m["role"] == "assistant":
            out += f"{gap}{text(m)}" + ("" if unended and m is unended[0] else "</s>")
        elif flags & MARKED and not (flags & NONEMPTY and not text(m)):
            out += f"[SYSTEM_PROMPT]{gap}{text(m)}{SAYS_HOW[kind - 1] if n == 0 and tools and kind in (1, 2) else ''}[/SYSTEM_PROMPT]"
    return out + (kit if at == len(messages) else "")


def calls_first(messages):
    """Does the conversation begin with calls?  There Unsloth's templates have the tools between the text of the answer and its calls, and the server does not."""
    return bool(messages[messages[0]["role"] == "system":][:1] and messages[messages[0]["role"] == "system"].get("tool_calls"))


def once(prompt):
    """A prompt of Mistral's with the last list of its tools alone."""
    first, *more = prompt.split("[AVAILABLE_TOOLS]")
    return first + "".join(x.partition("[/AVAILABLE_TOOLS]")[2] for x in more[:-1]) + ("[AVAILABLE_TOOLS]" + more[-1] if more else "")


def granite(messages, flags, now, think=False, tools=None):
    from dnchat_check import GRANITES, THOUGHTS
    default = GRANITES[flags // TEXT & 7]
    if think and flags & (TAGS | HEADS):
        default += THOUGHTS[1 if flags & TAGS else 2]
    def joined(m):                      # a text in parts: with a line feed before each that has something before it
        out = ""
        for p in m["content"] if isinstance(m["content"], list) else [{"type": "text", "text": text(m)}]:
            out += ("\n" if out else "") + p["text"] if p["type"] == "text" else ""
        return out
    gone = False
    if tools:
        head = joined(messages[0]) + "\n\n" if messages[0]["role"] == "system" else ""
        messages = [{"role": "system", "content": head + GRANITES_ABOUT[0] + "".join("\n" + tojson(t) for t in tools) + GRANITES_ABOUT[1]}, *messages[messages[0]["role"] == "system":]]
    elif flags & EMPTY and messages[0]["role"] == "system" and not joined(messages[0]):
        messages, gone = messages[1:], True     # (its own text stands there, whatever follows)
    if default and (gone or messages[0]["role"] != "system"):
        messages = [{"role": "system", "content": default.replace("DATE", now.strftime("%B %d, %Y"))}, *messages]
    end = "<|end_of_text|>" + (" " if flags & SPACE else "\n")
    return "".join(gave(messages, n, "<|start_of_role|>user<|end_of_role|>", end) if m["role"] == "tool" else
                   f"<|start_of_role|>{m['role']}<|end_of_role|>{joined(m)}{called(m, joined(m)) if m['role'] == 'assistant' else ''}{end}" for n, m in enumerate(messages)) + (
        "<|start_of_role|>assistant<|end_of_role|>")


def coder(messages, flags, tools):
    """Qwen3-Coder's, with its tools; without them it is ChatML."""
    way = flags // WAY & 3
    def shown(v):
        return tojson(v) if isinstance(v, dict) or way == 3 and isinstance(v, list) else str(v)
    def names(tag, v):
        return f"\n<{tag}>[{', '.join(f'`{x}`' if isinstance(x, str) else str(x) for x in v)}]</{tag}>" if isinstance(v, list) and v else ""
    def rest(schema, *but):
        return "".join(f"\n<{k}>{shown(v)}</{k}>" for k, v in (((k.translate({45: 95, 32: 95, 36: None}) if way == 1 else k), v) for k, v in schema.items() if k not in but))
    def about(x, always=False):
        return f"\n<description>{str(x.get('description', '')).strip()}</description>" if always or "description" in x else ""
    def parameter(name, x):
        return (f"\n<parameter>\n<name>{name}</name>" + (f"\n<type>{x['type']}</type>" if "type" in x else "") + about(x)
                + (names("enum", x.get("enum")) + rest(x, "type", "description", "enum", "required") + names("required", x.get("required")) if way < 2 else rest(x, "name", "type", "description"))
                + "\n</parameter>")
    out = ""
    first = messages[0]["role"] == "system"
    if first or tools:
        out = "<|im_start|>system\n" + (text(messages[0]) if first else "You are a helpful AI assistant that can interact with a computer to solve tasks." if flags & HELP else
                                        "You are Qwen, a helpful AI assistant that can interact with a computer to solve tasks.")
        if tools:
            out += "\n\n" + XML[0].removeprefix("" if way == 3 else "# Tools\n\n")
            for f in (t["function"] for t in tools):
                p = f.get("parameters", {})
                out += (f"\n<function>\n<name>{f['name']}</name>" + about(f, way < 2) + "\n<parameters>" + "".join(parameter(*x) for x in p.get("properties", {}).items())
                        + (names("required", p.get("required")) if way < 2 else rest(p, "type", "properties")) + "\n</parameters>"
                        + (rest({k: v for k, v in f.items() if k == "return"}) if way < 2 else rest(f, "type", "name", "description", "parameters")) + "\n</function>")
            out += XML[1]
        out += "<|im_end|>\n"
    messages = messages[first:]
    for n, m in enumerate(messages):
        if m["role"] == "tool":
            out += (("<|im_start|>user\n" if n and messages[n - 1]["role"] != "tool" else "") + f"<tool_response>\n{text(m)}\n</tool_response>\n"
                    + ("<|im_end|>\n" if n == len(messages) - 1 or messages[n + 1]["role"] != "tool" else ""))
        elif m["role"] == "assistant" and m.get("tool_calls"):
            body = text(m).strip()
            out += "<|im_start|>assistant\n" + (body + "\n\n" if body else "") + "\n".join(xml(c, None if way < 2 else way) for c in m["tool_calls"]) + "<|im_end|>\n"
        else:
            out += f"<|im_start|>{m['role']}\n{text(m)}<|im_end|>\n"
    return out + "<|im_start|>assistant\n"


def smol(messages, flags, now, think):
    from dnchat_check import REASONS, SMOLLM
    given = text(messages[0]) if messages[0]["role"] == "system" else ""
    if "/no_think" in given or "/think" in given:
        think = "/no_think" not in given
    own = given.replace("/no_think", "").replace("/think", "").rstrip()
    if "/system_override" in given:
        out = own.replace("/system_override", "").rstrip() + "<|im_end|>\n"
    else:
        out = (f"## Metadata\n\nKnowledge Cutoff Date: June 2025\nToday Date: {now.strftime('%d %B %Y')}\nReasoning Mode: {'/think' if think else '/no_think'}\n\n"
               f"## Custom Instructions\n\n{own or SMOLLM + (REASONS if think else '')}\n\n")
    none = "" if think else "<think>\n\n</think>\n"
    for m in messages:
        if m["role"] == "user":
            out += f"<|im_start|>user\n{text(m)}<|im_end|>\n"
        elif m["role"] == "assistant":
            body = text(m).lstrip("\n")
            out += f"<|im_start|>assistant\n{none}{body}<|im_end|>\n"
    return f"<|im_start|>system\n{out}<|im_start|>assistant\n{none}"


def bare(messages, think, low=False, tools=None):
    """Granite 4.2's; low: with a low effort."""
    first = messages[0]["role"] == "system"
    own = text(messages[0]) if first else ""
    if tools:
        functions = [{k: v for k, v in t["function"].items() if k not in ("strict", "defer_loading")} for t in tools if not t["function"].get("defer_loading")]
        own += ("\n\n" if own else "") + XML[0] + "".join("\n" + tojson(f) for f in functions) + XML[1]
    out = f"<|im_start|>system\n{own}<|im_end|>\n"
    messages = messages[first:]
    last = max((n for n, m in enumerate(messages) if m["role"] == "user"), default=-1)
    for n, m in enumerate(messages):
        body = text(m)
        if m["role"] == "tool":
            out += (("<|im_start|>user\n" if n and messages[n - 1]["role"] != "tool" else "") + f"<tool_response>\n{body}\n</tool_response>\n"
                    + ("<|im_end|>\n" if n == len(messages) - 1 or messages[n + 1]["role"] != "tool" else ""))
            continue
        if m["role"] == "assistant":
            reason = m.get("reasoning_content")
            if isinstance(reason, str) and reason.strip():
                body = f"<think>\n{reason}\n</think>\n{body}"
            elif "<think>" not in body and "</think>" not in body:
                body = "<think></think>" + body
            if m.get("tool_calls"):
                if n < last:
                    body = "<think></think>" + (body.split("</think>")[-1] if "</think>" in body else body.split("<think>")[0]).strip()
                out += f"<|im_start|>assistant\n{body.strip()}\n" + "".join(xml(c) + "\n" for c in m["tool_calls"]) + "<|im_end|>\n"
                continue
            if n < last and "<think>" in body and "</think>" in body:
                body = "<think></think>" + body.split("</think>")[-1]
            body = body.strip()
        elif low and n == last:
            body += "\n\n{reasoning effort: low}"
        out += f"<|im_start|>{m['role']}\n{body}<|im_end|>\n"
    return out + "<|im_start|>assistant\n" + ("<think>\n" if think else "<think></think>")


# ---- jinja2, as llama.cpp and transformers set it up ----

class Generation(jinja2.ext.Extension):
    tags = {"generation"}

    def parse(self, parser):
        next(parser.stream)
        return parser.parse_statements(["name:endgeneration"], drop_needle=True)


def environment(now):
    e = ImmutableSandboxedEnvironment(trim_blocks=True, lstrip_blocks=True, extensions=["jinja2.ext.loopcontrols", Generation])
    # As transformers has it: a template that gives another argument fails here, and has no row.
    e.filters["tojson"] = lambda x, ensure_ascii=False, indent=None, separators=None, sort_keys=False: json.dumps(
        x, ensure_ascii=ensure_ascii, indent=indent, separators=separators, sort_keys=sort_keys)

    def refuse(message):
        raise jinja2.TemplateError(message)
    e.filters["safe"] = str             # (as llama.cpp has it; jinja2's escapes what stands before it for HTML)
    e.globals |= {"raise_exception": refuse, "strftime_now": now.strftime}
    return e


def talks():
    if str(ROOT / "tests") not in sys.path:     # (once: the path is a word of the command that starts a process of a pool)
        sys.path[:0] = [str(ROOT / "tests")]
    from dnchat_check import PARTS, TALKS
    return TALKS | PARTS


def parts():
    talks()
    from dnchat_check import PARTS
    return PARTS


def prompts(template, end, bos=BOS_TEXT, about=None, tools=None, now=None, **more):
    """about: the conversations; more: other settings of the template.
    -> {(talk, enable_thinking): the prompt, None where the template refuses the talk}, or None when it is no template."""
    now = now or datetime.datetime.now(datetime.timezone.utc)
    try:
        t = environment(now).from_string(template)
    except Exception:
        return None
    out = {}
    for think in (None, False, True):
        for name, messages in (about or talks()).items():
            try:
                out[name, think] = t.render(messages=json.loads(json.dumps(messages)), add_generation_prompt=True, bos_token=bos,
                                            eos_token=end, tools=tools, **more, **({} if think is None else {"enable_thinking": think, **({"thinking": think} if "<|start_of_role|>" in template else {})}))
            except Exception:
                out[name, think] = None
    return out


def tooled(template):
    """-> ({name: conversation}, {name: list of tools or None}) of tests/dntool_check.py, as a template gets them: arguments are objects."""
    talks()
    from dntool_check import KITS, LONG_ID, ODD_TOOL, SCHEMAS, TALKS, TURNS, nine, plain
    if "[INST]" in template:            # (their ids have nine characters)
        return {name: plain(m) for name, m in (nine(TALKS | TURNS) | LONG_ID).items()}, KITS | {"an odd tool": [ODD_TOOL]}
    return {name: plain(m) for name, m in TALKS.items()}, KITS | (SCHEMAS if "<parameters>" in template or "Environment: ipython" in template else {})     # (what Qwen3-Coder's show of a schema, and the lines of Llama 3's)


def tools_of_mistral(template, end, flags):
    """The same for Mistral's.  They refuse much that the server takes (roles that do not alternate, ids of another length): such a conversation
    is not compared, but the usual ones must be there."""
    about, kits = tooled(template)
    now = datetime.datetime.now(datetime.timezone.utc)
    want = {(kit, *k): w for kit, tools in kits.items() for k, w in prompts(template, end, about=about, tools=tools).items()}
    if any(want[kit, name, None] is None for kit in kits for name in ("a question", "a system text", "a call and what it gave", "with an answer", "four calls, with names in what they gave", "it ends with a call")):
        return 0
    for kit, tools in kits.items():
        ends, first = prompts(template, "<|other|>", about=about, tools=tools), prompts(template, end, "<|first|>", about=about, tools=tools)
        for k in ends:
            w = want[(kit, *k)]
            if w is not None and (not flags & EOS and ends[k] != w or first[k] != ("<|first|>" + w[len(BOS_TEXT):] if flags & BOS else w)):
                return 0
    for kind in range(6) if flags & MARKED else (6, 7):
        if flags & SPACED or any((w is None) != (kind in (3, 6)) for k, w in want.items() if k[1] == "a longer id") and kind > 2:
            continue
        if all(w is None or once(w) == (BOS_TEXT if flags & BOS else "") + mistral(about[k[1]], flags | KIND[kind], template, now, kits[k[0]])
               for k, w in want.items() if not (kind == 5 and k[0] != "no tools" and calls_first(about[k[1]]))):
            return KIND[kind]
    return 0


def tools_of(template, end, flags):
    """The flags of a template of a known form for tools: those of src/zztool.s, or 0."""
    if is_mistral(flags):
        return tools_of_mistral(template, end, flags)
    if flags & SMOL or is_deep(flags) or flags & LLAMA3 and not flags & DATE or flags & GRANITE and flags & (TAGS | HEADS):
        return 0
    about, kits = tooled(template)
    now = datetime.datetime.now(datetime.timezone.utc)
    system = None if flags & GRANITE else said(template.encode())
    want = {(kit, *k): w for kit, tools in kits.items() for k, w in prompts(template, end, about=about, tools=tools).items()}
    asks = [k for k in want if not (closes(flags) and k[2] is None)]
    # Every one must be there: a template that refuses one that the server takes has no tools here.  Qwen3.5's
    # refuse a second system text and a talk without a question, and there the server is let off.
    # Llama 3's take one call in a message, and need one for the tools to stand before.
    if any(want[k] is None and not (flags & LLAMA3 and (k[0] != "no tools" and k[1] == "only a system text" or any(len(m.get("tool_calls") or []) > 1 for m in about[k[1]]))) and not (flags & OPENED and k[1] in ("two system texts", "three system texts", "only a system text", "nothing but tools")) for k in asks):
        return 0
    asks = [k for k in asks if want[k] is not None]
    # Another eos_token or bos_token must do with tools what the row says of the prompts without.
    for kit, tools in kits.items():
        ends = prompts(template, "<|other|>", about=about, tools=tools)
        first = prompts(template, end, "<|first|>", about=about, tools=tools)
        for k in ends:
            w = want[(kit, *k)]
            if w is not None and (not flags & EOS and ends[k] != w or first[k] != ("<|first|>" + w[len(BOS_TEXT):] if flags & BOS else w)):
                return 0
    # A default text that is left out of the hash in one place only may be another one in the branch for tools.
    once = system is not None and not (LONG <= len(system.encode()) <= MUCH and not set(system) & set("'\""))
    for bits in [TOOLS, TOOLS | VALUES] if flags & OPENED else [TOOLS] if flags & (GRANITE | BARE | LLAMA3) else [TOOLS | a | b for b in ([OWN] if once else [0, OWN]) for a in (0, DOUBLED)] + (
            [TOOLS | CODER | way * WAY | a | b for b in (0, OWN) for way in range(4) for a in (0, HELP)] if not flags & ~(BOS | EOS) and system is None else []):
        def written(kit, name, think, effort="xhigh"):
            m, tools = about[name], kits[kit]
            return ((BOS_TEXT if flags & BOS else "") + (granite(m, flags, now, bool(think), tools) if flags & GRANITE else llama3(m, flags, now.strftime("%d %b %Y"), tools) if flags & LLAMA3 else qwen35(m, flags | bits, bool(think), tools, effort) if flags & OPENED else
                                                         bare(m, bool(think), effort == "low", tools=tools) if flags & BARE else coder(m, bits, tools) if bits & CODER else
                                                         chatml(m, flags & ~(DOUBLED | OWN) | bits, system, bool(think), tools)))
        if all(want[k] == written(*k) or not flags & OPENED and bits & OWN and kits[k[0]] and about[k[1]][0]["role"] != "system" for k in asks):
            # How much effort is asked for makes no difference but for the forms that say it, as they say it without tools.
            says = flags & BARE or flags & OPENED and flags & SAYS
            for effort in ("low", "medium", "xhigh"):
                for kit, tools in kits.items():
                    for k, w in prompts(template, end, about=about, tools=tools, reasoning_effort=effort).items():
                        k = kit, *k
                        if flags & BARE and not k[2]:   # (it says so without reasoning too, the server does not: D130)
                            continue
                        if k in asks and w != (written(*k, effort) if says and k[2] else want[k]):
                            return 0
            return bits
    return 0


NEEDED = ("one question", "a system text", "several turns")     # (no system text is what some refuse, and then the server is let off)


def closes(flags):
    """Without enable_thinking said the server closes the reasoning, as with the big model: another prompt than the template's."""
    return bool(not flags & GRANITE and flags & THINK and (flags & OPENED or not flags & (PLAIN | CLOSED | ALWAYS)))


def is_deep(flags):
    return flags & DEEP == DEEP and not flags & GRANITE


def is_mistral(flags):
    return flags & MISTRAL == MISTRAL and not flags & GRANITE


def is_coder(flags):
    return bool(flags & CODER and not flags & (THINK | GRANITE | LLAMA3))


def flags_of(template):
    """-> (the flags with which every prompt is the form's, or None, how many differed at the best)."""
    form, end = ((MISTRAL, "</s>") if "[INST]" in template else (DEEP, "<｜end▁of▁sentence｜>") if "<｜User｜>" in template else (0, "<|im_end|>") if "<|im_start|>" in template else (GRANITE, "<|end_of_text|>") if "<|start_of_role|>" in template else
                 (LLAMA3, "<|eot_id|>"))
    want = prompts(template, end)
    if want is None or any(want[name, None] is None for name in NEEDED if name != "a system text"):
        return None, None
    now = datetime.datetime.now(datetime.timezone.utc)
    day = now.strftime("%d %b %Y")
    system = None if form else said(template.encode())
    best = None
    tried = {DEEP: [DEEP | THINK | a | b for a in (PLAIN, ALWAYS) for b in (0, DATE, DATE | TODAY)],
             MISTRAL: [MISTRAL | a | b | c | d | e for e in (0, UNENDED) for a in (MARKED, 0) for b in (0, SPACED) for c in (0, NONEMPTY) for d in (0, UNSAID) if a or not c | d | e],
             LLAMA3: [LLAMA3, LLAMA3 | DATE, LLAMA3 | DATE | TODAY],
             GRANITE: [GRANITE | n * TEXT | s | e | t for t in (TAGS, HEADS, 0) for n in range(6) if n or not t for s in (0, SPACE) for e in (0, EMPTY)],
             0: [0, *(THINK | OPENED | a | b | c for a in (0, KEEPS) for b in (0, MERGES) for c in (0, SAYS)), *(THINK | a | b | c for a in (0, PLAIN, CLOSED, ALWAYS) for b in (0, BLANK) for c in (0, HOLDS)), THINK | SMOL, THINK | BARE]}
    def written(messages, flags, think):
        return (granite(messages, flags, now, think) if flags & GRANITE else deep(messages, flags) if is_deep(flags) else mistral(messages, flags, template, now) if is_mistral(flags) else llama3(messages, flags, day) if flags & LLAMA3 else
                smol(messages, flags, now, think) if flags & SMOL else bare(messages, think) if flags & BARE else
                qwen35(messages, flags, think) if flags & OPENED else chatml(messages, flags, system, think))
    for flags in tried[form]:
        for bos in (0, BOS):
            wrong = [k for k, w in want.items() if w is not None and w != (BOS_TEXT if bos else "") + written(talks()[k[0]], flags, bool(k[1]))]
            if flags & GRANITE:             # some begin no answer behind a system text alone; the server does
                wrong = [k for k in wrong if k[0] not in ALONE or not want[k] or not written(talks()[k[0]], flags, None).startswith(want[k])]
            if not (flags & GRANITE and flags & EMPTY):     # texts in parts: the server puts nothing between them; not compared
                wrong = [k for k in wrong if not k[0] in parts()]
            if closes(flags):
                wrong = [k for k in wrong if k[1] is not None]
            if not wrong and flags & GRANITE and flags & (TAGS | HEADS):    # the text was there, and "thinking" is what brings it
                asked, other = (prompts(template, end, **{name: True}) for name in ("thinking", "enable_thinking"))
                wrong = [k for k in want if want["one question", True] is None or k[1] is None and (asked[k] != want[k[0], True] or other[k] != want[k])]
            if not wrong and flags & BARE and not is_deep(flags):  # it says when the effort is low, and only then, and the server writes no default text
                low, high = (prompts(template, end, reasoning_effort=e) for e in ("low", "high"))
                if system is not None or high != want or any(low[name, True] != bare(messages, True, True) for name, messages in talks().items() if name not in parts()):
                    return None, []
            if not wrong and is_mistral(flags) and flags & MARKED and not flags & UNSAID:       # the dates of other days: some templates work out yesterday themselves
                for other in ((2024, 3, 1), (2026, 1, 1), (2025, 3, 1), (2028, 2, 29), (2100, 3, 1), (2026, 8, 1), (2026, 10, 10), (2026, 12, 31)):
                    other = datetime.datetime(*other, 12, tzinfo=datetime.timezone.utc)
                    wrong += [k for k, w in prompts(template, end, now=other).items() if w is not None and k[0] not in parts() and w != (BOS_TEXT if bos else "") + mistral(talks()[k[0]], flags, template, other)]
            if not wrong and flags & OPENED and flags & SAYS:      # the other efforts
                for effort in ("low", "medium", "xhigh"):
                    asked = prompts(template, end, reasoning_effort=effort)
                    wrong += [k for k, w in asked.items() if k[1] and w is not None and k[0] not in parts() and w != (BOS_TEXT if bos else "") + qwen35(talks()[k[0]], flags, True, effort=effort)]
            if not wrong:
                other = prompts(template, "<|other|>")
                first = prompts(template, end, "<|first|>")     # bos_token, and not its text
                if any(w is not None and first[k] != ("<|first|>" + w[len(BOS_TEXT):] if bos else w) for k, w in want.items()):
                    return None, []
                flags |= bos | (EOS if other != want else 0)
                return flags | tools_of(template, end, flags), 0
            if best is None or len(wrong) < len(best):
                best = wrong
    return None, best


def read(files):
    out = {}
    for f in files:
        for t, about in json.loads(Path(f).read_text()).items():
            out.setdefault(t, []).extend(about["repos"])
    return out


def fetch(path, pages=150):
    """The templates of the most downloaded public GGUF repositories, by the search of the Hugging Face API."""
    out, seen = {}, 0
    url = "https://huggingface.co/api/models?filter=gguf&sort=downloads&limit=100&expand[]=gguf&expand[]=downloads"
    for _ in range(pages):
        with urllib.request.urlopen(url, timeout=120) as r:
            rows, link = json.loads(r.read()), r.headers.get("Link", "")
        seen += len(rows)
        for row in rows:
            g = row.get("gguf") or {}
            if g.get("architecture") in ARCHITECTURES and g.get("chat_template"):
                out.setdefault(g["chat_template"], {"repos": []})["repos"].append([row["id"], row.get("downloads", 0)])
        more = re.search(r'<([^>]+)>; rel="next"', link)
        if not more:
            break
        url = more[1]
    Path(path).write_text(json.dumps(out))
    print(f"{len(out)} templates of {seen} repositories")


def table(files):
    from dnchat_check import FORMS, TRIED, UNTRIED
    from dntool_check import TOOLED
    # A row that is there was compared when it was added, and stays (but for those of the test).
    known, lines = {int(k, 16): (int(f, 16), 0, name) for k, f, name in ROW.findall(TABLE.read_text()) if not name.startswith("tests/")}, []
    for name, t in [*((name, m.template) for name, m in FORMS.items() if not name.startswith("plain")), ("63 marks", TRIED), ("64 marks", UNTRIED)]:
        flags, _ = flags_of(t)
        assert flags is not None, name
        known[key(t.encode())] = flags, 0, f"tests/dnchat_check.py: {name}"
    for name, m in TOOLED.items():
        if name.startswith("plain"):        # (those of tools/plain_templates.py)
            continue
        flags, _ = flags_of(m.template)
        assert flags and flags & TOOLS, name
        known[key(m.template.encode())] = flags, 0, f"tests/dntool_check.py: {name}"
    counts = collections.Counter()
    fresh = {t: repos for t, repos in read(files).items() if len(t.encode()) <= MOST}
    with concurrent.futures.ProcessPoolExecutor(8) as pool:
        found = list(pool.map(flags_of, fresh))
    for (t, repos), (flags, _) in zip(fresh.items(), found):
        counts["fits" if flags is not None else "does not"] += 1
        k, (name, _) = key(t.encode()), max(repos, key=lambda r: r[1])
        if flags is None:
            assert k not in known, (name, "the table has a row for it, and it does not fit")
            continue
        was = known.get(k)
        if was and flags & GRANITE and was[0] == flags & ~(TAGS | HEADS):  # (a row from before D127: the reasoning is new)
            was = known[k] = flags, was[1], was[2]
        if was and flags & TOOLS and was[0] == flags & ~(KIND[7] if is_mistral(flags) else TOOLS | VALUES if flags & OPENED else TOOLS if flags & (GRANITE | BARE | LLAMA3) else TOOLS | CODER | 3 * WAY | HELP | OWN if is_coder(flags) else TOOLS | DOUBLED | OWN):     # (one from before D129, D130, D132 or D137)
            was = known[k] = flags, was[1], was[2]
        assert was is None or was[0] == flags, (name, was, flags)
        if was is None or was[1]:       # (of a row that was there the name stays)
            known[k] = flags, sum(r[1] for r in repos) + (was[1] if was else 0), was[2] if was else name
    # Who changes the default text of a template of Mistral's may leave it empty, fill an empty one, or write one without a date
    # where one was: these are rows of their own.
    pairs = [(f"tests/dnchat_check.py: {name}, its text turned", m.template) for name, m in FORMS.items() if not name.startswith("plain")]
    pairs += [(f"{max(repos, key=lambda r: r[1])[0]}, its text turned", t) for (t, repos), (flags, _) in zip(fresh.items(), found) if flags is not None]
    pairs = [(name, o) for name, t in pairs if (first := turned(t)) for o in (first, turned(first))]
    with concurrent.futures.ProcessPoolExecutor(8) as pool:
        for (name, t), (flags, _) in zip(pairs, pool.map(flags_of, [t for _, t in pairs])):
            counts["fits, turned" if flags is not None else "does not, turned"] += 1
            if flags is not None:
                was = known.setdefault(key(t.encode()), (flags, 0, name))
                assert was[0] in (flags, flags & ~KIND[7]), name
                known[key(t.encode())] = flags, *was[1:]        # (one from before D137)
    for k, (flags, loads, name) in sorted(known.items()):
        lines.append(f"    .quad 0x{k:012x}{flags:04x}" + (f"  # {name}" if name and (loads == 0 or loads >= 100000) else ""))
    TABLE.write_text(f"""# The chat templates the server knows (src/zzchat.s, D113), written by tools/chat_templates.py:
# {len(known)} hashes of 48 bits, each with 16 bits that say what the form of the prompt is.  A name is
# that of the most downloaded repository with the template, for those of 100,000 and more.
{chr(10).join(lines)}
""")
    print(dict(counts), len(known), "in the table")


def compare(job):
    """One template through the program: the prompt the server saves against jinja2's."""
    program, path, template, flags = job
    import dnchat_check as D
    end = "<|end_of_text|>" if flags & GRANITE else "<｜end▁of▁sentence｜>" if is_deep(flags) else "</s>" if is_mistral(flags) else "<|eot_id|>" if flags & LLAMA3 else "<|im_end|>"
    m = D.model("llama", template, end.encode(), pre="refact" if flags & GRANITE else "tekken" if is_mistral(flags) else "llama-bpe" if flags & LLAMA3 else "qwen2", bos=False, context=8192)   # (some have a long system text)
    with tempfile.TemporaryDirectory() as folder:
        file = Path(folder) / "m.gguf"
        m.write(file)
        n, wrong = 0, []
        try:
            s = D.Server(program, file)
        except RuntimeError as e:
            return 0, [str(e)]
        with s:
            for (name, think), want in prompts(template, end).items():
                if name in parts() and not (flags & GRANITE and flags & EMPTY):
                    continue
                if want is None or flags & GRANITE and name in ALONE or closes(flags) and think is None:
                    continue
                status, _ = s.chat(talks()[name], max_tokens=1, **({} if think is None else {"enable_thinking": think}))
                have = D.text_of(m, s.ids()).decode(errors="replace") if status == 200 else status
                n += 1
                if have != want:
                    wrong.append((path, name, think, have, want))
                elif name == "one question" and not think and s.ids() != D.pieces(program, file, want):
                    wrong.append((path, name, "other tokens", s.ids(), want))
            if flags & TOOLS:
                about, kits = tooled(template)
                from dntool_check import LONG_ID, TALKS as sent, TURNS, nine
                if is_mistral(flags):
                    sent = nine(sent | TURNS) | LONG_ID
                for kit, tools in kits.items():
                    for (name, think), want in prompts(template, end, about=about, tools=tools).items():
                        if want is None or closes(flags) and think is None:     # (None: the template refuses it)
                            continue
                        if is_mistral(flags):
                            want = once(want)
                            if flags & KIND[7] == KIND[5] and tools and calls_first(about[name]):
                                continue
                        status, _ = s.chat(sent[name], max_tokens=1, **({} if think is None else {"enable_thinking": think}), **({"tools": tools} if tools else {}))
                        if not flags & (GRANITE | OPENED | LLAMA3) and flags & OWN and tools and sent[name][0]["role"] != "system":
                            have, want = status, 400
                        else:
                            have = D.text_of(m, s.ids()).decode(errors="replace") if status == 200 else status
                        n += 1
                        if have != want:
                            wrong.append((path, kit, name, think, have, want))
            for effort in [] if is_deep(flags) else ["low"] if flags & BARE else ["low", "medium"] if flags & OPENED and flags & SAYS and not is_mistral(flags) else []:
                for (name, think), want in prompts(template, end, reasoning_effort=effort).items():
                    if think and want is not None and name not in parts():
                        status, _ = s.chat(talks()[name], max_tokens=1, reasoning_effort=effort)
                        have = D.text_of(m, s.ids()).decode(errors="replace") if status == 200 else status
                        n += 1
                        if have != want:
                            wrong.append((path, name, f"{effort} effort", have, want))
        return n, wrong


def check(program, files):
    known = {int(k, 16): int(f, 16) for k, f, _ in ROW.findall(TABLE.read_text())}
    jobs = [(program, max(repos, key=lambda r: r[1])[0], t, known[k]) for t, repos in read(files).items() if (k := key(t.encode())) in known]
    with concurrent.futures.ProcessPoolExecutor(8) as pool:     # (in threads the servers inherit each other's pipes)
        done = list(pool.map(compare, jobs, chunksize=4))
    wrong = [w for _, x in done for w in x]
    for w in wrong[:20]:
        print(w)
    print(f"{len(jobs)} templates, {sum(n for n, _ in done)} prompts, {len(wrong)} differ")
    return bool(wrong)


if __name__ == "__main__":
    what, *rest = sys.argv[1:] or [""]
    sys.path[:0] = [str(ROOT / "tests")]
    if what == "fetch" and len(rest) == 1:
        fetch(rest[0])
    elif what == "table" and rest:
        table(rest)
    elif what == "check" and len(rest) > 1:
        sys.exit(check(rest[0], rest[1:]))
    else:
        sys.exit(__doc__)
