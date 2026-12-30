#!/usr/bin/env python3
"""The plain chat templates that `inferasm serve` knows (docs/decisions.md, D143): the table src/zzplain.inc.

    python3 tools/plain_templates.py table FILE...          add those of the files to tools/plain_templates.json, and write the table
    python3 tools/plain_templates.py table                  write the table again from tools/plain_templates.json
    python3 tools/plain_templates.py check PROGRAM FILE...  every one of the files that the table has through the program

Most templates do no more than put texts around the messages: before and behind a system text, a question and an
answer, and where the answer begins.  Such a form is thirteen texts and a few flags (STRINGS, below).  They are found
by rendering a template with jinja2 on messages with a word each and cutting the prompt at the words, and taken
when the form then writes every prompt of the conversations of tests/dnchat_check.py as jinja2 does, on two other days too,
with every literal of the template in the texts of the messages, and with more messages and longer texts than the numbers
in it say (`faithful`).  That is no proof: a template that puts together what it looks for is not seen through.  Those of the forms of tools/chat_templates.py are not looked at.

A template that never reads a system text gets it as llama.cpp gives it: at the beginning of the first other message, with a line
feed behind it.  One that reads it and does not write it has a use of its own for it, and is not plain.  Which prompts are let off: a system text alone, and with such a template more than one at the beginning.
FILE is a JSON object {template: {"repos": [[name, downloads], ...]}} (tools/chat_templates.py fetch).
Needs jinja2; `check` also what tests/dnchat_check.py needs.
"""
import concurrent.futures
import datetime
import json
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
           "begin")                     # behind the last message: the answer begins
TRIM_SYSTEM, TRIM_USER, TRIM_ANSWER, NONE, JOIN, AS_USER, DROP, TRIM_LATER = (1 << n for n in range(8))     # NONE: an empty system text is as if it were not there;
                                        # JOIN: the template has no place for a system text; AS_USER, DROP: later ones are questions, or left out
BOS, EOS = "\1", "\2"
SKIP = {0xeb80e8255158, 0x4b1bf84109a8, 0x53b10af14884}     # their default texts are about a person: nothing to keep here
MOST, LEAST = 4096, 500                 # bytes of a text of a form; downloads of a template
NOW, *THEN = (datetime.datetime(*d, tzinfo=datetime.timezone.utc) for d in ((2026, 12, 30, 12), (2031, 7, 12, 3, 41, 26), (2033, 10, 3, 18, 7, 5)))     # (a Wednesday, a Saturday, a Monday)
ASKED = {}, {"enable_thinking": False}, {"enable_thinking": True}, {"thinking": False}, {"thinking": True}, *({"reasoning_effort": e} for e in ("none", "minimal", "low", "medium", "high", "xhigh"))


def user(t): return {"role": "user", "content": t}
def system(t): return {"role": "system", "content": t}
def said(t): return {"role": "assistant", "content": t}


def talks():
    from dnchat_check import TALKS
    return {name: m for name, m in TALKS.items() if name not in ct.ALONE}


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
    def __init__(self, source, now=NOW, bos=BOS, eos=EOS):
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

    def render(self, messages, begin=True, **more):
        if self.no_system and len(messages) > 1 and messages[0]["role"] == "system":       # system_message_not_supported of common/chat.cpp
            messages = [{**messages[1], "content": messages[0]["content"] + "\n" + messages[1]["content"]}, *messages[2:]]
        try:
            return self.program.render(messages=[Read(m, self.read) for m in json.loads(json.dumps(messages))], add_generation_prompt=begin, tools=None, **self.names, **more)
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


def form(source):
    """-> (the texts, the flags) of a template that is plain, or None."""
    from jinja2 import TemplateError
    try:
        t, *others = (Template(source, now) for now in (NOW, *THEN))
        f, trims = texts(t)
    except (ValueError, TypeError, IndexError, TemplateError):
        return None
    if any(len(s.encode()) > MOST or set(s) & {"\0", "\r"} for s in f.values()):
        return None
    several = [n for n, m in talks().items() if [x["role"] for x in m[:2]] == ["system"] * 2] if t.no_system else []
    want = {(n, k): w for n, m in talks().items() if n not in several for k, more in enumerate(ASKED) if (w := t.render(m, **more)) is not None}
    if any((n, 0) not in want for n in ct.NEEDED) or any(o.render(talks()[n]) != want[n, 0] for o in others for n in ct.NEEDED):
        return None
    if not (f["begin"] or f["user_end"]) or not (f["begin"] or f["answer_end"] or f["answer"]) or EOS in f["before"] + f["bare"][:1]:
        return None                     # (a prompt has at least one token)
    for g in splits(t, f):
        for way, later, end in ways(t, g):
            for none in (0, NONE):
                texts_, flags = {**g, "later": later, "later_end": end}, (trims & ~TRIM_LATER if way else trims) | way | none | (JOIN if t.no_system else 0)
                if all(w == written(talks()[n], texts_, flags) for (n, _), w in want.items()) and faithful(t, texts_, flags):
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
        g = dict(g)
        if next_ and head.endswith(next_):
            g.update(bare=less(head, next_), first=next_)
        if next_ and not t.no_system and f["system_user"].endswith(next_):
            g["system_end"] = less(f["system_user"], next_)
        yield g


def ways(t, f):
    """What a later system text may be: (flag, before it, behind it)."""
    out = between(t, [user("QoneQ"), system("QsayQ"), user("QtwoQ")], "QoneQ", "QsayQ", "QtwoQ")
    if out and out[1].startswith(f["user_end"]) and out[2].endswith(f["user"]):
        yield 0, out[1][len(f["user_end"]):], out[2][:len(out[2]) - len(f["user"])]
    yield AS_USER, "", ""
    yield DROP, "", ""


def faithful(t, f, flags):
    """Does nothing depend on what a text says, on its length or on how many there are?  Every literal of the template stands in the
    texts once, and is one, and so do the names of its two tokens; there are more messages than any number in it up to 1,000, and
    texts of more characters than any up to 131,072, of more words and lines than any up to 16,384."""
    words = literals(t)
    numbers = {int(v.replace("_", "")) for _, kind, v in t.program.environment.lex(t.source) if kind == "integer" and v.replace("_", "").isdigit()} - {0, 1}
    tries = []
    for w in [*words, BOS, EOS, " ".join(words), "7", "0", "-3", "1.5", "None", "a\tb"]:
        tries += [[system(f"a{w}b"), user(f"{w} c"), said(f"d {w}e"), user(f"f{w}")], [system(w), user(w), said(w), user("g")], [system("s"), user(f"{w}h{w}{w}"), said(f"i{w}{w}"), user(w)],
                  [user(w), said(w), user(w)], [user(f"a{w}b"), said(f"{w}c"), user(f"{w} d")]]
    for n in {40, *(k for n in numbers if n <= 1000 for k in (n, n + 1, n + 2, 2 * n + 2))}:
        turns = [said(f" a{k}\n") if k % 2 else user(f" q{k} ") for k in range(n)]
        tries += [turns, [system("s"), *turns]]
    for w in "", " ", "A", "Hi":
        tries += [[user("a"), said(w)], [user("a"), said(w), user("b")], [user(w)], [user("a"), system(w), user("b")], [user("a"), said("b"), user(w)], [system("s"), user(w), said("b"), user("c")]]
    for part, most in ("s", 1 << 17), ("s ", 1 << 14), ("s\n", 1 << 14):
        for n in {5000, *(n + k for n in numbers if n <= most for k in (1, 10))}:
            tries.append([system(part * n), user(part * n), said(part * n), user(part * n), system(part * n), user("r")])
            tries.append(tries[-1][:4])
    return all((want := t.render(talk)) is None or want == written(talk, f, flags) for talk in tries)


def written(messages, f, flags):
    """The prompt as src/zzplain.s writes it."""
    def say(text, bit): return text.strip() if flags & bit else text
    ms = [(m["role"], m["content"]) for m in messages if not (flags & NONE and m["role"] == "system" and not m["content"])]
    out, begins, close = f["before"], f["first"], ""
    if flags & JOIN:
        n = next((i for i, (role, _) in enumerate(ms) if role != "system"), len(ms))
        role, text = ms[n] if n < len(ms) else ("user", None)
        if n or ms:
            ms[:n + 1] = [(role, "\n".join([x for _, x in ms[:n]] + ([] if text is None else [text])))]
    if ms and ms[0][0] == "system":
        out += f["system"] + say(ms.pop(0)[1], TRIM_SYSTEM)
        begins, close = f["system_user"], f["system_end"]
    else:
        out += f["bare"]
    for role, text in ms:
        if role == "system" and flags & DROP:
            continue
        if role == "user" or role == "system" and flags & AS_USER:
            out += begins + say(text, TRIM_USER) + f["user_end"]
        elif role == "system":
            out += close + f["later"] + say(text, TRIM_LATER) + f["later_end"]
        else:
            out += close + f["answer"] + say(text, TRIM_ANSWER) + f["answer_end"]
        begins, close = f["user"], ""
    return out + close + f["begin"]


def key(raw):
    h = 0xcbf29ce484222325
    for c in raw:
        h = (h ^ c) * 0x100000001b3 & (1 << 64) - 1
    return h >> 16


def load():
    """-> {hash: ((texts, flags), downloads, name)}"""
    if not DATA.exists():
        return {}
    d = json.loads(DATA.read_text())
    return {int(k, 16): ((tuple(d["forms"][n][0]), d["forms"][n][1]), loads, name) for k, n, loads, name in d["templates"]}


def known_forms():
    return {int(k, 16) for k, _, _ in ct.ROW.findall(ct.TABLE.read_text())}


def table(files):
    known, others = load(), known_forms()
    all_ = ct.read(files)
    fresh = {t: sum(n for _, n in repos) for t, repos in all_.items() if len(t.encode()) <= ct.MOST and ct.key(t.encode()) not in others}
    fresh = [t for t, n in fresh.items() if n >= LEAST and key(t.encode()) not in SKIP]
    with concurrent.futures.ProcessPoolExecutor(8) as pool:
        for t, f in zip(fresh, pool.map(form, fresh, chunksize=4)):
            k = key(t.encode())
            assert f or k not in known, (max(all_[t], key=lambda r: r[1]), "the table has it, and it does not fit")
            if f:
                known[k] = f, sum(n for _, n in all_[t]), max(all_[t], key=lambda r: r[1])[0]
    from dnchat_check import FORMS, HEAVY, LONG, ROOMY
    for name, m in FORMS.items():
        if name.startswith("plain: "):
            f = form(m.template)
            assert f, name
            known.setdefault(key(m.template.encode()), (f, 0, f"tests/dnchat_check.py: {name[7:]}"))
    for source in LONG, HEAVY, ROOMY:
        assert (f := form(source))
        known[key(source.encode())] = f, 0, "tests/dnchat_check.py: long texts"
    forms = sorted({f for f, _, _ in known.values()})
    DATA.write_text("{\"forms\": [\n" + ",\n".join(json.dumps(f, ensure_ascii=False) for f in forms) + "\n], \"templates\": [\n"
                    + ",\n".join(json.dumps([f"{k:012x}", forms.index(f), n, name]) for k, (f, n, name) in sorted(known.items())) + "\n]}\n")
    assemble(forms, known)
    print(len(fresh), "templates looked at,", len(known), "in the table,", len(forms), "forms")


def assemble(forms, known):
    pool, at = [""], {}
    for f, _ in forms:
        pool += [s for s in f if s not in pool]
    n = 0
    for s in pool:
        at[s] = n
        n += len(s.encode()) + 1
    out = [f"# The plain chat templates (src/zzplain.s, D143), written by tools/plain_templates.py from tools/plain_templates.json:",
           f"# {len(known)} hashes of 48 bits, each with the number of its form; {len(forms)} forms, each the places of its {len(STRINGS)} texts and its flags;",
           "# and the texts.  A name is that of the most downloaded repository with the template, for those of 100,000 and more.", "pl_rows:"]
    for k, (f, n, name) in sorted(known.items()):       # (a sign in the middle of a line begins no comment on AArch64)
        out += [f"# {name}"] * (not n or n >= 100000) + [f"    .quad 0x{k:012x}{forms.index(f):04x}"]
    out += ["pl_rend:", "pl_forms:"] + ["    .long " + ", ".join(str(at[s]) for s in f) + f", {flags}" for f, flags in forms] + ["pl_texts:"]
    for s in pool:
        raw = s.encode()
        parts = [raw[i:i + 100] for i in range(0, len(raw), 100)] or [b""]
        out += [f'    .{"asciz" if i == len(parts) - 1 else "ascii"} "{"".join(chr(c) if 32 <= c < 127 and c not in (34, 92) else f"{chr(92)}{c:03o}" for c in p)}"' for i, p in enumerate(parts)]
    TABLE.write_text("\n".join(out) + "\n    .balign 8\n")


def prompt(t, form_, messages):
    """The prompt that the template t, with the names of its tokens, gives, or None.  Where it has no place for a system text, one alone is a question, and several at the beginning are joined."""
    f, flags = form_
    if not (flags & JOIN and all(x["role"] == "system" for x in messages[:2])):
        return t.render(messages)
    return written(messages, {k: s.replace(BOS, t.names["bos_token"]).replace(EOS, t.names["eos_token"]) for k, s in zip(STRINGS, f)}, flags)


def compare(job):
    """One template through the program: the prompt the server saves against jinja2's."""
    program, name, source, form_ = job
    import dnchat_check as D
    t = Template(source, bos=ct.BOS_TEXT, eos="</s>")
    m = D.model("llama", source, b"</s>", pre="llama-bpe", bos=False, context=8192)
    with tempfile.TemporaryDirectory() as folder:
        file = Path(folder) / "m.gguf"
        m.write(file)
        n, wrong = 0, []
        try:
            s = D.Server(program, file)
        except RuntimeError as e:
            return 0, [(name, str(e))]
        with s:
            for talk, messages in talks().items():
                want = prompt(t, form_, messages)
                if want is None:
                    continue
                status, _ = s.chat(messages, max_tokens=1)
                have = D.text_of(m, s.ids()).decode(errors="replace") if status == 200 else status
                n += 1
                if have != want:
                    wrong.append((name, talk, have, want))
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
