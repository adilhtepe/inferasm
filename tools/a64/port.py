#!/usr/bin/env python3
"""Writes the files of a64/ that follow src/ line by line (docs/arm64.md, "The files made by
tools/a64/port.py").

    python3 tools/a64/port.py            write them
    python3 tools/a64/port.py --check    say whether they are what it would write
    python3 tools/a64/port.py --driver tests/hc_driver.s <output> [NAME=value ...]
                                         write the part of a check in assembly for the port: what
                                         it has under a name of the engine stands in for that
    python3 tools/a64/port.py --with PT_CHECK zzwith <output>
                                         one file as it is with that constant defined (T-PART)

It reads the x86-64 sources as the assembler does, works out for the whole program which
registers, parts of registers and flags are still read after an instruction and what lies on
the stack (flow.py), and writes the AArch64 instructions that do the same (emit.py).  What has
no counterpart is written by hand in tools/a64/hand/, by the instructions it stands for.  What
needs a look (a flag that differs, a number out of range) is reported; tools/a64/seen.txt has
the reports that were looked at, and a new one ends the run with status 1."""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from emit import *

ROOT = os.path.dirname(os.path.dirname(HERE))
GEN = ('zzpart zzdnlin zzdnmul blas model gen fiber chat http json main zzchat zzdense zreq znum zserve zzlong zzwhole zzwith zpark '
       'zhparam zenv zzsys zver zzname zzhook zzwake zzdnmoe zztool zzcall zzcoder zzllama zzmist zzmtool zzspm zzplain zzxcall zzrows zzpage zzfew zzlock zzquota zzinit zzdoor zzlogp zzzjread zzzjwalk zzzjserve zzzschema zzzseq zzzturn').split()
HAND = 'io util gguf math math2 vec dequant tok thread lora qdot qdotf page hand'.split()
CODE = ('.text', 'zcode')
DATA = ('.ascii', '.asciz', '.string', '.byte', '.short', '.word', '.hword', '.long', '.int', '.quad', '.float',
        '.double', '.fill', '.zero')
# vexp8 of a64/math2.s takes and returns a whole ymm, v0 and v16 as in the files made here
UPPER = {'vexp8'}


# directives that another processor's GNU as reads otherwise: .word has 2 bytes on x86-64 and 4 on AArch64, .align counts
# bytes there and is a power of two here
SAME = {'.word': '.hword', '.align': '.balign'}


def same(t):
    """A line with a directive of x86-64, as the assembler for AArch64 has to read it."""
    return re.sub(r'^(\s*(?:[\w.$]+:\s*)?)(\.word|\.align)\b', lambda m: m.group(1) + SAME[m.group(2)], t)


def norm(t):
    return re.sub(r'\s*,\s*', ', ', re.sub(r'\s+', ' ', t.strip()))


class Port(Program):
    def __init__(s, driver=None, names=()):
        super().__init__()
        s.driver, s.names = driver, dict(names)
        s.raw = {'_start', 'env_start', 'wake_main', 'sig_restore', 'jj_failn', 'jr_fail'}
        s.stopnames = {'dn_stop', 'dn_stopz', 'jr_fail', 'jj_fail', 'jj_failn', 'jj_nosteps', 'jj_full', 'jj_nojson'}
        s.readers = {}

    def load(s):
        src = f'{ROOT}/src'
        d = Source(s, 'defs.inc', read_lines(f'{src}/defs.inc'))
        prev = {}
        for _ in range(2):
            r = Reader(s, d, src)
            r.run(prev)
            prev = r.syms
        s.consts, s.macros = dict(d.consts), dict(d.macros)
        if not s.driver:
            s.consts.update(s.names)            # (--with)
        for f in GEN:
            x = Source(s, f, s.patched(f, read_lines(f'{src}/{f}.s')))
            prev = {}
            for _ in range(3):
                r = Reader(s, x, src)
                r.run(prev)
                prev = dict(r.syms)
            s.files[f] = x
            s.readers[f] = r
            x.syms = prev
        if s.driver:
            f = os.path.splitext(os.path.basename(s.driver))[0]
            s.consts.update(s.names)
            x = Source(s, f, s.patched(f, read_lines(s.driver)))
            prev = {}
            for _ in range(3):
                r = Reader(s, x, src)
                r.run(prev)
                prev = dict(r.syms)
            s.files[f], s.readers[f], x.syms = x, r, prev
        s.external()

    def external(s):
        """`offset NAME` where NAME is a constant of another file: its value, not an address."""
        out = {g: f.consts[g] for f in s.files.values() for g in f.globals if g in f.consts}
        for f in s.files.values():
            for it in f.items:
                for o in it[1].ops if it[0] == 'ins' else ():
                    if o.kind == 'i' and o.addr in out and o.addr not in f.syms:
                        o.val, o.addr = out[o.addr], None

    def patched(s, f, lines):
        """The source with the passages of hand/<f>.s that begin with @x86 replaced: x86-64 code
        that depends on the length or the place of its instructions, in a form that does not."""
        p = f'{HERE}/hand/{f}.s'
        if not os.path.exists(p):
            return lines
        """A line `...` stands for all lines up to the next one named."""
        key = lambda l: norm(split_comment(l)[0])

        def fits(k, old):
            for q, o in enumerate(old):
                if o == '...':
                    while k < len(lines) and key(lines[k]) != old[q + 1]:
                        k += 1
                    continue
                if k >= len(lines) or key(lines[k]) != o:
                    return None
                k += 1
            return k
        for b in re.findall(r'^@x86.*\n((?:(?!@=).*\n)*)@=.*\n((?:(?!@).*\n)*)', open(p).read(), re.M):
            old = [key(l) for l in b[0].split('\n') if l.strip()]
            new = b[1].rstrip('\n').split('\n')
            at = [k for k in range(len(lines)) if key(lines[k]) == old[0] and fits(k, old)]
            if len(at) != 1:
                raise PortError(f'hand/{f}.s: {len(at)} places for: {old[0]}')
            lines = lines[:at[0]] + new + lines[fits(at[0], old):]
        return lines

    def number(s, n, t):
        r = s.readers[n.fsrc.name]
        return r.num(t)

    def align_of(s, n, name):
        f = n.fsrc
        if name not in f.syms:
            for g in s.files.values():
                if name in g.globals and name in g.syms:
                    f = g
                    break
            else:
                return None
        (sec, ep), off = f.syms[name]
        r = s.readers[f.name]
        if sec in CODE and ep == 0:
            return None
        return r.epal.get((sec, ep), r.secal.get(sec, 1) if ep == 0 else 1), off

    def hand(s):
        """The passages written by hand: {number of the first instruction: text}."""
        s.byhand = {}
        d = f'{HERE}/hand'
        if not os.path.isdir(d):
            return
        for fn in sorted(os.listdir(d)):
            f = s.files[fn[:-2]]
            code = [it[1] for it in f.items if it[0] == 'ins']
            blocks, cur = [], None
            for l in open(f'{d}/{fn}').read().split('\n'):
                if l.startswith('@x86'):
                    cur = None
                elif l.startswith('@@ '):
                    cur = [l[3:].strip(), []]
                    blocks.append(cur)
                elif cur is not None:
                    cur[1].append(l)
            for head, text in blocks:
                m = re.fullmatch(r'routine (\S+)(?: to (\S+))?', head)
                if m:
                    a = next(k for k, n in enumerate(code) if m.group(1) in [x for x, _ in f.labat.get(id(n), [])])
                    if m.group(2):
                        b = next(k for k, n in enumerate(code)
                                 if m.group(2) in [x for x, _ in f.labat.get(id(n), [])]) - 1
                    else:
                        b = a
                        while code[b].op != 'ret':
                            b += 1
                else:
                    m = re.fullmatch(r'(?:\[(\S+)\] )?(.*?)(?: \.\. (.*))?', head)
                    lo = 0
                    if m.group(1):
                        lo = next(k for k, n in enumerate(code)
                                  if m.group(1) in [x for x, _ in f.labat.get(id(n), [])])
                    try:
                        a = next(k for k in range(lo, len(code)) if norm(code[k].raw) == norm(m.group(2)))
                        b = a if not m.group(3) else next(k for k in range(a + 1, len(code))
                                                          if norm(code[k].raw) == norm(m.group(3)))
                    except StopIteration:
                        raise PortError(f'hand/{fn}: not found: {head}')
                while text and not text[-1].strip():
                    text.pop()
                for k in range(a, b + 1):
                    code[k].hand = text if k == a else []
                code[a].whole = head.startswith('routine')

    def labels(s):
        """The labels before every instruction, for hand()."""
        for f in s.files.values():
            f.labat, pend = {}, {}
            for it, sec in zip(f.items, f.secs):
                if it[0] == 'label':
                    pend.setdefault(sec, []).append((it[1], 0))
                elif it[0] == 'ins':
                    f.labat[id(it[1])] = pend.pop(sec, [])

    def fuse(s):
        for n in s.ins:
            m = n.next
            if n.hand is not None or m is None or m.labels or m.hand is not None:
                continue
            p, c = cond_of(m.op)
            if n.op in ('add', 'adc') and n.lout & C:
                s.fuse_add(n)
                continue
            if p != 'j' or m.lout & FLAGS or n.op not in ('cmp', 'test', 'bt'):
                continue
            if m.fk == 2:
                continue
            near = m.target is not None and m.target.fsrc is m.fsrc and m.target.sec == m.sec \
                and abs(m.target.n - m.n) < 1100 and m.target.n not in s.entries
            a, b = n.ops
            w = a.w if a.kind == 'r' else b.w if b.kind == 'r' else a.w
            zero = n.op == 'cmp' and b.kind == 'i' and b.val == 0 or \
                n.op == 'test' and a.kind == b.kind == 'r' and a.i == b.i
            f = None
            if n.op == 'bt':
                if c in ('c', 'b', 'nc', 'ae', 'nb') and near:
                    f = ('tbnz' if c in ('c', 'b') else 'tbz', 0)
            elif zero and c in ('e', 'z', 'be', 'na'):
                f = ('cbz', 0)
            elif zero and c in ('ne', 'nz', 'a', 'nbe'):
                f = ('cbnz', 0)
            elif zero and near and w >= 32 and (c in ('s', 'ns') or n.op == 'cmp' and c in ('l', 'ge')
                                                or n.op == 'test' and c in ('l', 'ge')):
                f = ('tbnz' if c in ('s', 'l') else 'tbz', w - 1)
            elif n.op == 'test' and b.kind == 'i' and b.val is not None and b.val > 0 and b.val & b.val - 1 == 0 \
                    and c in ('e', 'z', 'ne', 'nz') and near:
                f = ('tbz' if c in ('e', 'z') else 'tbnz', b.val.bit_length() - 1)
            if f:
                n.fused, m.fused = f, 'done'

    def fuse_add(s, n):
        """The carry of an addition that is read at once needs no turning round."""
        m, use = n.next, []
        while True:
            if m is None or m.labels or m.op in ('call', 'ret', 'jmp'):
                return
            p, c = cond_of(m.op)
            if m.use & C:
                if p and COND[c] != C or not p and m.op != 'adc' or m.hand is not None:
                    return
                use.append(m)
            if m.df & C:
                break
            if p == 'j':
                if m.target is None or m.target.lin & C:
                    return
                if not m.next.lin & C:
                    break
            elif not m.lout & C:
                break
            m = m.next
        if use:
            n.fused = 'A'
            for m in use:
                m.fused = 'A'

    # -- writing ------------------------------------------------------------------------------
    def write(s, f, em):
        out = []

        def line(t, com=None):
            if com:
                t = t.ljust(36) if len(t) < 36 else t + ' '
                t += '// ' + com
            out.append(t.rstrip())

        def labels_before():
            """Takes the labels at the end of `out` off it, with the comments among and behind them.  The label
            199 belongs to the instruction before (Emitter.jcc): what comes now stands behind it."""
            j = k1 = len(out)
            while j and out[j - 1] != '199:' and (re.match(r'[\w.$]+:$', out[j - 1]) or re.match(r'\s*(#|//|$)', out[j - 1])):
                j -= 1
                if out[j].endswith(':') and out[j][0] not in '# ':
                    k1 = j
            r = out[k1:]
            del out[k1:]
            return r
        out.append(f'# AArch64.  Written by tools/a64/port.py from src/{f.name}.s: a change belongs there, or')
        out.append('# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.')
        out.append('#')
        items, lastmac, incode = f.items, None, {}
        k = 0
        while k < len(items):
            it, sec = items[k], f.secs[k]
            k += 1
            if it[0] == 'text':
                out.append(it[1] if not it[1].startswith('  ') else it[1])
            elif it[0] == 'hidden':
                pass
            elif it[0] == 'macro':
                if it[1].name in s.a64macros:
                    continue
                line(f'.macro {it[1].name} ' + ', '.join(p + (f'={d}' if d else '') for p, d in it[1].params), it[2])
                for l, _ in it[1].body:
                    c, com = split_comment(l)
                    line(same(c.rstrip()), com)
                out.append('.endm')
            elif it[0] == 'label':
                if it[1] in f.drop:
                    continue
                j = k
                while j < len(items) and (items[j][0] in ('text', 'hidden') or f.secs[j] != sec):
                    j += 1
                if sec in CODE and j < len(items) and items[j][0] in ('ins', 'label') and incode.get(sec) == 'data':
                    out.append('.balign 4')
                    incode[sec] = 'code'
                out.append(it[1] + ':')
            elif it[0] == 'dir':
                t, com = it[1], it[2]
                d = t.split()[0]
                if d == '.include' and 'defs.inc' not in t:
                    t = t
                if d == '.long':
                    t = em.distances(f, t)
                t = same(t)
                if sec in CODE:
                    if d in ('.balign', '.align', '.p2align', '.skip', '.space'):
                        j = k
                        while j < len(items) and (items[j][0] in ('text', 'hidden', 'label') or f.secs[j] != sec):
                            j += 1
                        nx = items[j] if j < len(items) else ('end',)
                        nd = nx[1].split()[0] if nx[0] == 'dir' else ''
                        isdata = nd in DATA or nd in s.macros or nd in f.macros or nd == '.include'
                        if '0xcc' in t or not (isdata or (incode.get(sec) == 'data' and d in ('.skip', '.space'))):
                            continue
                    elif d in DATA or d in s.macros or d in f.macros or d == '.include' and 'defs' not in t:
                        incode[sec] = 'data'
                if d in ('.if', '.error') or re.match(r'\.equ\s+SYS_', t):
                    continue
                line(('    ' if d not in ('.include', '.section', '.text', '.data', '.bss', '.globl', '.pushsection',
                                          '.popsection', '.equ', '.set', '.balign', '.lcomm', '.weak') else '') + t, com)
            else:
                n = it[1]
                em.n = n
                if incode.get(sec) == 'data':
                    out.append('.balign 4')
                incode[sec] = 'code'
                if n.n in s.entries and not (n.hand == [] and n.hand is not None):
                    e = s.entries[n.n]
                    if e.saved and n.st == ('R',):
                        # how the code before runs into it
                        q = n.prev
                        lab = labels_before()
                        if q is not None and q.st is not None and n in q.succ and q.op != 'jmp' and q.saved:
                            if s.push(q) == ('R',):
                                out.append(f'    b {em.inner(n)}')
                        out.extend(lab)
                        line('    PUSH x30')
                        if getattr(n, 'inner', False):
                            out.append(em.inner(n) + ':')
                    elif not e.saved and n.prev is not None and n.prev.saved and n in n.prev.succ and \
                            n.prev.st is not None and s.push(n.prev) == ('R',):
                        lab = labels_before()
                        out.append('    POP x30')
                        out.extend(lab)
                if n.hand is not None:
                    out.extend(n.hand)
                    continue
                com = n.com
                if n.mac:
                    if n.mac is not lastmac:
                        line('    // ' + n.mac[0] + ('  // ' + n.mac[1] if n.mac[1] else ''))
                    com = None
                lastmac = n.mac
                r = em.emit(n)
                for q, l in enumerate(r):
                    if l.endswith(':'):
                        out.append(l)
                    elif q == 0:
                        line('    ' + l, com)
                    else:
                        line('    ' + l)
                if not r and com:
                    line('', com)
        return s.tidy(out)

    def tidy(s, out):
        """Short labels on the line of their instruction, as the rest of the port has them."""
        r = []
        k = 0
        while k < len(out):
            l = out[k]
            if re.fullmatch(r'\d{1,2}:', l) and k + 1 < len(out) and re.match(r'    [a-zA-Z]', out[k + 1]):
                r.append(l.ljust(4) + out[k + 1][4:])
                k += 2
                continue
            r.append(l)
            k += 1
        t, blank = [], 0
        for l in r:
            blank = blank + 1 if not l else 0
            if blank < 3:
                t.append(l)
        return '\n'.join(t).rstrip('\n') + '\n'

    def run(s):
        s.load()
        words = set()
        for h in HAND:
            p = f'{ROOT}/a64/{h}.s'
            if os.path.exists(p):
                for l in open(p):
                    words |= set(re.findall(r'[A-Za-z_][\w.$]*', split_comment(l)[0].split('//')[0]))
        d = open(f'{ROOT}/a64/defs.inc').read()
        s.a64macros = set(re.findall(r'^\.macro (\S+)', d, re.M))
        known = set()
        for m in re.finditer(r'^\.equ\s+(\w+)\s*,\s*([^/\n]*)', d, re.M):
            known.add(m.group(1))
            if m.group(1) in s.consts and not m.group(1).startswith('SYS_'):
                v = eval(m.group(2), {'__builtins__': {}}, dict(s.consts))
                if v != s.consts[m.group(1)]:
                    raise PortError(f'a64/defs.inc: {m.group(1)} is {v}, in src/defs.inc {s.consts[m.group(1)]}')
        if s.driver:
            words |= list(s.files.values())[-1].globals
        s.labels()
        s.hand()
        s.link(words)
        s.find_sys()
        for n in s.ins:
            if n.hand is not None and n.op == 'syscall':
                n.sys = n.sys
        s.stacks()
        for f in s.files.values():              # a global name that is only jumped to can be called too
            for g in f.globals:
                if g in f.code and f.code[g].st == ('R',):
                    s.entry(f.code[g])
        s.regions()
        s.liveness(UPPER)
        s.widths()
        s.saves()
        s.kinds()
        s.fuse()
        em = Emitter(s, known)
        res = {}
        for f in s.files.values():
            f.drop = set()
            seen, inside = {}, False
            for it in f.items:
                if it[0] == 'ins':
                    if it[1].hand == [] and it[1].hand is not None:
                        f.drop |= {l for l, _ in it[1].labels if not l.isdigit()}
        for f in s.files.values():
            s.write(f, em)                      # (first to know which routines are entered behind their PUSH)
        for f in s.files.values():
            res[f.name] = s.write(f, em)
        shared = set(re.findall(r'^\.equ\s+(\w+)', open(f'{ROOT}/src/defs.inc').read(), re.M)) - known
        # a constant that stays a name and that nobody defines would be a symbol
        for name, t in [*res.items(), *((f, included(f)) for f in INCLUDED)]:
            lost = shared - set(re.findall(r'^\s*\.(?:equ|set)\s+(\w+)', t, re.M))
            for l in t.split('\n'):
                l = '' if l.lstrip().startswith('#') else re.sub(r"'(?:\\.|[^\\])'" + r'|"(?:\\.|[^"\\])*"', '', l).split('//')[0]
                for w in re.findall(r'(?<![\w.$])[A-Za-z_]\w*', l):
                    if w in lost:
                        raise PortError(f'{name}: {w} of src/defs.inc, which a64/defs.inc has not: {l.strip()}')
        s.em = em
        return res


INCLUDED = ('zztpl.inc', 'zzzjinja.inc')      # of src/, without instructions


def included(name):
    """An include file of src/, whose comments behind a line begin with a sign that is none there on AArch64."""
    t = '\n'.join(map(same, open(f'{ROOT}/src/{name}').read().split('\n')))
    head = f'# AArch64.  Written by tools/a64/port.py from src/{name}.\n'
    return head + re.sub(r'(?m)^([^#\n]*\S)(\s+)# ', r'\1\2// ', t)


def driver(source, output, names):
    p = Port(source, ((n, int(v, 0)) for n, v in (a.split('=') for a in names)))
    res = p.run()
    f = os.path.splitext(os.path.basename(source))[0]
    for t in p.notes:
        if t.startswith(f + ':') and ('BY HAND' in t or 'runs out' in t):
            print(t)
    if lost := [t for t in p.notes if t.startswith(f + ':') and 'in no routine' in t]:
        sys.exit('\n'.join(lost))
    t = res[f].replace(f'src/{f}.s', f'tests/{f}.s', 1)
    if '.include "defs.inc"' not in t:
        t = '.include "defs.inc"\n' + t
    open(output, 'w').write(t)


def variant(name, file, output):
    """One file of src/ as it is assembled with a constant defined, for the program of a check.
    The files of a64/ must be those of src/ as it is: the program is linked with the others."""
    plain = Port().run()
    if plain[file] != open(f'{ROOT}/a64/{file}.s').read():
        sys.exit(f'a64/{file}.s is not what tools/a64/port.py writes: run it')
    p = Port(None, [(name, 1)])
    res = p.run()
    seen = {l.rstrip('\n') for l in open(f'{HERE}/seen.txt')}
    new = [t for t in p.notes if re.sub(r'^(\w+):\d+: ', r'\1: ', t) not in seen]
    others = [f for f, t in res.items() if f != file and t != open(f'{ROOT}/a64/{f}.s').read()]
    if new or others:
        sys.exit('\n'.join(new + [f'a64/{f}.s is another with {name}' for f in others]))
    if not os.path.exists(output) or open(output).read() != res[file]:
        open(output, 'w').write(res[file])


def main():
    if sys.argv[1:2] == ['--with']:
        return variant(*sys.argv[2:5])
    if sys.argv[1:2] == ['--driver']:
        return driver(sys.argv[2], sys.argv[3], sys.argv[4:])
    p = Port()
    res = p.run()
    seen = set()
    sf = f'{HERE}/seen.txt'
    if os.path.exists(sf):
        seen = {l.rstrip('\n') for l in open(sf) if l.strip() and l[0] != '#'}
    bad, now = 0, set()
    for t in p.notes:
        k = re.sub(r'^(\w+):\d+: ', r'\1: ', t)
        now.add(k)
        if k not in seen:
            print(t)
            bad += 1
    if '--accept' in sys.argv:
        with open(sf, 'w') as f:
            f.write('# What tools/a64/port.py reports and was looked at (docs/arm64.md).\n')
            f.write('\n'.join(sorted(now)) + '\n')
        bad = 0
    chk = '--check' in sys.argv
    res = {f + '.s': t for f, t in res.items()}
    res.update((f, included(f)) for f in INCLUDED)
    for f, t in res.items():
        q = f'{ROOT}/a64/{f}'
        if chk:
            if not os.path.exists(q) or open(q).read() != t:
                print(f'a64/{f} is not what tools/a64/port.py writes: run it')
                bad += 1
        else:
            open(q, 'w').write(t)
    print(f'{len(res)} files, {sum(t.count(chr(10)) for t in res.values())} lines, {len(p.ins)} instructions of src/'
          + (f', {bad} to look at' if bad else ''))
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main()
