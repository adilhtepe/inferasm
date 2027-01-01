"""What the instructions of the x86-64 sources read and write, and what follows from it for
the whole program: which parts of the registers and which flags are still read later, how
wide the values are, what lies on the stack, which routines call others.  Used by port.py.

A register is seen in parts, because an x86 instruction may write some and keep the rest: bits
0-7, 8-15, 16-31 and 32-63 of a general one; the lanes 0 and 1, the upper half of the lower
128 bits and the upper 128 bits of a vector."""
from x86 import *

C, Z, S, O, P = (1 << k for k in range(64, 69))
FLAGS = C | Z | S | O | P
WMASK = {8: 1, 16: 3, 32: 7, 64: 15}


def G(i, parts=15):
    return parts << 4 * i


def V(i, parts):
    return parts << 72 + 4 * i


ALLG = (1 << 64) - 1
ALLV = sum(V(i, 15) for i in range(16))
# what a routine that is not looked into (written by hand, or called through a pointer) may
# take or return in vectors: at most four numbers, and those of port.UPPER a ymm
ARGV = sum(V(i, 1) for i in range(4))
ARGY = V(0, 15)

COND = {'e': Z, 'z': Z, 'ne': Z, 'nz': Z, 'b': C, 'c': C, 'nae': C, 'ae': C, 'nb': C, 'nc': C,
        'a': C | Z, 'nbe': C | Z, 'be': C | Z, 'na': C | Z, 'l': S | O, 'ge': S | O, 'nge': S | O,
        'g': Z | S | O, 'le': Z | S | O, 's': S, 'ns': S, 'o': O, 'no': O, 'p': P, 'np': P}
# system calls: the number of arguments
NARG = {0: 3, 1: 3, 2: 3, 3: 1, 7: 3, 9: 6, 10: 3, 11: 2, 13: 4, 15: 0, 27: 3, 28: 3, 39: 0, 41: 3, 43: 3,
        44: 6, 45: 6, 48: 2, 49: 3, 50: 2, 54: 5, 56: 5, 60: 1, 74: 1, 82: 2, 87: 1, 99: 1, 186: 0, 201: 1,
        202: 6, 203: 3, 204: 3, 228: 2, 231: 1, 234: 3, 309: 3, 5: 2, 77: 2, 237: 6, 288: 4, 332: 5, 257: 4,
        74: 1, 89: 3, 4: 2, 35: 2, 157: 5}
SYSREG = [RDI, RSI, RDX, 10, 8, 9]
NORETURN = {'die', 'exit_ok'}

FP2 = {'vadd', 'vsub', 'vmul', 'vdiv', 'vmax', 'vmin'}


def cond_of(op):
    for p in ('j', 'set', 'cmov'):
        if op.startswith(p) and op[len(p):] in COND:
            return p, op[len(p):]
    return None, None


def rd(o, w=None):
    """Parts read when the operand is read."""
    if o.kind == 'r':
        return G(o.i, WMASK[w or o.w])
    if o.kind == 'm':
        return ad(o)
    if o.kind == 'v':
        return V(o.i, 7 if (w or o.w) == 128 else 15 if (w or o.w) == 256 else {32: 1, 64: 3}[w or o.w])
    return 0


def ad(o):
    m = 0
    if o.base is not None:
        m |= G(o.base)
    if o.idx is not None:
        m |= G(o.idx)
    return m


def wr(o):
    """(parts written, parts read to write there)."""
    if o.kind == 'r':
        return G(o.i, {8: 1, 16: 3}.get(o.w, 15)), 0
    if o.kind == 'v':
        return V(o.i, 15), 0
    return 0, ad(o)


def effects(n):
    """(uses, defs, copies): copies = [(part of the target, part of the source)]: the source
    is used only when the target is live afterwards."""
    op, a = n.op, n.ops
    p, c = cond_of(op)
    if p == 'j':
        return COND[c], 0, ()
    if p == 'set':
        d, u = wr(a[0])
        return COND[c] | u, d, ()
    if p == 'cmov':
        return COND[c] | rd(a[0]) | rd(a[1]), wr(a[0])[0], ()
    if op in ('jmp', 'call'):
        return (0 if a[0].kind == 'l' else rd(a[0], 64)), 0, ()
    if op == 'ret':
        return 0, 0, ()
    if op == 'mov':
        d, u = wr(a[0])
        if a[0].kind == 'r' and a[1].kind == 'r':
            return 0, d, [(G(a[0].i, 1 << k), G(a[1].i, 1 << k)) for k in range({8: 1, 16: 2, 32: 3, 64: 4}[a[0].w])]
        return u | rd(a[1], a[0].w if a[0].kind == 'r' else None), d, ()
    if op in ('movzx', 'movsx', 'movsxd', 'movabs'):
        return rd(a[1]), wr(a[0])[0], ()
    if op == 'lea':
        return ad(a[1]), wr(a[0])[0], ()
    if op in ('add', 'sub', 'and', 'or', 'xor', 'adc', 'sbb'):
        d, u = wr(a[0])
        if op in ('xor', 'sub') and a[0].kind == a[1].kind == 'r' and a[0].i == a[1].i:
            return 0, d | FLAGS, ()
        if op == 'sbb' and a[0].kind == a[1].kind == 'r' and a[0].i == a[1].i:
            return C, d | FLAGS, ()
        x = u | rd(a[0]) | rd(a[1], a[0].w if a[0].kind == 'r' else None)
        return x | (C if op in ('adc', 'sbb') else 0), d | FLAGS, ()
    if op in ('cmp', 'test'):
        return rd(a[0]) | rd(a[1]), FLAGS, ()
    if op in ('inc', 'dec', 'neg', 'not'):
        d, u = wr(a[0])
        f = {'inc': FLAGS & ~C, 'dec': FLAGS & ~C, 'neg': FLAGS, 'not': 0}[op]
        return u | rd(a[0]), d | f, ()
    if op == 'imul':
        if len(a) == 1:
            raise PortError(f'{n.file}:{n.line}: {n.raw}')
        return (rd(a[0]) if len(a) == 2 else 0) | rd(a[1]), wr(a[0])[0] | FLAGS, ()
    if op == 'mul':
        w = a[0].w
        return G(RAX, WMASK[w]) | rd(a[0]), G(RAX) | G(RDX) | FLAGS, ()
    if op in ('div', 'idiv'):
        w = a[0].w
        return G(RAX, WMASK[w]) | G(RDX, WMASK[w]) | rd(a[0]), G(RAX) | G(RDX) | FLAGS, ()
    if op in ('shl', 'shr', 'sar', 'rol', 'ror'):
        d, u = wr(a[0])
        x = u | rd(a[0]) | (rd(a[1]) if len(a) > 1 else 0)
        return x, d | (FLAGS if op[0] == 's' else 0), ()
    if op == 'bt':
        return rd(a[0]) | rd(a[1]), C, ()
    if op in ('bts', 'btr'):
        d, u = wr(a[0])
        return u | rd(a[0]) | rd(a[1]), d | C, ()
    if op in ('bsf', 'bsr'):
        return rd(a[1]), wr(a[0])[0] | FLAGS, ()
    if op == 'xchg':
        d0, u0 = wr(a[0])
        d1, u1 = wr(a[1])
        return u0 | u1 | rd(a[0]) | rd(a[1]), d0 | d1, ()
    if op == 'xchg_al_ah':
        return G(RAX, 3), G(RAX, 3), ()
    if op == 'push':
        return rd(a[0], 64), 0, ()
    if op == 'pop':
        d, u = wr(a[0])
        return u, d, ()
    if op == 'cdqe':
        return G(RAX, 7), G(RAX), ()
    if op in ('stc', 'clc'):
        return 0, C, ()
    if op == 'cmc':
        return C, C, ()
    if op in ('nop', 'vzeroupper', 'sfence', 'lfence', 'mfence', 'ud2'):
        return 0, 0, ()
    if op == 'prefetcht0':
        return ad(a[0]), 0, ()
    if op == 'rdtsc':
        return 0, G(RAX) | G(RDX), ()
    if op == 'cpuid':
        return G(RAX, 7) | G(RCX, 7), G(RAX) | G(RBX) | G(RCX) | G(RDX), ()
    if op == 'xgetbv':
        return G(RCX, 7), G(RAX) | G(RDX), ()
    if op == 'syscall':
        u = 0
        for k in SYSREG[:NARG.get(n.sys, 6)]:
            u |= G(k)
        return u | (G(RAX) if n.sys is None else 0), G(RAX) | G(RCX) | G(R11), ()
    if op in ('stosb', 'stosq'):
        return G(RAX, 1 if op == 'stosb' else 15) | G(RDI), G(RDI), ()
    if op == 'lodsb':
        return G(RSI), G(RAX, 1) | G(RSI), ()
    if op.startswith('rep'):
        x = op.split()[1]
        if x.startswith('stos'):
            return G(RAX, WMASK[8 if x[-1] == 'b' else 32 if x[-1] == 'd' else 64]) | G(RDI) | G(RCX), \
                G(RDI) | G(RCX), ()
        if x.startswith('movs'):
            return G(RSI) | G(RDI) | G(RCX), G(RSI) | G(RDI) | G(RCX), ()
        if x in ('cmpsb', 'cmpsq', 'cmpsd'):
            return G(RSI) | G(RDI) | G(RCX), G(RSI) | G(RDI) | G(RCX) | FLAGS, ()
    if op[0] == 'f':
        return 0, 0, ()
    if op[0] == 'v':
        return veffects(n)
    raise PortError(f'{n.file}:{n.line}: no effects for {n.raw}')


def lanes(d, a, ks):
    return [(V(d, 1 << k), V(a, 1 << k)) for k in ks]


def veffects(n):
    op, a = n.op, n.ops
    if len(a) == 2 and (op.startswith('vcvtsi2') or op in ('vcvtss2sd', 'vcvtsd2ss') or op[-2:] in ('ss', 'sd')
                        and op[1:4] in ('add', 'sub', 'mul', 'div', 'max', 'min', 'sqr')):
        a = n.ops = [a[0], a[0], a[1]]     # the short form
    d = wr(a[0])[0] if a and a[0].kind == 'v' else 0
    zero = op in ('vxorps', 'vxorpd', 'vpxor') and all(x.kind == 'v' for x in a) and a[1].i == a[2].i
    if zero:
        return 0, d, ()
    if op in ('vucomiss', 'vucomisd', 'vcomiss', 'vcomisd'):
        w = 32 if op[-1] == 's' and op[-2] == 's' else 64
        return rd(a[0], w) | (rd(a[1], w) if a[1].kind == 'v' else ad(a[1])), FLAGS, ()
    if op == 'vptest':
        return rd(a[0]) | rd(a[1]), FLAGS, ()
    if op in ('vmovss', 'vmovsd') or op == 'vmovlps' and a[0].kind == 'm':
        w = 32 if op == 'vmovss' else 64
        if len(a) == 3:
            k = (0,) if w == 32 else (0, 1)
            return rd(a[2], w), d, lanes(a[0].i, a[1].i, [x for x in range(3) if x not in k])
        if a[0].kind == 'm':
            return ad(a[0]) | rd(a[1], w), 0, ()
        return ad(a[1]), d, ()
    if op in ('vmovd', 'vmovq'):
        w = 32 if op == 'vmovd' else 64
        if a[0].kind == 'v':
            return rd(a[1], w), d, ()
        return (ad(a[0]) if a[0].kind == 'm' else 0) | rd(a[1], w), wr(a[0])[0], ()
    if op in ('vmovaps', 'vmovups', 'vmovapd', 'vmovupd', 'vmovdqa', 'vmovdqu', 'vmovntps'):
        if a[0].kind == 'm':
            return ad(a[0]) | rd(a[1]), 0, ()
        if a[1].kind == 'v':
            return 0, d, lanes(a[0].i, a[1].i, range(3 if a[0].w == 128 else 4))
        return ad(a[1]), d, ()
    if op in ('vmovmskps', 'vpextrw', 'vpmovmskb', 'vmovmskpd'):
        return rd(a[1]), wr(a[0])[0], ()
    if op in ('vcvtss2si', 'vcvttss2si', 'vcvtsd2si', 'vcvttsd2si'):
        w = 32 if 'ss2' in op else 64
        return rd(a[1], w) if a[1].kind == 'v' else ad(a[1]), wr(a[0])[0], ()
    scalar = {'ss': 32, 'sd': 64}.get(op[-2:]) if op != 'vbroadcastss' else None
    if op in ('vcvtsi2ss', 'vcvtsi2sd', 'vcvtss2sd', 'vcvtsd2ss') or scalar:
        w = scalar or 0
        src = {'vcvtss2sd': 32, 'vcvtsd2ss': 64}.get(op, w)
        if op == 'vcvtsi2ss':
            w = 32
        if op == 'vcvtsi2sd':
            w = 64
        k = range(1, 3) if w == 32 else (2,)
        u = rd(a[2]) if a[2].kind == 'r' else ad(a[2]) if a[2].kind == 'm' else rd(a[2], src)
        if op[1:4] in ('add', 'sub', 'mul', 'div', 'max', 'min'):
            u |= rd(a[1], w)
        return u, d, lanes(a[0].i, a[1].i, k)
    if op == 'vbroadcastss':
        return ad(a[1]) if a[1].kind == 'm' else rd(a[1], 32), d, ()
    if op == 'vextractf128':
        return (ad(a[0]) if a[0].kind == 'm' else 0) | V(a[1].i, 8 if a[2].val else 7), d, ()
    if op == 'vinsertf128':
        return (V(a[1].i, 7) if a[3].val else V(a[1].i, 8)) | rd(a[2]), d, ()
    if op == 'vcvtph2ps':
        if a[1].kind == 'm':
            return ad(a[1]), d, ()
        return V(a[1].i, 3 if a[0].w == 128 else 7), d, ()
    if op == 'vcvtps2ph':
        return (ad(a[0]) if a[0].kind == 'm' else 0) | rd(a[1]), d, ()
    if op in ('vshufps', 'vpshufd') and a[-1].val is not None:
        i, u = a[-1].val, 0
        s1, s2 = (a[1], a[2]) if op == 'vshufps' else (a[1], a[1])
        for k in range(4):
            s = s1 if k < 2 else s2
            if s.kind == 'v':
                u |= V(s.i, (1, 2, 4, 4)[i >> 2 * k & 3] | (8 if a[0].w == 256 else 0))
            else:
                u |= ad(s)
        if i < 4 and op == 'vshufps' and s1.kind == s2.kind == 'v' and s1.i == s2.i and i:
            return 0, d, [(V(a[0].i, 1), V(s1.i, (1, 2, 4, 4)[i])), (V(a[0].i, 6), V(s1.i, 1))]
        return u, d, ()
    m = re.fullmatch(r'v(add|sub|mul|div|max|min|and|or|xor|cmp|cmpneq)(ps|pd)|v(pand|por|pxor|paddd|psubd|pcmpgtd)', op)
    if m and a[0].kind == 'v':          # lane by lane
        u, cp = 0, []
        for x in a[1:3]:
            if x.kind == 'm':
                u |= ad(x)
                continue
            for k in range(3 if a[0].w == 128 else 4):
                two = m.group(2) == 'pd' and m.group(1) in ('add', 'sub', 'mul', 'div', 'max', 'min') and k < 2
                cp.append((V(a[0].i, 1 << k), V(x.i, 3 if two else 1 << k)))
        return u, d, cp
    if op == 'vhaddps' and a[1].kind == a[2].kind == 'v' and a[0].w == 128:
        q, x, y = a[0].i, a[1].i, a[2].i
        return 0, d, [(V(q, 1), V(x, 3)), (V(q, 2), V(x, 4)), (V(q, 4), V(y, 7))]
    u = 0
    for x in a[1:]:
        if x.kind != 'i':
            u |= rd(x)
    if a[0].kind == 'm':
        u |= ad(a[0])
    return u, d, ()


class Entry:
    def __init__(s, i):
        s.i, s.calls, s.open, s.region, s.drops, s.saved = i, [], False, set(), [], False


class Program:
    """All translated files: `ins` in one list, with their successors."""

    def __init__(s):
        s.consts, s.macros, s.unknown = {}, {}, set()
        s.files, s.ins, s.glob, s.notes = {}, [], {}, []
        s.tables = {}                       # {(file, table of distances): the jumps through it}
        s.ext_flags = set()

    def note(s, n, text):
        t = f'{n.file}:{n.line}: {text}: {n.raw}' if n else text
        if t not in s.notes:
            s.notes.append(t)

    def link(s, outside):
        """`outside`: the names that code written by hand refers to."""
        s.at = {}
        for f in s.files.values():
            f.code, f.nums, f.datal = {}, {}, set()
            pend, prev = {}, {}
            for k, it in enumerate(f.items):
                sec = f.secs[k]
                if it[0] == 'label':
                    pend.setdefault(sec, []).append((it[1], k))
                elif it[0] == 'ins':
                    n = it[1]
                    n.n = len(s.ins)
                    s.ins.append(n)
                    n.prev = prev.get(sec)
                    prev[sec] = n
                    n.labels = pend.pop(sec, [])
                    for name, at in n.labels:
                        if name.isdigit():
                            f.nums.setdefault(name, []).append((at, n))
                        else:
                            f.code[name] = n
                    n.fsrc = f
                elif it[0] == 'dir' and it[2] != 'soft':
                    d = it[1].split()[0]
                    if d in ('.ascii', '.asciz', '.byte', '.long', '.quad', '.short', '.word', '.float', '.double',
                             '.string', '.fill', '.zero') or d in s.macros or d in f.macros \
                       or d in ('.skip', '.space') and 'code' not in sec and sec != '.text':
                        for name, at in pend.pop(sec, []):
                            f.datal.add(name)
                        prev[sec] = None
        for f in s.files.values():
            for g in f.globals:
                if g in f.code:
                    s.glob[g] = f.code[g]
        s.entries = {}
        N = len(s.ins)
        for n in s.ins:
            nx = None
            n.succ, n.callee, n.target = [], None, None
        for n in s.ins:
            if n.prev is not None:
                n.prev.next = n
        for n in s.ins:
            if not hasattr(n, 'next'):
                n.next = None
        for n in s.ins:
            op = n.op
            p, c = cond_of(op)
            if p == 'j' or op in ('jmp', 'call'):
                o = n.ops[0]
                if o.kind == 'l':
                    n.target = s.resolve(n, o.name)
            for o in n.ops:
                t = o.sym if o.kind == 'm' else o.addr if o.kind == 'i' else None
                if t:
                    m = re.fullmatch(r'\s*(\d+[bf]|[A-Za-z_.$][\w.$]*)\s*', t)
                    if m and (m.group(1)[0].isdigit() or m.group(1) in n.fsrc.code or m.group(1) in s.glob):
                        x = s.resolve(n, m.group(1))
                        if x is not None:
                            s.entry(x).open = True
            if op == 'call':
                if n.target is not None:
                    s.entry(n.target).calls.append(n)
                elif n.ops[0].kind == 'r':      # through a table of distances: each of its targets is a routine
                    for x in s.table(n, None):
                        s.entry(x).open = True
        for f in s.files.values():
            for it in f.items:
                if it[0] == 'dir' and it[1].split()[0] in ('.quad', '.long') or it[0] == 'dir' and it[1].split()[0] in f.macros:
                    for w in re.findall(r'[A-Za-z_.$][\w.$]*', it[1]):
                        if w in f.code and '-' not in it[1]:
                            s.entry(f.code[w]).open = True
                        elif w in s.glob and '-' not in it[1]:
                            s.entry(s.glob[w]).open = True
        for n in s.ins:
            if getattr(n, 'whole', False):  # a routine written by hand keeps its own return address
                s.entry(n)
        s.stops = set()                     # own routines that end the program, or put the stack back to where a request began
        for f in s.files.values():
            for g in s.stopnames:
                if g in f.code:
                    s.stops.add(f.code[g].n)
                    s.entry(f.code[g])
        for g in outside:
            if g in s.glob:
                s.entry(s.glob[g]).open = True
        for f in s.files.values():
            for g in s.raw:
                if g in f.code:
                    s.entry(f.code[g])
        for n in s.ins:
            p, c = cond_of(n.op)
            x = []
            if n.op == 'jmp':
                if n.target is not None:
                    x = [n.target]
                elif n.ops[0].kind != 'l':
                    x = s.table(n) if n.ops[0].kind == 'r' else []
            elif n.op in ('ret', 'ud2') or n.op == 'syscall' and s.sysnum(n) in (60, 231, 15):
                pass
            else:
                if n.op == 'call' and n.ops[0].kind == 'l' and n.ops[0].name in NORETURN:
                    x = []
                elif n.next is not None:
                    x = [n.next]
                else:
                    s.note(n, 'code runs out here')
                if p == 'j' and n.target is not None:
                    x = x + [n.target]
            n.succ = x
    def regions(s):
        """What each routine consists of, with the code it goes on to in others.  Code that has
        dropped the return address belongs to the caller from there on."""
        for e in s.entries.values():
            e.region = set()
        more = {k: [e.i] for k, e in s.entries.items()}
        while more:
            k, st = more.popitem()
            e = s.entries[k]
            while st:
                n = st.pop()
                if n.n in e.region:
                    continue
                e.region.add(n.n)
                if n.n in s.dropped:
                    e.drops.append(n)
                    for q in list(s.callsof(e)):
                        more.setdefault(q, []).extend(n.succ)
                    continue
                st += n.succ
            for q in e.drops:
                for c in s.callsof(e):
                    if any(x.n not in s.entries[c].region for x in q.succ):
                        more.setdefault(c, []).extend(q.succ)
        s.returns = {}
        for e in s.entries.values():
            for k in e.region:
                n = s.ins[k]
                if n.op == 'ret' or n.op != 'call' and n.ops and n.ops[0].kind == 'l' and n.target is None:
                    s.returns.setdefault(k, set()).add(e.i.n)

    def table(s, n, unknown='where does it jump'):
        """The targets of a jump or a call through a table of distances, `.long label - table`."""
        k = n
        while k is not None and k.n > n.n - 8:
            for o in k.ops:
                if o.kind == 'm' and o.sym and k.op == 'lea' and (n.op == 'jmp' or s.leads(k, n)):
                    t, r = o.sym.strip(), []
                    for it in n.fsrc.items:
                        if it[0] == 'dir' and it[1].startswith('.long') and re.search(r'- *' + re.escape(t) + r'\b', it[1]):
                            r += [s.ins_at(n, x.split('-')[0].strip()) for x in split_args(it[1][5:])]
                    if r:
                        if n.op == 'jmp':       # (a routine that is called is entered at its name)
                            s.tables.setdefault((n.fsrc.name, t), []).append(n)
                        return r
            k = k.prev
        if unknown:
            s.note(n, unknown)
        return []

    def leads(s, k, n):
        """Is the address that k loads added to the register that n calls through?"""
        m = k.next
        while m is not None and m.n < n.n:
            if m.op == 'add' and [o.kind for o in m.ops] == ['r', 'r'] and m.ops[0].i == n.ops[0].i and m.ops[1].i == k.ops[0].i:
                return True
            m = m.next
        return False

    def callsof(s, e):
        """The routines (so far) that hold a call of e."""
        r = set()
        for c in e.calls:
            r |= {k for k, x in s.entries.items() if c.n in x.region}
        return r

    def ins_at(s, n, name):
        x = s.resolve(n, name)
        if x is None:
            raise PortError(f'{n.file}:{n.line}: {name}')
        return x

    def resolve(s, n, name):
        f = n.fsrc
        m = re.fullmatch(r'(\d+)([bf])', name)
        if m:
            l = f.nums.get(m.group(1), [])
            if m.group(2) == 'b':
                c = [x for at, x in l if at < n.pos]
                if c:
                    return c[-1]
            else:
                c = [x for at, x in l if at > n.pos]
                if c:
                    return c[0]
            return None
        if name in f.code:
            return f.code[name]
        return s.glob.get(name)

    def entry(s, n):
        if n.n not in s.entries:
            s.entries[n.n] = Entry(n)
        return s.entries[n.n]

    # -- system calls -------------------------------------------------------------------
    def sysnum(s, n):
        """The number of a system call that is set within the three instructions before it."""
        k = n
        for _ in range(3):
            if k.labels or k.prev is None:
                break
            k = k.prev
            if k.op == 'mov' and k.ops[0].kind == 'r' and k.ops[0].i == RAX and k.ops[1].kind == 'i':
                return k.ops[1].val
        return n.sys

    def find_sys(s):
        for n in s.ins:
            if n.op != 'syscall':
                continue
            k, q, only = n, 0, True
            while k.prev is not None and q < 40:
                if any(True for _ in k.labels) and k is not n and False:
                    break
                k = k.prev
                q += 1
                u, d, c = effects(k) if k.op not in ('call',) else (0, G(RAX), ())
                if d & G(RAX, 7):
                    if k.op == 'mov' and k.ops[1].kind == 'i' and k.ops[1].val is not None:
                        n.sys = k.ops[1].val
                        n.sysmov = k
                    elif k.op == 'xor' and k.ops[0].kind == k.ops[1].kind == 'r' and k.ops[1].i == RAX:
                        n.sys, n.sysmov = 0, k
                    if n.sys is not None and only and k.op == 'mov' and not k.labels and k.hand is None \
                            and n.hand is None:
                        k.hand = []             # the number stands in the macro of the call
                    break
                if u & G(RAX, 7) or k.op[0] == 'j' or k.op in ('call', 'ret') or k.next.labels:
                    only = False
            if n.sys is None and n.hand is None:
                s.note(n, 'which system call')

    # -- liveness -----------------------------------------------------------------------
    def liveness(s, upper_ok):
        ins = s.ins
        for n in ins:
            n.use, n.df, n.cp = effects(n)
            n.lin = n.lout = 0
            n.ext = False
            if n.ops and n.ops[0].kind == 'l' and n.target is None:
                n.ext = True
                f = n.ops[0].name
                n.use |= G(RSI) if f in NORETURN else ALLG | (ARGY if f in upper_ok else ARGV)
                if n.op == 'call':
                    n.df |= FLAGS
            elif n.op in ('call', 'jmp') and n.target is None:
                n.ext = True
                n.use |= ALLG | ARGV
        pred = [[] for _ in ins]
        for n in ins:
            for x in n.succ:
                pred[x.n].append(n.n)
        # who is to be looked at again when the live-in of an instruction changes
        for n in ins:
            if n.op == 'call' and n.target is not None:
                pred[n.target.n].append(n.n)
        retsof = {}
        for k, es in s.returns.items():
            for e in es:
                for c in s.entries[e].calls:
                    if c.next is not None:
                        retsof.setdefault(c.next.n, []).append(k)
        for k, v in retsof.items():
            pred[k] += v
        s.pred = pred
        s.retpoints = {k: [c.next.n for e in es for c in s.entries[e].calls if c.next is not None]
                       for k, es in s.returns.items()}
        s.retopen = {k: any(s.entries[e].open for e in es) for k, es in s.returns.items()}
        work = list(range(len(ins)))
        inq = [True] * len(ins)
        while work:
            k = work.pop()
            inq[k] = False
            n = ins[k]
            out = 0
            if n.op == 'call' and n.target is not None:
                out = n.target.lin
            else:
                for x in n.succ:
                    out |= x.lin
                if k in s.retpoints:
                    for r in s.retpoints[k]:
                        out |= ins[r].lin
                    if s.retopen[k]:
                        out |= ALLG | ARGV
            n.lout = out
            lin = n.use | (out & ~n.df)
            for d, x in n.cp:
                if out & d:
                    lin |= x
            if lin != n.lin:
                n.lin = lin
                for q in pred[k]:
                    if not inq[q]:
                        inq[q] = True
                        work.append(q)
        for n in ins:
            if n.ext and n.op == 'call' and n.lout & FLAGS:
                s.ext_flags.add((n.ops[0].name if n.ops[0].kind == 'l' else n.raw))

    # -- widths and constants -------------------------------------------------------------
    def widths(s):
        """n.w[r] = ('c', value) or the number of low bits that may be set, before n."""
        ins = s.ins
        top = tuple([64] * 16)

        def join(a, b):
            if a == b:
                return a
            return tuple(x if x == y else max(bits(x), bits(y)) for x, y in zip(a, b))
        for n in ins:
            n.w = None
        work = []

        def put(n, st):
            j = st if n.w is None else join(n.w, st)
            if j != n.w:
                n.w = j
                work.append(n)
        for e in s.entries.values():
            if e.open:
                put(e.i, top)
        for f in s.files.values():
            for g in f.globals:
                if g in s.raw and g in f.code:
                    put(f.code[g], top)
        n_iter = 0
        while work:
            n = work.pop()
            n_iter += 1
            st = s.step(n)
            if n.op == 'call' and n.target is not None:
                put(n.target, n.w)
                continue
            if n.n in s.retpoints:
                for r in s.retpoints[n.n]:
                    put(ins[r], st)
            for x in n.succ:
                put(x, st)
        for n in ins:
            if n.w is None:
                n.w = top
                n.dead = True
            else:
                n.dead = False

    def step(s, n):
        w = list(n.w)
        op, a = n.op, n.ops
        if n.ext and op == 'call':
            return tuple([64] * 16)

        def val(o, wd):
            if o.kind == 'i':
                return ('c', o.val & ((1 << wd) - 1)) if o.val is not None else 64
            if o.kind == 'r':
                x = w[o.i]
                if isinstance(x, tuple):
                    return ('c', x[1] & ((1 << wd) - 1))
                return min(x, wd) if wd >= 32 else x
            return min(wd, 64)
        d = a[0] if a else None
        if d is not None and d.kind == 'r' and op not in ('push', 'cmp', 'test', 'bt', 'call', 'jmp', 'mul', 'div'):
            full = d.w >= 32
            r = d.w
            if op == 'mov' or op == 'movabs':
                r = val(a[1], d.w)
                if not full and a[1].kind == 'r':
                    x = w[a[1].i]
                    r = x if isinstance(x, tuple) and x[1] < 1 << d.w else bits(x)
                elif not full and isinstance(r, int):
                    r = d.w if a[1].kind == 'm' else 64
                if r == 64 and d.w == 32:
                    r = 32
            elif op == 'movzx':
                r = val(a[1], a[1].w)
                if isinstance(r, int):
                    r = min(r, a[1].w)
            elif op in ('xor', 'sub') and a[1].kind == 'r' and a[1].i == d.i:
                r = ('c', 0)
            elif op == 'and' and a[1].kind == 'i' and a[1].val is not None and a[1].val >= 0:
                r = min(bits(w[d.i]), a[1].val.bit_length())
            elif op in ('or', 'xor') and full:
                r = min(d.w, max(bits(w[d.i]), bits(val(a[1], d.w)) if a[1].kind != 'm' else d.w))
            elif op == 'shr' and len(a) > 1 and a[1].kind == 'i' and full:
                r = max(min(bits(w[d.i]), d.w) - a[1].val, 0)
            elif op.startswith('set'):
                r = 1
            elif op.startswith('cmov'):
                r = max(min(bits(w[d.i]), d.w), min(bits(val(a[1], d.w)), d.w))
            elif op == 'pop':
                r = 64
            elif op == 'xchg':
                if a[1].kind == 'r':
                    x = w[a[1].i]
                    w[a[1].i] = min(bits(w[d.i]), d.w)
                    r = min(bits(x), d.w)
            elif op in ('vmovd',):
                r = 32
            elif not full:
                r = 33                          # arithmetic on a byte: not cut
            if not full:
                up = n.lout & G(d.i, 14 if d.w == 8 else 12)
                if up:                          # inserted: the rest stays
                    r = max(bits(w[d.i]), d.w)
                elif op in ('mov', 'movzx') or op.startswith('set'):
                    pass
                elif isinstance(r, int) and r != 33 and op != 'and':
                    r = 33
            w[d.i] = r
        elif op == 'mul':
            w[RAX] = a[0].w
            w[RDX] = a[0].w
        elif op == 'div':
            w[RAX] = w[RDX] = a[0].w
            if a[0].kind == 'r' and False:
                pass
        elif op == 'xchg' and a[1].kind == 'r':
            w[a[1].i] = a[1].w
        else:
            _, df, _ = n.use, n.df, 0
            for i in range(16):
                if df & G(i):
                    w[i] = 64
            if op == 'rdtsc':
                w[RAX] = w[RDX] = 32
            if op == 'lodsb':
                w[RAX] = max(bits(n.w[RAX]), 8) if n.lout & G(RAX, 14) else 8
            if op.startswith('rep') and 'cmps' not in op:
                w[RCX] = ('c', 0)
        return tuple(w)

    # -- the stack ------------------------------------------------------------------------
    def stacks(s):
        s.dropped = {}
        for _ in range(8):
            keep, k = list(s.notes), len(s.dropped)
            s.stacks1()
            if len(s.dropped) == k and _:
                break
            s.notes = keep
        else:
            raise PortError('the stacks do not settle')

    def caller(s, n):
        """The form of the stack at the calls of the routine n is in."""
        r = set()
        for c in n.entry.calls if getattr(n, 'entry', None) else ():
            r.add(c.st)
        r.discard(None)
        return r.pop() if len(r) == 1 else None

    def stacks1(s):
        for n in s.ins:
            n.st0, n.st = getattr(n, 'st', None), None
        work = []

        def put(n, st, frm):
            if st[0] == '?':
                x = s.dropped.get(frm.n)
                if x is None:
                    return
                st = x
            if n.st is None:
                n.entry = n.entry1 if n.n in s.entries else frm.entry
                n.st = st
                work.append(n)
            elif n.st != st:
                s.note(n, f'two forms of the stack {n.st} and {st} from {frm.file}:{frm.line}')
        for e in s.entries.values():
            e.i.entry1 = e.i.entry = e
            put(e.i, ('R',), e.i)
        for f in s.files.values():
            for g in s.raw:
                if g in f.code:
                    n = f.code[g]
                    n.st, n.entry1 = None, s.entry(n)
                    n.entry = n.entry1
                    put(n, ('K',), n)
        drops = []
        while work:
            n = work.pop()
            st = s.push(n)
            if st[0] == '?':
                drops.append(n)
            for x in n.succ:
                if x.st == ('K',) or st[0] == '?' and n.n not in s.dropped:
                    continue
                if x.n in s.stops:
                    continue
                if x.n in s.entries and st[0] != '?' and st != ('R',) and x.st == ('R',):
                    if not (st[0] == 'K'):
                        s.note(n, f'goes to a routine with {st} on the stack')
                    continue
                put(x, st, n)
        for n in drops:
            c = s.caller(n)
            if c is None:
                s.note(n, 'the return address is dropped and the callers differ')
            else:
                s.dropped[n.n] = c

    def push(s, n):
        st, op, a = n.st, n.op, n.ops
        if op == 'push':
            return st + (('P', 8),)
        if op == 'pop':
            return s.drop(n, st, 8)
        if op in ('sub', 'add') and a[0].kind == 'r' and a[0].i == RSP:
            if a[1].val is None:
                s.note(n, 'the frame is not a number')
                return st
            v = a[1].val if op == 'sub' else -a[1].val
            if v >= 0:
                return st + (('F', v),)
            return s.drop(n, st, -v)
        if op == 'and' and a[0].kind == 'r' and a[0].i == RSP:
            return st[:-1] + (('A', st[-1][1]),)
        if op == 'mov' and a[0].kind == 'r' and a[0].i == RSP:
            for k in range(len(st) - 1, 0, -1):
                if st[k][0] == 'A':
                    return st[:k]
            if st == ('K',) or a[1].kind == 'm':        # (another stack, which looks as this one)
                return st
            s.note(n, 'the stack pointer is set')
        if op == 'lea' and a[0].kind == 'r' and a[0].i == RSP:
            s.note(n, 'the stack pointer is set')
        return st

    def drop(s, n, st, k):
        while k > 0:
            if st == ('R',):
                return ('?',)
            if st == ('K',):
                s.note(n, 'pops what the kernel pushed')
                return st
            t, z = st[-1]
            if z <= k:
                k -= z
                st = st[:-1]
            else:
                if -(-z // 16) * 16 - -(-(z - k) // 16) * 16 != k:
                    s.note(n, f'a part of a frame of {z} is dropped')
                return st[:-1] + ((t, z - k),)
        return st

    def saves(s):
        """Which routines keep the return address on the stack.  Routines that share code
        do the same."""
        par = {k: k for k in s.entries}

        def find(x):
            while par[x] != x:
                par[x] = par[par[x]]
                x = par[x]
            return x
        # the body of a routine ends where it goes on in another one
        owner = {}
        for k, e in s.entries.items():
            if getattr(e.i, 'whole', False):
                e.body = {k}
                owner[k] = k
                continue
            seen, st = set(), [e.i]
            while st:
                n = st.pop()
                if n.n in seen:
                    continue
                seen.add(n.n)
                for x in n.succ if n.n not in s.dropped else ():
                    if x.n in s.entries and x.n != k and x.st == ('R',) and n.st is not None and s.push(n) != ('?',):
                        continue
                    if x.n == k:
                        continue
                    st.append(x)
            for q in e.drops:
                st = list(q.succ)
                while st:
                    n = st.pop()
                    if n.n in seen or n.n in s.entries:
                        continue
                    seen.add(n.n)
                    st += n.succ
            e.body = seen
            for q in seen:
                if q in owner:
                    par[find(k)] = find(owner[q])
                else:
                    owner[q] = k
        for e in s.entries.values():
            for q in e.drops:
                for c in e.calls:
                    par[find(e.i.n)] = find(owner[c.n])
        need = {}
        for k, e in s.entries.items():
            if any(s.ins[q].op == 'call' and not (s.ins[q].ops[0].kind == 'l' and s.ins[q].ops[0].name in NORETURN
                                                  and s.ins[q].target is None) for q in e.body):
                need[find(k)] = True
        for k, e in s.entries.items():
            e.saved = need.get(find(k), False) and e.i.st != ('K',)
        for n in s.ins:
            n.saved = False
            if n.op == 'call' and n.n not in owner:
                s.note(n, 'a call in no routine: nothing keeps the return address')
        for q, k in owner.items():
            s.ins[q].saved = s.entries[k].saved

    # -- flags ------------------------------------------------------------------------------
    def kinds(s):
        """n.fk: which kinds of flags may arrive: 1 = as cmp leaves them, 2 = a compare of floats."""
        for n in s.ins:
            n.fk = 0
        work = list(s.ins)
        while work:
            n = work.pop()
            if n.op in ('vucomiss', 'vucomisd'):
                o = 2
            elif n.df & (C | Z):
                o = 1
            else:
                o = n.fk
            t = []
            if n.op == 'call' and n.target is not None:
                t = [n.target]
            else:
                t = list(n.succ)
                if n.n in s.retpoints:
                    t += [s.ins[r] for r in s.retpoints[n.n]]
            for x in t:
                if o & ~x.fk:
                    x.fk |= o
                    work.append(x)


def bits(x):
    if isinstance(x, tuple):
        return x[1].bit_length()
    return x
