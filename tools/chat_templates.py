#!/usr/bin/env python3
"""The chat templates that `inferasm serve` knows for the architectures llama, qwen2, qwen3 and
qwen35 (docs/decisions.md, D113): the table src/zztpl.inc.

    python3 tools/chat_templates.py fetch FILE             collect the templates of public GGUF files
    python3 tools/chat_templates.py table FILE...          write src/zztpl.inc
    python3 tools/chat_templates.py add FILE...            the same, and keep what is in it
    python3 tools/chat_templates.py check PROGRAM FILE...  every one of them through the program

A template is a program in Jinja, and the engine has no interpreter for it: it writes three forms
itself.  `table` runs every template with jinja2 on the conversations of tests/dnchat_check.py, and
one whose prompts all are those of a form comes into the table: its hash, and what the form needs to
know.  The default system text of a ChatML template is left out of the hash, since that is what most
fine-tuned models change.  FILE is a JSON object {template: {"repos": [[name, downloads], ...]}}.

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
LLAMA3, THINK, BLANK, DATE, TODAY, BOS, EOS, PLAIN, HOLDS, CLOSED, OPENED = (1 << n for n in range(11))
SYSTEM, END = b"<|im_start|>system", b"<|im_end|>"
LONG, MUCH = 16, 4096                   # a default text of so many bytes is left out wherever it stands
MOST = 1 << 16                          # bytes of a template
TRIES = 64                              # marks that are looked at for a default text
BOS_TEXT = "<|begin_of_text|>"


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


def key(raw):
    """The hash of a template: FNV-1a without the lowest 16 bits, a byte 1 in the place of the default system text."""
    if where := default(raw):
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
    return re.sub(r"\\(.)", lambda m: "\n" if m[1] == "n" else m[1], text) if where[2] else text


# ---- the forms, as src/zzchat.s writes them ----

def text(m):
    return m["content"] if isinstance(m["content"], str) else ""


def chatml(messages, flags, system, think):
    out = f"<|im_start|>system\n{system}<|im_end|>\n" if system is not None and messages[0]["role"] != "system" else ""
    def given(t):                       # by a tool
        t = t.strip() if flags & OPENED else t
        return "<tool_response>" in t and "</tool_response>" in t if flags & HOLDS else t.startswith("<tool_response>") and t.endswith("</tool_response>")
    asked = [n for n, m in enumerate(messages) if m["role"] == "user" and not given(text(m))]
    last = asked[-1] if asked else len(messages) - 1
    for n, m in enumerate(messages):
        body = text(m).strip() if flags & OPENED else text(m)
        if flags & THINK and m["role"] == "assistant":
            reason = m.get("reasoning_content")
            if not isinstance(reason, str):
                reason = ""
                if "</think>" in body:
                    reason = body.split("</think>")[0].rstrip("\n").split("<think>")[-1].lstrip("\n")
                    body = body.split("</think>")[-1].lstrip("\n")
            if flags & OPENED:
                reason = reason.strip()
            if n > last and (flags & OPENED or n == len(messages) - 1 or (reason.strip() if flags & BLANK else reason)):
                body = "<think>\n" + reason.strip("\n") + "\n</think>\n\n" + body.lstrip("\n")
        out += f"<|im_start|>{m['role']}\n{body}<|im_end|>\n"
    if flags & OPENED and think:
        return out + "<|im_start|>assistant\n<think>\n"
    return out + "<|im_start|>assistant\n" + ("<think>\n\n</think>\n\n" if flags & THINK and not flags & PLAIN and (flags & CLOSED or not think) else "")


def llama3(messages, flags, day):
    def head(role):
        return f"<|start_header_id|>{role}<|end_header_id|>\n\n"
    out = ""
    if flags & DATE:
        out = head("system") + "Cutting Knowledge Date: December 2023\nToday Date: " + (day if flags & TODAY else "26 Jul 2024") + "\n\n"
        if messages[0]["role"] == "system":
            out += text(messages[0]).strip()
            messages = messages[1:]
        out += "<|eot_id|>"
    return out + "".join(head(m["role"]) + text(m).strip() + "<|eot_id|>" for m in messages) + head("assistant")


# ---- jinja2, as llama.cpp and transformers set it up ----

class Generation(jinja2.ext.Extension):
    tags = {"generation"}

    def parse(self, parser):
        next(parser.stream)
        return parser.parse_statements(["name:endgeneration"], drop_needle=True)


def environment(now):
    e = ImmutableSandboxedEnvironment(trim_blocks=True, lstrip_blocks=True, extensions=["jinja2.ext.loopcontrols", Generation])
    e.filters["tojson"] = lambda x, indent=None, **_: json.dumps(x, ensure_ascii=False, indent=indent)

    def refuse(message):
        raise jinja2.TemplateError(message)
    e.globals |= {"raise_exception": refuse, "strftime_now": now.strftime}
    return e


def talks():
    sys.path[:0] = [str(ROOT / "tests")]
    from dnchat_check import TALKS
    return TALKS


def prompts(template, end, bos=BOS_TEXT):
    """-> {(talk, enable_thinking): the prompt, None where the template refuses the talk}, or None when it is no template."""
    now = datetime.datetime.now(datetime.timezone.utc)
    try:
        t = environment(now).from_string(template)
    except Exception:
        return None
    out = {}
    for think in (None, False, True):
        for name, messages in talks().items():
            try:
                out[name, think] = t.render(messages=json.loads(json.dumps(messages)), add_generation_prompt=True, bos_token=bos,
                                            eos_token=end, tools=None, **({} if think is None else {"enable_thinking": think}))
            except Exception:
                out[name, think] = None
    return out


NEEDED = ("one question", "a system text", "several turns")     # (no system text is what some refuse, and then the server is let off)


def flags_of(template):
    """-> (the flags with which every prompt is the form's, or None, how many differed at the best)."""
    form, end = (0, "<|im_end|>") if "<|im_start|>" in template else (LLAMA3, "<|eot_id|>")
    want = prompts(template, end)
    if want is None or any(want[name, None] is None for name in NEEDED if name != "a system text"):
        return None, None
    day = datetime.datetime.now(datetime.timezone.utc).strftime("%d %b %Y")
    system = None if form else said(template.encode())
    best = None
    for flags in ([LLAMA3, LLAMA3 | DATE, LLAMA3 | DATE | TODAY] if form else [0, THINK | OPENED, *(THINK | a | b | c for a in (0, PLAIN, CLOSED) for b in (0, BLANK) for c in (0, HOLDS))]):
        for bos in (0, BOS):
            wrong = [k for k, w in want.items() if w is not None and w != (BOS_TEXT if bos else "") + (
                llama3(talks()[k[0]], flags, day) if form else chatml(talks()[k[0]], flags, system, bool(k[1])))]
            # Without enable_thinking said the server closes the reasoning, as with the big model: another prompt than the template's.
            if flags & THINK and not flags & (PLAIN | CLOSED):
                wrong = [k for k in wrong if k[1] is not None]
            if not wrong:
                other = prompts(template, "<|other|>")
                first = prompts(template, end, "<|first|>")     # bos_token, and not its text
                if any(w is not None and first[k] != ("<|first|>" + w[len(BOS_TEXT):] if bos else w) for k, w in want.items()):
                    return None, []
                return flags | bos | (EOS if other != want else 0), 0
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
            if g.get("architecture") in ("llama", "qwen2", "qwen3", "qwen35") and g.get("chat_template"):
                out.setdefault(g["chat_template"], {"repos": []})["repos"].append([row["id"], row.get("downloads", 0)])
        more = re.search(r'<([^>]+)>; rel="next"', link)
        if not more:
            break
        url = more[1]
    Path(path).write_text(json.dumps(out))
    print(f"{len(out)} templates of {seen} repositories")


def table(files, keep=False):
    from dnchat_check import FORMS, TRIED, UNTRIED
    known, lines = {}, []
    if keep:                            # (a name in the table says that it is one of those with 100,000)
        for x, name in re.findall(r"\.quad 0x([0-9a-f]{16})(?:  # (.*))?", TABLE.read_text()):
            known[int(x, 16) >> 16] = int(x, 16) & 0xffff, 100000 * bool(name), name
    for name, t in [*((name, m.template) for name, m in FORMS.items()), ("63 marks", TRIED), ("64 marks", UNTRIED)]:
        flags, _ = flags_of(t)
        assert flags is not None, name
        known[key(t.encode())] = flags, 0, f"tests/dnchat_check.py: {name}"
    counts = collections.Counter()
    for t, repos in read(files).items():
        flags, _ = flags_of(t) if len(t.encode()) <= MOST else (None, None)
        counts["fits" if flags is not None else "does not"] += 1
        if flags is None:
            continue
        k, (name, _) = key(t.encode()), max(repos, key=lambda r: r[1])
        was = known.get(k)
        assert was is None or was[0] == flags, (name, was, flags)
        known[k] = flags, sum(r[1] for r in repos) + (was[1] if was else 0), was[2] if was else name
    for k, (flags, loads, name) in sorted(known.items()):
        lines.append(f"    .quad 0x{k:012x}{flags:04x}" + (f"  # {name}" if loads >= 100000 or name.startswith("tests/") else ""))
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
    end = "<|eot_id|>" if flags & LLAMA3 else "<|im_end|>"
    m = D.model("llama", template, end.encode(), pre="llama-bpe" if flags & LLAMA3 else "qwen2", bos=False)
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
                if want is None or flags & THINK and not flags & (PLAIN | CLOSED) and think is None:
                    continue
                status, _ = s.chat(talks()[name], max_tokens=1, **({} if think is None else {"enable_thinking": think}))
                have = D.text_of(m, s.ids()).decode(errors="replace") if status == 200 else status
                n += 1
                if have != want:
                    wrong.append((path, name, think, have, want))
                elif name == "one question" and not think and s.ids() != D.pieces(program, file, want):
                    wrong.append((path, name, "other tokens", s.ids(), want))
        return n, wrong


def check(program, files):
    known = {int(x, 16) >> 16: int(x, 16) & 0xffff for x in re.findall(r"\.quad 0x([0-9a-f]{16})", TABLE.read_text())}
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
    elif what in ("table", "add") and rest:
        table(rest, what == "add")
    elif what == "check" and len(rest) > 1:
        sys.exit(check(rest[0], rest[1:]))
    else:
        sys.exit(__doc__)
