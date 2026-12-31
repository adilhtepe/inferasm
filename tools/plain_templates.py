#!/usr/bin/env python3
"""The plain chat templates that `inferasm serve` knows (docs/decisions.md, D143, D146 to D149, D151 and D152): the table src/zzplain.inc.

    python3 tools/plain_templates.py table FILE...          add those of the files to tools/plain_templates.json, and write the table
    python3 tools/plain_templates.py table                  write the table again from tools/plain_templates.json
    python3 tools/plain_templates.py check PROGRAM FILE...  every one of the files that the table has through the program

Most templates do no more than put texts around the messages: before and behind a system text, a question and an
answer, around the reasoning of an earlier one, and where the answer begins.  Such a form is sixteen texts and a few flags (STRINGS, below), and a
template has two, which may be the same: for a prompt with reasoning and for one without (enable_thinking).  They are found
by rendering a template with jinja2 on messages with a word each and cutting the prompt at the words, and taken
when the form then writes every prompt of the conversations of tests/dnchat_check.py as jinja2 does, on two other days too,
with every literal of the template in the texts of the messages, and with more messages and longer texts than the numbers
in it say (`faithful`).  That is no proof: a template that puts together what it looks for is not seen through.  Those of the forms of tools/chat_templates.py are not looked at.

The two forms are those for enable_thinking true and false.  A request that does not say gets that without reasoning, as from every
other form of the server: of the 26 published templates with two, only 1 writes the same prompt when nobody says anything.

Some templates have a place for tools.  Where the list is a JSON object a line and a call is written in one of the four ways of CALLS, their form has
eight texts more (OFFER, below), found and tried in the same way with the conversations of tests/dntool_check.py (`offer`, `faithful_tools`);
with any other list or call the template is plain without tools.  Two words of MiniCPM5's templates are let off (PLACES): in a system text one stands
where the tools go, and in the text of an answer another ends it.  Neither is looked for here: they are text, and the tools stand behind it.

A template that never reads a system text gets it as llama.cpp gives it: at the beginning of the first other message, with a line
feed behind it.  One that reads it and does not write it has a use of its own for it, and is not plain.  Which prompts are let off: a system text alone, and with such a template more than one at the beginning.
FILE is a JSON object {template: {"repos": [[name, downloads], ...]}} (tools/chat_templates.py fetch).
Needs jinja2; `check` also what tests/dnchat_check.py needs.
"""
import concurrent.futures
import datetime
import itertools
import json
import os
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path[:0] = [p for p in (str(ROOT / "tools"), str(ROOT / "tests")) if p not in sys.path]
import chat_templates as ct

DATA, TABLE = ROOT / "tools" / "plain_templates.json", ROOT / "src" / "zzplain.inc"
# The texts of a form.  Two of their characters stand for tokens: BOS and EOS, bos_token and eos_token of the file.
STRINGS = ("before",                    # before everything
           "bare",                      # where the conversation begins without a system text: the default one
           "first",                     # before a question that is the first message
           "user", "user_end",          # around any other, and behind each
           "answer", "answer_end",      # around an answer
           "system", "system_end",      # around a system text that is the first message
           "system_user",               # behind it, where a question follows
           "later", "later_end",        # around a later one
           "begin",                     # behind the last message: the answer begins
           "reason", "reasoned",        # around the reasoning of an earlier answer, between "answer" and its text,
           "none")                      # or this where it has none to show
TRIM_SYSTEM, TRIM_USER, TRIM_ANSWER, NONE, JOIN, AS_USER, DROP, TRIM_LATER = (1 << n for n in range(8))     # NONE: an empty system text is as if it were not there;
                                        # JOIN: the template has no place for a system text; AS_USER, DROP: later ones are questions, or left out
# What becomes of the reasoning of an earlier answer (D146).  SPLIT: a text with </think> has it before that; FIELD: it is written, also
# that of reasoning_content; but BEHIND: only behind the last question, and LAST: that of the last message, also where there is none.
# INNER: without the line feeds around it, BARE: or the white space.  FEEDS: the text of an answer has no line feeds at its
# begin, SHOWN: one with reasoning.  UNCUT: neither SPLIT nor FEEDS is for the last message.  LEFT: a text with one of the marks left in it,
# and without reasoning, is written as it is.  WRAPPED: what a tool gave is no question.  FOUND: reasoning of nothing is some.
SPLIT, FIELD, BEHIND, LAST, INNER, BARE, FEEDS, SHOWN, UNCUT, LEFT, WRAPPED, FOUND = (1 << n for n in range(8, 20))
# The texts of a template's tools (D147).
OFFER = ("head", "list", "tail",        # before the first system text, between that and the tools, and behind them
         "bare", "bared",               # around the tools without one
         "gave", "gave_next", "gave_end")       # before what the first tool gave, between two, and behind the last
# Its flags.  A line feed stands before the first call if the answer has a text: as it is written, or CUT: that without the reasoning
# before </think>, or SENT: as it came.  AHEAD: the tools stand before the system text.  UNOPENED: what a
# tool gave opens no turn when it is the first message: before it stands what the texts before the first and between two both end with.  The number of zztool.s for its calls is above them.
CUT, SENT, AHEAD, UNOPENED, FORM = 1, 2, 4, 8, 1 << 8
LLAMA = 6                               # that of Llama 3's calls (D151): a call is a turn of its own without the text, one for each; the tools have an indent of 4 and an
                                        # empty line behind each, and stand in the first message behind the system text, whoever sent it; what a tool gave is a JSON text
NEMO = 7                                # that of Mistral Small 2409's (D152): Nemo's with a blank behind each mark that opens; the tools stand before the last question, and no text of OFFER is needed
PLACES = "<tool_def_sep>", "<tool_sep>"     # two words that a template may look for in a text and the server does not
TAIL, TIGHT = 1 << 20, 1 << 21          # TAIL: the system text stands in the last question, when that is the last message; TIGHT: an answer that is the last message has no line feed behind it
MARKS = "<think>", "</think>"
BOS, EOS = "\1", "\2"
SKIP = {0xeb80e8255158, 0x4b1bf84109a8, 0x53b10af14884}     # their default texts are about a person: nothing to keep here
MOST, LEAST = 4096, 500                 # bytes of a text of a form; downloads of a template (none: that of a model itself, not of a GGUF file)
NOW, *THEN = (datetime.datetime(*d, tzinfo=datetime.timezone.utc) for d in ((2026, 12, 30, 12), (2031, 7, 12, 3, 41, 26), (2033, 10, 3, 18, 7, 5)))     # (a Wednesday, a Saturday, a Monday)
ASKED = {}, {"enable_thinking": False}, {"enable_thinking": True}, {"thinking": False}, {"thinking": True}, *({"reasoning_effort": e} for e in ("none", "minimal", "low", "medium", "high", "xhigh"))


def user(t): return {"role": "user", "content": t}
def system(t): return {"role": "system", "content": t}
def said(t): return {"role": "assistant", "content": t}


def told(x):
    return x if isinstance(x, str) else json.dumps(x, ensure_ascii=False)


def strung(x):
    return f"<![CDATA[{x}]]>" if isinstance(x, str) and set(x) & set("<&\n") else str(x)


# What a call is, by the number of zztool.s: before the first behind a text, and between two; the call itself, of a name and arguments.
CALLS = {1: ("\n", "\n", lambda name, given: f'<tool_call>\n{{"name": "{name}", "arguments": {json.dumps(given, ensure_ascii=False)}}}\n</tool_call>'),
         3: ("\n\n", "\n", lambda name, given: f"<tool_call>\n<function={name}>\n" + "".join(f"<parameter={k}>\n{told(v)}\n</parameter>\n" for k, v in given.items()) + "</function>\n</tool_call>"),
         10: ("", "", lambda name, given: f"<tool_call><function={name}>" + "".join(f"<parameter={k}>{told(v)}</parameter>" for k, v in given.items()) + "</function></tool_call>"),
         11: ("\n", "\n", lambda name, given: f'<function name="{name}">' + "".join(f'<param name="{k}">{strung(v)}</param>' for k, v in given.items()) + "</function>")}


def called(form_, calls, some):
    """The calls of an answer, some: behind a text."""
    first, between_, write = CALLS[form_]
    return first * bool(some and calls) + between_.join(write(c["function"]["name"], c["function"]["arguments"]) for c in calls)


def talks():
    from dnchat_check import TALKS
    return {name: [{k: v for k, v in x.items() if k != "reasoning_content" or v is None or isinstance(v, str)} for x in m] for name, m in TALKS.items() if name not in ct.ALONE}


def literals(t):
    """The texts in quotes in a template, as jinja2 reads them."""
    return sorted({v[1:-1].encode("ascii", "backslashreplace").decode("unicode-escape") for _, kind, v in t.program.environment.lex(t.source) if kind == "string"} - {""})


class Read(dict):
    """A message that notes whether its text was read, or the whole of it."""
    def __init__(self, m, notes):
        super().__init__(m)
        self.notes = notes

    def __iter__(self):                 # (so that dict(m) and **m come to __getitem__)
        return super().__iter__()


def noted(name, of_text):
    def method(self, *more):
        if not of_text or more[0] == "content":
            self.notes.add(dict.get(self, "role"))
        return getattr(dict, name)(self, *more)
    return method


for _ in "__getitem__", "get", "pop", "setdefault":
    setattr(Read, _, noted(_, True))
for _ in "values", "items", "copy", "popitem", "__repr__", "__eq__", "__ne__", "__or__":
    setattr(Read, _, noted(_, False))


class Template:
    """on: enable_thinking of every prompt, and Hermes 4's name for it; None: neither is said."""
    def __init__(self, source, now=NOW, bos=BOS, eos=EOS, on=None):
        self.asked = {} if on is None else {"enable_thinking": on, "thinking": on}
        self.source, self.program, self.names = source, ct.environment(now).from_string(source), {"bos_token": bos, "eos_token": eos}
        self.no_system, self.read = False, set()
        shown = set()
        for more in [], [said("QansQ"), user("QtwoQ")]:
            out = [self.render([system(x), user("QuseQ"), *more]) for x in ("QsysQ", "", *literals(self))]
            shown.add(out[0] is not None and "QsysQ" in out[0])
            if not shown & {True} and ("system" in self.read or len(set(out)) > 1):
                raise ValueError("a use of its own for a system text")
        if len(shown) > 1:
            raise ValueError("a system text in some conversations")
        self.no_system = shown == {False}

    def render(self, messages, begin=True, tools=None, **more):
        if self.no_system and len(messages) > 1 and messages[0]["role"] == "system":       # system_message_not_supported of common/chat.cpp
            messages = [{**messages[1], "content": messages[0]["content"] + "\n" + messages[1]["content"]}, *messages[2:]]
        try:
            return self.program.render(messages=[Read(m, self.read) for m in json.loads(json.dumps(messages))], add_generation_prompt=begin, tools=json.loads(json.dumps(tools)), **self.names, **{**self.asked, **more})
        except Exception:
            return None


def cut(text, *words):
    out = []
    for w in words:
        a, _, text = text.partition(w) if w in text else (None, None, None)
        if a is None:
            raise ValueError(w)
        out.append(a)
    return [*out, text]


def common(a, b):
    """What both begin with, but no part of a mark."""
    n = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
    for left, right in ("<>", "[]"):
        at = a.rfind(left, 0, n)
        if at >= 0 and right not in a[at:n]:
            n = at
    return a[:n]


def less(text, end):
    return text[:len(text) - len(end)] if end and text.endswith(end) else None


def texts(t):
    """The texts of the form that the template t has if it has one, and whether each role's text is trimmed."""
    q, r, a, s = "QoneQ", "QtwoQ", "QansQ", "QsayQ"
    f = dict.fromkeys(STRINGS, "")
    head, tail = cut(t.render([user(q)]), q)
    again, ua, au, end = cut(t.render([user(q), said(a), user(r)]), q, a, r)
    if (again, end) != (head, tail):
        raise ValueError("turns differ")
    f["before"] = BOS if head.startswith(BOS) else ""
    head = head[len(f["before"]):]
    bare = t.render([user(q)], begin=False)
    close = cut(bare, q)[1] if bare is not None else tail
    if not (tail.startswith(close) and ua.startswith(close)):
        close = common(tail, ua)
    f.update(user_end=close, begin=tail[len(close):], answer=ua[len(close):])
    out = t.render([user(q), said(a)], begin=False)
    close = cut(out, q, a)[2] if out is not None else ""
    if not au.startswith(close):
        close = common(au, close)
    f.update(answer_end=close, user=au[len(close):])
    f["bare"] = less(head, f["user"]) or ""
    out = t.render([said(a), user(q)], begin=False)
    if out is not None and (own := cut(out, a)[0][len(f["before"]):]).endswith(f["answer"]):
        own = own[:len(own) - len(f["answer"])]
        if head.startswith(own):
            f["bare"] = own
    f["first"] = head[len(f["bare"]):]
    if not t.no_system:
        own, then, end = cut(t.render([system(s), user(q)]), s, q)
        if not own.startswith(f["before"]) or end != tail:
            raise ValueError("a system text changes more")
        out = t.render([system(s)], begin=False)
        close = cut(out, s)[1] if out is not None and s in out else None
        if close is None or not then.startswith(close):
            close = less(then, f["user"])
        f.update(system=own[len(f["before"]):], system_user=then, system_end=then if close is None else close)
    trims = 0
    for bit, talk in (TRIM_SYSTEM, [system("%"), user("b")]), (TRIM_USER, [user("%")]), (TRIM_ANSWER, [user("a"), said("%"), user("b")]), \
            (TRIM_LATER, [user("a"), system("%"), user("b")]):
        white, none = (t.render([{**m, "content": m["content"].replace("%", w)} for m in talk]) for w in (" \n QxQ \n ", "QxQ"))
        if white == none is not None and not (bit == TRIM_SYSTEM and t.no_system):
            trims |= bit
    return f, trims


def reasoned(t, f):
    """The form f with what the template puts around the reasoning of an answer, whether that is in a field of the message or in its text."""
    for m in {**said("QansQ"), "reasoning_content": "QwhyQ"}, said("<think>QwhyQ</think>QansQ"):
        for more in [user("QtwoQ")], []:
            out = t.render([user("QoneQ"), m, *more], begin=False)
            try:
                _, left, right, _ = cut(out or "", "QoneQ", "QwhyQ", "QansQ")
            except ValueError:
                continue
            left = less(left[::-1], f["user_end"][::-1])
            if left is None or "<think>" in m["content"] and m["content"] in out:
                continue                # (it is written as it came)
            both = common(f["answer"], left[::-1])
            both = both[:both.rfind("<think>")] if "<think>" in both else both
            return {**f, "answer": both, "none": f["answer"][len(both):], "reason": left[::-1][len(both):], "reasoned": right}
    return f


def rules(source, f):
    """What may become of the reasoning of an answer: flags, those with the fewest first."""
    split, out = "</think>" in source, {0}
    for shown in {False, bool(f["reason"] or f["reasoned"])} if split or f["reason"] or f["reasoned"] else ():
        for where in [0, BEHIND] if shown else [0]:
            for has in [0, LAST, LAST | FOUND, FOUND] if shown else [0]:
                for inner in [0, INNER, BARE] if shown else [0]:
                    for text in [0, FEEDS, SHOWN] if shown else [0, FEEDS]:
                        for cuts in [0, SPLIT, SPLIT | UNCUT] if split else [0]:
                            for left in [0, LEFT] if shown and split else [0]:
                                for wrapped in [0, WRAPPED] if where or has & LAST else [0]:
                                    out.add(where | has | inner | text | cuts | left | wrapped | shown * FIELD)
    return sorted(out, key=lambda x: (x.bit_count(), x))


def form(source):
    """-> two forms, with reasoning and without, each (the texts, the flags, those of the tools or None), of a template that is plain, or None."""
    on, off = one(source, True), one(source, False)
    if not on or not off:
        return None
    tools = [offer(source, x, y) for x, y in ((True, on), (False, off))] if "tools" in source else [None]
    if None in tools or on == off and tools[0] != tools[1]:
        tools = None, None              # (two forms that differ in the tools alone would be two for the reasoning)
    if on != off:
        a, b = (dict(zip(STRINGS, x[0])) for x in (on, off))
        if a["answer_end"] != b["answer_end"] or a["before"] != b["before"] or not (a["begin"] and b["begin"]) or on[1] & JOIN != off[1] & JOIN \
                or MARKS[0] in b["begin"].split(MARKS[1])[-1]:
            return None                 # (one token ends an answer, each prompt has a token, and an answer without reasoning does not begin in it)
    return (*on, tools[0]), (*off, tools[1])


def tool_talks(mistral=False):
    from dntool_check import TALKS, TURNS, nine, plain
    return {name: plain(m) for name, m in (nine(TALKS | TURNS) if mistral else TALKS).items()}


def llama_offer(t, f):
    """The texts of OFFER of a template with Llama 3's calls, or None."""
    q, r, a, s, g, h = "QoneQ", "QtwoQ", "QansQ", "QsayQ", "QgaveQ", "QmoreQ"
    kit = [{"type": "function", "function": {"name": f"Q{x}Q", "description": x, "parameters": {"type": "object", "properties": {}}}} for x in "xy"]
    call = [{"id": "c1", "type": "function", "function": {"name": "QcallQ", "arguments": {"k": 1}}}]
    try:
        bare, bared, _ = cut(t.render([user(q)], tools=kit) or "", listed(kit), q)
        head, list_, tail, _ = cut(t.render([system(s), user(q)], tools=kit) or "", s, listed(kit), q)
        out = t.render([user(q), {**said(a), "tool_calls": call}, *({"role": "tool", "tool_call_id": "c1", "content": x} for x in (g, h)), user(r)], tools=kit) or ""
        behind, gave_next, gave_end, _ = cut(out.partition(f["answer"] + lone(call[0]) + f["answer_end"])[2], json.dumps(g), json.dumps(h), r)
    except ValueError:
        return None
    if bared or tail or not all(x.startswith(f["before"]) for x in (bare, head)) or not gave_end.endswith(f["user"]):
        return None
    return dict(zip(OFFER, (head[len(f["before"]):], list_, "", bare[len(f["before"]):], "", behind, gave_next, less(gave_end, f["user"]) if f["user"] else gave_end)))


def offer(source, on, form_):
    """What the template of a plain form does with tools -> (the texts of OFFER, the flags), or None when it is not that or the calls are others."""
    t, *others = (Template(source, now, on=on) for now in (NOW, *THEN))
    f, flags = dict(zip(STRINGS, form_[0])), form_[1]
    if flags & JOIN:
        return None
    if flags & TAIL:                    # (the system text stands in the last question: only Mistral's are such)
        return None if flags & (NONE | DROP | WRAPPED | TIGHT) else tried(t, others, f, flags, dict.fromkeys(OFFER, ""), 0, NEMO, [{"id": "c1", "type": "function", "function": {"name": "f", "arguments": {"k": 1}}}] * 2)
    if not flags & TIGHT and (texts_ := llama_offer(t, f)):
        return tried(t, others, f, flags, texts_, 0, LLAMA, [{"id": "c1", "type": "function", "function": {"name": "f", "arguments": {"k": 1}}}] * 2)
    q, r, a, s, g, h = "QoneQ", "QtwoQ", "QansQ", "QsayQ", "QgaveQ", "QmoreQ"
    kit = [{"type": "function", "function": {"name": f"Q{x}Q", "description": x, "parameters": {"type": "object", "properties": {}}}} for x in "xy"]
    first, last = shown(kit[:1]), shown(kit[1:])
    calls = [{"id": f"c{n}", "type": "function", "function": {"name": f"Qcall{n}Q", "arguments": {"k": n}}} for n in (1, 2)]
    def gave(x, n): return {"role": "tool", "tool_call_id": f"c{n}", "content": x}
    try:
        bare, sep, bared, _ = cut(t.render([user(q)], tools=kit) or "", first, last, q)
        out = t.render([system(s), user(q)], tools=kit) or ""
        ahead = AHEAD * (out.find(first) < out.find(s))
        head, list_, tail, _ = (x for n, x in enumerate(cut(out, *((first, last, s, q) if ahead else (s, first, last, q)))) if n != (1 if ahead else 2))
        out = t.render([user(q), {**said(a), "tool_calls": calls}, gave(g, 1), gave(h, 2), user(r)], tools=kit) or ""
        own = next((n for n in CALLS if a + called(n, calls, True) + f["answer_end"] in out), None)
        if own is None:
            return None
        behind, gave_next, gave_end, _ = cut(out.partition(a + called(own, calls, True) + f["answer_end"])[2], g, h, r)
    except ValueError:
        return None
    if sep != "\n" or not all(x.startswith(f["before"]) for x in (bare, head)) or not all(x.endswith(f["user"]) for x in (bared, tail, gave_end)):
        return None
    texts_ = dict(zip(OFFER, (head[len(f["before"]):], list_, less(tail, f["user"]) if f["user"] else tail, bare[len(f["before"]):], less(bared, f["user"]) if f["user"] else bared,
                              behind, gave_next, less(gave_end, f["user"]) if f["user"] else gave_end)))
    return tried(t, others, f, flags, texts_, ahead, own, calls)


def tried(t, others, f, flags, texts_, ahead, own, calls):
    """These texts and their flags, when the prompts of the conversations are the template's with them, or None."""
    if any(len(x.encode()) > MOST or set(x) & {"\0", "\r"} for x in texts_.values()):
        return None
    from dntool_check import FREE, NOW as SOON, ODD_TOOL, WEATHER
    kits = [WEATHER, SOON], [WEATHER], None, [ODD_TOOL, FREE, WEATHER]
    talks_ = tool_talks(own == NEMO)
    want = [(m, k, w) for m in talks_.values() for k in kits if (w := t.render(m, tools=k)) is not None]
    if own == NEMO and any(t.render(talks_[name], tools=k) is None for name in USUAL for k in kits) or own == NEMO and not takes_nine(t):
        return None
    if len(want) < len(talks_) * len(kits) * (2 if own in (LLAMA, NEMO) else 3) // 4 or any(o.render(m, tools=k) != w for o in others for m, k, w in want) \
            or any(t.render(m, tools=k, **ask) != w for ask in ASKED if "reasoning_effort" in ask for m, k, w in want):
        return None
    for some in (0,) if own in (LLAMA, NEMO) else (x | n for n in (0, UNOPENED) for x in (0, CUT, SENT)):       # (its calls have no text before them)
        both = texts_, some | ahead | own * FORM
        for again in (False, True)[:1 + (own == NEMO)]:     # (the published one writes them again, the server does not)
            if all(w == written(m, f, flags, k, both, again) for m, k, w in want) and faithful_tools(t, f, flags, both, calls, again):
                return tuple(texts_[k] for k in OFFER), both[1]
    return None


def faithful_tools(t, f, flags, both, calls, again):
    """The same of what a tool, a call and what it gave say, of how long that is, and of how many there are."""
    numbers = numbers_in(t)
    words, tries = [*(w for w in literals(t) if w not in PLACES), *MARKS, BOS, EOS, "", " ", "\n", "7", "None", "<tool_response>\nx\n</tool_response>"], []
    for w in words:
        kit = [{"type": "function", "function": {"name": f"f{w}", "description": w, "parameters": {"type": "object", "properties": {w: {"type": "string", "description": f"a{w}b"}}}}},
               {"type": "function", "function": {"name": "g", "description": "", "parameters": {"type": "object", "properties": {}, "required": []}}}]
        it = [{"id": w, "type": "function", "function": {"name": f"{w}n", "arguments": {w: w, "z": [w, {"y": f" {w}"}]}}}]
        same = [{"type": "function", "function": {"name": w, "description": "d", "parameters": {"type": "object", "properties": {w: {"type": w}}, "required": [w]}}}]
        tries += [([user("a"), {**said(""), "tool_calls": [{"id": "c", "type": "function", "function": {"name": w, "arguments": {}}}]}, {"role": "tool", "tool_call_id": "c", "name": w, "content": "1"}], same)]
        for text in w, f"{w}b", f"a{w}", f" {w} ", f"<think>{w}</think>{w}":
            for more in {}, {"reasoning_content": w}, {"reasoning_content": f"r{w}"}:
                for behind in [], [user(w)], [said(w)], [{"role": "tool", "tool_call_id": w, "name": w, "content": f"{w}g"}, said(f"{w}e")]:
                    talk = [user("a"), {**said(text), **more, "tool_calls": it}, {"role": "tool", "tool_call_id": w, "content": w}, *behind]
                    tries += [(talk, kit), ([system(w), *talk], kit), ([system("s"), *talk], None)]
        tries += [([system(w), user(w), system(w), user("b")], kit), ([user(w), said(w), user("b")], kit)]
    tries += [([user("a"), {**said(""), "tool_calls": [{"id": "c", "type": "function", "function": {"name": "f", "arguments": {"x": f"a{c}b", "y": [c], c: 1}}}]}], kit) for c in map(chr, [*range(1, 128), 0x85, 0xa0, 0xad, 0x2028, 0xfeff])]      # every sign alone in a value
    tries += [([*first, user("a"), {**said("b"), "reasoning_content": "why"}, *more], kit) for first in ([], [system("s")]) for more in ([], [said("c")], [user("c")])]
    turns = user("b"), said("b"), system("b"), {**said(""), "tool_calls": calls[:1]}, {"role": "tool", "tool_call_id": "c1", "content": "1"}
    tries += [([*first, *x], k) for n in (1, 2, 3, 4) for x in itertools.product(turns, repeat=n) for first in ([], [system("s")]) for k in (kit, None)]      # every order of them
    for part, most in ("s", 1 << 17), ("s ", 1 << 14), ("s\n", 1 << 14):
        for w in (part * n for n in {5000, *(n + k for n in numbers if n <= most for k in (1, 10))}):
            kit = [{"type": "function", "function": {"name": "f", "description": w, "parameters": {"type": "object", "properties": {}}}}]
            it = [{"id": "c", "type": "function", "function": {"name": "f", "arguments": {"a": w}}}]
            talk = [user("a"), {**said(w), "tool_calls": it}, {"role": "tool", "tool_call_id": "c", "content": w}, {"role": "tool", "tool_call_id": "c", "content": w}]
            tries += [(talk, kit), ([system(w), *talk, said("b")], kit), ([*talk, user("b")], None)]
    for n in {3, 40, *(k for n in numbers if n <= 1000 for k in (n, n + 1, 2 * n + 2))}:
        kit = [{"type": "function", "function": {"name": f"f{k}", "parameters": {"type": "object", "properties": {}}}} for k in range(n)]
        gave = [{"role": "tool", "tool_call_id": f"c{k}", "content": f"{k}"} for k in range(n)]
        many = [{**calls[0], "id": f"c{k}"} for k in range(n)]
        two = both[1] // FORM != LLAMA      # (its templates refuse a message with two calls)
        tries += [([system("s" * 5000), user("a"), {**said(x), "tool_calls": many}, *gave, *([user("b")] * (n % 2))], kit) for x in ("", "b" * 5000)]
        turns = [m for k in range(n) for m in ({**said("b" * (k % 2)), "tool_calls": calls[:1 + k % 2 * two]}, *gave[:1 + k % 2 * two])]
        tries += [([user("a"), *turns, *more], kit) for more in ([], [{**said(""), "tool_calls": calls[:1]}])]
    if both[1] // FORM == NEMO:         # (`takes_nine`)
        from dntool_check import nine
        tries = [(nine({0: talk})["0"], kit) for talk, kit in tries]
    return all((want := t.render(talk, tools=kit)) is None or want == written(talk, f, flags, kit, both, again) for talk, kit in tries)


USUAL = "a question", "a system text", "a call and what it gave", "with an answer", "four calls, with names in what they gave", "it ends with a call"      # what a template that refuses much must take


def takes_nine(t):
    """Does the template refuse a longer id, of which the server writes the last nine characters, in a call and in what a tool gave?"""
    nine, long = "abcDEF123", "call_ab12CD34ef"
    return all(t.render([user("a"), {**said(""), "tool_calls": [{"id": a, "type": "function", "function": {"name": "f", "arguments": {}}}]}, {"role": "tool", "tool_call_id": b, "content": "1"}]) is None for a, b in ((long, nine), (nine, long)))


def shown(tools):
    """The list of the tools, as jinja2's tojson has them in ct.environment."""
    return "\n".join(json.dumps(x, ensure_ascii=False) for x in tools)


def listed(tools):
    """The same as Llama 3's templates have it."""
    return "".join(json.dumps(x, ensure_ascii=False, indent=4) + "\n\n" for x in tools)


def nemo(what):
    """The tools of a request, the calls of a message or what a tool gave, as Mistral Small 2409's template has them."""
    if isinstance(what, list):
        return "[AVAILABLE_TOOLS] [" + ", ".join('{"type": "function", "function": {' + ", ".join(f'"{k}": ' + (f'"{v}"' if isinstance(v, str) else json.dumps(v, ensure_ascii=False)) for k, v in x["function"].items() if k != "return") + "}}" for x in what) + "][/AVAILABLE_TOOLS]"
    if what["role"] == "tool":
        return f'[TOOL_RESULTS] {{"content": {what["content"]}, "call_id": "{what["tool_call_id"]}"}}[/TOOL_RESULTS]'
    return "[TOOL_CALLS] [" + ", ".join(f'{{"name": {json.dumps(c["function"]["name"], ensure_ascii=False)}, "arguments": {json.dumps(c["function"]["arguments"], ensure_ascii=False)}, "id": "{c["id"]}"}}' for c in what["tool_calls"]) + "]"


def lone(call):
    """A call of Llama 3's."""
    return f'{{"name": "{call["function"]["name"]}", "parameters": {json.dumps(call["function"]["arguments"], ensure_ascii=False)}}}'


def one(source, on):
    from jinja2 import TemplateError
    try:
        t, *others = (Template(source, now, on=on) for now in (NOW, *THEN))
        f, trims = texts(t)
    except (ValueError, TypeError, IndexError, TemplateError):
        return None
    f = reasoned(t, f)
    if any(len(s.encode()) > MOST or set(s) & {"\0", "\r"} for s in f.values()):
        return None
    several = [n for n, m in talks().items() if [x["role"] for x in m[:2]] == ["system"] * 2] if t.no_system else []
    asked = [k for k in ASKED if not k.keys() & {"enable_thinking", "thinking"}]
    want = {(n, k): w for n, m in talks().items() if n not in several for k, more in enumerate(asked) if (w := t.render(m, **more)) is not None}
    if any((n, 0) not in want for n in ct.NEEDED) or any(o.render(talks()[n]) != w for o in others for (n, k), w in want.items() if not k):
        return None
    if any(w != want.get((n, 0)) for (n, _), w in want.items()):
        return None
    if not (f["begin"] or f["user_end"]) or not (f["begin"] or f["answer_end"] or f["answer"]) or EOS in f["before"] + f["bare"][:1]:
        return None                     # (a prompt has at least one token)
    want = sorted(((n, w) for (n, k), w in want.items() if not k), key=lambda x: ("reason" not in x[0], "mark" not in x[0]))
    first = rules(source, f)
    if len(first) > 1:                  # what an answer becomes is found without the rest of the form
        plain = [(n, w) for n, w in want if not any(x["role"] == "system" for x in talks()[n])]
        for g, tight in ((g, x) for g in splits(t, f) for x in ([0, TIGHT] if g["answer_end"].endswith("\n") else [0])):
            if fit := [r for r in first if all(w == written(talks()[n], g, trims | r | tight) for n, w in plain)]:
                first = fit
                break
        else:
            return None
    for rule in first[:4]:
        for g in splits(t, f):
            for way, later, end in ways(t, g):
                for none in (0, NONE, TAIL, TIGHT, NONE | TIGHT):
                    if none == TAIL and t.no_system or rule & WRAPPED and t.no_system or none & TIGHT and not g["answer_end"].endswith("\n"):
                        continue
                    texts_, flags = {**g, "later": later, "later_end": end}, (trims & ~TRIM_LATER if way else trims) | way | none | rule | (JOIN if t.no_system else 0)
                    if all(w == written(talks()[n], texts_, flags) for n, w in want) and faithful(t, texts_, flags):
                        return tuple(texts_[k] for k in STRINGS), flags
    return None


def between(t, messages, *words):
    try:
        return cut(t.render(messages) or "", *words)
    except ValueError:
        return None


def splits(t, f):
    """The same texts cut at other places: what stands behind a question and before the next one says not where the one ends."""
    yield f
    q, r, s = "QoneQ", "QtwoQ", "QsayQ"
    two, late = between(t, [user(q), user(r)], q, r), between(t, [user(q), system(s), user(r)], q, s, r)
    tail, ua, au, head = f["user_end"] + f["begin"], f["user_end"] + f["answer"], f["answer_end"] + f["user"], f["bare"] + f["first"]
    most = min(len(common(tail, x)) for x in [tail, ua] + [x[1] for x in (two, late) if x])
    for n in range(most, -1, -1):
        next_ = two[1][n:] if two else f["user"]
        if not au.endswith(next_):
            continue
        g = {**f, "user_end": tail[:n], "begin": tail[n:], "answer": ua[n:], "user": next_, "answer_end": less(au, next_) if next_ else au}
        yield g
        if next_ and not t.no_system and f["system_user"].endswith(next_):
            g = {**g, "system_end": less(f["system_user"], next_)}
            yield g
        if next_ and head.endswith(next_):
            yield {**g, "bare": less(head, next_), "first": next_}


def ways(t, f):
    """What a later system text may be: (flag, before it, behind it)."""
    out = between(t, [user("QoneQ"), system("QsayQ"), user("QtwoQ")], "QoneQ", "QsayQ", "QtwoQ")
    if out and out[1].startswith(f["user_end"]) and out[2].endswith(f["user"]):
        yield 0, out[1][len(f["user_end"]):], out[2][:len(out[2]) - len(f["user"])]
    yield AS_USER, "", ""
    yield DROP, "", ""


def numbers_in(t):
    """The whole numbers in a template but for 0 and 1."""
    return {int(v.replace("_", "")) for _, kind, v in t.program.environment.lex(t.source) if kind == "integer" and v.replace("_", "").isdigit()} - {0, 1}


def faithful(t, f, flags):
    """Does nothing depend on what a text says, on its length or on how many there are?  Every literal of the template stands in the
    texts once, and is one, and so do the names of its two tokens; there are more messages than any number in it up to 1,000, and
    texts of more characters than any up to 131,072, of more words and lines than any up to 16,384."""
    words = literals(t)
    numbers = numbers_in(t)
    tries = []
    for w in [*words, BOS, EOS, " ".join(words), "7", "0", "-3", "1.5", "None", "a\tb"]:
        tries += [[system(f"a{w}b"), user(f"{w} c"), said(f"d {w}e"), user(f"f{w}")], [system(w), user(w), said(w), user("g")], [system("s"), user(f"{w}h{w}{w}"), said(f"i{w}{w}"), user(w)],
                  [user(w), said(w), user(w)], [user(f"a{w}b"), said(f"{w}c"), user(f"{w} d")]]
    for n in {40, *(k for n in numbers if n <= 1000 for k in (n, n + 1, n + 2, 2 * n + 2))}:
        turns = [said(f" a{k}\n") if k % 2 else user(f" q{k} ") for k in range(n)]
        tries += [turns, [system("s"), *turns]]
        reasons = [{**m, "reasoning_content": f"r{k}"} if m["role"] == "assistant" else m for k, m in enumerate(turns)]
        tries += [reasons, [user("a"), *(m for m in reasons if m["role"] == "assistant")]]
    for w in *words, *MARKS, "7", "a\tb", "":      # the reasoning
        why = {**said(f"{w}b"), "reasoning_content": f"{w} c{w}"}, said(f"<think>\n{w}d{w}\n</think>\n\n{w}e"), said(f"{w}f</think>g"), {**said(w), "reasoning_content": w}
        tries += [[*first, x, *more] for x in why for first in ([user("a")], [system("s"), user(w)]) for more in ([], [user("h")], [user("h"), x], [user(f"<tool_response>{w}</tool_response>"), x])]
    for w in "", " ", "A", "Hi":
        tries += [[user(w), user("b")], [system("s"), user("a"), system(w)], [system(w), user("a"), said("b"), system("t")]]
        tries += [[user("a"), {**said("b"), key: w}, *more] for key in ("reasoning_content", "reasoning", "thinking") for more in ([], [user("c")])]
        tries += [[user("a"), {**m, key: w}] for key in ("reasoning_content", "reasoning", "thinking") for m in (user("b"), system("b"))] + [[{**m, "reasoning_content": w}, user("c")] for m in (user("b"), system("b"))]
        tries += [[*first, {**said("a"), "reasoning_content": w}, *more] for first in ([], [system("s")]) for more in ([], [{**said("b"), "reasoning_content": "r"}])]
        tries += [[user("a"), said(w)], [user("a"), said(w), user("b")], [user(w)], [user("a"), system(w), user("b")], [user("a"), said("b"), user(w)], [system("s"), user(w), said("b"), user("c")]]
    for part, most in ("s", 1 << 17), ("s ", 1 << 14), ("s\n", 1 << 14):
        for n in {5000, *(n + k for n in numbers if n <= most for k in (1, 10))}:
            tries.append([system(part * n), user(part * n), said(part * n), user(part * n), system(part * n), user("r")])
            tries.append(tries[-1][:4])
            tries.append([user("q"), {**said("a"), "reasoning_content": "r" + part * n}, said(f"<think>r{part * n}</think>b"), user("r")])
            tries.append(tries[-1][:-1])
    return all((want := t.render(talk)) is None or want == written(talk, f, flags) for talk in tries)


def wrapped(text):
    return text.startswith("<tool_response>") and text.endswith("</tool_response>")


def written(messages, f, flags, tools=None, both=(None, 0), again=False):
    """The prompt as src/zzplain.s writes it, both: the texts and flags of the tools; again: as the template does, Mistral's tools before every question that is the same as the last."""
    offer_, way = both
    def say(text, bit): return text.strip() if flags & bit else text
    ms = [m for m in messages if not (flags & NONE and m["role"] == "system" and not m["content"])]
    ends = bool(ms) and ms[-1] is messages[-1]          # (one that is as if it were not there is the last message all the same)
    out, begins, close = f["before"], f["first"], ""
    if flags & JOIN:
        n = next((i for i, m in enumerate(ms) if m["role"] != "system"), len(ms))
        m = ms[n] if n < len(ms) else user(None)
        if n or ms:
            ms[:n + 1] = [{**m, "content": "\n".join([x["content"] for x in ms[:n]] + ([] if m["content"] is None else [m["content"]]))}]
    tail = ms.pop(0)["content"] if flags & TAIL and ms and ms[0]["role"] == "system" else None
    asked, there = max((n for n, m in enumerate(ms) if m["role"] == "user" and not (flags & WRAPPED and wrapped(say(m["content"], TRIM_USER)))), default=len(ms) - 1), len(ms)
    own_form, kit_at = way // FORM, max((n for n, m in enumerate(ms) if m["role"] == "user"), default=None)
    if tools and own_form != NEMO:
        llama = way // FORM == LLAMA
        begins, own = f["user"], [listed(tools) if llama else shown(tools)]
        if ms and ms[0]["role"] == "system":
            own.insert(bool(way & AHEAD), say(ms.pop(0)["content"], TRIM_SYSTEM))
            out += offer_["head"] + offer_["list"].join(own) + offer_["tail"]
        else:
            out += offer_["bare"] + own[0] + offer_["bared"]
        if llama and ms:
            out += say(ms.pop(0)["content"], TRIM_USER) + f["user_end"]
    elif ms and ms[0]["role"] == "system" and tail is None:
        out += f["system"] + say(ms.pop(0)["content"], TRIM_SYSTEM)
        begins, close = f["system_user"], f["system_end"]
    else:
        out += f["bare"]
    asked -= there - len(ms)            # (the last question may be the message in the turn of Llama's tools)
    for n, m in enumerate(ms):
        role, text = m["role"], m["content"]
        if role == "system" and flags & DROP:
            continue
        if role == "user" or role == "system" and flags & AS_USER:
            own = say(tail, TRIM_SYSTEM) + f["system_user"] if tail is not None and ends and n == len(ms) - 1 else ""
            out += (nemo(tools) if tools and own_form == NEMO and role == "user" and (n == kit_at or again and m == ms[kit_at]) else "") + begins + own + say(text, TRIM_USER) + f["user_end"]
        elif own_form == NEMO and (role == "tool" or m.get("tool_calls")):
            out += nemo(m) + (f["answer_end"] if role != "tool" else "")
        elif role == "tool":
            before = offer_["gave"]
            if way & UNOPENED and messages[0]["role"] == "tool" and not n:
                before = os.path.commonprefix([before[::-1], offer_["gave_next"][::-1]])[::-1]
            again = n and ms[n - 1]["role"] == "tool"
            out += ("" if again else close + before) + (json.dumps(text, ensure_ascii=False) if way // FORM == LLAMA else text) + offer_["gave_next" if ms[n + 1:] and ms[n + 1]["role"] == "tool" else "gave_end"]
        elif role == "system":
            out += close + f["later"] + say(text, TRIM_LATER) + f["later_end"]
        elif way // FORM == LLAMA and m.get("tool_calls"):
            out += close + "".join(f["answer"] + lone(c) + f["answer_end"] for c in m["tool_calls"])
        else:
            before, bare, own = answer(m, f, flags, n > asked, ends and n == len(ms) - 1)
            some = bare if way & CUT else text if way & SENT else own
            own = before + own
            if m.get("tool_calls"):
                own += called(way // FORM, m["tool_calls"], some)
            out += close + own + f["answer_end"]
        begins, close = f["user"], ""
    if flags & TIGHT and ends and ms and ms[-1]["role"] == "assistant":
        out = out[:-1]
    return out + close + f["begin"]


def answer(m, f, flags, behind, last):
    """An earlier answer: what stands before its text, that without its reasoning, and that as it is written."""
    text, why = m["content"], m.get("reasoning_content") if flags & FIELD else None
    found, whole = isinstance(why, str), flags & UNCUT and last
    if not found:
        why = ""
        if flags & SPLIT and "</think>" in text and not whole:
            why = text.split("</think>")[0].rstrip("\n").split("<think>")[-1].lstrip("\n")
            text = text.split("</think>")[-1]
            text, found = text.lstrip("\n"), True
    if flags & LEFT and not why and any(x in text for x in MARKS):
        return f["answer"], text, text
    bare, has = text, found if flags & FOUND else why
    why = why.strip() if flags & BARE else why.strip("\n") if flags & INNER else why
    shown = flags & FIELD and (behind or not flags & BEHIND) and (has or flags & LAST and last and behind)
    if flags & TRIM_ANSWER:
        text = text.strip()
    elif flags & FEEDS and not whole or flags & SHOWN and shown:
        text = text.lstrip("\n")
    return f["answer"] + (f["reason"] + why + f["reasoned"] if shown else f["none"]), bare, text


def key(raw):
    h = 0xcbf29ce484222325
    for c in raw:
        h = (h ^ c) * 0x100000001b3 & (1 << 64) - 1
    return h >> 16


def load():
    """-> {hash: (the two forms, downloads, name)}"""
    if not DATA.exists():
        return {}
    d = json.loads(DATA.read_text())
    tools = [None, *((tuple(x), way) for x, way in d["tools"])]
    return {int(k, 16): (tuple((tuple(d["forms"][n][0]), d["forms"][n][1], tools[d["forms"][n][2]]) for n in both), loads, name) for k, *both, loads, name in d["templates"]}


def known_forms():
    return {int(k, 16) for k, _, _ in ct.ROW.findall(ct.TABLE.read_text())}


def table(files):
    known, others = {k: x for k, x in load().items() if not x[2].startswith("tests/")}, known_forms()
    all_ = ct.read(files)
    fresh = {t: sum(n for _, n in repos) for t, repos in all_.items() if len(t.encode()) <= ct.MOST and ct.key(t.encode()) not in others}
    fresh = [t for t, n in fresh.items() if (n >= LEAST or not n and not any("gguf" in name.lower() for name, _ in all_[t])) and key(t.encode()) not in SKIP]
    with concurrent.futures.ProcessPoolExecutor(8) as pool:
        for t, f in zip(fresh, pool.map(form, fresh, chunksize=4)):
            k = key(t.encode())
            assert f or k not in known, (max(all_[t], key=lambda r: r[1]), "the table has it, and it does not fit")
            if f:
                known[k] = f, sum(n for _, n in all_[t]), max(all_[t], key=lambda r: r[1])[0]
    from dnchat_check import ASIDE, FORMS
    for name, m in FORMS.items():
        if name.startswith("plain: "):
            f = form(m.template)
            assert f, name
            known.setdefault(key(m.template.encode()), (f, 0, f"tests/dnchat_check.py: {name[7:]}"))
    for source in ASIDE:
        assert (f := form(source))
        known[key(source.encode())] = f, 0, "tests/dnchat_check.py: long texts"
    from dntool_check import HEAVY, LLAMAS, NEMOS, PLAIN
    for name, source in (PLAIN | LLAMAS | NEMOS | HEAVY).items():
        assert (f := form(source)) and f[0][2], name
        known[key(source.encode())] = f, 0, f"tests/dntool_check.py: {name}"
    forms = sorted({f for both, _, _ in known.values() for f in both}, key=order)
    tools = [None, *sorted({f[2] for f in forms if f[2]})]
    DATA.write_text("{\"tools\": [\n" + ",\n".join(json.dumps(x, ensure_ascii=False) for x in tools[1:]) + "\n], \"forms\": [\n"
                    + ",\n".join(json.dumps([*f[:2], tools.index(f[2])], ensure_ascii=False) for f in forms) + "\n], \"templates\": [\n"
                    + ",\n".join(json.dumps([f"{k:012x}", *map(forms.index, both), n, name]) for k, (both, n, name) in sorted(known.items())) + "\n]}\n")
    assemble(known)
    print(len(fresh), "templates looked at,", len(known), "in the table,", len(forms), "forms,", sum(bool(both[0][2]) for both, _, _ in known.values()), "with tools,", len(tools) - 1, "forms of those")


def order(form_):
    return form_[:2], form_[2] or ()


def assemble(known):
    pairs = sorted({x for both, _, _ in known.values() for x in (both, (both[1], both[1]))}, key=lambda x: (*map(order, x),))
    tools = [None, *sorted({f[2] for f, _ in pairs if f[2]})]
    pool, at = [""], {}
    for f in [f for f, _ in pairs] + tools[1:]:
        pool += [s for s in f[0] if s not in pool]
    n = 0
    for s in pool:
        at[s] = n
        n += len(s.encode()) + 1
    out = [f"# The plain chat templates (src/zzplain.s, D143, D146 to D149, D151 and D152), written by tools/plain_templates.py from tools/plain_templates.json:",
           f"# {len(known)} hashes of 48 bits, each with the number of its form; {len(pairs)} forms, each the places of its {len(STRINGS)} texts, its flags,",
           f"# the number of the form for a prompt without reasoning and that of its tools, 0 without; {len(tools) - 1} of tools, each the places of {len(OFFER)} texts and its flags; and the texts.  A name is that of the most downloaded repository with the template, for those of 100,000 and more.", "pl_rows:"]
    for k, (f, n, name) in sorted(known.items()):       # (a sign in the middle of a line begins no comment on AArch64)
        out += [f"# {name}"] * (not n or n >= 100000) + [f"    .quad 0x{k:012x}{pairs.index(f):04x}"]
    out += ["pl_rend:", "pl_forms:"] + ["    .long " + ", ".join(str(at[s]) for s in f) + f", {flags}, {pairs.index((off, off))}, {tools.index(own)}" for (f, flags, own), off in pairs]
    out += ["pl_tools:"] + ["    .long " + ", ".join(str(at[s]) for s in f) + f", {flags}" for f, flags in tools[1:]] + ["pl_texts:"]
    for s in pool:
        raw = s.encode()
        parts = [raw[i:i + 100] for i in range(0, len(raw), 100)] or [b""]
        out += [f'    .{"asciz" if i == len(parts) - 1 else "ascii"} "{"".join(chr(c) if 32 <= c < 127 and c not in (34, 92) else f"{chr(92)}{c:03o}" for c in p)}"' for i, p in enumerate(parts)]
    TABLE.write_text("\n".join(out) + "\n    .balign 8\n")


def prompt(t, form_, messages):
    """The prompt that the template t, with the names of its tokens, gives, or None.  Where it has no place for a system text, one alone is a question, and several at the beginning are joined."""
    f, flags, _ = form_
    if not (flags & JOIN and all(x["role"] == "system" for x in messages[:2])):
        return t.render(messages)
    return written(messages, {k: s.replace(BOS, t.names["bos_token"]).replace(EOS, t.names["eos_token"]) for k, s in zip(STRINGS, f)}, flags)


def compare(job):
    """One template through the program: the prompt the server saves against jinja2's."""
    program, name, source, both = job
    import dnchat_check as D
    sides = [Template(source, bos=ct.BOS_TEXT, eos="</s>", on=on) for on in (True, False)]
    m = D.model("llama", source, b"</s>", pre="llama-bpe", bos=False, context=8192)
    if any(x[2] and x[2][1] // FORM == 11 for x in both):       # (the program wants the marks of these calls in the vocabulary)
        from dntool_check import CPM_NAMES, rich
        m = rich(m, CPM_NAMES)
    nemos = any(x[2] and x[2][1] // FORM == NEMO for x in both)
    if nemos:
        from dntool_check import rich
        m = rich(m)
    with tempfile.TemporaryDirectory() as folder:
        file = Path(folder) / "m.gguf"
        m.write(file)
        n, wrong = 0, []
        try:
            s = D.Server(program, file)
        except RuntimeError as e:
            return 0, [(name, str(e))]
        with s:
            for on, t, one_ in zip((True, False), sides, both):
                asks = [(talk, messages, messages, None) for talk, messages in talks().items()]
                if one_[2]:
                    from dntool_check import KITS, TALKS, TURNS, nine
                    sent = nine(TALKS | TURNS) if nemos else TALKS
                    asks += [(f"{talk}, {kit}", sent[talk], messages, tools) for kit, tools in KITS.items() for talk, messages in tool_talks(nemos).items()]
                for talk, sent, messages, tools in asks:
                    want = t.render(messages, tools=tools) if one_[2] else prompt(t, one_, messages)
                    if want is None:
                        continue
                    if nemos and tools:
                        want = ct.once(want)
                    status, _ = s.chat(sent, max_tokens=1, enable_thinking=on, **({"tools": tools} if tools else {}))
                    have = D.text_of(m, s.ids()).decode(errors="replace") if status == 200 else status
                    n += 1
                    if have != want:
                        wrong.append((name, on, talk, have, want))
        return n, wrong


def check(program, files):
    known = load()
    jobs = [(program, max(repos, key=lambda r: r[1])[0], t, known[k][0]) for t, repos in ct.read(files).items() if (k := key(t.encode())) in known]
    with concurrent.futures.ProcessPoolExecutor(8) as pool:
        done = list(pool.map(compare, jobs, chunksize=4))
    wrong = [w for _, x in done for w in x]
    for w in wrong[:20]:
        print(w)
    print(f"{len(jobs)} templates, {sum(n for n, _ in done)} prompts, {len(wrong)} differ")
    return bool(wrong)


if __name__ == "__main__":
    what, *rest = sys.argv[1:] or [""]
    if what == "table":
        table(rest)
    elif what == "check" and len(rest) > 1:
        sys.exit(check(rest[0], rest[1:]))
    else:
        sys.exit(__doc__)
