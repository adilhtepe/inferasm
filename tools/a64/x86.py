"""Reading the x86-64 sources of src/ (GNU as, Intel syntax): lines, macros, operands and
constants, and what every instruction reads and writes.  Used by port.py."""
import re

R64 = 'rax rcx rdx rbx rsp rbp rsi rdi r8 r9 r10 r11 r12 r13 r14 r15'.split()
R32 = 'eax ecx edx ebx esp ebp esi edi'.split() + [f'r{i}d' for i in range(8, 16)]
R16 = 'ax cx dx bx sp bp si di'.split() + [f'r{i}w' for i in range(8, 16)]
R8 = 'al cl dl bl spl bpl sil dil'.split() + [f'r{i}b' for i in range(8, 16)]
REGS = {}
for w, names in ((64, R64), (32, R32), (16, R16), (8, R8)):
    for i, n in enumerate(names):
        REGS[n] = (i, w)
RAX, RCX, RDX, RBX, RSP, RBP, RSI, RDI = range(8)
R11 = 11
PTR = {'byte': 8, 'word': 16, 'dword': 32, 'qword': 64, 'xmmword': 128, 'ymmword': 256}


class PortError(Exception):
    pass


class Reg:
    kind = 'r'

    def __init__(s, i, w):
        s.i, s.w = i, w

    def __repr__(s):
        return f'Reg({s.i},{s.w})'


class Vec:
    kind = 'v'

    def __init__(s, i, w):
        s.i, s.w = i, w


class Imm:
    kind = 'i'

    def __init__(s, text, val, addr=None):
        s.text, s.val, s.addr = text, val, addr     # addr: "offset sym"


class Mem:
    kind = 'm'

    def __init__(s, w, base, idx, scale, text, val, sym):
        s.w, s.base, s.idx, s.scale = w, base, idx, scale
        s.text, s.val, s.sym = text, val, sym       # the constant part; sym: [rip+...]


class Lab:
    kind = 'l'

    def __init__(s, name):
        s.name = name


class Ins:
    def __init__(s, file, line, op, args, com, raw):
        s.file, s.line, s.op, s.args, s.com, s.raw = file, line, op, args, com, raw
        s.succ, s.sys, s.labels, s.mac, s.sec, s.ops, s.pos = [], None, [], None, None, [], 0
        s.fused = s.hand = None


def split_comment(l):
    """The line without its comment, and the comment (or None)."""
    q = None
    i = 0
    while i < len(l):
        c = l[i]
        if q:
            if c == '\\':
                i += 1
            elif c == q:
                q = None
        elif c == '"':
            q = c
        elif c == "'" and i + 1 < len(l):
            i += 2 if l[i + 1] == '\\' else 1
            if i + 1 < len(l) and l[i + 1] == "'":
                i += 1
        elif c == '#':
            return l[:i], l[i + 1:].strip()
        elif c == '/' and l[i:i + 2] == '/*':
            e = l.find('*/', i)
            if e < 0:
                raise PortError('a comment over several lines: ' + l)
            if l[e + 2:].strip():
                l = l[:i] + ' ' + l[e + 2:]
                continue
            return l[:i], l[i + 2:e].strip()
        i += 1
    return l, None


def read_lines(path):
    """The lines of a file, a comment over several lines as one on each of them."""
    out, open_ = [], False
    for l in open(path).read().split('\n'):
        if open_:
            e = l.find('*/')
            out.append('# ' + (l if e < 0 else l[:e]).strip())
            open_ = e < 0
            continue
        if l.lstrip().startswith('/*') and '*/' not in l:
            out.append('# ' + l.lstrip()[2:].strip())
            open_ = True
            continue
        out.append(l)
    return out


def split_args(t):
    out, d, q, cur, i = [], 0, None, '', 0
    while i < len(t):
        c = t[i]
        if q:
            cur += c
            if c == '\\':
                i += 1
                cur += t[i]
            elif c == q:
                q = None
        elif c == '"':
            q = c
            cur += c
        elif c == "'" and i + 1 < len(t):
            k = 3 if t[i + 1] == '\\' else 2
            if i + k < len(t) and t[i + k] == "'":
                k += 1
            cur += t[i:i + k]
            i += k
            continue
        elif c in '[(':
            d += 1
            cur += c
        elif c in '])':
            d -= 1
            cur += c
        elif c == ',' and d == 0:
            out.append(cur.strip())
            cur = ''
        else:
            cur += c
        i += 1
    if cur.strip() or out:
        out.append(cur.strip())
    return out


LABEL = re.compile(r'\s*([A-Za-z_.$][\w.$\\@]*|\d+):(?!:)')
IDENT = re.compile(r"'(\\?.)'?|(?<![\w.$])([A-Za-z_.$][\w.$]*)|0x[0-9a-fA-F]+|\d+")
ESC = {'\\n': 10, '\\r': 13, '\\t': 9, '\\\\': 92, "\\'": 39, '\\"': 34, '\\0': 0}


def evaluate(text, look):
    """An assembler expression as a number, or None when it holds a name `look` does not know."""
    bad = []

    def sub(m):
        t = m.group(0)
        if t[0] == "'":
            c = m.group(1)
            return str(ESC[c] if len(c) > 1 else ord(c))
        if m.group(2):
            v = look(t)
            if v is None:
                bad.append(t)
                return '0'
            return f'({v})'
        return str(int(t, 0)) if t[0] != '0' or t[:2].lower() == '0x' or t == '0' else str(int(t, 8))
    e = IDENT.sub(sub, text)
    if bad:
        return None
    e = e.replace('/', '//').replace('!', ' not ')
    e = e.replace('||', ' or ').replace('&&', ' and ')
    try:
        return int(eval(e, {'__builtins__': {}}))
    except Exception:
        return None


class Macro:
    def __init__(s, name, params, body):
        s.name, s.params, s.body = name, params, body
        s.data = None


class Source:
    """One file of src/: `items` is a list of ('ins', Ins), ('label', name), ('dir', text,
    comment), ('text', line)."""

    def __init__(s, prog, name, lines):
        s.prog, s.name = prog, name
        s.items, s.consts, s.macros = [], {}, {}
        s.lines, s.globals = lines, set()
        s.nmac = 0


class Reader:
    def __init__(s, prog, src, incdir):
        s.prog, s.src, s.dir = prog, src, incdir
        s.sec = ['.text']
        s.cond = []             # a stack of [taken, any taken before]
        s.pos = {}              # section -> bytes since the last code in it, and
        s.epoch = {}            # how often there was code: only labels of one stretch have a distance
        s.syms = {}             # label -> (section, offset)
        s.secal, s.epal = {}, {}    # alignment of a section, of a stretch behind a .balign

    def look(s, name):
        if name == '.':
            return ('@', s.here(), s.pos.get(s.sec[-1], 0))
        for t in (s.src.consts, s.prog.consts):
            if name in t:
                return t[name]
        v = s.syms.get(name) or s.src_prev.get(name)
        if v:
            return ('@',) + v
        return s.later.get(name)        # (defined further down)

    def here(s):
        return s.sec[-1], s.epoch.get(s.sec[-1], 0)

    def num(s, text):
        """Value; differences of two addresses of one section are numbers too."""
        class A:
            def __init__(a, sec, off):
                a.sec, a.off = sec, off

            def __sub__(a, b):
                if isinstance(b, A):
                    if a.sec != b.sec:
                        raise ValueError
                    return a.off - b.off
                return A(a.sec, a.off - b)

            def __add__(a, b):
                return A(a.sec, a.off + b)
            __radd__ = __add__
        env = {}

        def look(n):
            v = s.look(n)
            if v is None:
                return None
            if isinstance(v, tuple):
                k = f'A{len(env)}'
                env[k] = A(v[1], v[2])
                return k
            return v
        bad = []

        def sub(m):
            t = m.group(0)
            if t[0] == "'":
                c = m.group(1)
                return str(ESC[c] if len(c) > 1 else ord(c))
            if m.group(2) or t == '.':
                v = look(t)
                if v is None:
                    bad.append(t)
                    return '0'
                return f'({v})'
            return str(int(t, 8) if re.fullmatch(r'0[0-7]+', t) else int(t, 0))
        t = re.sub(r"(?<![\w.$)'])\.(?![\w.$'])", ' .Lhere_ ', text)
        if '.Lhere_' in t:
            env['HERE'] = A(s.here(), s.pos.get(s.sec[-1], 0))
            t = t.replace('.Lhere_', 'HERE')
            s_look = look

            def look(n, s_look=s_look):
                return 'HERE' if n == 'HERE' else s_look(n)
        e = IDENT.sub(sub, t)
        if bad:
            return None
        e = e.replace('/', '//').replace('||', ' or ').replace('&&', ' and ')
        e = re.sub(r'!(?!=)', ' not ', e)
        env['__builtins__'] = {}
        try:
            v = eval(e, env)
            return None if isinstance(v, A) else int(v)
        except Exception:
            return None

    # -- macros and lines ---------------------------------------------------------------
    def run(s, prev):
        s.src_prev = prev
        s.later = dict(s.src.consts)
        s.src.items, s.src.secs, s.src.consts = [], [], {}
        s.src.nmac = 0
        s.feed([(l, i + 1) for i, l in enumerate(s.src.lines)], None)

    def put(s, it):
        s.src.items.append(it)
        s.src.secs.append(s.sec[-1])

    def feed(s, lines, mac):
        i = 0
        first = mac
        while i < len(lines):
            l, no = lines[i]
            i += 1
            code, com = split_comment(l)
            m = re.match(r'(\s*[\w.$]+:)\s*(\.(?:rept|irpc?)\s.*)', code)
            if m:                       # a label before a repetition: a line of its own
                lines = lines[:i] + [(m.group(2), no)] + lines[i:]
                code = m.group(1)
            t = code.strip()
            w = t.split(None, 1)
            d = w[0] if w else ''
            if d in ('.ifdef', '.ifndef', '.if', '.ifc', '.ifb', '.ifnb'):
                if s.cond and not s.cond[-1][0]:
                    s.cond.append([False, True])
                    continue
                a = w[1] if len(w) > 1 else ''
                if d == '.ifdef':
                    v = s.look(a.strip()) is not None and a.strip() not in ('MACOS', 'DARWIN_EMU')
                elif d == '.ifndef':
                    v = s.look(a.strip()) is None or a.strip() in ('MACOS', 'DARWIN_EMU')
                elif d == '.ifc':
                    x = split_args(a)
                    v = x[0] == x[1]
                elif d == '.ifb':
                    v = not a.strip()
                elif d == '.ifnb':
                    v = bool(a.strip())
                else:
                    v = s.num(a)
                    if v is None:
                        v = 0           # (the tests of sizes end in .error; the port has its own)
                s.cond.append([bool(v), bool(v)])
                continue
            if d == '.elseif':
                v = not s.cond[-1][1] and bool(s.num(w[1]))
                s.cond[-1] = [v, v or s.cond[-1][1]]
                continue
            if d == '.else':
                s.cond[-1][0] = not s.cond[-1][1]
                continue
            if d == '.endif':
                s.cond.pop()
                continue
            if s.cond and not s.cond[-1][0]:
                continue
            if d == '.macro':
                m = re.match(r'([\w$.]+)[\s,]*(.*)', w[1])
                body, depth = [], 1
                while True:
                    bl, bn = lines[i]
                    i += 1
                    bt = split_comment(bl)[0].split()
                    if bt and bt[0] == '.macro':
                        depth += 1
                    if bt and bt[0] == '.endm':
                        depth -= 1
                        if depth == 0:
                            break
                    body.append((bl, bn))
                ps = []
                for p in re.split(r'[\s,]+', m.group(2).strip()):
                    if p:
                        n, _, dv = p.partition('=')
                        ps.append((n, dv))
                mm = Macro(m.group(1), ps, body)
                s.src.macros[mm.name] = mm
                if s.is_data(mm):
                    s.put(('macro', mm, com))
                continue
            if d in ('.rept', '.irp', '.irpc'):
                body, depth = [], 1
                while True:
                    bl, bn = lines[i]
                    i += 1
                    bt = split_comment(bl)[0].split()
                    if bt and bt[0][-1] == ':':
                        bt = bt[1:]
                    if bt and bt[0] in ('.rept', '.irp', '.irpc'):
                        depth += 1
                    if bt and bt[0] == '.endr':
                        depth -= 1
                        if depth == 0:
                            break
                    body.append((bl, bn))
                if d == '.rept':
                    for _ in range(s.num(w[1])):
                        s.feed(body, mac)
                else:
                    p, *vals = [x for x in re.split(r'[\s,]+', w[1]) if x]
                    for v in vals:
                        s.feed([(re.sub(r'\\' + p + r'(?!\w)', lambda _: v, b), n) for b, n in body], mac)
                continue
            if not t:
                if com is not None and mac is None:
                    s.put(('text', '#' + (' ' + com if com else '')))
                elif mac is None:
                    s.put(('text', ''))
                continue
            while True:
                m = LABEL.match(code)
                if not m:
                    break
                n = m.group(1)
                s.put(('label', n))
                p = s.pos.setdefault(s.sec[-1], 0)
                if not n.isdigit():
                    s.syms[n] = (s.here(), p)
                code = code[m.end():]
            t = code.strip()
            if not t:
                if com:
                    s.put(('text', '                                    // ' + com))
                continue
            w = t.split(None, 1)
            d, a = w[0], (w[1].strip() if len(w) > 1 else '')
            mm = s.src.macros.get(d) or s.prog.macros.get(d)
            if mm:
                if s.is_data(mm):
                    s.put(('dir', t, com))
                    s.expand_data(mm, a, no)
                else:
                    s.src.nmac += 1
                    s.expand(mm, a, no, first or (t, com))
                continue
            m = re.match(r'([\w.$]+)\s*=\s*(.*)', t)
            if d[0] == '.' or m:
                s.directive(d, a, t, com)
                continue
            ins = Ins(s.src.name, no, d, a, com, t)
            if mac:
                ins.mac = mac
            ins.sec, ins.pos = s.sec[-1], len(s.src.items)
            s.operands(ins)
            s.put(('ins', ins))
            s.epoch[s.sec[-1]] = s.epoch.get(s.sec[-1], 0) + 1  # code has another length in the port
            s.pos[s.sec[-1]] = 0

    def is_data(s, mm):
        if mm.data is None:
            mm.data = True
            for l, _ in mm.body:
                c = split_comment(l)[0]
                while LABEL.match(c):
                    c = c[LABEL.match(c).end():]
                c = c.strip()
                if not c or c[0] == '.' or c[0] == '\\':
                    continue
                k = s.src.macros.get(c.split()[0]) or s.prog.macros.get(c.split()[0])
                if not k or not s.is_data(k):
                    mm.data = False
        return mm.data

    def subst(s, mm, a, no):
        vals = {}
        args = split_args(a) if ',' in a or '"' in a else a.split()
        pos = []
        for x in args:
            k = re.match(r'(\w+)=(.*)', x)
            if k and k.group(1) in dict(mm.params):
                vals[k.group(1)] = k.group(2)
            else:
                pos.append(x)
        for (n, dv), v in zip(mm.params, pos):
            vals[n] = v
        for n, dv in mm.params:
            vals.setdefault(n, dv)
        out = []
        for l, bn in mm.body:
            for n in sorted(vals, key=len, reverse=True):
                l = re.sub(r'\\' + n + r'(?!\w)(\\\(\))?', lambda _: vals[n], l)
            out.append((l.replace('\\@', str(s.src.nmac)).replace('\\()', ''), no))
        return out

    def expand(s, mm, a, no, mac):
        s.feed(s.subst(mm, a, no), mac)

    def expand_data(s, mm, a, no):
        """The constants and sizes a data macro makes; its lines go to the port as they are."""
        keep, s.src.items = s.src.items, []
        ks, s.src.secs = s.src.secs, []
        n = s.src.nmac
        s.feed(s.subst(mm, a, no), ('', None))
        labels = [i for i in s.src.items if i[0] == 'label']
        s.src.items, s.src.secs, s.src.nmac = keep, ks, n
        for i in labels:
            s.put(('hidden', i[1]))

    def directive(s, d, a, t, com):
        put = True
        cur = s.sec[-1]
        pos = s.pos.setdefault(cur, 0)
        n = 0
        if d in ('.equ', '.set'):
            k, e = split_args(a)
            v = s.num(e)
            if v is None:
                s.src.consts.pop(k, None)
                s.prog.unknown.add(k)
            else:
                s.src.consts[k] = v
        elif d in ('.text', '.data', '.bss'):
            s.sec[-1] = d
        elif d == '.section':
            s.sec[-1] = split_args(a)[0]
        elif d == '.pushsection':
            s.sec.append(split_args(a)[0])
        elif d == '.popsection':
            s.sec.pop()
        elif d in ('.balign', '.align'):
            v = s.num(split_args(a)[0])
            s.secal[cur] = max(s.secal.get(cur, 1), v)
            if s.epoch.get(cur, 0) and v > 1:
                n = None
                s.epal[cur, s.epoch[cur] + 1] = v
            else:
                n = -pos % v
        elif d in ('.skip', '.space', '.zero'):
            n = s.num(split_args(a)[0])
        elif d == '.lcomm':
            k, e = split_args(a)[:2]
            v = s.num(e)
            b = s.pos.setdefault('.bss', 0)
            if v is None:
                raise PortError(f'{s.src.name}: .lcomm {a}')
            al = 8 if v >= 8 else 4 if v >= 4 else 2 if v >= 2 else 1
            b += -b % al
            s.syms[k] = (('.bss', s.epoch.get('.bss', 0)), b)
            s.pos['.bss'] = b + v
            s.secal['.bss'] = max(s.secal.get('.bss', 1), al)
            s.put(('hidden', k))
        elif d in ('.ascii', '.asciz', '.string'):
            for x in split_args(a):
                q = re.sub(r'\\([0-7]{1,3}|x[0-9a-fA-F]+|.)', 'e', x.strip()[1:-1])
                n += len(q.encode()) + (d != '.ascii')
        elif d in ('.byte', '.short', '.word', '.hword', '.long', '.int', '.float', '.quad', '.double'):
            n = len(split_args(a)) * {'.byte': 1, '.short': 2, '.word': 2, '.hword': 2, '.quad': 8,
                                      '.double': 8}.get(d, 4)
        elif d == '.fill':
            x = split_args(a)
            c, z = s.num(x[0]), s.num(x[1]) if len(x) > 1 else 1
            n = c * z if c is not None and z is not None else None
        elif d in ('.include',):
            f = a.strip('"')
            if f.startswith('build/'):
                n = 16                  # the identity of the build
                t = t.replace('build/', 'build/a64/')
            elif f != 'defs.inc':
                keep, ks = s.src.items, s.src.secs
                s.src.items, s.src.secs = [], []
                s.feed([(l, 0) for l in read_lines(f'{s.dir}/{f}')], ('', None))
                lab = [i for i in s.src.items if i[0] in ('label', 'hidden')]
                s.src.items, s.src.secs = keep, ks
                s.put(('dir', t, com))
                for i in lab:
                    s.put(('hidden', i[1]))
                return
        elif d == '.intel_syntax':
            put = False
        elif d in ('.globl', '.global', '.weak', '.type', '.size', '.error', '.warning', '.hidden', '.incbin'):
            if d in ('.globl', '.global', '.weak'):
                for x in split_args(a):
                    s.src.globals.add(x)
        else:
            raise PortError(f'{s.src.name}: directive {t}')
        if n is None:
            s.epoch[cur] = s.epoch.get(cur, 0) + 1
            s.pos[cur] = 0
        elif n and d != '.lcomm':
            s.pos[cur] = pos + n
        if cur in ('.text', 'zcode') and (re.fullmatch(r'\.byte (0x66, 0x90|((0x66|0x2e), )*0x0f, 0x1f(, 0x[048][04])(, 0x00)*)', t)
                                          or d == '.skip' and re.search(r', 0x(90|cc)$', t)):
            put = False                 # an instruction that does nothing, and room between routines
        if put:
            s.put(('dir', t, com))

    def operands(s, ins):
        op = ins.op
        if op in ('rep', 'repe', 'repz', 'repne'):
            ins.op, ins.args = op + ' ' + ins.args, ''
            return
        a = split_args(ins.args)
        if (op[0] == 'j' or op == 'call') and '[' not in ins.args and ins.args not in REGS:
            ins.ops = [Lab(ins.args)]
        elif op[0] == 'f' and op[1:2] != 'e':
            ins.ops = []
        elif ins.args == 'al, ah':
            ins.op, ins.ops = 'xchg_al_ah', []
        else:
            ins.ops = [s.operand(x, op) for x in a]

    # -- operands -----------------------------------------------------------------------
    def operand(s, t, op):
        t = t.strip()
        if t in REGS:
            return Reg(*REGS[t])
        m = re.fullmatch(r'([xy])mm(\d+)', t)
        if m:
            return Vec(int(m.group(2)), 128 if m.group(1) == 'x' else 256)
        w = None
        m = re.match(r'(\w+)\s+ptr\s*(.*)', t)
        if m and m.group(1) in PTR:
            w, t = PTR[m.group(1)], m.group(2).strip()
        if t.startswith('['):
            return s.mem(t[1:t.rindex(']')], w)
        m = re.match(r'offset\s+(.*)', t)
        if m:
            v = s.num(m.group(1))
            return Imm(m.group(1), v, m.group(1) if v is None else None)
        return Imm(t, s.num(t))

    def mem(s, t, w):
        terms, d, cur, sg = [], 0, '', '+'
        q = 0
        while q < len(t):
            c = t[q]
            if c in '([':
                d += 1
            if c in ')]':
                d -= 1
            if c == "'":
                cur += t[q:q + 3]
                q += 3
                continue
            if d == 0 and c in '+-' and cur.strip() and cur.strip()[-1] not in '*/<>&|':
                terms.append((sg, cur.strip()))
                cur, sg = '', c
            elif d == 0 and c in '+-' and not cur.strip():
                sg = c if sg == '+' else '+' if c == '-' else '-'
            else:
                cur += c
            q += 1
        terms.append((sg, cur.strip()))
        base = idx = None
        scale, rip, rest = 1, False, []
        for sg, x in terms:
            if x == 'rip':
                rip = True
            elif x in REGS and REGS[x][1] == 64:
                if base is None:
                    base = REGS[x][0]
                elif idx is None:
                    idx = REGS[x][0]
                else:
                    raise PortError('three registers')
            else:
                m = re.fullmatch(r'(\w+)\s*\*\s*(.+)', x)
                m2 = re.fullmatch(r'(.+)\s*\*\s*(\w+)', x)
                if m and m.group(1) in REGS:
                    r, k = m.group(1), m.group(2)
                elif m2 and m2.group(2) in REGS:
                    r, k = m2.group(2), m2.group(1)
                else:
                    rest.append((sg, x))
                    continue
                k = s.num(k)
                if idx is not None:
                    if base is None and scale == 1:
                        base = idx
                    else:
                        raise PortError('two indices')
                idx, scale = REGS[r][0], k
        text = ''
        for sg, x in rest:
            text += (sg if text or sg == '-' else '') + x
        if rip:
            return Mem(w, None, None, 1, text, None, text)
        if idx == RSP:
            base, idx = idx, base
        val = s.num(text) if text else 0
        return Mem(w, base, idx, scale, text, val, None)
