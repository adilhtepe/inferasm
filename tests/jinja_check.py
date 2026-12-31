#!/usr/bin/env python3
"""T-JINJA: the interpreter for chat templates (src/zzzjread.s, src/zzzjwalk.s) by the command
`inferasm template`, against jinja2 as llama.cpp and transformers set it up.

- Small templates, one or more for every statement, operator, filter, test, method and
  function: the same text, and refused where jinja2 refuses.
- Random programs of all of them: the same.
- The templates of T-DNCHAT and T-DNTOOL with their conversations and tools: the same.
- Which bytes of a prompt are the client's: every character of the client's is replaced by
  one of a range nobody else uses, so the text itself says where it came from.
- What the reader refuses, with the line; templates that are cut or changed at random: read
  or refused, never a crash.
- A template that never comes to an end, one that calls itself, one that makes ever longer
  texts: refused, and the request behind it is answered.
No model needed.  Needs jinja2 (and what T-DNCHAT needs, whose conversations it takes).

Usage: jinja_check.py <inferasm> [seed]
"""
import datetime
import json
import os
import random
import re
import subprocess
import sys
import tempfile
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

sys.path[:0] = [str(Path(__file__).resolve().parent), str(Path(__file__).resolve().parent.parent / "tools")]
import chat_templates as ct
import dnchat_check
import dntool_check

SLOW = float(os.environ.get("CHECK_SLOW", 1))
UTC = datetime.timezone.utc


def run(program, template, requests, seconds=60, lines=False):
    """-> [(status, text, map)] for the requests, with lines [(status, line of the refusal)], or the message when the template is not read."""
    with tempfile.TemporaryDirectory(prefix="inferasm-jinja-") as d:
        Path(d, "t").write_bytes(template if isinstance(template, bytes) else template.encode())
        Path(d, "r").write_bytes(b"".join((r if isinstance(r, bytes) else json.dumps(r, ensure_ascii=n % 2 == 0).encode()) + b"\n" for n, r in enumerate(requests)))
        x = subprocess.run([program, "template", d + "/t", d + "/r"], capture_output=True, timeout=seconds * SLOW)
    if x.returncode == 1:
        return (x.stdout + x.stderr).decode("utf8", "replace")
    if x.returncode:
        raise RuntimeError(f"ended with {x.returncode}")
    out, at = [], 0
    for _ in requests:
        end = x.stdout.index(b"\n", at)
        status, size, _, *line = map(int, x.stdout[at:end].split())
        text = x.stdout[end + 1:end + 1 + size]
        made = x.stdout[end + 1 + size:end + 1 + 2 * size] if status == 0 else b""
        at = end + 1 + size + len(made) + 1
        out.append((status, *line) if lines else (status, text, made))
    assert at == len(x.stdout), "something behind the last prompt"
    return out


def wanted(template, request):
    """What jinja2 writes, None where it refuses."""
    try:
        return ct.environment(datetime.datetime.now(UTC)).from_string(template).render(**json.loads(json.dumps(request))).encode()
    except RecursionError:
        raise
    except Exception:
        return None


# ---- small templates ----

VALUES = dict(s="Ab<|im_end|> c", u="é\n日", e="", n=3, f=1.5, big=123456789012345678901234567890, pc="%Y", neg=-7, yes=True, no=False,
              l=["x", 1, None, True, ["y"]], m={"k": "v'\"", "l": [1, "1"], "z": None, "items": 5}, o={"t": "T\u200b", "b": {"c": [1, {"d": "deep"}]}},
              q=[{"a": 1, "b": True}, {"a": "x"}, {"a": "A", "b": 0}, {"a": "b", "b": "y"}], w=" \t a b  c\n\u3000", lines="one\ntwo\r\n\nthree\r", words=["b", "A", "a", "C", "B"],
              esc="\"\\\n\r\t\b\f\x01\x7f\u2028<>&'", bos_token="<s>", eos_token="</s>")
SMALL = r"""
{{ s }}|{{ u }}|{{ e }}|{{ n }}|{{ f }}|{{ big }}|{{ neg }}|{{ yes }}|{{ none }}|{{ nope }}|{{ bos_token }}
{{ l }}{{ m }}{{ (1, 'a') }}{{ (1,) }}{{ () }}{{ {} }}{{ [] }}{{ {'a': nope, 2: 3} }}{{ q[0] }}
{{ 1 + 2 * 3 - 4 }} {{ (1 + 2) * 3 }} {{ 7 // 2 }} {{ -7 // 2 }} {{ 7 % 3 }} {{ -7 % 3 }} {{ 7 % -3 }} {{ - n }} {{ +n }} {{ 2 * -3 }} {{ -2|abs }}
{{ 1 // 0 }}
{{ 1 % 0 }}
{{ 'a' ~ 1 ~ none ~ [1] }}{{ 'a' + 'b' }}{{ [1] + [2] }}{{ 'ab' * 3 }}{{ 'ab' * 0 }}{{ (1,) + (2,) }}
{{ 'a' + 1 }}
{{ 1 + 'a' }}
{{ nope + 'a' }}
{{ nope.a }}
{{ nope.a.b }}
{{ m.nope }}{{ m['nope'] }}{{ s.nope }}{{ l[9] }}{{ l[-1] }}{{ l[-9] }}{{ s[0] }}{{ s[-1] }}{{ s[99] }}
{{ m.nope.b }}
{{ m.k }}{{ m['l'][1] }}{{ o.b.c[1].d }}{{ m['items'] }}{{ l.0 }}{{ m.l.1 }}{{ s.0 }}{{ l.9 }}
{{ s[1:] }}|{{ s[:2] }}|{{ s[-3:] }}|{{ s[::-1] }}|{{ s[1:9:2] }}|{{ s[9:1:-2] }}|{{ u[1:] }}|{{ l[1:3] }}|{{ l[::-1] }}|{{ s[5:2] }}|{{ s[:] }}
{{ 1 < 2 }}{{ 1 < 2 < 3 }}{{ 1 < 2 > 3 }}{{ 2 >= 2 }}{{ 'a' < 'b' }}{{ 'ab' > 'b' }}{{ 1 == 1.0 }}{{ 1 == true }}{{ 'a' != 'b' }}{{ [1] == [1] }}{{ m == m }}{{ {'a': 1, 'b': 2} == {'b': 2, 'a': 1} }}{{ (1,) == [1] }}{{ none == none }}
{{ 1 < 'a' }}
{{ none < 1 }}
{{ 'a' in 'abc' }}{{ '' in 'abc' }}{{ 1 in l }}{{ 'k' in m }}{{ 'v' in m }}{{ 'z' not in m }}{{ [1] in [[1]] }}{{ 'a' in nope }}
{{ 1 in 'abc' }}
{{ 1 in 5 }}
{{ not 1 }}{{ not '' }}{{ 1 and 2 }}{{ 0 and nope.x.y }}{{ 0 or 'x' }}{{ '' or [] or 0 }}{{ not 1 == 2 }}{{ (true and false) or none }}
{{ 1 if 2 else 3 }}{{ 1 if 0 else 3 }}{{ 1 if 0 }}{{ 'a' if 1 else 'b' if 0 else 'c' }}{{ ('a' if 0 else 'b') ~ 'c' }}
{% if n == 3 %}three{% elif n == 4 %}four{% else %}none{% endif %}{% if e %}x{% endif %}{% if l %}l{% endif %}{% if m %}m{% endif %}{% if 0.0 %}f{% endif %}{% if f %}F{% endif %}
{% for i in l %}{{ loop.index }}{{ loop.index0 }}{{ loop.revindex }}{{ loop.revindex0 }}{{ loop.first }}{{ loop.last }}{{ loop.length }}{{ loop.previtem }}{{ loop.nextitem }}{{ i }};{% endfor %}{{ i }}
{% for i in [] %}x{% else %}empty{% endfor %}{% for i in nope %}x{% else %}empty{% endfor %}{% for a, b in [(1, 2), (3, 4)] %}{{ a ~ b }}{% endfor %}{% for k in m %}{{ k }}{% endfor %}{% for c in u %}[{{ c }}]{% endfor %}
{% for i in range(9) if i % 2 %}{{ i }}{{ loop.length }}{% endfor %}{% for i in range(9) %}{% if i == 2 %}{% continue %}{% endif %}{% if i == 5 %}{% break %}{% endif %}{{ i }}{% endfor %}
{% for i in [1, 2] %}{% continue %}{% else %}else{% endfor %}{% for i in [1, 2] %}{% break %}{% else %}else{% endfor %}{% for i in [1, 2] %}{% if i == 2 %}{% break %}{% endif %}{% else %}else{% endfor %}
{% for i in 5 %}{% endfor %}
{% for a, b in [(1, 2, 3)] %}{% endfor %}
{% for k, v in m|items %}{{ k }}={{ v }};{% endfor %}{% for k, v in m.items() %}{{ k }}={{ v }};{% endfor %}
{% for i in [1, 2] %}{% for j in [3, 4] %}{{ loop.index ~ i ~ j }}{% endfor %}{{ loop.index }}{% endfor %}
{% set a = 1 %}{{ a }}{% set a, b = 2, 3 %}{{ a }}{{ b }}{% set a %} text {{ b }}{% endset %}[{{ a }}]{% set a | trim | upper %} text {{ b }}{% endset %}[{{ a }}]{% for i in [1] %}{% set a = 9 %}{{ a }}{% endfor %}{{ a }}{% if 1 %}{% set a = 8 %}{% endif %}{{ a }}
{% set ns = namespace(a=1, b='x') %}{% for i in [1, 2] %}{% set ns.a = ns.a + i %}{% endfor %}{{ ns.a }}{{ ns.b }}{{ ns.c }}{% set ns.c = [1] %}{{ ns.c }}{{ ns['a'] }}
{% set n.a = 1 %}
{% set ns = namespace({'a': 5}, b=6) %}{{ ns.a }}{{ ns.b }}{{ dict(a=1, b=2) }}{{ dict([('a', 1), (2, 3)]) }}{{ dict({'a': 1}, b=3) }}
{% macro f(a, b='d', c=n) %}<{{ a }}{{ b }}{{ c }}>{% endmacro %}{{ f(1) }}{{ f(1, 2) }}{{ f(1, c=3) }}{{ f() }}{{ f(b=1, a=2) }}{% set x = f('q') %}{{ x|length }}{{ f(f(1)) }}
{% macro f(a) %}{% if a > 0 %}{{ a }}{{ f(a - 1) }}{% endif %}{% endmacro %}{{ f(5) }}
{% macro f(a) %}{% endmacro %}{{ f(1, 2) }}
{% macro f(a) %}{% endmacro %}{{ f(b=2) }}
{{ s() }}
{% filter upper %}a{{ s }}{% endfilter %}{% filter replace('a', 'b') %}aba{% endfilter %}{% filter trim %}  x {% endfilter %}|
{% generation %}g{{ n }}{% endgeneration %}
{# a comment {{ n }} #}{#- another -#}   {{ n }}   {{- n -}}   x {%- if 1 -%}   y   {%- endif -%}   z{{+ n }}
{{ range(3)|list }}{{ range(1, 4)|list }}{{ range(5, 0, -2)|list }}{{ range(3, 1)|list }}{{ range(0)|list }}
{{ raise_exception('No: ' + s) }}
{{ strftime_now('%Y-%m-%d') }}{{ strftime_now('%d %b %Y') }}{{ strftime_now('%B %d, %Y') }}{{ strftime_now('100%%') }}
{{ w|trim }}|{{ s|trim('Ac') }}|{{ n|trim }}|{{ s|upper }}|{{ s|lower }}|{{ 'aB cD'|capitalize }}|{{ "it's a-b c"|title }}|{{ n|string }}|{{ m|string }}|{{ s|length }}|{{ u|length }}|{{ l|length }}|{{ m|length }}|{{ nope|length }}
{{ n|length }}
{{ 'straße ÇĞİıÖŞÜ éàœ ŸΑΣς ЖяЁ'|upper }}|{{ 'straße ÇĞİıÖŞÜ ÉÀŒ ŸΑΔ ЖЯЁ'|lower }}|{{ 'ßa'|capitalize }}
{{ l|join }}{{ words|join(', ') }}{{ words|join(n) }}{{ q|join('-', attribute='a') }}{{ q|map(attribute='a')|join('+') }}{{ 'abc'|join('.') }}
{{ nope|default('d') }}{{ e|default('d') }}{{ e|default('d', true) }}{{ none|default('d') }}{{ none|default('d', true) }}{{ nope|default }}{{ e|default('d', boolean=true) }}{{ n|default('d', true) }}{{ nope|d('x') }}
{{ 'abc'|list }}{{ m|list }}{{ nope|list }}{{ (1, 2)|list }}{{ m|items|list }}{{ nope|items|list }}{{ m.keys()|list }}{{ {'a': 1}.values()|list }}
{{ s|replace('A', 'x') }}{{ 'aaa'|replace('a', 'b', 2) }}{{ 'aaa'|replace('', '-') }}{{ 'aaa'|replace('a', '') }}{{ n|replace('3', '4') }}{{ s|safe }}
{{ q|selectattr('b')|list }}{{ q|selectattr('a', 'equalto', 'x')|list }}{{ q|selectattr('a', 'eq', 1)|list }}{{ q|rejectattr('b')|list }}{{ q|rejectattr('a', 'in', ['x', 1])|list }}{{ q|selectattr('b', 'defined')|list }}{{ q|selectattr('a', 'string')|list|length }}
{{ l|select|list }}{{ l|reject|list }}{{ l|select('string')|list }}{{ l|reject('none')|list }}{{ [1, 2, 3]|select('gt', 1)|list }}{{ [1, 2, 3]|select('odd')|list }}{{ none|selectattr('a')|list }}
{{ q|map(attribute='b')|list }}{{ q|map(attribute='b', default='?')|list }}{{ words|map('upper')|list }}{{ words|map('replace', 'a', 'z')|list }}{{ [o]|map(attribute='b.c')|list }}{{ [[1, 2]]|map(attribute=1)|list }}{{ [' a ']|map('trim')|list }}
{{ words|first }}{{ words|last }}{{ []|first }}{{ 'abc'|first }}{{ 'abc'|last }}{{ words|sort }}{{ words|sort(reverse=true) }}{{ q[1:]|sort(attribute='a') }}{{ [3, 1, 2]|sort }}{{ words|unique|list }}{{ [3, 1, 2]|min }}{{ [3, 1, 2]|max }}{{ words|min }}{{ words|max }}{{ []|min }}
{{ [1, 'a']|sort }}
{{ '12'|int }}{{ ' -5 '|int }}{{ 'x'|int }}{{ 'x'|int(7) }}{{ f|int }}{{ '3.7'|int }}{{ none|int }}{{ true|int }}{{ '+4'|int }}{{ -3|abs }}{{ [1, 2]|reverse|list }}{{ 'abc'|reverse }}
{{ m|tojson }}{{ s|tojson }}{{ u|tojson }}{{ u|tojson(ensure_ascii=true) }}{{ '😀'|tojson(ensure_ascii=true) }}{{ esc|tojson }}{{ f|tojson }}{{ big|tojson }}{{ (1, 'a')|tojson }}{{ none|tojson }}{{ true|tojson }}
{{ m|tojson(indent=2) }}{{ []|tojson(indent=2) }}{{ {}|tojson(indent=2) }}{{ o|tojson(indent=4) }}{{ m|tojson(separators=(',', ':')) }}{{ {'b': 1, 'a': 2}|tojson(sort_keys=true) }}{{ {1: 2}|tojson }}{{ m|tojson(indent=none) }}
{{ nope|tojson }}
{{ [nope]|tojson }}
{{ esc }}{{ [esc] }}{{ ["it's"] }}{{ ['a"b'] }}{{ ['a"b\'c'] }}{{ ['\u200b\xa0é\t\x01'] }}
{{ n is defined }}{{ nope is defined }}{{ nope is undefined }}{{ none is none }}{{ n is none }}{{ s is string }}{{ n is string }}{{ m is mapping }}{{ l is mapping }}{{ l is iterable }}{{ s is iterable }}{{ n is iterable }}{{ l is sequence }}{{ m is sequence }}
{{ n is number }}{{ true is number }}{{ f is number }}{{ s is number }}{{ n is integer }}{{ f is integer }}{{ f is float }}{{ true is boolean }}{{ n is boolean }}{{ true is true }}{{ 1 is true }}{{ false is false }}{{ n is odd }}{{ n is even }}{{ range is callable }}{{ s is callable }}
{{ n is eq 3 }}{{ n is equalto(3) }}{{ n is ne 3 }}{{ n is in [1, 3] }}{{ n is not in [1, 3] }}{{ n is not none }}{{ not n is none }}{{ n is gt 2 }}{{ n is lt 2 }}{{ n is ge 3 }}{{ n is le 3 }}{{ s is not defined or n is defined }}
{{ w.strip() }}|{{ w.lstrip() }}|{{ w.rstrip() }}|{{ s.strip('Ac') }}|{{ s.lstrip('A') }}|{{ s.rstrip('c ') }}|{{ s.startswith('Ab') }}{{ s.startswith(('x', 'A')) }}{{ s.endswith('c') }}{{ s.endswith('x') }}{{ ''.startswith('') }}
{{ 'a,b,,c'.split(',') }}{{ 'a,b,,c'.split(',', 1) }}{{ w.split() }}{{ w.split(none, 1) }}{{ ''.split() }}{{ ''.split(',') }}{{ 'a</think>b'.split('</think>')[-1] }}{{ lines.splitlines() }}{{ ''.splitlines() }}
{{ s.split('') }}
{{ 'aXbX'.replace('X', '-') }}{{ 'aXbX'.replace('X', '-', 1) }}{{ s.upper() }}{{ s.lower() }}{{ 'aB'.capitalize() }}{{ 'a b'.title() }}{{ 'abcab'.index('b') }}{{ 'ababa'.count('ab') }}{{ 'aaa'.count('') }}{{ [1, 2, 1].count(1) }}{{ [1, 2].index(2) }}{{ ', '.join(words) }}
{{ 'abc'.index('z') }}
{{ [1].index(2) }}
{{ m.get('k') }}{{ m.get('nope') }}{{ m.get('nope', 'd') }}{{ m.get('z', 'd') }}
{{ s.get('k') }}
{{ l.append(1) }}
{{ m.update({'a': 1}) }}
{{ 'a' 'b' "c" }}{{ 'a\nb\t\\\'\"\x41\u00e9\101\q' }}{{ "it's" }}{{ 1000 }}
{{ 1.5 }}{{ 1e3|int }}{{ [1, 2,] }}{{ {'a': 1,} }}{{ (1, 2,) }}{{ (n) }}
{{ l|first|upper ~ n|string|length }}{{ -n|abs }}{{ n * 2|abs }}{{ not n is odd }}{{ (s|lower).upper() }}{{ (l + [2])|length }}{{ s|trim|length > 3 and n == 3 }}
{% for i in [1, 2, 3] %}{% set x %}a{{ i }}{% if i == 2 %}{% break %}{% endif %}{% endset %}[{{ x }}]{% endfor %}|{{ x }}
{% for i in [1, 2, 3] %}{% filter upper %}a{{ i }}{% if i == 2 %}{% continue %}{% endif %}b{% endfilter %}{% endfor %}|
{% for i in [1, 2] %}{% for j in [1, 2] %}{% set x %}{% break %}{% endset %}{% endfor %}{{ i }}{% endfor %}
{% if q|selectattr('nope') %}yes{% endif %}{% if []|map('upper') %}yes{% endif %}{% if []|unique %}yes{% endif %}{% if []|reverse %}yes{% endif %}{% if {}|items %}yes{% endif %}{% if []|select|list %}no{% endif %}
{% set g = [1, 2, 3]|select %}{{ g|list }}{{ g|list }}{% if g %}still{% endif %}
{% set g = [1, 2, 3]|select %}{{ g|first }}{{ g|first }}{{ g|list }}
{% set g = [1, 2, 3]|select %}{% for i in g %}{{ i }}{% endfor %}{% for i in g %}{{ i }}{% else %}empty{% endfor %}
{{ [1, 2]|select|length }}
{{ [1, 2]|select|last }}
{{ [1, 2]|map('string')|tojson }}
{{ ([1, 2]|select)[0] }}{{ ([1, 2]|select).a }}
{{ ([1, 2]|select) is iterable }}{{ ([1, 2]|select) is sequence }}{{ ([1, 2]|select) is defined }}{{ 2 in [1, 2]|select }}{{ [1, 2]|select|reverse|list }}{{ [2, 1]|select|sort }}{{ [1, 2]|select|join('-') }}{{ [1, 2]|select|max }}
{{ dict([['a', 1]]|select) }}{{ dict((('a', 1), ('b', 2))) }}
{{ [(1, 2), (1, 2), (1, (3, 'a'))]|unique|list }}{{ [1, 1.0, true]|unique|list|length }}
{{ [[1], [1]]|unique|list }}
{{ [(1, [2])]|unique|list }}
{{ {(1, 2): 3} }}{{ {1: 'a', true: 'b'} }}{{ {1: 'a', 1.0: 'b'} }}
{{ {[1]: 2} }}
{{ [1] in {} }}
{{ m.get([1]) }}
{{ namespace(a=1) is defined }}{{ [namespace(a=1)]|length }}
{% macro f(a) %}{{ varargs }}{{ kwargs }}{% endmacro %}{{ f(1) }}
{% macro f(a, varargs=5) %}{{ varargs }}{% endmacro %}{{ f(1) }}
{% macro f(a) %}{% endmacro %}{{ [f]|length }}
{% for i in [1, 2] %}{{ loop.depth }}{{ loop.depth0 }}{% for j in [1] %}{{ loop.depth }}{{ loop.depth0 }}{% endfor %}{% endfor %}
{% for i in [1] %}{{ loop is iterable }}{{ loop is sequence }}{% endfor %}
{{ range(1, stop=3)|list }}
{{ range() }}
{{ range(1, 2, 3, 4) }}
{{ dict(1, 2) }}
{{ namespace(1, 2) }}
{{ raise_exception(message='x') }}
{{ strftime_now(format='%Y') }}
{{ strftime_now() }}
{{ raise_exception() }}
{{ 1 is sameas 1 }}{{ 1 is sameas true }}{{ none is sameas none }}{{ true is sameas true }}{{ 'a' is sameas 'b' }}
{{ '0x1F'|int }}{{ '1 2'|int }}{{ '+-1'|int }}{{ '- 1'|int }}{{ '.5'|int }}{{ '.'|int }}{{ '5.'|int }}{{ '-.5'|int }}{{ '1.2.3'|int }}{{ '007'|int }}{{ '-0'|int }}{{ '--1'|int }}{{ '1e'|int }}{{ 'e1'|int }}{{ '1.x'|int }}{{ ''|int }}{{ '-'|int }}{{ '+'|int }}{{ '1_'|int }}{{ '_1'|int }}
{{ f|int }}{{ 2.9|int }}{{ 1e3|int }}{{ 1.5e2|int }}{{ 0.0|int }}{{ '\t7\n'|int }}
{{ 'a\x0bb\x0cc\x1cd\x1de\x1ef\x85g\u2028h\u2029i\r\nj\n\rk'.splitlines() }}
{{ 'ơư ǎ ș ț Ǆ ȧ ơƯ'|upper }}{{ 'ƠƯ Ǎ Ș Ț Ȧ'|lower }}{{ 'ἀ ἁ'|upper }}{{ 'ἈἘἨ'|lower }}
{{ 'aʼb ªb ºc ßd éf 1a 日a'.title() }}{{ 'ħello'.title() }}
{{ '\x7f\x1f~'|tojson(ensure_ascii=true) }}{{ '\x7f\x1f~'|tojson }}
{{ ['\u0600\u061c\u06dd\u070f\u08e2\u180e\ufff9\ufeff\U0001d173\U000e0001\ue000\U0010ffff'] }}{{ ['\xad\u2028\u3000 '] }}
{{ 100 * 100 * 100 * 1000000 }}{{ -5 // 3 }}{{ 0 * -1 }}{{ 4611686018427387 * 1000 + 903 }}{{ -(4611686018427387 * 1000 + 903) - 1 }}
{{ [1, 2, 3][::100000000000000000] }}{{ [1, 2, 3][::-100000000000000000] }}{{ 'abc'[100000000000000000:] }}{{ 'abc'[-100000000000000000:] }}
{{ [1, 2][::0] }}
{{ [3, 1][n:]|first }}{{ (1, 2, 3)[1:] }}{{ (1, 2)|reverse|list }}{{ 'a.b'|replace('.', '') }}
{{ m == o }}{{ [1, [2, (3,)]] == [1, [2, (3,)]] }}{{ {'a': [1]} == {'a': [1]} }}{{ {'a': 1} == {'b': 1} }}
{{ 1_000 }}{{ 1_0.5 }}{{ 1.0 == 1 }}{{ 1.5 > 1 }}{{ [1.5, 0.5, 1]|sort }}{{ [1.5, 0.5]|max }}{{ 0.0 or 'zero' }}{{ 1e-400 or 'zero' }}
{{ s.items }}{{ m.items is callable }}{{ m.nope is callable }}
{{ [1, 2, 3]|select('nope')|list }}
{{ words|map('nope')|list }}
{{ words|map('replace', 'a')|list }}
{{ [1]|select('gt')|list }}
{{ f(1) if f is callable else 'no' }}
{{ [none, 1]|map('default', 'x')|list }}{{ [none, 1]|map('default', 'x', true)|list }}
{{ '%'|string ~ '%%' }}{{ s|string|string }}{{ [1, 2]|string|length }}
{{ loop }}{{ varargs }}
{% for x in [1, 2, 3] if x != 2 %}{{ loop.index }}{{ x }}{{ loop.last }}{% endfor %}{% for a in 'ab' %}{{ loop.previtem is defined }}{% endfor %}
""".strip("\n").split("\n")
# What stands around the tags of whole lines.
LAYOUT = "a\n  {% if n %}\n  b\n  {% endif %}\nc {% if n %}\nd{% endif %} \n\n\t{# x #}\n e\n{{ n }}\n\n  {%- if n %}\n\nf\n{%- endif -%}\n\n g {%+ if n %}h{% endif +%}\n  {%+ if n %}i{% endif %}\n"
SMALL += [LAYOUT, LAYOUT.replace("\n", "\r\n"), LAYOUT + "\n", "\n", " ", "x\n", "x\n\n", "{{ n }}\n"]
# White space of Unicode beside a tag; a namespace of a map whose keys are no texts; what is left of a generator; arguments.
SMALL += ["a\u00a0{%- if true %}\u3000{%- endif -%}\u3000b\x1c{{- n -}}\u2028\x0b\u00e9{{- n }}\u00a0", "\u3000 {% if n %}a\n\u2003{% endif %}\u2003{{ n }}\n\u00e9{% if n %}{% endif %}", "\u3000{%- if n %}{% endif -%}\u3000", "{#- a -#}\u00a0{{ n }}",
          "{% set ns = namespace({n: 1, 'a': 2, (1, 2): 3, none: 4}) %}{{ ns.a }}", "{{ namespace(dict([(n, 1), ('a', 2)])).a }}", "{% set ns = namespace({n: 1}) %}[{{ ns.a }}]",
          "{% set g = [1, 2, 3]|select %}{{ 2 in g }}{{ g|list }}", "{% set g = [1, 2, 3]|select %}{{ 4 in g }}{{ g|list }}", "{% set g = [1, 2, 3]|select %}{{ 3 in g }}{{ 1 in g }}{{ g|list }}",
          "{{ ','.join([1, 2]) }}", "{{ ','.join(['a', none]) }}", "{{ ','.join(['a', 'b']) }}{{ [1, 2]|join(',') }}", "{% filter length %}abc{% endfilter %}", "{% set x|length %}abc{% endset %}{{ x + 1 }}",
          "{% macro m(a) %}{{ a }}{% endmacro %}{{ m(1, a=2) }}", "{% macro m(a, b) %}{{ a }}{{ b }}{% endmacro %}{{ m(1, b=2) }}{{ m(b=1, a=2) }}", "{% macro m(varargs, kwargs) %}{{ varargs }}{{ kwargs }}{% endmacro %}{{ m(1, 2) }}",
          "{{ m|tojson(indent=1000)|length }}", "{% set e = nope|default %}{{ 'a' in e }}{{ e in 'a' }}{{ e.split('a') }}{{ e.split() }}{{ e.replace('a', 'b') }}{{ e|replace('a', 'b') }}{{ e.count('a') }}{{ e.splitlines() }}{{ e|trim }}{{ e.lstrip('a') }}{{ e|length }}{{ e[::-1] }}{{ e|upper }}{{ e.title() }}{{ [e, e|join]|unique|list }}|",
          "{{ '\u00e9'|int }}{{ '1\u00e9'|int(5) }}{{ '\u4e16'|int(6) }}{{ '\U0001f30a'|int(8) }}{{ '7.\u00e9'|int(9) }}{{ '\u066a'|int }}{{ '\u065f'|int }}{{ '\u066b1'|int }}", "{{ '@AZ[`az{\u00e9\u0561\u0531'|upper }}{{ '@AZ[`az{\u00c9\u0531'|lower }}{{ '@aZ `bZ {c'|title }}{{ 'ABc dE1Fg \u00c9\u00c9'.title() }}", "{{ s.endswith(('', 'a')) }}{{ 'a'.startswith(('abc', 'b')) }}"]

# ---- what the reader refuses: the template, the line, a word of the message ----

BROKEN = [("a\n{{ n", 2, "not closed"), ("{% if n %}", 1, "block"), ("{% if n %}\n{% endfor %}", 2, "block"), ("\n\n{{ n | nofilter }}", 3, "filter"), ("{{ n is notest }}", 1, "test"),
          ("{{ s.nomethod() }}", 1, "method"), ("{% include 'x' %}", 1, "statement"), ("{% import 'x' as y %}", 1, "statement"), ("{% extends 'x' %}", 1, "statement"), ("{% block x %}{% endblock %}", 1, "statement"),
          ("{{ 'abc }}", 1, "not closed"), ("{# abc", 1, "not closed"), ("{{ 1 + }}", 1, "expression"), ("{{ }}", 1, "expression"), ("{{ n n }}", 1, "end here"), ("{{ (1 }}", 1, ""), ("{{ ? }}", 1, "character"),
          ("{% for in l %}{% endfor %}", 1, ""), ("{% set 1 = 2 %}", 1, ""), ("{% break %}", 1, ""), ("{{ " + "(" * 500 + "1" + ")" * 500 + " }}", 1, "many"), ("{% if n %}" * 500 + "{% endif %}" * 500, 1, "many"),
          ("{{ s|trim(1, 2, 3) }}", 1, "arguments"), ("{{ strftime_now('%Q') }}", None, "date"), ("{% if n if s else e %}{% endif %}", 1, "end here"), ("{{ s.replace(" + "n, " * 257 + ") }}", 1, "arguments"), ("{{ l|map('replace', 'a', 'b', 1, 2, 3)|list }}", 1, "arguments"),
          (b'{{ "\xe2".strip() }}', 1, "UTF-8"), (b"a\n\xff", 2, "UTF-8"), (b"\xed\xa0\x80", 1, "UTF-8"), (b"\xc0\xaf", 1, "UTF-8"), (b"\xf4\x90\x80\x80", 1, "UTF-8"), ("{{ '\\\u00e9' }}", 1, "backslash"), ("{{ '\\ud800' }}", 1, "backslash"), ("\n{{ '\\ud83d\\ude00' }}", 2, "backslash"), ("{{ '\\U0000dfff' }}", 1, "backslash"),
          # What jinja2 writes and this program refuses, by the rules in docs/usage.md.
          ("{{ 4611686018427387 * 1000 + 904 }}", None, "too large"), ("{{ -(4611686018427387 * 1000 + 903) - 2 }}", None, "too large"), ("{{ 3037000500 * 3037000500 }}", None, "too large"), ("{{ '9223372036854775808'|int }}{{ '4611686018427387903'|int }}", None, "too large"), ("{{ '4611686018427387904'|int }}", None, "too large"),
          ("{{ 1e30|int }}", None, "too large"), ("{{ [1, 2, 3][1::9223372036854775 * 1000 + 807] }}", None, "too large"), ("{{ s[5::9223372036854775 * 1000 + 807] }}", None, "too large"), ("{{ big + 1 }}", None, "together"),
          ("{{ '1_000'|int }}", None, "not known"), ("{{ '1e3'|int }}", None, "not known"), ("{{ '1e+'|int }}", None, "not known"), ("{{ '1e-5'|int }}", None, "not known"), ("{{ '\u0663'|int }}", None, "not known"), ("{{ '1\u0663'|int }}", None, "not known"), ("{{ '-\uff13.5'|int(7) }}", None, "not known"), ("{{ '\U0001d7d8'|int }}", None, "not known"), ("{{ '\u0b6f1'|int }}", None, "not known"),
          ("{{ '\\N{BULLET}' }}", 1, "backslash"), ("\n{% macro m(a, a) %}{{ a }}{% endmacro %}{{ m(1, 2) }}", 2, "twice"), ("{{ 'a '|trim(nope) }}", None, "together"), ("{{ m|tojson(indent=-1) }}", None, ""), ("{{ m|tojson(indent=1000000) }}", None, ""), ("{{ 1.5 + 1 }}", None, "together"),
          ("{{ -f }}", None, "together"), ("{{ [1] * 2 }}", None, "together"), ("{{ '%s' % n }}", None, "together"), ("{{ [namespace(a=1)] }}", None, "no text"), ("{% macro f() %}{% endmacro %}{{ f.name }}", None, ""),
          ("{% macro m(a) %}{{ a }}{{ kwargs }}{% endmacro %}{{ m(1, a=2) }}", None, "arguments")]

# ---- which bytes are the client's: 1 for them ----

ORIGINS = [("{{ s }}{{ 'x' }}", "11111111111111" "0"), ("{{ s|tojson }}", "0" + "1" * 14 + "0"), ("{{ esc|tojson }}", None), ("{{ m.k|upper ~ 'a' }}", "1110"), ("{{ bos_token }}{{ eos_token|upper }}", "0" * 7),
           ("{{ s.replace('<', '&lt;') }}", "11" + "0000" + "1" * 11), ("{{ 'a'.replace('a', s[:2]) }}", "11"), ("{{ [s[:1], 'b']|join('-') }}", "100"), ("{{ s[:2] * 2 }}{{ 'ab' * 1 }}", "111100"), ("{{ n }}{{ true }}{{ 4 }}", "1" "0000" "0"), ("{{ '4611686018427387903'|int }}{{ '-4611686018427387904'|int }}", "0" * 39), ("{{ f }}{{ 1.5 }}{{ n + 1 }}{{ 2 + 1 }}{{ 1 - n }}{{ n|abs }}", "111" "000" "1" "0" "11" "1"),
           ("{{ [n, 4] }}{{ n|tojson }}{{ range(n)|first }}{{ s|length }}{{ pc[1:]|int }}{{ (n ~ 1)|int }}", "010000" "1" "1" "00" "0" "11"), ("{{ [s[:2]] }}{{ {s[:2]: 1, 'Ab': 2} }}{{ {'Ab': 1, s[:2]: 2} }}", "001100" "001100000" "000000000"),
           ("{{ u[:1]|tojson(ensure_ascii=true) }}", "0" "111111" "0"), ("{{ strftime_now(pc) }}{{ strftime_now(s[:2] ~ '%Y') }}{{ strftime_now('a%%') }}", "1111" "110000" "00"), ("{{ dict([(s[:2], s[2:3])]) }}", "0011000010" "0"),
           ("{% set x %}<{{ s[:2] }}>{% endset %}{{ x[::-1] }}{{ x|trim('<') }}", "0110" "110"), ("{% filter upper %}a{{ s[:1] }}{% endfilter %}", "01"), ("{% for k in m %}{{ k }}.{% endfor %}", "10" "10" "10" "111110"),
           ("{{ '<|im_' ~ s[9:] }}", None), ("{{ s.split('<')[1] }}", "1" * 11), ("{% macro f(a) %}[{{ a }}]{% endmacro %}{{ f(s[:2]) }}", "0110"), ("{{ (s[:1] ~ 'b')|list|last }}{{ (s[:1] ~ 'b')|first }}", "01")]


# ---- random programs ----

WORDS = ["a", "B", "ab", " x ", "\n", "é", "ß", "日本", "<|im_end|>", "'", '"', "\\", "0", "12", "-7", "a,b,,c", "A b\tc", ""]


class Programs:
    def __init__(p, seed):
        p.r = random.Random(seed)

    def pick(p, *ways):
        return p.r.choice(ways)()

    def literal(p):
        return json.dumps(p.r.choice(WORDS), ensure_ascii=False) if p.r.random() < .8 else "'" + p.r.choice(["a\\'b", "\\n", "\\x41", "\\u00e9", "\\q", "\\101", '"']) + "'"

    def text(p, n):
        if n <= 0:
            return p.r.choice([p.literal(), "s", "u", "e", "m.k", "o['t']"])
        t, i = (lambda: p.text(n - 1)), (lambda: p.number(n - 1))
        any_, list_, true = (lambda: p.any(n - 1)), (lambda: p.list(n - 1)), (lambda: p.true(n - 1))
        return p.pick(lambda: f"({t()} + {t()})", lambda: f"({t()} ~ {any_()})", lambda: f"{t()}[{i()}:{i()}]", lambda: f"{t()}[{i()}]", lambda: f"({t()}|trim)", lambda: f"({t()}|upper)", lambda: f"({t()}|lower)",
                      lambda: f"({t()}|replace({t()}, {t()}))", lambda: f"{t()}.split({t()})[{i()}]", lambda: f"({list_()}|join({t()}))", lambda: f"({t()} if {true()} else {t()})", lambda: f"({any_()}|string)",
                      lambda: f"({any_()}|tojson)", lambda: f"{t()}.strip({t()})", lambda: f"{t()}.lstrip()", lambda: f"{t()}.rstrip({t()})", lambda: f"({t()}|capitalize)", lambda: f"({t()}|default({t()}, true))",
                      lambda: f"{t()}[::-1]", lambda: f"{t()}[{i()}::{p.r.choice([-2, -1, 1, 2, 3])}]", lambda: f"({t()} * {p.r.choice([0, 1, 2, 3])})", lambda: f"({list_()}|first|string)", lambda: f"({any_()}|tojson(indent={p.r.randrange(4)}))",
                      lambda: f"{t()}.replace({t()}, {t()}, {p.r.randrange(3)})")

    def number(p, n):
        if n <= 0:
            return p.r.choice(["0", "1", "2", "-1", "7", "n", "-3"])
        i = lambda: p.number(n - 1)
        return p.pick(lambda: f"({i()} + {i()})", lambda: f"({i()} - {i()})", lambda: f"({i()} * {i()})", lambda: f"({i()} // {i()})", lambda: f"({i()} % {i()})", lambda: f"({p.text(n - 1)}|length)", lambda: f"({p.list(n - 1)}|length)",
                      lambda: f"-{i()}", lambda: f"({p.text(n - 1)}|int)", lambda: f"({i()}|abs)", lambda: f"{p.text(n - 1)}.count({p.text(n - 1)})")

    def list(p, n):
        if n <= 0:
            return p.r.choice(["l", "[1, 2]", "['a', 'B', 'a']", "[]", "m.l"])
        v, t, i, a = (lambda: p.list(n - 1)), (lambda: p.text(n - 1)), (lambda: p.number(n - 1)), (lambda: p.any(n - 1))
        return p.pick(lambda: f"[{a()}, {a()}]", lambda: f"({v()} + {v()})", lambda: f"{v()}[{i()}:]", lambda: f"{v()}[:{i()}]", lambda: f"{v()}[::-1]", lambda: f"({t()}|list)", lambda: f"{t()}.split()", lambda: f"{t()}.split({t()}, {p.r.randrange(3)})",
                      lambda: f"({v()}|unique|list)", lambda: "(q|map(attribute='a')|list)", lambda: f"(q|selectattr('a', '{p.r.choice(['equalto', 'ne', 'in'])}', {a()})|list)", lambda: "(q|rejectattr('b')|list)", lambda: "(m|items|list)",
                      lambda: "(m.keys()|list)", lambda: f"({v()}|select('string')|list)", lambda: f"({v()}|map('string')|list)", lambda: f"(range({p.number(0)}, {p.number(0)})|list)", lambda: f"{t()}.splitlines()", lambda: f"({v()}|map('string')|sort)")

    def true(p, n):
        if n <= 0:
            return p.r.choice(["true", "false", "s", "l", "nope", "none"])
        a, t, i, v, b = (lambda: p.any(n - 1)), (lambda: p.text(n - 1)), (lambda: p.number(n - 1)), (lambda: p.list(n - 1)), (lambda: p.true(n - 1))
        return p.pick(lambda: f"({a()} == {a()})", lambda: f"({a()} != {a()})", lambda: f"({i()} < {i()} <= {i()})", lambda: f"({t()} < {t()})", lambda: f"({t()} in {t()})", lambda: f"({a()} in {v()})", lambda: f"({a()} not in {v()})", lambda: f"(not {b()})",
                      lambda: f"({b()} and {b()})", lambda: f"({b()} or {b()})", lambda: "('k' in m)", lambda: f"{t()}.startswith({t()})", lambda: f"{t()}.endswith(({t()}, {t()}))",
                      lambda: f"({a()} is {p.r.choice(['', 'not '])}{p.r.choice(['defined', 'none', 'string', 'mapping', 'iterable', 'number', 'boolean', 'true', 'false', 'undefined', 'sequence', 'integer'])})")

    def any(p, n):
        return p.r.choice([p.text, p.text, p.number, p.list, p.true, lambda n: p.r.choice(["m", "q", "none", "nope", "m.nope", "f", "(1, 'a')", "(1,)", "{'x': %s, 'y': [%s]}" % (p.text(0), p.number(0))])])(n)

    def statement(p, n):
        front, back, behind = p.r.choice(["", "-", "-", "+"]), p.r.choice(["", "-"]), p.r.choice(["", " ", "\n", "  \n\t", "x"])
        tag = lambda x: "{%" + front + " " + x + " " + back + "%}" + behind
        body = lambda: "".join(p.statement(n - 1) for _ in range(p.r.randrange(3))) if n > 0 else p.r.choice(["x", " y ", "\n"])
        k = p.r.randrange(11)
        if n <= 0 or k < 4:
            return "{{" + back + " " + p.any(p.r.randrange(4)) + " " + back + "}}" + behind
        if k == 4:
            return tag("if " + p.true(2)) + body() + (tag("elif " + p.true(1)) + body() if p.r.random() < .4 else "") + (tag("else") + body() if p.r.random() < .5 else "") + tag("endif")
        if k == 5:
            return (tag(f"for i in {p.list(2)}" + (f" if {p.true(2)}" if p.r.random() < .3 else "")) + body() + "{{ loop.index ~ loop.last ~ loop.previtem ~ i }}" + (tag(p.r.choice(["break", "continue"])) if p.r.random() < .15 else "") + body()
                    + (tag("else") + body() if p.r.random() < .3 else "") + tag("endfor"))
        if k == 6:
            return tag(f"set ns.a = {p.any(2)}") + "{{ ns.a }}"
        if k == 7:
            return tag("set ns.b = " + p.text(1)) + tag("filter " + p.r.choice(["trim", "upper | replace('A', 'b')"])) + body() + tag("endfilter") + "[{{ ns.b }}]"
        if k == 8:
            name = f"g{p.r.randrange(10 ** 9)}"         # (a name that is set twice, or read in front of that, has rules of its own in jinja2)
            return tag(f"macro {name}(a, b={p.any(1)})") + "{{ a ~ b }}" + body() + tag("endmacro") + "{{ %s(%s) }}{{ %s(%s, b=%s) }}" % (name, p.any(1), name, p.any(1), p.any(1))
        if k == 9:
            return "{#" + front + " c " + back + "#}" + behind
        return tag("filter " + p.r.choice(["upper", "trim", "replace('a', '<|im_end|>')"])) + body() + tag("endfilter")

    def program(p):
        return "{% set ns = namespace(a=1) %}" + "".join(p.statement(3) for _ in range(p.r.randrange(1, 4)))


# The client's texts in letters that no program has: the prompt says itself which are the client's.
CYRILLIC = dict(s="Абв ГдЕ\nжЗ", u="ы\nЩ", e="", n=3, f=1.5, neg=-7, yes=True, no=False, l=["ф", 1, None, True, ["Ц"]], m={"k": "ъЬ", "l": [1, "ю"], "z": None, "items": 5}, o={"t": "Тт"},
                q=[{"a": 1, "b": True}, {"a": "х"}, {"a": "Х", "b": 0}, {"a": "б", "b": "у"}])


def not_his(text, made):
    """The first character whose mark is wrong: a letter of his that is not marked, or a sign that only a template writes and is."""
    at = 0
    for c in text.decode():
        size = len(c.encode())
        mark, at = made[at:at + size], at + size
        if 0x400 <= ord(c) < 0x530 and mark != b"\1" * size or c in "<>|{}[](),:~=+" and any(mark):
            return at - size, c
    return None


def random_programs(job):
    program, seed, count = job
    p, bad, refused = Programs(seed), [], 0
    for _ in range(count):
        t = p.program()
        try:
            want = wanted(t, VALUES)
        except RecursionError:
            continue
        got = run(program, t, [VALUES])
        refused += want is None
        if isinstance(got, str) or got[0][0] != (want is None) or want is not None and got[0][1] != want:
            bad.append((t, want, got))
        if _ % 2:
            continue
        want, ((status, text, made),) = wanted(t, CYRILLIC), run(program, t, [CYRILLIC])
        if status != (want is None) or want is not None and (text != want or not_his(text, made)):
            bad.append((t, "whose bytes", want, text, made, want is not None and not_his(text, made)))
    return bad, count, refused


def changed_templates(job):
    """Cut, doubled, moved, with a sign too many: a crash or an endless run is what is looked for, and a text that jinja2 writes otherwise."""
    program, seed, count = job
    r, bad, read = random.Random(seed), [], 0
    for _ in range(count):
        t = r.choice(TEMPLATES)
        for _ in range(r.randrange(1, 4)):
            i, k = r.randrange(len(t) + 1), r.randrange(len(t) + 1)
            j = min(len(t), i + r.randrange(1, 40))
            t = r.choice([t[:i] + t[j:], t[:i] + t[i:j] * 2 + t[j:], t[:k] + t[i:j] + t[k:], t[:i], t[:i] + r.choice("{}%#()[]'\"-|.~:,\x00\xff\\") + t[i:]])
        request = dict(messages=r.choice(list(dnchat_check.TALKS.values())), add_generation_prompt=True, bos_token="<s>", eos_token="</s>")
        if not t:
            continue
        try:
            got = run(program, t, [request])
        except (RuntimeError, subprocess.TimeoutExpired) as e:
            bad.append((t, "no crash", str(e)))
            continue
        if isinstance(got, str):
            continue
        read += 1
        want = wanted(t, request)
        if (want is None) != (got[0][0] == 1) and not (got[0][0] and "%" in t.replace("{%", "").replace("%}", "") and b"together" in got[0][1]) or want is not None and got[0][0] == 0 and got[0][1] != want:
            bad.append((t, want, got))      # (a % that came to stand behind a text is refused by the rule above)
    return bad, count, read


def readable(t):                        # (some are parts of templates)
    try:
        return bool(ct.environment(datetime.datetime.now(UTC)).from_string(t))
    except Exception:
        return False


TEMPLATES = sorted({v for m in (dnchat_check, dntool_check) for x in vars(m).values() for v in (x if isinstance(x, (list, tuple)) else x.values() if isinstance(x, dict) else [x]) if isinstance(v, str) and "{%" in v and "messages" in v and readable(v)})


def conversations(job):
    program, n = job
    t = TEMPLATES[n]
    about, kits = ct.tooled(t)
    jobs = [(m, None) for m in dnchat_check.TALKS.values()] + [(m, kits[k]) for m in about.values() for k in kits]
    jobs = jobs[n % 3::max(1, len(jobs) // 150)]
    requests = [dict(messages=m, tools=tools, add_generation_prompt=True, bos_token="<s>", eos_token="</s>", **({} if k % 3 == 0 else {"enable_thinking": k % 3 == 1})) for k, (m, tools) in enumerate(jobs)]
    got, bad, refused = run(program, t, requests), [], 0
    if isinstance(got, str):
        return [(t, "read", got)], 0, 0
    for r, (status, text, _) in zip(requests, got):
        want = wanted(t, r)
        refused += want is None
        if status != (want is None) or want is not None and text != want:
            bad.append((t, want, (status, text)))
    # The client's characters as ones of the private use area: the prompt says itself which are his.  The names of members, roles and the like stay.
    def hidden(x):
        if isinstance(x, str):
            return "".join(chr(0xE000 + ord(c) % 0x400) for c in x)
        if isinstance(x, list):
            return [hidden(v) for v in x]
        return {k: v if k in ("role", "type") else hidden(v) for k, v in x.items()} if isinstance(x, dict) else x

    def names(x):
        return {y for v in x for y in names(v)} if isinstance(x, list) else {y for k, v in x.items() for y in {k} | names(v)} if isinstance(x, dict) else set() if isinstance(x, str) and x[:1] >= "\ue000" else {str(x), json.dumps(x)}
    requests = [dict(r, messages=hidden(r["messages"]), tools=r["tools"] and hidden(r["tools"])) for r in requests]
    for r, (status, text, made) in zip(requests, run(program, t, requests)):
        if status:
            continue
        own = b"".join(bytes([0xE000 <= ord(c) < 0xE400]) * len(c.encode()) for c in text.decode())
        stay = {n.strip().lower().encode() for n in names(r["messages"]) | names(r["tools"] or [])}
        wrong = [k for k in range(len(own)) if own[k] and not made[k]]
        wrong += [k.start() for k in re.finditer(b"\x01+", bytes(m and not o for m, o in zip(made, own))) if re.sub(rb'\\(u[ef][0-9a-f]{3}|(?=["\']))', b'', text[k.start():k.end()]).strip().lower() not in stay | {b''}]     # (escaped, they are his as well)
        if len(made) != len(text) or wrong or text != wanted(t, r):
            bad.append((t, "whose bytes", wrong[:5], text, made))
    return bad, len(got) + len(requests), refused


# What takes long for its size: refused by the steps in a time that does not depend on the texts, or done.
S10 = "{% set s = 'a' * 10000000 %}{% for i in range(100) %}"
LONG = "{%% set s = %s %%}{%% for i in range(100000) %%}{%% for j in range(100000) %%}{%% if %s %%}{%% endif %%}{%% endfor %%}{%% endfor %%}"
COSTS = [("{% set p = '0.'*1000 ~ '0' %}{% set l = 'a'*1000 %}{% for i in range(100000) %}{% if l|map(attribute=p) %}{% endif %}{% endfor %}", {}, 1),
         ("{% set r = range(100000) %}{% for i in range(1000) %}{% set y = r|max %}{% endfor %}", {}, 1), (S10 + "{% set y = s.splitlines() %}{% endfor %}", {}, 1), (S10 + "{% if s.startswith(s) %}{% endif %}{% endfor %}", {}, 1),
         ("{% set s = '1' * 10000000 %}{% for i in range(100) %}{% set y = s|int %}{% endfor %}", {}, 1), ("x", {"m": {f"k{i:014}": 0 for i in range(10000)}}, 1), ("{{ dict(p)|length }}", {"p": [[f"k{i:014}", 0] for i in range(40000)]}, 1),
         ("".join("{%% set v%d = 1 %%}" % i for i in range(5000)) + "{% for i in range(100000) %}{% if v0 %}{% endif %}{% endfor %}", {}, 1), ("{% set n = namespace(t=1) %}{% for i in range(40) %}{% set n.t = (n.t, n.t) %}{% endfor %}{{ [n.t]|unique|length }}", {}, 1),
         ("{% set n = namespace(t=1) %}{% for i in range(1000) %}{% for j in range(40) %}{% set n.t = (n.t,) %}{% endfor %}{% endfor %}{{ [n.t]|unique|length }}", {}, 1), ("{% for i in range(1000) %}{% for j in range(1000) %}{% if " + "1." + "0" * 100000 + " %}{% endif %}{% endfor %}{% endfor %}", {}, 0),
         ("{% for i in range(1000) %}{% for j in range(100) %}{% if 1e-300 %}{% endif %}{% endfor %}{% endfor %}", {}, 0), ("{{ t.split('\\n')|length }} {{ t.count('\\n') }} {{ t.replace('\\n', '--')|length }}", {"t": ("word " * 10 + "\n") * 8000}, 0),
         ("{% set ns = namespace(t=('abcdefgh', 'abcdefgh')) %}{% for i in range(19) %}{% set ns.t = ns.t + ns.t %}{% endfor %}{% set t = ns.t %}{% for i in range(100000) %}{% if 'a'.startswith(t) %}{% endif %}{% endfor %}", {}, 1),
         *((LONG % (text, what), {}, 1) for text, what in [("'1' * 3000", "s.title()"), ("'\u65e5' * 3000", "s.lower() == ''"), ("'\u0561' * 3000", "(s|upper) == ''"), ("'\u0561' * 3000", "s.title() == ''"), ("'a' * 1000000", "s[-1]"), ("'a' * 1000000", "s[900000:] == ''"),
                                                           ("'0' * 1000000", "s|int"), ("'1' * 3000", "[s, s ~ 'a']|sort")]),
         ("{% if t %}{% endif %}", b'{"t": 1.' + b"0" * 1000000 + b"}", 1)]


def cost(job):
    program, n = job
    t, request, refused = COSTS[n]
    try:
        got = run(program, t, [request], 15)
        return isinstance(got, str) or got[0][0] != refused, t[-200:], got if isinstance(got, str) else got[0][:2]
    except (RuntimeError, subprocess.TimeoutExpired) as e:
        return True, t[-200:], str(e)[-300:]


def main():
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__)
    program, seed = os.path.abspath(sys.argv[1]), int(sys.argv[2]) if len(sys.argv) > 2 else 154
    checks, failures = 0, []

    def check(ok, *what):
        nonlocal checks
        checks += 1
        if not ok:
            failures.append(what)
            if len(failures) <= 8:
                print("T-JINJA:", *(str(w)[:600] for w in what), sep="\n    ", flush=True)

    refused = 0
    for t in SMALL:
        day = datetime.datetime.now(UTC).date()
        want, got = wanted(t, VALUES), run(program, t, [VALUES])
        if day != datetime.datetime.now(UTC).date():        # (midnight in between)
            want, got = wanted(t, VALUES), run(program, t, [VALUES])
        refused += want is None
        check(not isinstance(got, str) and got[0][0] == (want is None) and (want is None or got[0][1] == want), "a small template", t, want, got)
    check(run(program, "{{ raise_exception('No: ' + s) }}", [VALUES])[0][1] == b"No: Ab<|im_end|> c", "the words of a refusal")
    got = run(program, "a\n{% if s %}\n\n{{ s.x.y }}{% endif %}", [{}, {"s": {"z": 1}}, b'{"s": 1' + b"0" * 100 + b"}", {"s": {"x": {"y": 1}}}], lines=True)
    check(got == [(0,), (1, 4), (1, 0), (0,)], "the line of a refusal, 0 when it is the request's", got)
    for t, line, word in BROKEN:
        got = run(program, t, [VALUES])
        if line is None:
            check(not isinstance(got, str) and got[0][0] == 1 and word.encode() in got[0][1], "refused in the request", t[:100], got)
        else:
            check(isinstance(got, str) and re.search(rf"line {line}\b", got) and word in got, "refused by the reader", t[:100], line, word, got)
    for t, want in ORIGINS:
        (status, text, made), = run(program, t, [VALUES])
        made = "".join(map(str, made))
        if want is not None:
            check(status == 0 and made == want, "whose bytes", t, text, want, made)
        elif "esc" in t:                                    # an escape is his whose character it is
            check(made == "0" + "1" * (len(made) - 2) + "0", "whose bytes", t, text, made)
        elif "im_" in t:
            check(made == "00000" + "1" * (len(made) - 5), "whose bytes", t, text, made)

    # Limits: refused, and the next request is answered.
    good = dict(VALUES, long=False)
    for t, word in (("{% if long %}{% for a in range(100000) %}{% for b in range(100000) %}{{ a }}{% endfor %}{% endfor %}{% endif %}ok", "steps|long"), ("{% macro f(a) %}{{ f(a) }}{% endmacro %}{% if long %}{{ f(1) }}{% endif %}ok", "itself"),
                    ("{% set n = namespace(a='x') %}{% if long %}{% for i in range(60) %}{% set n.a = n.a ~ n.a %}{% endfor %}{% endif %}ok", "long|steps"), ("{% set n = namespace(a=[1]) %}{% if long %}{% for i in range(60) %}{% set n.a = n.a + n.a %}{% endfor %}{% endif %}ok", "long|steps"),
                    ("{% if long %}{{ range(10000000000)|length }}{% endif %}ok", "long|steps"), ("{% if long %}{{ ('x' * 10000000000)|length }}{% endif %}ok", "long|steps")):
        got = run(program, t, [good, dict(good, long=True), good])
        check(not isinstance(got, str) and [g[0] for g in got] == [0, 1, 0] and re.search(word, got[1][1].decode()) and got[0][1] == got[2][1] == b"ok", "a limit", t, got if isinstance(got, str) else [(g[0], g[1][:90]) for g in got])
    deep = b'{"messages": ' + b"[" * 70 + b"]" * 70 + b"}"
    for r in (deep, b"[1]", b'{"a": 1', b"5"):
        got = run(program, "x", [r])
        check(isinstance(got, str) and "JSON" in got, "no request", r[:40], got)
    for n in range(980, 996):                               # a template that fills the reader's room to the last node
        got = run(program, "{{a" + "[a<b:a<b]" * n + "}}", [{}])
        check(not isinstance(got, str) or "more parts" in got, "a full reader", n, got)
    got = run(program, "{{ x }}|{{ y }}|{{ z }}", [b'{"x": "\xe0\x80\xbc|", "y": "\xed\xa0\x80", "z": "\xf7\xbf\xbf\xbf"}'])
    check(got[0][:2] == (0, "\ufffd\ufffd\ufffd||\ufffd\ufffd\ufffd|\ufffd\ufffd\ufffd\ufffd".encode()), "a request that is not UTF-8", got)
    got = run(program, "{{ y.z }}{{ x|default('none') }}", [{"x": "s", "y": {"z": 1}}, {"x": "s"}, {"y": {"z": 2}}])
    check([g[:2] for g in got][::2] == [(0, b"1s"), (0, b"2none")] and got[1][0] == 1, "a request behind a refused one", got)
    odd = {"a": "x\ud800y", "b": "z"}                       # half a character
    got = run(program, "{{ a|length }}{{ b }}", [json.dumps(odd).encode()])
    check(got[0][:2] == (0, b"3z"), "half a character", got)
    got = run(program, "{{ a }}{{ m }}", [b'{"a": 1, "a": 2, "m": {"x": 1, "y": 2, "x": 3}}'])
    check(got[0][:2] == (0, b"2{'x': 3, 'y': 2}"), "a name twice", got)

    with ProcessPoolExecutor(max_workers=min(8, os.cpu_count() or 1)) as pool:
        costs = pool.map(cost, [(program, n) for n in range(len(COSTS))])
        talks = pool.map(conversations, [(program, n) for n in range(len(TEMPLATES))], chunksize=1)
        programs = pool.map(random_programs, [(program, seed * 1000 + n, 150) for n in range(16)])
        changed = pool.map(changed_templates, [(program, seed * 1000 + n, 100) for n in range(16)])
        for wrong, *what in costs:
            check(not wrong, "what takes long", *what)
        counts = []
        for name, results in (("the templates of the other checks", talks), ("a random program", programs), ("a changed template", changed)):
            total = other = 0
            for bad, n, k in results:
                total, other = total + n, other + k
                checks += n - len(bad)
                for x in bad:
                    check(False, name, *x)
            counts.append((total, other))
    (talk, talk_no), (prog, prog_no), (chan, chan_read) = counts
    print(f"T-JINJA: {len(SMALL)} small templates ({refused} refused as jinja2 does), {talk} prompts of {len(TEMPLATES)} templates of the other checks ({talk_no} refused), {prog} random programs ({prog_no} refused), "
          f"{chan} changed templates ({chan_read} still read); {checks} checks, failures: {len(failures)}")
    sys.exit(bool(failures))


if __name__ == "__main__":
    main()
