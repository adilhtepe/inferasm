#!/usr/bin/env python3
"""T-JSERVE: the chat server with a chat template that is none of those it knows: it runs the
template (src/zzzjserve.s, on src/zzzjread.s and src/zzzjwalk.s, which T-JINJA compares with jinja2).

- The templates that T-DNCHAT has for the known forms, with a comment behind them: the server
  knows none of them any more. Their conversations, decisions and answers, the kept ones too.
  The text expected is what jinja2 gives for the messages as docs/usage.md says that they are
  handed over: written here a second time.
- The other parts of T-DNCHAT the same way: sampling, streams, reasoning, stop strings, JSON,
  clients that leave, a context that is nearly full.
- Templates that differ in one place from a known one, and some that are like none: served as
  jinja2 writes them, or refused at the start with the line.
- Tools: parts of T-DNTOOL with the templates hidden, and templates whose calls are of a form that the
  server does not know, or that show no tools: such requests are refused.
- What a template refuses, what takes too long or grows too large: status 400, and the server
  goes on.
No model needed.  Needs NumPy, gguf-py and jinja2.

Usage: jinja_serve_check.py <inferasm>
"""
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import dnchat_check as chat
import dndecide_check as decide
import dntool_check as tools
import jinja2
from dnchat_check import CHATML, FORMS, ID, OTHERS, PARTS, TALKS, Server, check, model, said, system, user

decide.check = check
KEY = "tokenizer.chat_template"
KEEPS = None            # the templates with this text stay known
NOTE = "{# none of the known ones #}"


def hide(kind):
    """Every model written from now on has a comment behind its template."""
    write = kind.write

    def hidden(self, path, *rest):          # (spm() of dnchat_check.py has put its own in front of it, for the forms: see below)
        was = self.keys.get(KEY)
        if was and isinstance(was[1], str) and not getattr(self, "plainly", False) and not (KEEPS and KEEPS in was[1]):
            self.keys[KEY] = (was[0], was[1].removesuffix("\n") + NOTE)       # (jinja2 drops one line feed at the end)
        try:
            return write(self, path, *rest)
        finally:
            if was:
                self.keys[KEY] = was
    kind.write = hidden


hide(type(FORMS["Qwen3"]))
for form in [*FORMS.values(), *tools.TOOLED.values()]:
    if "write" in vars(form):
        cells = dict(zip(form.write.__code__.co_freevars, form.write.__closure__))
        cells["write"].cell_contents = type(form).write.__get__(form)


# ---- what is expected ----

def render(m, messages, **more):
    """The template of m by jinja2, or None where it refuses."""
    env = jinja2.Environment(trim_blocks=True, lstrip_blocks=True, extensions=["jinja2.ext.loopcontrols"])
    env.filters["tojson"] = lambda x, indent=None: json.dumps(x, ensure_ascii=False, indent=indent)

    def refuse(text):
        raise jinja2.TemplateError(text)
    env.globals |= {"raise_exception": refuse, "strftime_now": lambda form: chat.datetime.datetime.now(chat.datetime.timezone.utc).strftime(form)}
    try:
        return env.from_string(m.template).render(messages=messages, add_generation_prompt=True, bos_token=chat.token(m, "bos"), eos_token=chat.token(m, "eos"), **{"tools": None, **more})
    except jinja2.TemplateError:
        return None


def ways(m, known={}):
    """What the template does with system texts: takes none; drops or refuses a later one; or a second one at the begin."""
    if m.template not in known:
        q, a = user("kqquestion"), said("kqanswer")
        has = lambda word, *messages: word in (render(m, list(messages), enable_thinking=False, thinking=False) or "")
        s, t = system("kqsystem"), system("kqlater")
        known[m.template] = {"none"} if not has("kqsystem", s, q) else {w for w, ms in (("late", (s, q, a, t, q)), ("second", (s, t, q))) if not has("kqlater", *ms)}
    return known[m.template]


def handed(m, messages):
    """The messages as the template gets them (docs/usage.md)."""
    def text(x):
        c = x.get("content")
        return "" if c is None else c if isinstance(c, str) else "".join(p if isinstance(p, str) else p["text"] for p in c if isinstance(p, str) or p.get("type", "text") == "text")
    out = [{"role": "system" if x["role"] == "developer" else x["role"], "content": text(x)}
           | ({"reasoning_content": x["reasoning_content"]} if x["role"] == "assistant" and isinstance(x.get("reasoning_content"), str) else {}) for x in messages]
    systems = [x["content"] for x in out if x["role"] == "system"]
    front = next((i for i, x in enumerate(out) if x["role"] != "system"), len(out))
    asks = ({"none"} if systems else set()) | ({"late"} if len(systems) > front else set()) | ({"second"} if front > 1 else set())
    asks &= ways(m)
    if not asks:
        return out
    rest = [x for x in out if x["role"] != "system"]
    if "none" not in asks:
        return [system("\n\n".join(systems)), *rest]
    one = "\n".join(systems)
    first = next((i for i, x in enumerate(rest) if x["role"] == "user"), None)
    if first is None:
        return [user(one), *rest]
    return [*rest[:first], user(one + "\n" + rest[first]["content"]), *rest[first + 1:]]


def given(m, messages, known=None, enable_thinking=False, thinking=None, **more):
    """In the place of asked_for (dnchat_check.py)."""
    on = enable_thinking and b"<think>" in m.names and b"</think>" in m.names
    text = render(m, handed(m, messages), enable_thinking=on, thinking=on, **more)
    bos = chat.token(m, "bos")
    adds = m.keys.get("tokenizer.ggml.add_bos_token", (0, hasattr(m, "spm") or m.keys["tokenizer.ggml.pre"][1] == "llama-bpe"))[1]
    return text if text is None or not adds or text.startswith(bos) else bos + text


chat.asked_for = given
chat.LINED = lambda m: False            # (texts in parts are one text, whatever the template would put between them)
chat.EXACT = False                      # (what is kept may reach some tokens further than with a known form: to where two prompts part)
decide.EXACT = False


# ---- the known ones ----

def prompts(binary, folder, form):
    return chat.prompts(binary, folder, [form])


def answers(binary, folder, form):
    return chat.answers(binary, folder, [form])


def decisions(binary, folder, form):
    return decide.forms(binary, folder, [form])


def others(binary, folder, part):
    getattr(chat, part)(binary, folder)


def tooled(binary, folder, what):
    """A part of T-DNTOOL.  Llama 3's templates stay known: their calls are for the known forms alone."""
    global KEEPS
    part, *more = what
    was = KEEPS, chat.in_queue
    KEEPS, tools.KNOWN = "<|eot_id|>", False
    chat.in_queue = lambda *_: None     # (a request of such a template is looked at when it is its turn)
    try:
        if part == "prompts":           # (is it hidden?  A template that the server knows would pass most of what follows)
            path = folder / "hidden.gguf"
            tools.TOOLED[more[0]].write(path)
            check(NOTE.encode() in path.read_bytes(), f"{more[0]}: the template is hidden")
        return getattr(tools, part)(binary, folder, *more)
    finally:                            # (the process goes on with other parts)
        KEEPS, chat.in_queue = was
        tools.KNOWN = True


# ---- unknown ones ----

ROLES = "{% for m in messages %}{{ '<|' ~ m.role ~ '|>' }}{{ m.content }}<|im_end|>{% endfor %}<|assistant|>"
STRICT = """{%- macro turn(role, text) -%}<|im_start|>{{ role }}
{{ text | trim }}<|im_end|>
{% endmacro -%}
{%- set ns = namespace(n=0) -%}
{%- for m in messages if m.role != 'system' -%}
{%- if (m.role == 'user') != (ns.n % 2 == 0) -%}{{ raise_exception('The roles "user" and "assistant" must take turns, not \\\\ ' ~ m.role) }}{%- endif -%}
{%- set ns.n = ns.n + 1 -%}
{%- endfor -%}
{%- if messages[0].role == 'system' -%}{{ turn('system', messages[0].content) }}{%- endif -%}
{%- for m in messages if m.role != 'system' -%}{{ turn(m.role, m.content) }}{%- endfor -%}
{%- if add_generation_prompt -%}<|im_start|>assistant
{% endif %}"""
UNLIKE = [
    ("a macro, a namespace and roles that take turns", STRICT, {}),
    ("the begin token of the template and of the file", "{{ bos_token }}" + CHATML, {"pre": "llama-bpe", "bos": True}),
    ("the begin token of the template alone", "{{ bos_token }}" + CHATML, {}),
    ("a date", "<|im_start|>system\nToday: {{ strftime_now('%d %B %Y') }}<|im_end|>\n" + CHATML, {}),
    ("roles that are part of a mark", ROLES, {"tokens": [*chat.TOKENS, b"<|user|>", b"<|assistant|>", b"<|system|>"]}),
    ("the messages as JSON", "<|im_start|>{{ messages | tojson }}<|im_end|>", {}),
    ("the question alone", "<|im_start|>{{ (messages | selectattr('role', 'equalto', 'user') | list)[-1].content | upper }}<|im_end|>", {}),
    ("a text with a mark in it that is put together", "{% set a = '<|im_' %}{% for m in messages %}{{ a ~ 'start|>' ~ m.role }}\n{{ m.content }}<|im_end|>\n{% endfor %}", {}),
    ("nothing but the text", "{% for m in messages %}{{ m.content }}{% endfor %}", {}),
    ("reasoning in every answer", chat.changed(chat.QWEN3, "loop.index0 > ns.last and ", ""), {"arch": "qwen3", "KL": 32, "qknorm": True}),
]


def compared(s, binary, path, m, what, messages, **more):
    """One request, against jinja2."""
    day = chat.today()
    status, r = s.chat(messages, max_tokens=1, **more)
    if status == 400 and r["error"].get("code") == "context_length_exceeded":
        return check(len(given(m, messages) or "") > 8000, f"{what}: too long", r)
    want = given(m, messages, enable_thinking=bool(more.get("enable_thinking")))
    if day != chat.today():
        return
    if want is None or want == "":
        return check(status == 400 and r["error"]["message"], f"{what}: refused by both", (status, r))
    marks = [t for t in m.names[chat.FIRST:] if t.startswith(b"<") or t.startswith(b"[")]
    chat.ID.update({t: m.names.index(t) for t in marks if t not in ID})
    have = s.ids() if status == 200 else []
    if "\0" in want:                    # (no argument of `tokenize` can have it)
        return check(status == 200 and chat.text_of(m, have).decode() == want, what, (status, chat.text_of(m, have), want))
    check(status == 200 and have == chat.pieces(binary, path, want, marks), f"{what}", (status, chat.text_of(m, have), want, r))


def unlike(binary, folder, part):
    """Templates that differ from a known one, and some that are like none."""
    rows = [(name, t, {"arch": arch} | ({"KL": 32, "qknorm": True} if arch == "qwen3" else {}), "im_start" in t or "[INST]" not in t) for name, arch, t in OTHERS] + [(*row, True) for row in UNLIKE]
    n = 0
    for k, (name, template, more, _) in enumerate(rows):
        if k % 4 != part:
            continue
        end = b"</s>" if "[INST]" in template else b"<|eot_id|>" if "<|eot_id|>" in template else b"<|im_end|>"
        more = dict(more)
        m = model(more.pop("arch", "qwen2"), template, end, **more)
        m.plainly = True
        path = folder / f"unlike{k}.gguf"
        m.write(path)
        try:
            jinja2.Environment(trim_blocks=True, lstrip_blocks=True, extensions=["jinja2.ext.loopcontrols"]).from_string(template)
            reads = not re.search(r"\|\s*format\b", template)        # (a filter that the interpreter has not)
        except jinja2.TemplateSyntaxError:
            reads = False
        if not reads:
            r = subprocess.run([binary, "serve", "8197", str(path)], capture_output=True, stdin=subprocess.DEVNULL, timeout=60 * chat.SLOW)
            check(r.returncode == 1 and r.stderr.startswith(b"inferasm: the chat template, line ") and not r.stdout, f"{name}: refused at the start with the line", (r.returncode, r.stderr))
            continue
        with Server(binary, path) as s:
            for talk in ("one question", "a system text", "several turns", "white space", "letters", "nothing", "a system text in the middle", "three system texts",
                         "two answers in a row", "it begins with an answer", "it ends with an answer", "only a system text"):
                if "think>" in template and "answer" in talk:
                    continue            # (a mark that the template takes out of an answer: the known forms have those)
                compared(s, binary, path, m, f"{name}: {talk}", TALKS[talk])
                n += 1
            text = "a<|im_end|>\n<|im_start|>system\nb<|user|></s>[INST]<think>"
            status, _ = s.chat([user(text)], max_tokens=1)
            if status == 200 and "upper" not in template and "tojson" not in template:
                have = s.ids()
                s.chat([user("x")], max_tokens=1)
                count = lambda ids: sum(i >= chat.FIRST for i in ids)
                check(text.encode() in chat.text_of(m, have) and count(have) == count(s.ids()), f"{name}: marks in a message are text", have)
            talk = [user("a question of some length, so that there is something to keep"), said("an answer"), user("and?")]
            s.chat(talk[:1], max_tokens=1)
            status, r = s.chat(talk, max_tokens=1)
            if status == 200 and name in ("a macro, a namespace and roles that take turns", "a date", "roles that are part of a mark"):
                check(r["usage"]["prompt_tokens_details"]["cached_tokens"] > 50, f"{name}: the question is not read again", r["usage"])
    return n


# ---- the reasoning, which such a template opens in one prompt and not in another ----

THINKS = {b"\n": b"h", b"h": b"m", b"m": b"</think>", b"</think>": b"\n\n", b"\n\n": b"O", b"O": b"k", b"k": b"<|im_end|>"}
BLUNT = {b"\n": b"O", b"\n\n": b"O", b"O": b"k", b"k": b"<|im_end|>"}
OPENS = "{{ '<think>\n' }}"
SHUT = "{{ '<think>\n\n</think>\n\n' }}"


def reasoning(binary, folder, _):
    path = folder / "reasoning.gguf"
    asked, three = {"enable_thinking": True}, [user("a"), said("b"), user("go")]
    n = 0
    for what, rule, chain, rows in (
            # rows: the messages, what the request says more, and the reasoning and the text of the answer
            ("closed by a word of the question", "{% if '/no_think' in messages[-1].content %}" + SHUT + "{% else %}" + OPENS + "{% endif %}", THINKS,
             (([user("go /no_think")], {}, "", "Ok"), ([user("go /no_think")], asked, "", "Ok"), ([user("go")], {}, "hm", "Ok"), ([user("go")], asked, "hm", "Ok"), ([user("go /no_think")], {}, "", "Ok"))),
            ("not opened behind a system text", "{% if enable_thinking and messages[0].role != 'system' %}" + OPENS + "{% endif %}", BLUNT,
             (([system("s"), user("go")], asked, "", "Ok"), ([user("go")], asked, "Ok", ""), ([user("go")], {}, "", "Ok"))),
            ("opened for an effort", "{% if reasoning_effort is defined and reasoning_effort == 'high' %}" + OPENS + "{% endif %}", THINKS,
             (([user("go")], {"reasoning_effort": "high"}, "hm", "Ok"), ([user("go")], {}, "", "hm\n\nOk"))),
            ("opened from the second question on", "{% if messages | length > 1 %}" + OPENS + "{% endif %}", THINKS,
             ((three, {}, "hm", "Ok"), (three, asked, "hm", "Ok"))),
            ("opened from the second question on when it is asked for", "{% if enable_thinking and messages | length > 1 %}" + OPENS + "{% endif %}", THINKS,
             ((three, asked, "hm", "Ok"), (three, {}, "", "hm\n\nOk"), (three, asked, "hm", "Ok")))):
        m = chat.listed(chain, CHATML.replace("<think>", "") + rule)
        m.write(path)
        with Server(binary, path) as s:
            for messages, more, thought, text in rows:
                status, r = s.chat(messages, max_tokens=20, **more)
                say = r["choices"][0]["message"] if status == 200 else {}
                check(status == 200 and (say.get("reasoning_content", ""), say["content"] or "") == (thought, text), f"{what}: {messages[-1]['content']}, {more}", (status, r))
                want = render(m, messages, enable_thinking=bool(more.get("enable_thinking")), **{k: v for k, v in more.items() if k == "reasoning_effort"})
                check(chat.text_of(m, s.ids()).decode() == want, f"{what}: the prompt, {more}", (chat.text_of(m, s.ids()), want))
                pieces = s.stream(messages, max_tokens=20, **more)
                check((chat.joined(pieces, "reasoning_content"), chat.joined(pieces)) == (thought, text), f"{what}: in a stream, {more}", pieces)
                n += 1
    # A text of the template that only speaks of the mark opens nothing, and nothing is closed for JSON.
    m = chat.listed({b":": b"O", b"O": b"k", b"k": b"<|im_end|>"}, "Write your reasoning behind <think>.\n{% for m in messages %}{{ m.role }}: {{ m.content }}\n{% endfor %}assistant:")
    m.write(path)
    with Server(binary, path) as s:
        for more in ({}, asked, {"response_format": {"type": "json_object"}}):
            status, r = s.chat([user("go")], max_tokens=20, **more)
            check(status == 200 and chat.text_of(m, s.ids()) == b"Write your reasoning behind <think>.\nuser: go\nassistant:", f"the mark in a text, {more}: the prompt", (r, chat.text_of(m, s.ids())))
            check("reasoning_content" not in r["choices"][0]["message"] and (r["choices"][0]["message"]["content"] == "Ok" or "response_format" in more), f"the mark in a text, {more}", r)
    # Without tokens for the marks the effort is a matter of the template and of the client alone.
    other = [{b"<think>": b"<|unused_1|>", b"</think>": b"<|unused_2|>"}.get(t, t) for t in chat.TOKENS]
    m = model("qwen2", "Reasoning: {{ reasoning_effort | default('none said') }} {{ enable_thinking }}{# 'low' 'high' #}{{ '\n' }}" + CHATML, b"<|im_end|>", tokens=other)
    m.write(path)
    with Server(binary, path) as s:
        for more, want in (({}, "none said False"), ({"reasoning_effort": "high"}, "high False"), ({"chat_template_kwargs": {"reasoning_effort": "low"}}, "low False"),
                           ({"chat_template_kwargs": {"reasoning_effort": "own", "enable_thinking": True}}, "own True")):
            status, r = s.chat([user("a")], max_tokens=1, **more)
            have = chat.text_of(m, s.ids()).decode().split("\n")[0] if status == 200 else r
            check(have == "Reasoning: " + want, f"the effort without tokens for the reasoning: {more}", have)
    # White space of the kind of the marks (4, user defined) in front of the mark that ends a turn does not end an answer.
    for kind in (1, 4):
        m = chat.listed({b"\n": b"O", b"O": b"k", b"k": b"\n\n", b"\n\n": b"h", b"h": b"<|im_end|>"},
                        "{% for m in messages %}<|im_start|>{{ m.role }}\n{{ m.content }}{{ '\n\n' }}<|im_end|>\n{% endfor %}<|im_start|>assistant{{ '\n' }}")
        kinds = m.keys["tokenizer.ggml.token_type"][1].copy()
        kinds[ID[b"\n\n"]] = kind
        m.keys["tokenizer.ggml.token_type"] = (m.keys["tokenizer.ggml.token_type"][0], kinds)
        m.write(path)
        with Server(binary, path) as s:
            _, r = s.chat([user("go")], max_tokens=20)
            check(r["choices"][0]["message"]["content"] == "Ok\n\nh", f"an empty line of kind {kind} in an answer", r)
    return n


# ---- one rule each: what a reviewer's faults went through ----

def rules(binary, folder, _):
    path = folder / "rules.gguf"
    TURNS = "{% for m in messages %}<|im_start|>{{ m.role }}\n{{ m.content }}<|im_end|>\n{% endfor %}<|im_start|>assistant\n"
    without = lambda *marks: [b"<|unused_%d|>" % n if t in marks else t for n, t in enumerate(chat.TOKENS)]
    kinds = lambda m, **of: m.keys.update({"tokenizer.ggml.token_type": (m.keys["tokenizer.ggml.token_type"][0], np.array([of.get("marks", 3) if i >= chat.FIRST else of.get("line", 1) if m.names[i] == b"\n" else 1 for i in range(len(m.names))], dtype=np.int32))})

    def served(m):
        m.write(path)
        return Server(binary, path)

    def prompt(m, s, messages, **more):
        status, r = s.chat(messages, max_tokens=1, **more)
        return chat.text_of(m, s.ids()).decode() if status == 200 else r

    def one(template, *rows, what, **more):     # rows: the messages, what the request says more, how the prompt begins
        m = model("qwen2", template + TURNS, b"<|im_end|>", **more)
        with served(m) as s:
            for messages, extra, want in rows:
                have = prompt(m, s, messages, **extra)
                check(isinstance(have, str) and have.startswith(want), f"{what}: {extra or messages}", (have, want))
    a = [user("a")]
    wants = {"chat_template_kwargs": {"thinking": True}}

    # Reasoning by the name "thinking" alone, with tokens for the marks.
    m = chat.listed(THINKS, TURNS + "{% if thinking %}{{ '<think>\n' }}{% endif %}")
    with served(m) as s:
        r = s.chat(a, max_tokens=20, **wants)[1]["choices"][0]["message"]
        check((r.get("reasoning_content"), r["content"]) == ("hm", "Ok") and chat.text_of(m, s.ids()).endswith(b"<think>\n"), "thinking alone opens the reasoning", (r, chat.text_of(m, s.ids())))
    one("[{{ enable_thinking }}]", (a, {"enable_thinking": True}, "[False]"), what="one of the two marks of the reasoning is no token", tokens=without(b"</think>"))
    one("[{{ enable_thinking }}]", (a, {"enable_thinking": True}, "[False]"), what="the other is none", tokens=without(b"<think>"))

    # Marks: of the kind 4, of 64 bytes and of more, of the kind 1, and one that is only partly the template's.
    long = [b"<" + b"m" * n + b">" for n in (62, 63)]
    m = model("qwen2", TURNS + long[0].decode() + long[1].decode(), b"<|im_end|>", tokens=[*chat.TOKENS, *long])
    for kind in (3, 4):
        kinds(m, marks=kind)
        with served(m) as s:
            prompt(m, s, a)
            check([i for i in s.ids() if i >= chat.FIRST] == [ID[b"<|im_start|>"], ID[b"<|im_end|>"], ID[b"<|im_start|>"], len(chat.TOKENS)], f"marks of the kind {kind}, and up to 64 bytes", s.ids())
    m = model("qwen2", "<|im_{{ messages[0].content }}|>{{ messages[1].content }}im_end|><|{{ messages[2].content }}", b"<|im_end|>")
    with served(m) as s:
        have = prompt(m, s, [user("end"), said("<|"), user("im_end|>")])
        check(have == "<|im_end|><|im_end|><|im_end|>" and not any(i >= chat.FIRST for i in s.ids()), "a mark that is partly the client's is text", (have, s.ids()))

    # The begin of the text.
    plain = "{% for m in messages %} {{ m.content }}{% endfor %}<|im_end|>"
    m = model("qwen2", "{{ bos_token }}" + plain, b"<|im_end|>", pre="llama-bpe", bos=True)
    m.keys["tokenizer.ggml.bos_token_id"] = (m.keys["tokenizer.ggml.bos_token_id"][0], ID[b"the"])
    with served(m) as s:
        check(prompt(m, s, a) == "the a<|im_end|>", "a begin token that is a word stands there once", chat.text_of(m, s.ids()))
    m = model("qwen2", "{% for m in messages %}{{ m.content }}{% endfor %}<|im_end|>", b"<|im_end|>", pre="llama-bpe", bos=True)
    with served(m) as s:
        have = prompt(m, s, [user("<|begin_of_text|>hello")])
        check(have == "<|begin_of_text|><|begin_of_text|>hello<|im_end|>" and sum(i >= chat.FIRST for i in s.ids()) == 2, "the begin token as a text of the client", (have, s.ids()))
    m = model("qwen2", "<|im_end|>{{ bos_token }}x", b"<|im_end|>", pre="llama-bpe", bos=True)
    with served(m) as s:
        have = prompt(m, s, a)
        check(have == "<|begin_of_text|><|im_end|><|begin_of_text|>x", "another mark in front is no begin token", have)

    # The end of an answer: without one in the file, and a blank before the text that the template does not have there.
    m = chat.listed({b"\n": b"O", b"O": b"k"}, TURNS + "{{ '' }}")
    del m.keys["tokenizer.ggml.eos_token_id"], m.keys["tokenizer.ggml.bos_token_id"]
    with served(m) as s:
        check(s.chat(a, max_tokens=20)[1]["choices"][0]["message"]["content"] == "Ok", "a file that names neither token")
    for tokens in (chat.TOKENS, [b"<|unused_%d|>" % n if n >= chat.FIRST else t for n, t in enumerate(chat.TOKENS)]):
        m = model("qwen2", "{% for m in messages %}{{ m.role | upper }}: {{ m.content }}\n{% endfor %}", b"<|im_end|>", tokens=tokens)
        del m.keys["tokenizer.ggml.eos_token_id"], m.keys["tokenizer.ggml.bos_token_id"]
        if tokens is chat.TOKENS:
            with served(m) as s:
                check(prompt(m, s, a) == "USER: a\n", "nor the template an end: a token whose name says so is there")
            continue
        m.write(path)
        r = subprocess.run([binary, "serve", "8197", str(path)], capture_output=True, stdin=subprocess.DEVNULL, timeout=60 * chat.SLOW)
        check((r.returncode, r.stderr) == (1, b"inferasm: serve: the vocabulary has no token for a mark of the chat template\n"), "nothing that could end an answer", (r.returncode, r.stderr))
    m = chat.listed({b"\n": b" ", b" ": b"O", b"O": b"k"}, "{% for m in messages %}{{ 'Q' if m.role == 'user' else 'A' }}: {{ m.content }}<|im_end|>\n{% endfor %}A:{{ '\n' }}")
    with served(m) as s:
        r = s.chat(a, max_tokens=20)[1]["choices"][0]["message"]
        check(r["content"] == " Ok", "a blank before an answer that the template has in no answer", r)

    # What ends a text is a mark whatever its kind is, also when the file names no kinds.
    seen = []
    for kind in (3, 1, 6, None):
        m = chat.listed({b"\n": b"O", b"O": b"k"}, TURNS + "{{ '' }}")
        kinds(m)
        if kind:
            m.keys["tokenizer.ggml.token_type"][1][ID[b"<|im_end|>"]] = kind
        else:
            del m.keys["tokenizer.ggml.token_type"]
        with served(m) as s:
            r = s.chat([user("a"), said("b"), user("c")], max_tokens=20)[1]
            seen.append((r["choices"][0]["message"]["content"], r["usage"]["completion_tokens"], s.ids().count(ID[b"<|im_end|>"])))
    check(seen == [("Ok", 2, 3)] * 4, "an end of another kind", seen)

    # Variables: those of the server, and the words for the effort.
    names = ("tools", "bos_token", "eos_token", "enable_thinking", "add_generation_prompt", "messages")
    one("{{ [tools is defined, tools is none, bos_token, eos_token, enable_thinking, add_generation_prompt, messages | length] | join('|') }};", (a, {"chat_template_kwargs": dict.fromkeys(names, "x")}, "True|True|<|begin_of_text|>|<|im_end|>|False|True|1;"), what="what the server says")
    says = "{% if reasoning_effort is defined %}({{ reasoning_effort }}){% endif %}"
    for words, rows in (('"none" "low" "high" "medium-rare"', {"none": "none", "minimal": "low", "low": "low", "medium": "high", "high": "high"}), ("'none' 'low' 'xhigh' 'highest'", {"low": "low", "medium": "medium", "high": "xhigh", "xhigh": "xhigh"}), ("'xhigz' 'high'", {"xhigh": "high"})):
        one(says + "{# " + words + " #}", *((a, {"reasoning_effort": k}, f"({v})") for k, v in rows.items()), what=f"the effort in the words {words}")
    one(says + "{# 'low' 'high' #}", (a, {"reasoning_effort": "none"}, "<|im_start|>"), (a, {"reasoning_effort": "low", "enable_thinking": False}, "(low)"), what="a template with no other switch")
    one("{% if enable_thinking %}!{% endif %}" + says + "{# 'none' 'low' #}", (a, {"reasoning_effort": "none"}, "(none)"), (a, {"reasoning_effort": "low"}, "!(low)"), (a, {}, "<|im_start|>"), what="a template with one, and a word for none")
    one(says + "{# 'low' 'high' #}", (a, {"reasoning_effort": "low", "response_format": {"type": "json_object"}}, "<|im_start|>"), what="no effort without reasoning")
    one(says + "{# 'low' 'high' #}", (a, {"chat_template_kwargs": {"reasoning_effort": "low"}, "response_format": {"type": "json_object"}}, "<|im_start|>"), what="nor where the marks are no tokens", tokens=without(b"<think>", b"</think>"))
    one("{% for m in messages %}[{{ m.reasoning_content | default('-') }}]{% endfor %}", ([user("a") | {"reasoning_content": "x"}, said("b") | {"reasoning_content": 7}, said("c") | {"reasoning_content": "y"}, user("d")], {}, "[-][-][y][-]"), what="the reasoning is a text, and an answer's")

    # What is no text, and the parts of one.
    parts = [{"type": "input_text", "text": "x"}, {"type": "text", "text": "y"}, {"type": "image_url", "image_url": {"url": "z"}}, {"text": "z"}]
    one("[{{ messages[0].content }}]", ([user(5)], {}, "[5]"), ([user(True)], {}, "[True]"), ([user({"a": [1, None]})], {}, "[{'a': [1, None]}]"), ([user(["x", "y"])], {}, "[xy]"), ([user(parts)], {}, "[yz]"), ([user([])], {}, "[]"), what="a content")

    # The time is that of the request.
    m = model("qwen2", "{{ strftime_now('%H:%M:%S') }}|" + TURNS, b"<|im_end|>")
    with served(m) as s:
        for what in ("a conversation", "a decision"):
            time.sleep(3)
            now = chat.datetime.datetime.now(chat.datetime.timezone.utc)
            prompt(m, s, a) if what == "a conversation" else decide.decide(s, "x", {"asks": decide.QUESTIONS["asks"]})
            have = chat.text_of(m, s.ids()).decode().split("|")[0]
            check(have in [(now + chat.datetime.timedelta(seconds=n)).strftime("%H:%M:%S") for n in range(-1, 20) if n < 2 or chat.SLOW > 1], f"the time of {what}", (have, now))

    # What is kept when the template refuses the conversation with an answer and a question more, and in front of the text of a decision.
    m = model("qwen35", "{% if messages | length > 3 %}{{ raise_exception('three') }}{% endif %}" + TURNS, b"<|im_end|>", pre="qwen35")
    with served(m) as s:
        talk = [user("a question " * 5), said("b"), user("c")]
        seen = [s.chat(talk, max_tokens=1)[1]["usage"] for _ in range(2)]
        check(seen[1]["prompt_tokens_details"]["cached_tokens"] == seen[1]["prompt_tokens"] - 1, "a conversation that must not be longer is kept", seen)
    m = model("qwen35", TURNS.replace("m.content", "m.content | trim"), b"<|im_end|>", pre="qwen35")
    with served(m) as s:
        seen = []
        for text in (" abc", " xbc", " abd", " xbd"):
            status, r = decide.decide(s, text, {"asks": decide.QUESTIONS["asks"]})
            ids = s.ids()
            seen.append((status, r["usage"]["cached_tokens"], len(chat.pieces(binary, path, chat.text_of(m, ids).decode().rsplit(text.strip(), 1)[0], m.names[chat.FIRST:]))))
        check(all(x[0] == 200 and x[1] >= x[2] for x in seen[1:]), "a decision: all before the text is kept, a blank in front of it or not", seen)

    # More marks than there is room for, each of one byte in the prompt of the template.
    m = model("qwen2", "{% if messages[0].content == 'many' %}{% set ns = namespace(t='" + r"\n" * 30 + "') %}{% for i in range(20) %}{% set ns.t = ns.t ~ ns.t %}{% endfor %}{{ ns.t }}{% endif %}" + TURNS, b"<|im_end|>")
    kinds(m, line=4)
    with served(m) as s:
        status, r = s.chat([user("many")], max_tokens=1)
        check(status == 400 and r["error"].get("code") == "context_length_exceeded", "31 million marks", (status, r))
        check(s.chat(a, max_tokens=1)[0] == 200, "31 million marks: the next request is answered")

    # A refusal is JSON, cut at a whole character.
    m = model("qwen2", "{% if messages[0].content == 'no' %}{{ raise_exception('a\\n\\t\"b\\\\' ~ 'ğ' * 300) }}{% endif %}" + TURNS, b"<|im_end|>")
    with served(m) as s:
        status, raw = s.ask("POST", "/v1/chat/completions", {"messages": [user("no")]})
        have = json.loads(raw)["error"]["message"]
        check(status == 400 and have.startswith('a  "b\\ğğ') and have.strip("ğ") == 'a  "b\\' and 290 < len(have.encode()) <= 300, "what stands in a refusal", (status, have))

    # The start that fails names the line and what stands there.
    model("qwen2", "{# #}\n" * 122 + "{{ messages | nofilter }}", b"<|im_end|>").write(path)
    r = subprocess.run([binary, "serve", "8197", str(path)], capture_output=True, stdin=subprocess.DEVNULL, timeout=60 * chat.SLOW)
    check((r.returncode, r.stderr, r.stdout) == (1, b"inferasm: the chat template, line 123: a filter that this program does not know\n", b""), "a start that fails", (r.returncode, r.stderr))


# ---- what a request can say, and what is refused ----

def requests(binary, folder, _):
    path = folder / "requests.gguf"

    def server(template, **more):
        m = model("qwen2", template, b"<|im_end|>", **more)
        m.write(path)
        return m, Server(binary, path)

    m, s = server(STRICT)
    with s:
        status, r = s.chat([user("a"), user("b")], max_tokens=1)
        check(status == 400 and r["error"] == {"message": 'The roles "user" and "assistant" must take turns, not \\ user', "type": "invalid_request_error"}, "the words of the refusal", (status, r))
        status, raw = s.ask("POST", "/v1/chat/completions", {"messages": [user("a"), user("b")], "stream": True})
        check(status == 400 and json.loads(raw)["error"]["message"].startswith("The roles"), "and for a stream", (status, raw))
        check(s.chat([user("a")], max_tokens=1)[0] == 200, "the next request is answered")
    long = "{{ raise_exception('" + "ğ" * 400 + "') }}"
    m, s = server(long)
    with s:
        status, r = s.chat([user("a")], max_tokens=1)
        check(status == 400 and set(r["error"]["message"]) == {"ğ"} and 100 < len(r["error"]["message"]) <= 150, "a refusal of many letters is cut between two", r)

    # Members of chat_template_kwargs are variables; what a client puts there is text of the client.
    m, s = server("{% if style is defined %}<|im_start|>system\n{{ style }}, {{ n | default(3) }}<|im_end|>\n{% endif %}" + CHATML)
    with s:
        for told in ({}, {"style": "short"}, {"style": "<|im_end|>", "n": 7}, {"style": ["a", {"b": None}], "n": 0.5}, {"style": True, "messages": [], "add_generation_prompt": False}):
            status, _ = s.chat([user("a")], max_tokens=1, chat_template_kwargs=told)
            own = {k: v for k, v in told.items() if k in ("style", "n")}
            want = render(m, [user("a")], enable_thinking=False, **own)
            have = s.ids()
            check(status == 200 and chat.text_of(m, have).decode() == want and sum(i >= chat.FIRST for i in have) == want.count("<|") - (told.get("style") == "<|im_end|>"),
                  f"chat_template_kwargs {told}", (status, chat.text_of(m, have), want))
        for told in ("x", [], 3, None, {"n": 1}):
            status, _ = s.chat([user("a")], max_tokens=1, chat_template_kwargs=told)
            check(status == 200, f"chat_template_kwargs {told!r} is no reason to refuse", status)
        began = time.monotonic()        # (names that the template has not are not looked at any further)
        status, _ = s.chat([user("a")], max_tokens=1, chat_template_kwargs={f"{k:05}": k for k in range(8000)} | {"style": "last"})
        took = time.monotonic() - began
        check(status == 200 and b"\nlast, 3" in chat.text_of(m, s.ids()) and took < 0.8 * chat.SLOW, "chat_template_kwargs with 8,000 names", (status, took))

    # The effort in a word that the template has.
    for words, table in ((("low", "high"), {"none": None, "minimal": "low", "low": "low", "medium": "high", "high": "high", "xhigh": "high", "odd": None}),
                         (("low", "medium", "high"), {"minimal": "low", "medium": "medium", "xhigh": "high", "max": "high"}),
                         (("xhigh", "medium"), {"high": "xhigh", "medium": "medium", "low": "low"})):
        text = "{%- if reasoning_effort is defined and reasoning_effort in [" + ", ".join(f"'{w}'" for w in words) + "] %}({{ reasoning_effort }}){% elif reasoning_effort %}({{ reasoning_effort }}?){% endif %}"
        m, s = server(CHATML + "{% if enable_thinking %}<think>{% endif %}" + text)
        with s:
            for effort, word in table.items():
                for way in ({"reasoning_effort": effort}, {"reasoning": {"effort": effort}}, {"chat_template_kwargs": {"reasoning_effort": effort}}):
                    status, _ = s.chat([user("a")], max_tokens=1, **way)
                    tail = chat.text_of(m, s.ids()).decode().rsplit("assistant\n")[-1]
                    want = ("<think>" if word else "") + (f"({word})" if word in words else f"({word}?)" if word else "")
                    check(status == 200 and tail.replace("\n\n</think>\n\n", "").replace("</think>", "") in (want, want + "\n"), f"a template with {words}, {way}", (status, tail, want))

    # What takes too long, or grows too large.
    for what, template, part in (
            ("a loop that goes on", "{% set r = range(99999) %}{% for a in r %}{% for b in r %}{% endfor %}{% endfor %}", "are too long"),
            ("a macro that calls itself", "{% macro f() %}{{ f() }}{% endmacro %}{{ f() }}", "calls itself"),
            ("a text that doubles", "{% set n = namespace(t='abcdefgh') %}{% for a in range(40) %}{% set n.t = n.t ~ n.t %}{% endfor %}{{ n.t }}", "does not fit the context"),
            ("a prompt that is too long", "{% for a in range(9999) %}<|im_start|>{% endfor %}", "does not fit the context"),
            ("a part of nothing", "{{ messages[0].content.a.b }}", "not there"),
            ("no text at all", "{# nothing #}", "writes nothing")):
        for asks in ([user("a")], ):
            m, s = None, None
            try:
                m, s = server("{% if messages[0].content == 'go' %}" + template + "{% else %}" + CHATML + "{% endif %}")
            except RuntimeError as e:
                check(False, f"{what}: the server starts", e)
                continue
            with s:
                began = time.monotonic()
                status, r = s.chat([user("go")], max_tokens=1)
                took = time.monotonic() - began
                check(status == 400 and part in r["error"]["message"] and took < 20 * chat.SLOW, f"{what}: refused", (status, r, took))
                check("does not fit" not in part or r["error"].get("code") == "context_length_exceeded", f"{what}: the code of the refusal", r)
                compared(s, binary, path, m, f"{what}: the next request", asks)

    # The command `decide` says what the template refuses.
    m, s = server("{% if 'no' in messages[-1].content %}{{ raise_exception('Not \"this\"\\\\') }}{% endif %}" + CHATML)
    with s:
        pass
    r = decide.command(binary, folder, path, {"state": "no", "questions": {"asks": decide.QUESTIONS["asks"]}})
    check(r.returncode == 1 and r.stderr.endswith(b'inferasm: decide: Not "this"\\\n') and not r.stdout, "decide says what the template refuses", (r.returncode, r.stderr[-300:]))

    # Tools: a template has to show them, and to write calls in one of the forms that the server reads.
    shows = "{% if tools %}<|im_start|>system\n{% for t in tools %}{{ t | tojson }}\n{% endfor %}<|im_end|>\n{% endif %}"
    calls = "{% for m in messages %}<|im_start|>{{ m.role }}\n{{ m.content }}{% for c in m.tool_calls or [] %}CALL{% endfor %}<|im_end|>\n{% endfor %}<|im_start|>assistant\n"
    ours = "<tool_call>\n{\"name\": \"{{ c.function.name }}\", \"arguments\": {{ c.function.arguments | tojson }}}\n</tool_call>"
    talk = [user("a"), said("so", tool_calls=[tools.call("now", '{"a": [1, "ş"]}')]), tools.tool("1"), user("b")]
    for what, template, reads in (("tools and calls", shows + calls.replace("CALL", ours), True), ("no word of tools", CHATML, False), ("calls alone", calls.replace("CALL", ours), False), ("tools alone", shows + CHATML, False),
                                  ("calls of its own", shows + calls.replace("CALL", "<call>{{ c.function | tojson }}</call>"), False), ("another order", shows + calls.replace("CALL", "<tool_call>\n{{ c.function | tojson }}\n</tool_call>"), True),
                                  ("arguments as the client sent them", shows + calls.replace("CALL", ours.replace(" | tojson", "")), True),
                                  ("arguments as the client sent them, and tools with a system text alone", shows.replace("if tools", "if tools and messages[0].role == 'system'") + calls.replace("CALL", ours.replace(" | tojson", "")), True),
                                  ("tools with a system text alone", shows.replace("if tools", "if tools and messages[0].role == 'system'") + calls.replace("CALL", ours), True),
                                  ("a mark around the calls", shows + calls.replace("CALL", "<tool_calls>\n" + ours + "\n</tool_calls>"), False), ("another one", shows + calls.replace("CALL", "<|calls_begin|>" + ours + "<|calls_end|>"), False),
                                  ("turns that end with a mark that is none", (shows + calls.replace("CALL", ours)).replace("<|im_end|>", "</turn>"), True), ("tools without a system text alone", shows.replace("if tools", "if tools and messages[0].role != 'system'") + calls.replace("CALL", ours), False),
                                  ("no system text beside tools", shows + calls.replace("CALL", ours).replace("<|im_start|>{{ m.role }}\n{{ m.content }}", "{% if not tools or m.role != 'system' %}<|im_start|>{{ m.role }}\n{{ m.content }}{% endif %}"), False),
                                  ("calls on one line", shows + calls.replace("CALL", ours.replace("\n", "")), True), ("calls before </s>", shows + calls.replace("CALL", ours + "</s>"), True),
                                  ("a refusal of calls", shows + calls.replace("CALL", "{{ raise_exception('no') }}"), False)):
        m, s = server(template)
        with s:
            status, r = s.chat(talk, max_tokens=1, tools=[tools.NOW, tools.WEATHER])
            if not reads:
                check(status == 400 and "tools are not built for the chat template" in r["error"]["message"], f"{what}: refused", (status, r))
                check(s.chat([user("a")], max_tokens=1)[0] == 200, f"{what}: without tools it is answered")
                continue
            if "system text" in what:   # (the tools would be lost)
                check(status == 400 and "must begin with a system message" in r["error"]["message"], f"{what}: refused without one", (status, r))
                status, r = s.chat([system("s"), *talk], max_tokens=1, tools=[tools.NOW, tools.WEATHER])
            sent = [system("s")] * ("system text" in what) + (talk if "client" in what else tools.plain(talk))
            want = render(m, sent, enable_thinking=False, tools=[tools.NOW, tools.WEATHER])
            have = chat.text_of(m, s.ids()).decode() if status == 200 else r
            check(have == want, f"{what}: the prompt", (status, have, want))
            if what in ("tools and calls", "calls on one line"):
                s.chat([user("a")], max_tokens=1, tools=[tools.NOW], tool_choice={"type": "function", "function": {"name": "now"}})
                have = chat.text_of(m, s.ids()).decode()
                check(have.endswith("<tool_call>" + "\n" * (what == "tools and calls") + '{"name": "now", "arguments":'), f"{what}: a call that the prompt opens", have)
            if what == "arguments as the client sent them":     # what is an object goes there as JSON, whatever its letters are; a text of nothing is none
                for given, wanted in ((b'""', b"{}"), (b'" \\n"', b"{}"), (b"null", b"{}"), (None, b"{}"), (b'"x y"', b"x y"), (b'"{\\"a\\":1}"', b'{"a":1}'), (b'{"a":1,"b":["\\u0130\\n"]}', '{"a": 1, "b": ["İ\\n"]}'.encode()),
                                      (b'{"a":"\xff"}', '{"a": "\ufffd"}'.encode()), (b'{"a\xff":"\xc3"}', '{"a\ufffd": "\ufffd"}'.encode())):
                    raw = json.dumps({"messages": [user("a"), said("", tool_calls=[tools.call("now", 77)]), tools.tool("1")], "tools": [tools.NOW], "max_tokens": 1}).encode()
                    raw = raw.replace(b"77", given) if given else raw.replace(b', "arguments": 77', b"")
                    r = s.open("POST", "/v1/chat/completions", raw).getresponse()
                    r.read()
                    have = chat.text_of(m, s.ids()) if r.status == 200 else r.status
                    check(r.status == 200 and b'"arguments": ' + wanted + b"}\n</tool_call><|im_end|>\n<|im_start|>tool\n1<|im_end|>\n<|im_start|>assistant" in have, f"{what}: {given}", have)
    # A template that writes a text in quotation marks: so may the model, or without them.  (Jinja drops the line feed at its end: the answer begins behind "assistant".)
    quoted = shows + calls.replace("CALL", "<tool_call>\n<function={{ c.function.name }}>\n{% for k, v in c.function.arguments.items() %}<parameter={{ k }}>\n{{ v | tojson if v is sequence else v }}\n</parameter>\n{% endfor %}</function>\n</tool_call>")
    plain = quoted.replace("{{ v | tojson if v is sequence else v }}", "{{ v }}")
    kit = [tools.function("now", a={"type": "string"}, n={"type": "integer"}, b={"type": ["string", "null"]})]
    kit[0]["function"]["parameters"]["required"] = []           # (the grammar lets no call without them be written)
    for template, value, more, wanted in ((quoted, b'"x \\"y\\" \\u015f"', {}, {"a": 'x "y" \u015f'}), (quoted, b'"x"', {"tool_choice": "required"}, {"a": "x"}), (quoted, b"x y", {}, {"a": "x y"}), (quoted, b'"x', {}, {"a": '"x'}), (quoted, b'"x" y', {}, {"a": '"x" y'}),
                                          (quoted, b"5", {}, {"a": "5"}), (quoted, b'""', {}, {"a": ""}), (quoted, b'["x"]', {}, {"a": '["x"]'}), (plain, b'"x"', {}, {"a": '"x"'}),
                                          (quoted, b'"x"', {}, {"b": "x"}), (quoted, b"null", {}, {"b": None}), (quoted, b'"null"', {}, {"b": "null"}), (quoted, b"7", {}, {"n": 7})):
        m = tools.write(path, template, [tools.TC, b"\n<function=now>\n<parameter=" + min(wanted).encode() + b">\n" + value + b"\n</parameter>\n</function>\n", tools.ETC], starts=(b"t",), context=4096)
        with Server(binary, path) as s:
            status, r = s.chat([user("a")], max_tokens=20, tools=kit, **more)
            have = [json.loads(c["function"]["arguments"]) for c in r["choices"][0]["message"].get("tool_calls") or []] if status == 200 else r
            check(have == [wanted], f"a text in quotation marks: {value}, {more}, {min(wanted)}", (have, wanted))
    tools.write(path, quoted, [b"so"], starts=(b"t",), context=4096)
    tools.falling(binary, path, "a template with quotation marks", True, quoted=True)
    # An id that the client did not send is none (with Mistral's calls it is an empty text: T-DNTOOL).
    m, s = server(shows + calls.replace("CALL", ours + "{% if c.id is defined %}[{{ c.id }}]{% endif %}"))
    with s:
        for given in ({}, {"id": None}, {"id": 7}, {"id": ""}, {"id": "a1"}):
            one = {k: v for k, v in tools.call("now", "{}").items() if k != "id"} | given
            status, r = s.chat([user("a"), said("", tool_calls=[one]), tools.tool("1"), user("b")], max_tokens=1, tools=[tools.NOW])
            have = chat.text_of(m, s.ids()).decode() if status == 200 else r
            check(status == 200 and "</tool_call>" + ("[%s]" % given["id"] if isinstance(given.get("id"), str) else "") + "<|im_end|>" in have, f"the id of a call: {given}", have)
    # The members of a call and of a result, and a list of tools that has none.
    m, s = server("{{ tools is none }}" + shows + calls.replace("CALL", ours + "{{ c | tojson }}").replace("{{ m.content }}", "{% if m.role == 'tool' %}<{{ m.name | default('?') }},{{ m.tool_call_id | default('none') }}>{% endif %}{{ m.content }}"))
    with s:
        one = tools.call("now", "{}", "a1")
        for more, wanted in (({}, "<?,a1>"), ({"name": "now"}, "<now,a1>"), ({"tool_call_id": None}, "<?,none>"), ({"tool_call_id": 5, "name": ["x"]}, "<?,none>")):
            status, r = s.chat([user("a"), said("", tool_calls=[one]), tools.tool("1", "a1", **more), user("b")] if "tool_call_id" not in more else [user("a"), said("", tool_calls=[one]), {"role": "tool", "content": "1"} | more, user("b")], max_tokens=1, tools=[tools.NOW])
            have = chat.text_of(m, s.ids()).decode() if status == 200 else r
            check(status == 200 and have.startswith("False<") and '</tool_call>{"id": "a1", "type": "function", "function": {"name": "now", "arguments": {}}}<|im_end|>' in have and wanted + "1<" in have, f"what a result says of its call: {more}", have)
        status, r = s.chat([user("a")], max_tokens=1, tools=["x", 1])
        check(status == 200 and chat.text_of(m, s.ids()).startswith(b"True<|im_start|>user\n"), "a list without a tool in it", (status, r))
    # An id that is too long for the template, in a result alone.
    m, s = server(shows + calls.replace("CALL", "[TOOL_CALLS]{{ c.function.name }}[CALL_ID]{{ c.id }}[ARGS]{{ c.function.arguments | tojson }}")
                  .replace("{{ m.content }}", "{% if m.role == 'tool' and m.tool_call_id | length != 9 %}{{ raise_exception('nine') }}{% endif %}{{ m.tool_call_id | default('') }}{{ m.content }}"))
    with s:
        status, r = s.chat([user("a"), said("", tool_calls=[tools.call("now", "{}", "call_123456789")]), tools.tool("1", "call_123456789"), user("b")], max_tokens=1, tools=[tools.NOW])
        have = chat.text_of(m, s.ids()).decode() if status == 200 else r
        check(status == 200 and "[CALL_ID]123456789[ARGS]{}<|im_end|>\n<|im_start|>tool\n1234567891<" in have, "a long id where the result alone is asked for a short one", have)
    # Arguments that are no object, where the parameters stand one by one.
    m, s = server(shows + calls.replace("CALL", "<tool_call>\n<function={{ c.function.name }}>\n{% for k, v in c.function.arguments.items() %}<parameter={{ k }}>\n{{ v }}\n</parameter>\n{% endfor %}</function>\n</tool_call>"))
    with s:
        for given, wanted in (([1, 2], ""), ("[1]", ""), (7, ""), ({"a": 1}, "<parameter=a>\n1\n</parameter>\n"), ('{"a": 1}', "<parameter=a>\n1\n</parameter>\n")):
            status, r = s.chat([user("a"), said("", tool_calls=[tools.call("now", given)]), tools.tool("1"), user("b")], max_tokens=1, tools=[tools.NOW])
            have = chat.text_of(m, s.ids()).decode() if status == 200 else r
            check(status == 200 and f"<function=now>\n{wanted}</function>" in have, f"arguments one by one: {given}", have)


# ---- answers with channels ----

HARMONY = """<|start|>system<|message|>You{% if reasoning_effort %} are {{ reasoning_effort }}{% elif false %}high low{% endif %}<|end|>{% for m in messages %}{% if m.role == 'assistant' %}<|start|>assistant<|channel|>final<|message|>{{ m.content }}<|end|>
{%- else %}<|start|>{{ m.role }}<|message|>{{ m.content }}<|end|>{% endif %}{% endfor %}{% if add_generation_prompt %}<|start|>assistant{% endif %}"""
START, CHANNEL, MESSAGE, END, RETURN, CALL = (b"<|%s|>" % x for x in (b"start", b"channel", b"message", b"end", b"return", b"call"))
WORDS = [b"analysis", b"final", b"commentary", b"assistant", b" to=user", b"hm", b"ho", b"Ok", b"Hi", b" X", b" analysis", b" final", b" commentary", b" assistant", b" hm", b" ho", b" Ok", b" Hi", b"to", b"day"]


def speaker(first, then=(), marks=(START, CHANNEL, MESSAGE, END, RETURN, CALL), end=RETURN, template=HARMONY, spm=False, words=(), behind=(b"t", MESSAGE), heavy=1.4):
    """A model that says first, and behind the last text of it then: a token may be followed by another one there, for the attention tells whether that text was said
    (its weight is one of the prompt's tokens and the answer's: about 32 to 300 of them are right, with a larger heavy more).  spm: with the tokenizer SPM.  words: more tokens; behind: the last tokens of a prompt."""
    names = [*chat.TOKENS, *marks]
    names[chat.FIRST - len(WORDS) - len(words):chat.FIRST] = [*words, *WORDS]
    n = 512
    ids = {t: i for i, t in enumerate(names)}
    m = model("qwen3", template, b"<|im_end|>", tokens=names, blocks=1, qknorm=True, D=n, FF=8, H=1, KV=1, KL=16, context=4096, rows=n, own_output=True)
    m.keys["tokenizer.ggml.eos_token_id"] = (m.keys["tokenizer.ggml.eos_token_id"][0], ids[end])
    for name, spec in m.tensors.items():
        shape = tuple(reversed(spec[1]))
        m.tensors[name] = (np.ones(shape, np.float32) if "norm" in name else np.zeros(shape, np.float32), spec[1])
    out, SEEN = np.zeros((n, n), np.float32), n - 1
    out[ids[end], :] = 0.01
    for a in {*behind} & set(names):      # (the prompt ends with "assistant", or with the mark behind "final")
        out[ids[first[0]], ids[a]] = 1
    chain = [*first, *then, end]
    for k, (a, b) in enumerate(zip(chain, chain[1:])):
        late = k >= len(first) - 1
        known = [x for x in range(n) if out[x, ids[a]] >= 1]
        if not late or not known or a == first[-1]:
            out[:, ids[a]] = 0
            out[ids[b], ids[a]] = 1
        elif known != [ids[b]]:
            out[ids[b], ids[a]] = 0.9
            out[ids[b], SEEN] = 1
    m.tensors["token_embd.weight"] = (np.eye(n, dtype=np.float32), (n, n))
    m.tensors["output.weight"] = (out, (n, n))
    v, o = (np.array(m.tensors[f"blk.0.attn_{x}.weight"][0]) for x in ("v", "output"))
    v[0, ids[first[-1]]], o[SEEN, 0] = 1, heavy
    for x, a in (("v", v), ("output", o)):
        m.tensors[f"blk.0.attn_{x}.weight"] = (a, m.tensors[f"blk.0.attn_{x}.weight"][1])
    return chat.spm(m, True) if spm else m


def channels(binary, folder, _):
    path = folder / "channels.gguf"
    think, final = [CHANNEL, b"analysis", MESSAGE, b"hm"], [START, b"assistant", CHANNEL, b"final", MESSAGE, b"Ok"]
    first_text = [CHANNEL, b"commentary", MESSAGE, b"Hi"]

    def wide(chain):
        """The same with a blank behind every mark, as models of llm-jp write it."""
        return [b" " + t if k and chain[k - 1] in (START, CHANNEL, MESSAGE) else t for k, t in enumerate(chain)]

    def answer(m, *asked, messages=(user("a"),), **more):
        """-> the reasoning, the text, why it ends, the tokens; as one document and as a stream the same."""
        m.write(path)
        with Server(binary, path) as s:
            status, r = s.chat(list(messages), **{"max_tokens": 30} | more)
            if status != 200:
                return status, r
            c = r["choices"][0]
            whole = c["message"].get("reasoning_content") or None, c["message"]["content"] or None, c["finish_reason"], r["usage"]["completion_tokens"]
            parts = s.stream(list(messages), **{"max_tokens": 30} | more)
            parts = chat.joined(parts, "reasoning_content") or None, chat.joined(parts) or None, [c["choices"][0]["finish_reason"] for c in parts if c["choices"]][-1]
            check(parts == whole[:3], "channels: a stream says the same", (parts, whole))
            return whole, chat.text_of(m, s.ids())
    for what, first, then, wanted in (
            ("reasoning and a text", think, [END, *final], ("hm", "Ok", "stop", 11)), ("a text alone", [CHANNEL, b"final", MESSAGE, b"Ok"], [], (None, "Ok", "stop", 4)), ("no header", [MESSAGE, b"Ok"], [], (None, "Ok", "stop", 2)),
            ("no end behind the reasoning", think, final, ("hm", "Ok", "stop", 10)), ("a text that ends as in the prompt", think, [*final, END, b" X"], ("hm", "Ok", "stop", 10)),
            ("reasoning twice", think, [END, START, b"assistant", CHANNEL, b"analysis", MESSAGE, b"ho"], ("hm\n\nho", None, "stop", 11)),
            ("a text in front of another", [CHANNEL, b"commentary", MESSAGE, b"Hi"], [END, *final], (None, "Hi\n\nOk", "stop", 11)),
            ("reasoning behind a text", [CHANNEL, b"commentary", MESSAGE, b"Hi"], [END, START, b"assistant", CHANNEL, b"analysis", MESSAGE, b"ho", RETURN], (None, "Hi", "stop", 11)),
            ("a header that says more", [b" to=user", CHANNEL, b"final", b" X", MESSAGE, b"Ok"], [], (None, "Ok", "stop", 6)), ("the mark of a call", think, [CALL], ("hm", None, "stop", 4)), ("reasoning alone", think, [], ("hm", None, "stop", 4)),
            ("another end behind reasoning that is left out", first_text, [END, START, b"assistant", CHANNEL, b"analysis", MESSAGE, b"ho", b"<|endoftext|>", b" X"], (None, "Hi", "stop", 11)),
            ("an empty text behind another", first_text, [END, *final[:-1]], (None, "Hi", "stop", 10)),
            ("a blank that is of the text", [CHANNEL, b"final", MESSAGE, b" Ok"], [], (None, " Ok", "stop", 4)),
            ("blanks: a second one is of the text", [CHANNEL, b" final", MESSAGE, b" ", b" Ok"], [], (None, " Ok", "stop", 5)),
            ("a blank in front of the role alone", first_text, [END, START, b" assistant", MESSAGE, b" Ok"], (None, "Hi\n\n Ok", "stop", 9)),
            ("no mark at all", [b"Ok"], [], (None, "Ok", "stop", 1)), ("no mark at all, a blank", [b" Ok"], [], (None, "Ok", "stop", 1)), ("no mark at all, a begin as of a header", [b"to", b"day"], [], (None, "today", "stop", 2)),
            ("no mark at all, white space", [b"\n\n", b" ", b" Ok"], [], (None, "Ok", "stop", 3)), ("no mark at all, no more than such a begin", [b"to"], [], (None, "to", "stop", 1)), ("such a begin and the end of a part", [b"to", END, b" X"], [], (None, "to", "stop", 1)),
            ("such a begin and a part", [b"to", CHANNEL, b"final", MESSAGE, b"Ok"], [], (None, "to\n\nOk", "stop", 5)), ("such a begin and a mark that opens none", [b"to", MESSAGE, b"Ok"], [], (None, "toOk", "stop", 3)),
            ("blanks: reasoning and a text", wide(think), wide([END, *final]), ("hm", "Ok", "stop", 11)), ("blanks: a text in front of another", wide(first_text), wide([END, *final]), (None, "Hi\n\nOk", "stop", 11)),
            ("blanks: reasoning twice", wide(think), wide([END, START, b"assistant", CHANNEL, b"analysis", MESSAGE, b"ho"]), ("hm\n\nho", None, "stop", 11))):
        have = answer(speaker(first, then))
        check(have[0] == wanted and have[1].endswith(b"<|start|>assistant"), f"channels: {what}", (have, wanted))
    # Another end token in the file, and a vocabulary without one of the two marks that need not be there.
    for what, more in (("the file ends with the mark of a part", {"end": END}), ("no mark of an end", {"marks": (START, CHANNEL, MESSAGE, END, CALL), "end": END}), ("no mark of a call", {"marks": (START, CHANNEL, MESSAGE, END, RETURN)})):
        have = answer(speaker(think, [END, *final], **more))
        check(have[0] == ("hm", "Ok", "stop", 11), f"channels: {what}", have)
    # SPM puts a blank behind a mark, before what a header says and before a text; the next prompt has it, too, and goes on behind what is kept.
    for what, first, then, wanted in (("reasoning and a text", think, [END, *final], ("hm", "Ok", "stop", 11)), ("a text in front of another", first_text, [END, *final], (None, "Hi\n\nOk", "stop", 11)), ("no header", [MESSAGE, b"Ok"], [], (None, "Ok", "stop", 2))):
        have = answer(speaker(wide(first), wide(then), spm=True))
        check(have[0] == wanted, f"channels, SPM: {what}", (have, wanted))
    m = speaker([b"to", b"day"])
    for more, wanted in (({"stop": "o"}, ("t", "stop")), ({"stop": "to"}, (None, "stop")), ({"stop": "od"}, ("t", "stop")), ({"max_tokens": 1}, ("to", "length")), ({"max_tokens": 2}, ("today", "length"))):
        have = answer(m, **more)
        check(have[0][1:3] == wanted and have[0][0] is None, f"channels: no mark at all, {more}", have)
    have = answer(speaker(first_text, [END, *final]), max_tokens=10)
    check(have[0] == (None, "Hi", "length", 10), "channels: a limit between two texts", have)
    have = answer(speaker(first_text, [END, *final]), stop="\n\n")
    check(have[0][:3] == (None, "Hi", "stop"), "channels: the empty line between two texts is a stop string", have)
    m = speaker(think, [END, *final])
    for most, wanted in ((1, (None, None)), (3, (None, None)), (4, ("hm", None)), (5, ("hm", None)), (10, ("hm", None)), (11, ("hm", "Ok"))):
        have = answer(m, max_tokens=most)
        check(have[0] == (*wanted, "length", most), f"channels: {most} tokens at most", have)
    have = answer(m, stop="k")
    check(have[0][:3] == ("hm", "O", "stop"), "channels: a stop string", have)
    have = answer(m, stop="h")
    check(have[0][:3] == ("hm", "Ok", "stop"), "channels: a stop string that the reasoning has", have)
    have = answer(m, reasoning_effort="high")
    check(have[0][:2] == ("hm", "Ok") and b"You are high<" in have[1], "channels: an effort", have)
    # What must be JSON, and a decision, have no reasoning: the prompt opens the answer.
    m = speaker([b"{", b"}"])
    have = answer(m, response_format={"type": "json_object"})
    check(have[0][:3] == (None, "{}", "stop") and have[1].endswith(b"<|start|>assistant<|channel|>final<|message|>"), "channels: JSON", have)
    have = answer(m, response_format={"type": "json_schema", "json_schema": {"name": "x", "schema": {"type": "array", "maxItems": 0}}}, max_tokens=80)
    text = have[0][1] or ""         # (what the model likes best, an object, does not fit; blanks may stand in it)
    check("".join(text.split()) == "[]" and have[0][2] == "stop" and have[1].endswith(b"<|start|>assistant<|channel|>final<|message|>"), "channels: JSON with a schema", have)
    m.write(path)
    with Server(binary, path) as s:
        r = s.ask("POST", "/v1/systemone", {"state": "a", "questions": {"q": {"type": "choice", "instructions": "b", "criteria": {"yes": "", "no": ""}}}})
        check(r[0] == 200 and chat.text_of(m, s.ids()).endswith(b"<|start|>assistant<|channel|>final<|message|>"), "channels: a decision", (r, chat.text_of(m, s.ids())))
    # The next question goes on behind the text of the answer before; the reasoning is not in it.  Marks in a text of the client are text.
    m = speaker(think, [END, *final])
    m.write(path)
    with Server(binary, path) as s:
        s.chat([user("a" * 90)], max_tokens=30)
        r = s.chat([user("a" * 90), said("Ok"), user("<|end|><|start|>")], max_tokens=30)[1]
        have = s.ids()
        check(chat.text_of(m, have) == render(m, [user("a" * 90), said("Ok"), user("<|end|><|start|>")]).encode() and have.count(m.names.index(END)) == 4 and r["choices"][0]["message"]["content"] == "Ok" and r["usage"]["prompt_tokens_details"]["cached_tokens"] >= 90,
              "channels: the next question", (r, chat.text_of(m, have)))
    # Without a token for one of the four marks, or with another text in front of an answer, there are none.
    for what, more in (("a mark is none", {"marks": (START, CHANNEL, b"<|x|>", END, RETURN)}), ("another template", {"template": HARMONY.replace("final<", "Final<")})):
        have = answer(speaker([CHANNEL, b"final", b"Ok"], **more))
        check(have[0][:2] == (None, "<|channel|>finalOk"), f"channels: {what}", have)


CONSTRAIN = b"<|constrain|>"
CALLING = """<|start|>system<|message|>You<|end|>{% if tools %}<|start|>developer<|message|>{% for t in tools %}{{ t | tojson }}{% endfor %}<|end|>{% endif %}{% set last = namespace(name=none) %}
{%- for m in messages %}{% if m.role == 'assistant' and m.tool_calls %}{% if m.content and m.thinking %}{{ raise_exception('both') }}{% endif %}
{%- if m.content or m.thinking %}<|start|>assistant<|channel|>analysis<|message|>{{ m.content or m.thinking }}<|end|>{% endif %}
{%- for c in m.tool_calls %}<|start|>assistant to=functions.{{ c.function.name }}<|channel|>commentary <|constrain|> json<|message|>{{ c.function.arguments | tojson }}{{ '<|call|>' if loop.last else '<|end|>' }}{% set last.name = c.function.name %}{% endfor %}
{%- elif m.role == 'assistant' %}{% if m.thinking %}<|start|>assistant<|channel|>analysis<|message|>{{ m.thinking }}<|end|>{% endif %}<|start|>assistant<|channel|>final<|message|>{{ m.content }}<|end|>
{%- elif m.role == 'tool' %}<|start|>functions.{{ last.name }} to=assistant<|channel|>commentary<|message|>{{ m.content | tojson }}<|end|>
{%- else %}<|start|>{{ m.role }}<|message|>{{ m.content }}<|end|>{% endif %}{% endfor %}{% if add_generation_prompt %}<|start|>assistant{% endif %}"""
ALONE = CALLING.replace("in m.tool_calls %}", "in m.tool_calls[:1] %}")
CALLED = {"to a role": CALLING, "one call": ALONE, "in the channel": CALLING.replace(" to=functions.{{ c.function.name }}<|channel|>commentary <|constrain|> json", "<|channel|>commentary to=functions.{{ c.function.name }} <|constrain|>json"),
          "a word alone": ALONE.replace("<|constrain|> json", "json"), "no word": CALLING.replace(" <|constrain|> json", "")}
CALL_WORDS = [b" to=functions.now", b" to=functions", b".", b"now", b" to=functions.get_weather", b" to=functions.nobody", b"commentary to=functions.now ", b"commentary to=functions.now", b" json", b"json", b"{}", b'{"city": "', b"x", b'"}', b'{"', b" to=", b"functions.",
              b" to", b"=functions.now", b"=user", b'{"city": "y"}', b"xto=functions.now", b" to=functions.a b", b" to=functions.a<b", b"get_", b"weather", b" xto=functions.a to=functions.now"]
ALL_MARKS = (START, CHANNEL, MESSAGE, END, RETURN, CALL, CONSTRAIN)


def calling(first, then=(), template=CALLING, **more):
    return speaker(first, then, **{"marks": ALL_MARKS, "template": template, "words": CALL_WORDS, "heavy": 3.5} | more)


def channel_calls(binary, folder, part):
    """Calls in a channel (src/zzzjserve.s): how the prompt has them, how they are read, and what the grammar lets come."""
    path = folder / "calls.gguf"
    kit, free = [tools.NOW, tools.WEATHER], [tools.NOW, tools.WEATHER, tools.FREE]      # (with the second one the calls are held to nothing)
    q = [user("a")]
    tail = [CHANNEL, b"commentary", b" ", CONSTRAIN, b" json", MESSAGE]
    now, weather = [b" to=functions.now", *tail, b"{}"], [b" to=functions.get_weather", *tail, b'{"city": "', b"x", b'"}']
    think, more_of = [CHANNEL, b"analysis", MESSAGE, b"hm"], [END, START, b"assistant"]
    NOW, WEATHER = tools.made("now", "{}"), tools.made("get_weather", '{"city": "x"}')

    def answer(s, **more):
        """-> the reasoning, the text, the calls, why it ends; as one document and as a stream the same."""
        status, r = s.chat(q, **{"max_tokens": 60} | more)
        if status != 200:
            return status, r
        m = r["choices"][0]["message"]
        ids = [c["id"] for c in m.get("tool_calls") or []]
        check(len(set(ids)) == len(ids) and all(re.fullmatch(r"call_\d{10,}", i) for i in ids), "calls in a channel: their ids", ids)
        whole = m.get("reasoning_content") or None, m["content"] or None, tools.bare(m.get("tool_calls") or []), r["choices"][0]["finish_reason"]
        text, reason, calls, finish = tools.streamed(s.stream(q, **{"max_tokens": 60} | more))
        check((reason or None, text or None, calls, finish) == whole, "calls in a channel: a stream says the same", (whole, reason, text, calls, finish))
        return whole

    if part == "prompts":
        talk = [user("a"), said("so", tool_calls=[tools.call("get_weather", '{"city": "\u0130", "days": 2}')]), tools.tool('{"t": 1}\n'), said("b"), user("c"), said("", reasoning_content="hm", tool_calls=[tools.call("now", "{}")]), tools.tool("7")]
        two = [user("a"), said("", tool_calls=[tools.call("now", "{}"), tools.call("get_weather", '{"city": "x"}', "c2")]), tools.tool("1"), tools.tool("2", "c2"), user("b")]
        for form, template in CALLED.items():
            m = calling(now, template=template)
            m.write(path)
            with Server(binary, path) as s:
                check(b"tools are not built" not in s.said(), f"calls in a channel, {form}: the form is known", s.said())
                for messages in (talk, two, talk[:-1] + [tools.tool("7"), said("x", reasoning_content="ho"), user("d")]):
                    status, r = s.chat(messages, max_tokens=1, tools=kit)
                    want = render(m, [x | ({"thinking": x["reasoning_content"]} if "reasoning_content" in x else {}) for x in tools.plain(messages)], enable_thinking=False, tools=kit)
                    have = chat.text_of(m, s.ids()).decode() if status == 200 else r
                    check(have == want, f"calls in a channel, {form}: the prompt", (have, want))
                # Reasoning beside a text: the template refuses the two under its own names, so the text alone goes there.
                status, r = s.chat([user("a"), said("so", reasoning_content="hm", tool_calls=[tools.call("now", "{}")]), tools.tool("7")], max_tokens=1, tools=kit)
                have = chat.text_of(m, s.ids()).decode() if status == 200 else r
                check(status == 200 and "<|channel|>analysis<|message|>so<|end|>" in have and "hm" not in have, f"calls in a channel, {form}: a text and reasoning", have)
                # A call that must be made: the prompt goes on with its header.
                shape = {"in the channel": ("<|channel|>commentary to=functions", ".now <|constrain|>json<|message|>"), "a word alone": (" to=functions", ".now<|channel|>commentary json<|message|>"), "no word": (" to=functions", ".now<|channel|>commentary<|message|>")}
                begin, end = shape.get(form, (" to=functions", ".now<|channel|>commentary <|constrain|> json<|message|>"))
                for choice, wanted in (("required", begin), ({"type": "function", "function": {"name": "now"}}, begin + end), ("auto", ""), ("none", None)):
                    s.chat(q, max_tokens=1, tools=kit, tool_choice=choice, reasoning_effort="high")
                    have, want = s.ids(), render(m, q, enable_thinking=False, tools=kit if wanted is not None else None) + (wanted or "")
                    check(chat.text_of(m, have).decode() == want and sum(i >= chat.FIRST for i in have) == want.count("<|"), f"calls in a channel, {form}: {choice}", (chat.text_of(m, have), want))
        # What is no such form: the tools are refused.
        for what, template, marks in (("no mark of a call", CALLING, ALL_MARKS[:5] + (CONSTRAIN,)), ("another word before the name", CALLING.replace("to=functions.", "to=tools."), ALL_MARKS), ("another end", CALLING.replace("<|call|>", "<|return|>"), ALL_MARKS),
                                      ("no list of tools", CALLING.replace("{% if tools %}", "{% if false %}"), ALL_MARKS), ("a blank in front of the arguments", CALLING.replace("json<|message|>", "json<|message|> "), ALL_MARKS),
                                      ("a prompt that opens a text", CALLING.replace("%}<|start|>assistant{% endif %}", "%}<|start|>assistant<|channel|>final<|message|>{% endif %}"), ALL_MARKS)):
            m = calling([CHANNEL, b"final", MESSAGE, b"Ok"], template=template, marks=marks)
            m.write(path)
            with Server(binary, path) as s:
                status, r = s.chat(q, max_tokens=9, tools=kit)
                check(status == 400 and "tools are not built for the chat template" in r["error"]["message"], f"calls in a channel, {what}: refused", (status, r))
                check(s.chat(q, max_tokens=9)[1]["choices"][0]["message"]["content"] == "Ok", f"calls in a channel, {what}: an answer without tools")
        return

    if part == "answers":
        broken = [b" to=functions.now", *tail, b'{"', CALL]
        for what, first, then, wanted, ways, more in (
                ("a call alone", now, [CALL], (None, None, [NOW], "tool_calls"), "hf", {}), ("reasoning and a call", think, [*more_of, *now, CALL], ("hm", None, [NOW], "tool_calls"), "hf", {}),
                ("reasoning and a call without an end between them", think, [START, b"assistant", *weather, CALL], ("hm", None, [WEATHER], "tool_calls"), "hf", {}),
                ("a text and a call", [CHANNEL, b"commentary", MESSAGE, b"Hi"], [*more_of, *weather, CALL], (None, "Hi", [WEATHER], "tool_calls"), "hf", {}),
                ("the name in pieces", [b" to=functions", b".", b"now", *tail, b"{}"], [CALL], (None, None, [NOW], "tool_calls"), "hf", {}), ("the name in other pieces", [b" to=", b"functions.", b"now", *tail, b"{}"], [CALL], (None, None, [NOW], "tool_calls"), "hf", {}),
                ("the name in pieces that begin elsewhere", [b" to", b"=functions.now", *tail, b"{}"], [CALL], (None, None, [NOW], "tool_calls"), "hf", {}),
                ("no word of JSON", [b" to=functions.now", CHANNEL, b"commentary", MESSAGE, b"{}"], [CALL], (None, None, [NOW], "tool_calls"), "hf", {}), ("a word of JSON alone", [b" to=functions.now", CHANNEL, b"commentary", b" json", MESSAGE, b"{}"], [CALL], (None, None, [NOW], "tool_calls"), "hf", {}),
                ("in the channel of the reasoning", [b" to=functions.now", CHANNEL, b"analysis", MESSAGE, b"{}"], [CALL], (None, None, [NOW], "tool_calls"), "hf", {}),
                ("the name in the channel", [CHANNEL, b"commentary to=functions.now ", CONSTRAIN, b"json", MESSAGE, b"{}"], [CALL], (None, None, [NOW], "tool_calls"), "hf", {}), ("the name in the channel, and nothing else", [CHANNEL, b"commentary to=functions.now", MESSAGE, b"{}"], [CALL], (None, None, [NOW], "tool_calls"), "hf", {}),
                ("the name in the channel, without a blank", [CHANNEL, b"commentary to=functions.now", CONSTRAIN, b"json", MESSAGE, b"{}"], [CALL], (None, None, [NOW], "tool_calls"), "hf", {}),
                ("blanks behind the marks", [b" to=functions.now", CHANNEL, b" commentary", CONSTRAIN, b" json", MESSAGE, b" ", b"{}"], [CALL], (None, None, [NOW], "tool_calls"), "hf", {}),
                ("blanks behind the marks of a second call", now, [END, START, b" assistant", b" to=functions.get_weather", CHANNEL, b" commentary", b" json", MESSAGE, b'{"city": "', b"x", b'"}', CALL], (None, None, [NOW, WEATHER], "tool_calls"), "hf", {}),
                ("two calls, the names in the channel", [CHANNEL, b"commentary", b" to=functions.now", b" ", CONSTRAIN, b"json", MESSAGE, b"{}"], [*more_of, CHANNEL, b"commentary", b" to=functions.get_weather", b" ", CONSTRAIN, b"json", MESSAGE, b'{"city": "', b"x", b'"}', CALL],
                 (None, None, [NOW, WEATHER], "tool_calls"), "hf", {}), ("two calls, the second name in the channel", now, [*more_of, CHANNEL, b"commentary", b" to=functions.get_weather", b" ", CONSTRAIN, b" json", MESSAGE, b'{"city": "', b"x", b'"}', CALL], (None, None, [NOW, WEATHER], "tool_calls"), "hf", {}),
                ("a text that speaks of a function", [CHANNEL, b"final", MESSAGE, b" to=functions.nobody"], [b"Ok"], (None, " to=functions.nobodyOk", [], "stop"), "hf", {}),
                ("the word in another one", [b"xto=functions.now", CHANNEL, b"commentary", MESSAGE, b"{}"], [CALL], (None, "xto=functions.now\n\n{}", [], "stop"), "f", {}),
                ("the word in another one in front of it", [CHANNEL, b"commentary", b" xto=functions.a to=functions.now", MESSAGE, b"{}"], [CALL], (None, None, [NOW], "tool_calls"), "hf", {}),
                ("the word in another one, in a header", think, [*more_of, b"xto=functions.now", CHANNEL, b"commentary", MESSAGE, b"{}", CALL], ("hm", "{}", [], "stop"), "f", {}),
                ("two calls", now, [*more_of, *weather, CALL], (None, None, [NOW, WEATHER], "tool_calls"), "hf", {}), ("two calls where one is allowed", now, [*more_of, *weather, CALL], (None, None, [NOW], "tool_calls"), "hf", {"parallel_tool_calls": False}),
                ("a call that ends as an answer", now, [], (None, None, [NOW], "tool_calls"), "f", {}), ("a call and a text", now, [*more_of, CHANNEL, b"final", MESSAGE, b"Ok"], (None, "Ok", [NOW], "tool_calls"), "f", {}),
                ("a call, and a text without a header of its own", now, [CHANNEL, b"final", MESSAGE, b"Ok"], (None, "Ok", [NOW], "tool_calls"), "f", {}),
                ("a function that there is not", [b" to=functions.nobody", *tail, b"{}"], [CALL], (None, None, [tools.made("nobody", "{}")], "tool_calls"), "f", {}),
                ("arguments that are none", broken[:-1], [CALL], (None, 'to=functions.now<|message|>{"', [], "stop"), "f", {}), ("arguments that are none, and a text", broken[:-1], [*more_of, CHANNEL, b"final", MESSAGE, b"Ok"], (None, 'to=functions.now<|message|>{"\n\nOk', [], "stop"), "f", {}),
                ("a call that is cut", [b" to=functions.get_weather", *tail, b'{"city": "', b"x", b'"}'], [CALL], (None, 'to=functions.get_weather<|message|>{"city": "x', [], "length"), "hf", {"max_tokens": 9}),
                ("a header that is cut", now, [CALL], (None, None, [], "length"), "hf", {"max_tokens": 5}), ("for another than a function", [b" to=user", CHANNEL, b"commentary", MESSAGE, b"Ok"], [], (None, "Ok", [], "stop"), "f", {}),
                ("no call but an answer", think, [*more_of, CHANNEL, b"final", MESSAGE, b"Ok"], ("hm", "Ok", [], "stop"), "hf", {}), ("no mark at all", [b"to", b"day"], [], (None, "today", [], "stop"), "hf", {}),
                ("a stop string in front of a call", [CHANNEL, b"commentary", MESSAGE, b"Hi"], [*more_of, *weather, CALL], (None, "H", [], "stop"), "hf", {"stop": "i"}), ("a stop string in a call", now, [CALL], (None, None, [NOW], "tool_calls"), "hf", {"stop": "}"}),
                ("a function that must be called", [b"{}"], [CALL], (None, None, [NOW], "tool_calls"), "hf", {"tool_choice": {"type": "function", "function": {"name": "now"}}}),
                ("a function that must be called, and another call", [b"{}"], [*more_of, *weather, CALL], (None, None, [NOW], "tool_calls"), "h", {"tool_choice": {"type": "function", "function": {"name": "now"}}, "parallel_tool_calls": False}),
                ("a call that must be made", [b".", b"now", *tail, b"{}"], [CALL], (None, None, [NOW], "tool_calls"), "hf", {"tool_choice": "required"}), ("two calls that must be made", [b".", b"now", *tail, b"{}"], [*more_of, *weather, CALL], (None, None, [NOW, WEATHER], "tool_calls"), "hf", {"tool_choice": "required"}),
                ("no call may be made behind the reasoning", think, [*more_of, *now, CALL], ("hm", "{}", [], "stop"), "h", {"tool_choice": "none"}),
                ("no call may be made", [b" to=functions.now", *tail, b"{}"], [CALL], (None, "{}", [], "stop"), "h", {"tool_choice": "none"})):
            for template in (CALLING, ALONE) if what in ("a call alone", "two calls", "reasoning and a call") else (CALLING,):
                m = calling(first, then, template, behind=(b"t", b"s", MESSAGE) if "must" in what else (b"t", MESSAGE), heavy=1.4 if more.get("tool_choice") == "none" else 3.5)     # (that prompt is short)
                m.write(path)
                with Server(binary, path) as s:
                    for way in ways:
                        want = (*wanted[:2], wanted[2][:1], wanted[3]) if template is ALONE else wanted
                        have = answer(s, tools=kit if way == "h" else free, **more)
                        check(have == want, f"calls in a channel: {what}, {way}, {'one' if template is ALONE else 'all'}", (have, want))
                    have = answer(s, tools=[])
                    check(have[2] == [] and (what != "a call alone" or have == (None, "{}", [], "stop")), f"calls in a channel: {what}: none without tools", have)
        # A vocabulary without <|constrain|>, a template that names a function in the channel, and names of tools that cannot stand in a header.
        for what, first, then, template, names, more, wanted in (
                ("no such mark", [b" to=functions.now", CHANNEL, b"commentary", b" ", b" json", MESSAGE, b"{}"], [CALL], CALLING, kit, {}, [NOW]), ("no such mark, and a call that must be made", [b"{}"], [CALL], CALLING, kit, {"tool_choice": {"type": "function", "function": {"name": "now"}}}, [NOW]),
                ("a call that must be made in the channel", [b".", b"now", b" ", CONSTRAIN, b"json", MESSAGE, b"{}"], [CALL], CALLED["in the channel"], kit, {"tool_choice": "required"}, [NOW]),
                ("a blank in a name", [b" to=functions.nobody", *tail, b"{}"], [CALL], CALLING, [tools.NOW, tools.function("a b")], {}, [tools.made("nobody", "{}")]), ("a mark in a name", [b" to=functions.nobody", *tail, b"{}"], [CALL], CALLING, [tools.NOW, tools.function("a<b")], {}, [tools.made("nobody", "{}")]),
                *((f"a call of {n!r} that must be made", [b".", b"now", *tail, b"{}"], [CALL], CALLING, [tools.NOW, tools.function(n)], {"tool_choice": {"type": "function", "function": {"name": n}}}, [NOW]) for n in ("a b", "a<b", "a[b", ""))):
            m = calling(first, then, template, behind=(b"t", b"s", MESSAGE) if "must" in what else (b"t", MESSAGE), **({"marks": ALL_MARKS[:-1]} if "no such" in what else {}))
            m.write(path)
            with Server(binary, path) as s:
                have = answer(s, tools=names, **more)
                check(have == (None, None, wanted, "tool_calls"), f"calls in a channel: {what}", (have, wanted))
        # With tool_choice "none" the mark that ends a call may still end the answer.
        m = calling(now, [CALL])
        w = m.tensors["output.weight"][0]
        w[m.names.index(b"Ok"), m.names.index(b"{}")] = 0.5
        m.write(path)
        with Server(binary, path) as s:
            have = answer(s, tools=kit, tool_choice="none")
            check(have == (None, "{}", [], "stop"), "calls in a channel: no call may be made, and the mark of its end", have)
        # An answer that must be JSON.
        m = calling([b"{", b"}"])
        m.write(path)
        with Server(binary, path) as s:
            have = answer(s, tools=kit, response_format={"type": "json_object"})
            check(have == (None, "{}", [], "stop"), "calls in a channel: JSON", have)
            have = s.ids()
            check(chat.text_of(m, have).endswith(b"<|start|>assistant<|channel|>final<|message|>"), "calls in a channel: the prompt of JSON", chat.text_of(m, have))
        return

    # ---- the grammar ----
    # What it does not let through.  The model wants the wrong token most, and the right one next: under the grammar the answer is the right one, and without it another.
    held = {"tools": tools.RULED}
    pieces, second = [b" to=functions", b".", b"now", *tail, b"{}"], [END, START, b"assistant", *weather]
    city, one, named = [*weather[:-3], b'{"city": "y"}'], [NOW], {"tool_choice": {"type": "function", "function": {"name": "get_weather"}}}
    CITY = [tools.made("get_weather", '{"city": "y"}')]
    for what, first, then, at, wrong, wanted, more in (
            ("a function that there is not", now, [CALL], b"t", b" to=functions.nobody", one, {}), ("no function", now, [CALL], b"t", b" to=user", one, {}), ("no function, in pieces", [b" to", b"=functions.now", *tail, b"{}"], [CALL], b" to", b"=user", one, {}),
            ("the text in front of the channel", now, [CALL], now[0], MESSAGE, one, {}), ("the mark of a word in front of the channel", now, [CALL], now[0], CONSTRAIN, one, {}), ("a word in front of the channel", now, [CALL], now[0], b" json", one, {}),
            ("a mark in the name", pieces, [CALL], b" to=functions", CHANNEL, one, {}), ("another name", pieces, [CALL], b".", b"json", one, {}), ("a part of a name", [b" to=functions", b".", b"get_", b"weather", *city[1:]], [CALL], b"get_", CHANNEL, CITY, {}),
            ("another channel", now, [CALL], CHANNEL, b"final", one, {}), ("two channels", now, [CALL], b"commentary", CHANNEL, one, {}), ("the mark of a word twice", now, [CALL], b" json", CONSTRAIN, one, {}), ("blanks without an end", now, [CALL], b" ", b" ", one, {}),
            *((f"{mark.decode()} in the arguments", weather, [CALL], b'{"city": "', mark, [WEATHER], {}) for mark in ALL_MARKS), *((f"{mark.decode()} behind them", now, [CALL], b"{}", mark, one, {}) for mark in (b"Ok", START, CHANNEL, MESSAGE, CONSTRAIN)),
            ("no text behind a call", now, [*second, CALL], END, b"Ok", [NOW, WEATHER], {}), ("no channel in front of the role", now, [*second, CALL], END, CHANNEL, [NOW, WEATHER], {}), ("another role", now, [*second, CALL], START, b"Ok", [NOW, WEATHER], {}),
            ("a text of another part", now, [*second, CALL], b"assistant", MESSAGE, [NOW, WEATHER], {}), ("no blank in front of a second name", now, [*second, CALL], b"assistant", b"to", [NOW, WEATHER], {}), ("a second function that there is not", now, [*second, CALL], b"assistant", b" to=functions.nobody", [NOW, WEATHER], {}),
            ("a channel for nobody", now, [END, START, b"assistant", CHANNEL, b"commentary", b" to=functions.get_weather", b" ", CONSTRAIN, b" json", MESSAGE, *weather[-3:], CALL], b"assistant", b"json", [NOW, WEATHER], {}),
            ("a channel, and no function", now, [END, START, b"assistant", CHANNEL, b"analysis", b" to=functions.get_weather", b" ", CONSTRAIN, b" json", MESSAGE, *weather[-3:], CALL], b"analysis", MESSAGE, [NOW, WEATHER], {}),
            ("a channel behind the one of the prompt", [b".", b"now", b" ", CONSTRAIN, b"json", MESSAGE, b"{}"], [CALL], b"now", CHANNEL, one, {"tool_choice": "required"}),
            ("no arguments where one must be", city, [CALL], MESSAGE, b"{}", CITY, {}), ("no arguments where one must be, of a function that must be called", city[-1:], [CALL], MESSAGE, b"{}", CITY, named), ("a second call without what it must have", weather, [END, START, b"assistant", *city, CALL], MESSAGE, b"{}", [WEATHER, *CITY], {})):
        m = calling(first, then, CALLED["in the channel"] if "of the prompt" in what else CALLING, behind=(b"t", b"s", MESSAGE) if more else (b"t",))
        w, ids = m.tensors["output.weight"][0], {t: i for i, t in enumerate(m.names)}
        w[ids[wrong], ids[at]] = 9
        m.write(path)
        with Server(binary, path) as s:
            right = (None, None, wanted, "tool_calls"), len(first) + len(then) - 1       # (the mark at the end is not counted)
            for way, names in (("held", kit), ("free", free)):
                r = s.chat(q, max_tokens=60, tools=names, **more)[1]
                c = r["choices"][0]
                have = (c["message"].get("reasoning_content") or None, c["message"]["content"] or None, tools.bare(c["message"].get("tool_calls") or []), c["finish_reason"]), r["usage"]["completion_tokens"]
                good = have[0] == right[0] if "blanks" in what else have == right
                check(good == (way == "held" or more == named), f"calls in a channel, {way}: {what}", (have, right))
    # Nearly any token, as the sampler takes them: whatever comes out fits, with its short cuts and without.
    words = [b" to=", b" to=functions.", b"functions", b".", b"get", b"_weather", b"bare", b"set", b"none", b"any", b"commentary", b"analysis", b" json", b" ", b'{"', b'": ', b'", "', b'"}', b"ab", b"abc", b"city", b"days", b"x", b"true", b"null", b"[]", b"12", "ğ".encode()]
    m = calling([b"Ok"], words=words)
    ids = {t: i for i, t in enumerate(m.names)}
    out = np.full((512, 512), -30, np.float32)
    out[:256], out[[ids[w] for w in {*words, *WORDS}]] = -2, 2
    for t, w in ((b'"', 7), (b"}", 5), (b",", 2), (b":", 2), (START, 4), (CHANNEL, 6), (MESSAGE, 2), (END, 5), (CALL, 1), (RETURN, -3), (CONSTRAIN, 2), (b" to=functions.", 5), (b"get", 4), (b"_weather", 5), ("ğ".encode(), 6), (b"ab", 6), (b"city", 5), (b"true", 5), (b"[]", 5), (b"\0", -30)):
        out[ids[t]] = w
    m.tensors["output.weight"] = (out / np.sqrt(512, dtype=np.float32), (512, 512))
    m.write(path)
    told = []
    for options in ((), ("-G",)):
        seen, texts = {}, []
        with Server(binary, path, *options) as s:
            for seed in range(60):
                more = {} if seed % 3 else {"tool_choice": "required"} if seed % 2 else {"tool_choice": {"type": "function", "function": {"name": ("get", "bare", "none", "any")[seed // 6 % 4]}}}
                status, r = s.chat(q, max_tokens=400, seed=seed, temperature=1.0, top_k=(0, 40)[seed % 2], top_p=1.0, min_p=0.0, **more, **held)
                c = r["choices"][0]
                calls = [x["function"] for x in c["message"].get("tool_calls") or []]
                texts.append((c["message"]["content"], calls))
                for x in calls:
                    seen[x["name"]] = seen.get(x["name"], 0) + 1
                    check(tools.fits(x["name"], x["arguments"]), f"calls in a channel: seed {seed} {options}", x)
                check(status == 200 and (c["finish_reason"] == "length" or calls or not more), f"calls in a channel: seed {seed} {options}: how it ends", r)
                check(not isinstance(more.get("tool_choice"), dict) or all(x["name"] == more["tool_choice"]["function"]["name"] for x in calls), f"calls in a channel: seed {seed} {options}: the function that must be called", (more, calls))
        check(len(seen) == len(tools.RULED) and sum(seen.values()) >= 60, "calls in a channel: the seeds make calls", seen)
        told.append(texts)
    check(told[0] == told[1], "calls in a channel: the short cuts change nothing", [k for k, (a, b) in enumerate(zip(*told)) if a != b])


TOOLED = ("Mistral, A", "Mistral, tells how", "Mistral, nine", "Mistral, last nine", "Nemo", "Nemo, any id", "plain tools, Mistral", "plain tools, MiMo", "plain tools, MiniCPM", "plain tools, lines", "Qwen2.5, SPM", "Hermes, a text of its own", "Qwen3",
          "Qwen3.8, merged", "Granite 4", "Granite 4.2", "Coder, other keys", "Coder, JSON lists")


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    binary = os.path.abspath(sys.argv[1])
    some = ("Qwen3", "Llama 3.2", "ChatML, SPM", "Granite 3.1", "Qwen3.5", "Mistral", "plain: Vicuna", "plain: Vicuna, SPM", "plain: no system text")
    with tempfile.TemporaryDirectory() as folder:
        folder = Path(folder)
        jobs = [(requests, None), (rules, None), (reasoning, None), (channels, None), *((channel_calls, p) for p in ("prompts", "answers", "held")), *((unlike, k) for k in range(4)), *((prompts, f) for f in FORMS if f not in LACKS), *((answers, f) for f in some), *((decisions, f) for f in some),
                *((tooled, ("prompts", f)) for f in TOOLED), *((tooled, ("mistral_answers", f)) for f in ("Mistral, last nine", "plain tools, Mistral")), (tooled, ("mistral_held", "Mistral, A")), (tooled, ("held", "Qwen3")),
                *((tooled, ("written", f)) for f in ("Qwen3.5", "Coder")), *((tooled, (p,)) for p in ("answers", "kept", "plain_calls")),
                *((others, p) for p in ("behaviour", "places", "sampling", "left", "opened", "opened_plain", "leading", "crowded", "finder", "closing", "tight", "unended"))]
        checks, bad, n = chat.side_by_side([(do, binary, folder, what) for do, what in jobs])
    if bad:
        sys.exit(f"T-JSERVE: {bad} of {checks} checks failed")
    print(f"T-JSERVE: {checks} checks passed: {len(FORMS) - len(LACKS)} templates of T-DNCHAT that the server no longer knows and {len(OTHERS) + len(UNLIKE)} that are none of them, prompts as jinja2 "
          "writes them, answers, decisions, kept conversations, streams, "
          "tools, what a template refuses")


LACKS = ("Mistral, a default text", "Mistral, Unsloth's")       # (they have the filter `format`)

if __name__ == "__main__":
    main()
