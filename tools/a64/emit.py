"""The AArch64 instructions for one x86-64 instruction.  Used by port.py.

Flags.  Everything that sets flags leaves them as an AArch64 compare does, whose C is the
opposite of the carry of x86: jb is b.lo, jae b.hs.  A float compare has its own reading.
Vectors.  xmm3 is v3, the upper half of ymm3 v19."""
from flow import *

N64 = {k: v for k, v in enumerate(R64)}
N32 = {k: v for k, v in enumerate(R32)}
CC = {'e': 'eq', 'z': 'eq', 'ne': 'ne', 'nz': 'ne', 'b': 'lo', 'c': 'lo', 'nae': 'lo', 'ae': 'hs', 'nb': 'hs',
      'nc': 'hs', 'a': 'hi', 'nbe': 'hi', 'be': 'ls', 'na': 'ls', 'l': 'lt', 'nge': 'lt', 'ge': 'ge', 'g': 'gt',
      'le': 'le', 's': 'mi', 'ns': 'pl', 'o': 'vs', 'no': 'vc'}
FCC = {'b': 'lt', 'c': 'lt', 'nae': 'lt', 'ae': 'ge', 'nb': 'ge', 'nc': 'ge', 'a': 'gt', 'nbe': 'gt', 'be': 'le',
       'na': 'le', 'p': 'vs', 'np': 'vc'}
INV = {'eq': 'ne', 'ne': 'eq', 'lo': 'hs', 'hs': 'lo', 'hi': 'ls', 'ls': 'hi', 'lt': 'ge', 'ge': 'lt', 'gt': 'le',
       'le': 'gt', 'mi': 'pl', 'pl': 'mi', 'vs': 'vc', 'vc': 'vs'}
SYS = {35: 'nanosleep', 157: 'prctl', 0: 'read', 1: 'write', 3: 'close', 5: 'fstat', 9: 'mmap', 10: 'mprotect', 11: 'munmap', 13: 'rt_sigaction',
       15: 'rt_sigreturn', 27: 'mincore', 28: 'madvise', 39: 'getpid', 41: 'socket', 43: 'accept', 44: 'sendto',
       45: 'recvfrom', 48: 'shutdown', 49: 'bind', 50: 'listen', 54: 'setsockopt', 56: 'clone', 60: 'exit_thread', 74: 'fsync',
       77: 'ftruncate', 99: 'sysinfo', 149: 'mlock', 152: 'munlockall', 186: 'gettid', 202: 'futex', 203: 'setaffinity', 204: 'getaffinity',
       228: 'clock_gettime', 231: 'exit', 234: 'tgkill', 237: 'mbind', 309: 'getcpu'}
# those whose arguments differ: macros of a64/defs.inc
SYSM = {2: 'SYS_OPEN', 7: 'SYS_POLL', 27: 'SYS_MINCORE', 28: 'SYS_MADVISE', 82: 'SYS_RENAME', 87: 'SYS_UNLINK', 201: 'SYS_TIME'}


def bitmask(v, w):
    """Whether v is an immediate of the logical instructions."""
    m = (1 << w) - 1
    v &= m
    if v == 0 or v == m:
        return False
    for e in (2, 4, 8, 16, 32, 64):
        if e > w:
            break
        em = (1 << e) - 1
        p = v & em
        if all((v >> k & em) == p for k in range(0, w, e)):
            if p == 0 or p == em:
                continue
            for r in range(e):
                q = (p >> r | p << e - r) & em
                if q & q + 1 == 0:
                    return True
            return False
    return False


class Emitter:
    def __init__(s, prog, a64consts):
        s.p, s.known, s.out = prog, a64consts, []
        s.missing = set()

    # -- small helpers --------------------------------------------------------------------
    def o(s, t):
        s.buf.append(t)

    def note(s, t):
        s.p.note(s.n, t)

    def t(s):
        """A scratch register."""
        k = s.nt
        s.nt += 1
        if k > 5:
            raise PortError(f'{s.n.file}:{s.n.line}: no scratch register left: {s.n.raw}')
        return k

    def tn(s, k, w):
        return f't{k}' if w == 64 else f't{k}w'

    def rn(s, i, w):
        return ('sp' if i == RSP else N64[i]) if w == 64 else N32[i]

    def expr(s, text):
        """The text of a constant for the port, or None when it has names it cannot take."""
        for w in re.findall(r"(?<![\w'])[A-Za-z_.$][\w.$]*", re.sub(r"'\\?.'?|0x[0-9a-fA-F]+", '0', text)):
            if w in s.known or w in s.n.fsrc.consts:
                continue
            return None
        if re.search(r'\bt\d\b', text):
            return None
        return text.strip()

    def imm(s, text, val):
        if text is None:
            return f'#{val}'
        e = s.expr(text)
        if e is None or not e:
            return f'#{val}'
        if val is not None and val < 0 and not e.startswith('-'):
            return f'#{val}'
        return '#' + (e if re.fullmatch(r"[\w.$']+|'\\?.'|-\d+", e) else f'({e})')

    def movi(s, d, w, val, text=None):
        """d (a name) = val."""
        m = (1 << w) - 1
        if val is None:
            s.note('a number that is not known')
            s.o(f'mov {d}, #({text})')
            return
        u = val & m
        if u < 65536 or any(u == (u >> k & 0xffff) << k for k in range(16, w, 16)) or bitmask(u, w):
            s.o(f'mov {d}, ' + (s.imm(text, val) if text else f'#{hex(u) if u > 65535 else u}'))
            return
        if (~u & m) < 65536 or any((~u & m) == ((~u & m) >> k & 0xffff) << k for k in range(16, w, 16)):
            v = u - (1 << w)
            s.o(f'mov {d}, ' + (s.imm(text, val) if text and val < 0 else f'#{v}'))
            return
        first = True
        for k in range(0, w, 16):
            x = u >> k & 0xffff
            if x or k == 0 and False:
                s.o(f'{"movz" if first else "movk"} {d}, #{hex(x)}' + (f', lsl #{k}' if k else ''))
                first = False

    def addi(s, d, a, v, w, text=None, fl=''):
        """d = a + v (names)."""
        op, x = ('add', v) if v >= 0 else ('sub', -v)
        tx = text if v >= 0 else None
        if x == 0 and not fl:
            if d != a:
                s.o(f'mov {d}, {a}')
            return
        if x < 4096 or x & 0xfff == 0 and x < 1 << 24:
            s.o(f'{op}{fl} {d}, {a}, ' + (s.imm(tx, x) if x < 4096 else f'#{x}'))
        elif x < 1 << 24 and not fl:
            s.o(f'{op} {d}, {a}, #{x >> 12 << 12}')
            s.o(f'{op} {d}, {d}, #{x & 0xfff}')
        else:
            t = s.tn(s.t(), w)
            s.movi(t, w, x)
            if a == 'sp' or d == 'sp':
                s.o(f'{op}{fl} {d}, {a}, {t}, uxtx')
            else:
                s.o(f'{op}{fl} {d}, {a}, {t}')

    def spoff(s, off):
        """Where [rsp+off] of x86 is above sp."""
        x = y = 0
        st = s.n.st
        while True:
            for t, z in reversed(st[1:]):
                if off < x + z or (t in 'FA' and off == x + z and off and st is s.n.st):
                    return y + off - x
                x += z
                y += -(-z // 16) * 16
            if st[0] == 'K':
                return y + off - x
            if st is not s.n.st or off < x + 8:
                break
            st = s.p.caller(s.n)            # the frame of the caller
            if st is None:
                break
            x += 8
            y += 16 if s.n.saved else 0
        s.note('reaches past the return address')
        return y + off - x

    def sym(s, m):
        return m.sym.strip()

    def aligned(s, name, size):
        m = re.fullmatch(r'([A-Za-z_.$][\w.$]*)\s*(?:([+-].*))?', name)
        if not m:
            return False
        off = 0
        if m.group(2):
            off = s.p.number(s.n, '0' + m.group(2))
            if off is None:
                return False
        a = s.p.align_of(s.n, m.group(1))
        return a is not None and a[0] % size == 0 and (a[1] + off) % size == 0

    def symname(s, m):
        """The name in the port of what a [rip+...] operand names (constants inside it as they are)."""
        return m.sym.strip()

    def addr(s, m, size, plain=False, keep=None):
        """The address operand of a load or store of `size` bytes (0: any, only a register or
        a pair's offset is allowed)."""
        n = s.n
        if m.sym is not None:
            t = s.t()
            nm = s.symname(m)
            if not plain and size and s.aligned(nm, size):
                s.o(f'adrp t{t}, {nm}')
                return f'[t{t}, :lo12:{nm}]'
            s.o(f'LA t{t}, {nm}')
            return f'[t{t}]'
        v, text = m.val, m.text
        base = m.base
        if v is None and base is not None and m.idx is None and re.fullmatch(r'[A-Za-z_]\w*', m.text.strip()):
            t = s.t()                           # a variable at a distance in a register
            s.o(f'LA t{t}, {m.text.strip()}')
            s.o(f'add t{t}, t{t}, {s.rn(base, 64)}')
            return f'[t{t}]'
        if v is None:
            raise PortError(f'{n.file}:{n.line}: {n.raw}: displacement {m.text}')
        if base == RSP:
            v2 = s.spoff(v)
            if v2 != v:
                text = None
            v = v2
        b = s.rn(base, 64) if base is not None else None
        if m.idx is not None:
            k = m.scale.bit_length() - 1
            if 1 << k != m.scale:
                raise PortError(f'{n.file}:{n.line}: scale')
            i = N64[m.idx]
            if b is None:
                t = s.t()
                s.o(f'lsl t{t}, {i}, #{k}')
                b = f't{t}'
            elif v == 0 and not plain and size and (k == 0 or 1 << k == size):
                return f'[{b}, {i}' + (f', lsl #{k}]' if k else ']')
            else:
                t = s.t()
                if b == 'sp':
                    s.o(f'add t{t}, sp, {i}' + (f', lsl #{k}' if k else ''))
                else:
                    s.o(f'add t{t}, {b}, {i}' + (f', lsl #{k}' if k else ''))
                b = f't{t}'
        elif b is None:
            t = s.t()
            s.movi(f't{t}', 64, v)
            return f'[t{t}]'
        if v == 0:
            return f'[{b}]'
        if plain:
            z = size or 1
            if size and v % z == 0 and -64 * z <= v < 64 * z:
                return f'[{b}, {s.imm(text, v)}]'
        elif -256 <= v < 256 or 0 <= v < 4096 * size and v % size == 0:
            return f'[{b}, {s.imm(text, v)}]'
        t = s.t()
        if not plain and v > 0 and v < 1 << 24 and v % size == 0 and v & 0xfff and v & 0xfff < 4096 * size:
            s.o(f'add t{t}, {b}, #{v >> 12 << 12}')
            return f'[t{t}, #{v & 0xfff}]'
        s.addi(f't{t}', b, v, 64, text)
        return f'[t{t}]'

    def load(s, d, m, w, sx=None):
        """d: a pair (name64, name32)."""
        a = s.addr(m, w // 8)
        if sx:
            s.o(f'ldrs{ {8: "b", 16: "h", 32: "w"}[w]} {d[0] if sx == 64 else d[1]}, {a}')
        else:
            s.o(f'ldr{ {8: "b", 16: "h"}.get(w, "")} {d[0] if w == 64 else d[1]}, {a}')

    def store(s, r, m, w, a=None):
        s.o(f'str{ {8: "b", 16: "h"}.get(w, "")} {r}, {a or s.addr(m, w // 8)}')

    def reg(s, i):
        return (s.rn(i, 64), s.rn(i, 32))

    def tr(s):
        k = s.t()
        return (f't{k}', f't{k}w')

    def val(s, o, w, ext=None):
        """The name of a register with the value of o; ext 'u' / 's': extended to 32 bits
        when w is less."""
        if o.kind == 'r':
            if w >= 32:
                return s.rn(o.i, w)
            r = N32[o.i]
            if ext == 'u' and bits(s.n.w[o.i]) > w:
                t = s.tr()[1]
                s.o(f'uxt{"b" if w == 8 else "h"} {t}, {r}')
                return t
            if ext == 's':
                t = s.tr()[1]
                s.o(f'sxt{"b" if w == 8 else "h"} {t}, {r}')
                return t
            return r
        if o.kind == 'm':
            t = s.tr()
            s.load(t, o, w, 32 if ext == 's' and w < 32 else None)
            return t[0] if w == 64 else t[1]
        v = o.val
        if o.addr:
            t = s.tr()
            s.o(f'LA {t[0]}, {o.addr}')
            return t[0] if w == 64 else t[1]
        if w < 32:
            v &= (1 << w) - 1
            if ext == 's' and v >> w - 1:
                v -= 1 << w
        if v == 0:
            return 'xzr' if w == 64 else 'wzr'
        t = s.tr()[0 if w == 64 else 1]
        s.movi(t, max(w, 32), v, o.text)
        return t

    def upper(s, i, w):
        """Whether the bits above the w lowest of a register are read later."""
        return bool(s.n.lout & G(i, 14 if w == 8 else 12))

    def put(s, o, w, r):
        """Write the w bits of the register named r (its 32-bit name when w < 64) to o."""
        if o.kind == 'm':
            s.store(r, o, w)
        elif w >= 32:
            d = s.rn(o.i, w)
            if d != r:
                s.o(f'mov {d}, {r}')
        elif s.upper(o.i, w):
            s.o(f'bfi {N32[o.i] if not s.n.lout & G(o.i, 8) else N64[o.i]}, '
                f'{r if not s.n.lout & G(o.i, 8) else s.wide(r)}, #0, #{w}')
        elif N32[o.i] != r:
            s.o(f'mov {N32[o.i]}, {r}')

    def wide(s, r):
        if r == 'wzr':
            return 'xzr'
        if r[0] == 't':
            return r[:-1]
        return N64[R32.index(r)]

    # -- the instruction --------------------------------------------------------------------
    def emit(s, n):
        s.n, s.buf, s.nt = n, [], 0
        if n.st is None:
            s.note('not reached')
            n.st = ('R',)
        s.fl = n.lout & FLAGS & n.df
        if n.dead and n.op not in ('ret', 'jmp'):
            pass
        op = n.op
        p, c = cond_of(op)
        if n.fused == 'gone':
            return []
        if p == 'j':
            s.jcc(n, c)
        elif p == 'set':
            s.setcc(n, c)
        elif p == 'cmov':
            s.cmov(n, c)
        elif op.startswith('rep'):
            s.rep(n)
        elif op[0] == 'v' and op != 'vzeroupper':
            s.vec(n)
        else:
            f = getattr(s, 'i_' + op, None)
            if f is None:
                s.note('BY HAND')
                return [f'.error "{n.raw}"']
            f(n)
        return s.buf

    def i_nop(s, n):
        pass

    def i_ud2(s, n):
        s.o('udf #0')
    i_vzeroupper = i_sfence = i_lfence = i_nop

    def i_mov(s, n):
        d, a = n.ops
        if d.kind == 'r' and d.i == RSP:
            t = s.val(a, 64)
            s.o(f'mov sp, {t}')
            return
        w = d.w if d.kind == 'r' else a.w if a.kind == 'r' else d.w
        if w is None:
            raise PortError(f'{n.file}:{n.line}: size of {n.raw}')
        if d.kind == 'm':
            if a.kind == 'i' and a.addr:
                t = s.tr()
                s.o(f'LA {t[0]}, {a.addr}')
                r = t[0]
            else:
                r = s.val(a, w)
                if r == 'sp':
                    r = s.tr()[0]
                    s.o(f'mov {r}, sp')
            s.store(r, d, w)
            return
        if w >= 32:
            r = s.rn(d.i, w)
            if a.kind == 'i':
                if a.addr:
                    s.o(f'LA {s.rn(d.i, 64)}, {a.addr}')
                else:
                    s.movi(r, w, a.val, a.text)
            elif a.kind == 'm':
                s.load(s.reg(d.i), a, w)
            elif w == 32 or a.i != d.i:
                if a.i == d.i and bits(n.w[d.i]) <= 32:
                    return
                s.o(f'mov {r}, {s.rn(a.i, w)}')
            return
        if not s.upper(d.i, w):
            if a.kind == 'i':
                s.movi(N32[d.i], 32, a.val & (1 << w) - 1, a.text if a.val >= 0 else None)
            elif a.kind == 'm':
                s.load(s.reg(d.i), a, w)
            elif a.i != d.i:
                s.o(f'mov {N32[d.i]}, {N32[a.i]}')
            return
        s.put(d, w, s.val(a, w))
    i_movabs = i_mov

    def i_movzx(s, n):
        d, a = n.ops
        if a.kind == 'm':
            s.load(s.reg(d.i), a, a.w)
        elif bits(n.w[a.i]) <= a.w:
            if a.i != d.i:
                s.o(f'mov {N32[d.i]}, {N32[a.i]}')
        else:
            s.o(f'uxt{"b" if a.w == 8 else "h"} {N32[d.i]}, {N32[a.i]}')

    def i_movsx(s, n):
        d, a = n.ops
        if a.kind == 'm':
            s.load(s.reg(d.i), a, a.w, d.w)
        else:
            s.o(f'sxt{ {8: "b", 16: "h", 32: "w"}[a.w]} {s.rn(d.i, d.w)}, {N32[a.i]}')
    i_movsxd = i_movsx

    def i_cdqe(s, n):
        s.o('sxtw rax, eax')

    def i_lea(s, n):
        d, m = n.ops
        r = s.rn(d.i, d.w if d.w == 64 else 32)
        if m.sym is not None:
            s.o(f'LA {N64[d.i]}, {s.symname(m)}')
            return
        w = 64 if d.w == 64 else 32
        v, text = m.val, m.text
        if v is None and m.base is not None and m.idx is None and re.fullmatch(r'[A-Za-z_]\w*', m.text.strip()):
            t = s.t()                           # a variable at a distance in a register
            s.o(f'LA t{t}, {m.text.strip()}')
            s.o(f'add {N64[d.i]}, t{t}, {s.rn(m.base, 64)}')
            return
        if v is None:
            raise PortError(f'{n.file}:{n.line}: {n.raw}')
        if m.base == RSP:
            x = s.spoff(v)
            text = text if x == v else None
            v = x
            w = 64
            if n.st[-1][0] == 'P' and d.i != RSP:
                s.note('the address of something pushed')
        nm = lambda i: s.rn(i, w)
        if m.idx is None:
            if m.base is None:
                s.movi(r, w, v, text)
            else:
                s.addi(r, nm(m.base), v, w, text)
            return
        k = m.scale.bit_length() - 1
        sh = f', lsl #{k}' if k else ''
        if m.base is None:
            s.o(f'lsl {r}, {nm(m.idx)}, #{k}')
        else:
            s.o(f'add {r}, {nm(m.base)}, {nm(m.idx)}{sh}')
        if v:
            s.addi(r, r, v, w, text)

    def alu(s, n):
        op, (d, a) = n.op, n.ops
        w = d.w if d.kind == 'r' else a.w if a.kind == 'r' else d.w
        if d.kind == 'r' and d.i == RSP:
            return s.stackptr(n)
        if d.kind == a.kind == 'r' and d.i == a.i and op in ('xor', 'sub'):
            if d.kind == 'r' and w < 32 and s.upper(d.i, w):
                s.put(d, w, 'wzr')
            else:
                s.o(f'mov {N32[d.i]}, #0')
            if s.fl:
                s.o('cmp xzr, xzr')
            return
        if d.kind == a.kind == 'r' and d.i == a.i and op == 'sbb':
            s.o(f'csetm {s.rn(d.i, w)}, lo')
            if s.fl:
                s.note('flags of sbb')
            return
        if w < 32:
            return s.alu8(n, op, d, a, w)
        x = s.val(d, w) if d.kind == 'm' else s.rn(d.i, w)
        r = x
        fl = s.fl
        if op in ('adc', 'sbb'):
            return s.carry(n, op, d, a, w, x)
        if op in ('add', 'sub'):
            f = 's' if fl else ''
            if a.kind == 'i' and a.val is not None:
                v = a.val if op == 'add' else -a.val
                if fl & C and op == 'add' or -v > 4095 or v > 4095 or v == 0 and fl:
                    if abs(v) > 4095 or fl:
                        if (f or abs(v) >= 1 << 24):
                            t = s.val(a, w)
                            s.o(f'{op}{f} {r}, {x}, {t}')
                        else:
                            s.addi(r, x, v, w, a.text if op == 'add' else None)
                    else:
                        s.addi(r, x, v, w, a.text if op == 'add' else None, f)
                else:
                    k = abs(v)
                    s.o(f'{"add" if v >= 0 else "sub"}{f} {r}, {x}, {s.imm(a.text if a.val >= 0 else None, k)}')
            else:
                y = s.val(a, w)
                if y == 'sp' and op == 'add' and not f:
                    x, y = y, x             # (sp is the first of the two, or in a register)
                elif y == 'sp':
                    y = s.tr()[0]
                    s.o(f'mov {y}, sp')
                s.o(f'{op}{f} {r}, {x}, {y}')
            if op == 'add' and fl & C and n.fused != 'A':
                if fl & (Z | S | O):
                    s.note('carry of an addition together with other flags')
                t = s.tr()[0]
                s.o(f'cset {t}, hs')
                s.o(f'cmp xzr, {t}')
            if d.kind == 'm':
                s.store(r, d, w)
            return
        # and or xor
        z = {'and': 'and', 'or': 'orr', 'xor': 'eor'}[op]
        plain = not fl & C and op == 'and'
        f = 's' if fl and plain else ''
        if a.kind == 'i':
            u = a.val & (1 << w) - 1
            if bitmask(u, w):
                y = s.imm(a.text, a.val) if a.val >= 0 else f'#{hex(u)}'
            elif u == 0 and op != 'and':
                y = None
            else:
                y = s.val(a, w)
        else:
            y = s.val(a, w)
        if y is not None:
            s.o(f'{z}{f} {r}, {x}, {y}')
        if fl and not f:
            s.o(f'cmp {r}, #0')
        if d.kind == 'm':
            s.store(r, d, w)
    i_add = i_sub = i_and = i_or = i_xor = i_adc = i_sbb = alu

    def carry(s, n, op, d, a, w, x):
        r = x
        if op == 'sbb':
            f = 's' if s.fl else ''
            if a.kind == 'i' and a.val == -1 and not s.fl:
                # x + 1 - CF
                s.o(f'cinc {r}, {x}, hs')
            else:
                s.o(f'sbc{f} {r}, {x}, {s.val(a, w)}')
        else:
            if s.fl:
                s.note('flags of adc')
            if a.kind == 'i' and a.val == 0:
                s.o(f'cinc {r}, {x}, {"hs" if n.fused == "A" else "lo"}')
            elif n.fused == 'A':
                s.o(f'adc {r}, {x}, {s.val(a, w)}')
            else:
                y = s.val(a, w)
                t = s.tr()[0 if w == 64 else 1]
                s.o(f'cset {t}, lo')
                s.o(f'add {t}, {t}, {y}')
                s.o(f'add {r}, {x}, {t}')
        if d.kind == 'm':
            s.store(r, d, w)

    def alu8(s, n, op, d, a, w):
        fl = s.fl
        x = s.val(d, w)
        keep = d.kind == 'r' and s.upper(d.i, w)
        t = s.tr()[1] if keep else (N32[d.i] if d.kind == 'r' else x)
        z = {'and': 'and', 'or': 'orr', 'xor': 'eor', 'add': 'add', 'sub': 'sub'}.get(op)
        if z is None:
            s.note('BY HAND')
            return
        if op in ('add', 'sub'):
            if fl:
                y = s.val(a, w, None)
                h = 32 - w
                u = s.tr()[1]
                s.o(f'lsl {u}, {x}, #{h}')
                s.o(f'{op}s {u}, {u}, {y}, lsl #{h}')
                s.o(f'lsr {t}, {u}, #{h}')
                if op == 'add' and fl & C:
                    s.note('carry of an addition of bytes')
            elif a.kind == 'i':
                s.o(f'{z} {t}, {x}, {s.imm(a.text if a.val >= 0 else None, a.val & (1 << w) - 1)}')
            else:
                s.o(f'{z} {t}, {x}, {s.val(a, w)}')
        else:
            if a.kind == 'i':
                u = a.val & (1 << w) - 1
                if op == 'and' and bits(n.w[d.i] if d.kind == 'r' else w) <= w and not bitmask(u, 32) and bitmask(u | 0xffffffff << w & 0xffffffff, 32):
                    s.o(f'{z} {t}, {x}, #{hex(u | 0xffffffff << w & 0xffffffff)}')
                elif bitmask(u, 32):
                    s.o(f'{z} {t}, {x}, {s.imm(a.text if a.val >= 0 else None, u)}')
                else:
                    s.o(f'{z} {t}, {x}, {s.val(a, w)}')
            else:
                s.o(f'{z} {t}, {x}, {s.val(a, w)}')
            if fl:
                if fl & ~Z:
                    q = s.tr()[1]
                    s.o(f'sxt{"b" if w == 8 else "h"} {q}, {t}')
                    s.o(f'cmp {q}, #0')
                else:
                    s.o(f'tst {t}, #{hex((1 << w) - 1)}')
        s.put(d, w, t)

    def i_cmp(s, n):
        a, b = n.ops
        w = a.w if a.kind == 'r' else b.w if b.kind == 'r' else a.w
        if w is None:
            raise PortError(f'{n.file}:{n.line}: size of {n.raw}')
        if n.fused and n.fused != 'A':
            return s.fuse(n, a, w)
        fl = n.lout & FLAGS
        if not fl:
            s.note('a compare whose flags nobody reads')
            return
        if w >= 32:
            x = s.val(a, w)
            if x in ('xzr', 'wzr'):
                x = s.tr()[0 if w == 64 else 1]
                s.o(f'mov {x}, #0')
            s.cmpv(x, b, w)
            return
        if fl & S and not fl & O and not fl & (C | Z):
            x = s.val(a, w)
            y = s.val(b, w)
            t = s.tr()[1]
            s.o(f'lsl {t}, {x}, #{32 - w}')
            s.o(f'cmp {t}, {y}, lsl #{32 - w}')
            return
        if fl & (S | O):
            if fl & C:
                s.note('signed and unsigned flags of a compare of bytes')
            e = 's'
        else:
            e = 'u'
        x = s.val(a, w, e)
        if b.kind == 'i':
            v = b.val & (1 << w) - 1
            if e == 's' and v >> w - 1:
                v -= 1 << w
            if abs(v) < 4096:
                s.o(f'{"cmp" if v >= 0 else "cmn"} {x}, {s.imm(b.text if b.val == v else None, abs(v))}')
                return
        s.o(f'cmp {x}, {s.val(b, w, e)}')

    def cmpv(s, x, b, w):
        if b.kind == 'i' and b.val is not None:
            v = b.val
            if v >> w - 1 == 1:
                v -= 1 << w
            if abs(v) < 4096 or abs(v) & 0xfff == 0 and abs(v) < 1 << 24:
                s.o(f'{"cmp" if v >= 0 else "cmn"} {x}, '
                    + (s.imm(b.text if v >= 0 else None, abs(v)) if abs(v) < 4096 else f'#{abs(v)}'))
                return
        s.o(f'cmp {x}, {s.val(b, w)}')

    def i_test(s, n):
        a, b = n.ops
        w = a.w if a.kind == 'r' else b.w if b.kind == 'r' else a.w
        if n.fused and n.fused != 'A':
            return s.fuse(n, a, w)
        fl = n.lout & FLAGS
        if not fl:
            s.note('a test whose flags nobody reads')
            return
        same = a.kind == b.kind == 'r' and a.i == b.i
        if w >= 32:
            x = s.val(a, w)
            if same:
                s.o(f'cmp {x}, #0')
                return
            if b.kind == 'i':
                u = b.val & (1 << w) - 1
                y = (s.imm(b.text, b.val) if b.val >= 0 else f'#{hex(u)}') if bitmask(u, w) else s.val(b, w)
            else:
                y = s.val(b, w)
            if fl & C:
                t = s.tr()[0 if w == 64 else 1]
                s.o(f'and {t}, {x}, {y}')
                s.o(f'cmp {t}, #0')
            else:
                s.o(f'tst {x}, {y}')
            return
        if same:
            x = s.val(a, w, 's' if fl & (S | O) else 'u')
            s.o(f'cmp {x}, #0')
            return
        x = s.val(a, w)
        if b.kind == 'i':
            u = b.val & (1 << w) - 1
            y = s.imm(b.text if b.val == u else None, u) if bitmask(u, 32) else s.val(b, w)
            if not fl & ~Z:
                s.o(f'tst {x}, {y}')
                return
        else:
            y = s.val(b, w)
        t = s.tr()[1]
        s.o(f'and {t}, {x}, {y}')
        if fl & ~Z:
            s.o(f'sxt{"b" if w == 8 else "h"} {t}, {t}')
            s.o(f'cmp {t}, #0')
        else:
            s.o(f'tst {t}, #{hex((1 << w) - 1)}')

    def fuse(s, n, a, w):
        """A compare with zero (or the test of one bit) that the branch after it makes itself."""
        k, f = n.fused
        if k in ('cbz', 'cbnz'):
            n.freg = s.val(a, w, 'u' if w < 32 else None)
        else:
            n.freg = s.val(a, w)

    def i_inc(s, n):
        d = n.ops[0]
        w = d.w
        op = 'add' if n.op == 'inc' else 'sub'
        if w < 32:
            return s.alu8(n, op, d, Imm('1', 1), w)
        x = s.val(d, w)
        if n.lout & C and s.fl:
            s.note('inc: the carry of before and its own flags')
        s.o(f'{op}{"s" if s.fl else ""} {x}, {x}, #1')
        if d.kind == 'm':
            s.store(x, d, w)
    i_dec = i_inc

    def i_neg(s, n):
        d = n.ops[0]
        x = s.val(d, d.w)
        if d.w < 32:
            s.note('BY HAND')
        s.o(f'neg{"s" if s.fl else ""} {x}, {x}')
        if d.kind == 'm':
            s.store(x, d, d.w)

    def i_not(s, n):
        d = n.ops[0]
        x = r = s.val(d, d.w)
        if d.kind == 'r' and d.w < 32 and s.upper(d.i, d.w):
            r = s.tr()[1]                   # the bits above stay
        s.o(f'mvn {r}, {x}')
        s.put(d, d.w, r)

    def i_imul(s, n):
        d = n.ops[0]
        w = d.w
        r = s.rn(d.i, w)
        if s.fl:
            s.note('flags of imul')
        if len(n.ops) == 2:
            x, b = r, n.ops[1]
        else:
            x, b = s.val(n.ops[1], w), n.ops[2]
        if b.kind == 'i' and b.val > 0 and b.val & b.val - 1 == 0:
            s.o(f'lsl {r}, {x}, #{b.val.bit_length() - 1}')
        else:
            s.o(f'mul {r}, {x}, {s.val(b, w)}')

    def i_mul(s, n):
        a = n.ops[0]
        if a.w == 64:
            r = s.val(a, 64)
            if s.fl & C or n.lout & G(RDX):
                t = s.tr()[0]
                s.o(f'umulh {t}, rax, {r}')
                s.o(f'mul rax, rax, {r}')
                if n.lout & G(RDX):
                    s.o(f'mov rdx, {t}')
                if s.fl & C:
                    s.o(f'cmp xzr, {t}')
            else:
                s.o(f'mul rax, rax, {r}')
        else:
            r = s.val(a, 32)
            t = s.tr()[0]
            s.o(f'umull {t}, eax, {r}')
            if n.lout & G(RDX):
                s.o(f'lsr rdx, {t}, #32')
            s.o(f'mov eax, {t}w')
            if s.fl:
                s.note('flags of a 32-bit mul')
        if s.fl & ~C:
            s.note('flags of mul')

    def i_div(s, n):
        a = n.ops[0]
        if bits(n.w[RDX]) != 0:
            s.note(f'div with rdx not known to be 0')
        w = a.w
        ax, dx = ('rax', 'rdx') if w == 64 else ('eax', 'edx')
        r = s.val(a, w)
        if n.lout & G(RDX):
            t = s.tr()[0 if w == 64 else 1]
            s.o(f'udiv {t}, {ax}, {r}')
            s.o(f'msub {dx}, {t}, {r}, {ax}')
            if n.lout & G(RAX):
                s.o(f'mov {ax}, {t}')
        else:
            s.o(f'udiv {ax}, {ax}, {r}')

    def shift(s, n):
        op, d = n.op, n.ops[0]
        w = d.w
        c = n.ops[1] if len(n.ops) > 1 else Imm('1', 1)
        a = {'shl': 'lsl', 'shr': 'lsr', 'sar': 'asr', 'rol': 'ror', 'ror': 'ror'}[op]
        fl = s.fl
        x = s.val(d, w, {'shr': 'u', 'sar': 's'}.get(op) if w < 32 else None)
        r = x if d.kind == 'm' or w >= 32 else s.tr()[1] if s.upper(d.i, w) else N32[d.i]
        if d.kind == 'r' and w >= 32:
            r = s.rn(d.i, w)
        if w < 32 and op in ('rol', 'ror'):
            s.note('BY HAND')
        cb = None
        if fl & C:
            if c.kind != 'i':
                s.note('carry of a shift by cl')
            if fl & (Z | S | O):
                s.note('carry of a shift together with other flags')
            cb = s.tr()[0 if w == 64 else 1]
            s.o(f'ubfx {cb}, {x}, #{w - c.val if op == "shl" else c.val - 1}, #1')
        if c.kind == 'i':
            v = c.val
            if op == 'rol':
                s.o(f'ror {r}, {x}, #{w - v}')
            else:
                s.o(f'{a} {r}, {x}, {s.imm(c.text, v)}')
        else:
            if fl:
                s.note('flags of a shift by cl')
            y = s.rn(RCX, w if w == 64 else 32)
            if op == 'rol':
                t = s.tr()[0 if w == 64 else 1]
                s.o(f'neg {t}, {y}')
                y = t
            s.o(f'{a} {r}, {x}, {y}')
        if cb:
            s.o(f'cmp {"xzr" if w == 64 else "wzr"}, {cb}')
        elif fl:
            if w < 32:
                s.o(f'tst {r}, #{hex((1 << w) - 1)}')
                if fl & S:
                    s.note('sign of a shift of a byte')
            else:
                s.o(f'cmp {r}, #0')
        s.put(d, w, r)
    i_shl = i_shr = i_sar = i_rol = i_ror = shift

    def i_bt(s, n):
        d, b = n.ops
        w = d.w if d.kind == 'r' else b.w if b.kind == 'r' and d.w is None else d.w
        if n.op == 'bt' and b.kind == 'r' and d.kind == 'm':
            w = b.w
        one = 0 if w == 64 else 1
        a = None
        if d.kind == 'r':
            x = s.rn(d.i, w)
        elif b.kind == 'i':
            x = s.val(d, w)
        else:
            t = s.tr()[0]
            u = s.t()
            bb = s.addr(d, 0, True)[1:-1]
            s.o(f'lsr {t}, {N64[b.i]}, #{w.bit_length() - 1}')
            s.o(f'add t{u}, {bb}, {t}, lsl #{3 if w == 64 else 2}')
            a = f'[t{u}]'
            x = s.tr()[one]
            s.o(f'ldr {x}, {a}')
        z = 'xzr' if w == 64 else 'wzr'
        if isinstance(n.fused, tuple):
            if b.kind == 'i':
                n.freg, n.fbit = x, b.val
            else:
                t = s.tr()[one]
                s.o(f'lsr {t}, {x}, {s.rn(b.i, w)}')
                n.freg, n.fbit = t, 0
        elif n.lout & C:
            t = s.tr()[one]
            if b.kind == 'i':
                s.o(f'ubfx {t}, {x}, {s.imm(b.text, b.val)}, #1')
            else:
                s.o(f'lsr {t}, {x}, {s.rn(b.i, w)}')
                s.o(f'and {t}, {t}, #1')
            s.o(f'cmp {z}, {t}')
        if n.op == 'bt':
            if not n.lout & C and not isinstance(n.fused, tuple):
                s.note('bt whose carry nobody reads')
            return
        z = 'orr' if n.op == 'bts' else 'bic'
        if b.kind == 'i':
            if n.op == 'bts':
                s.o(f'orr {x}, {x}, {s.one(b)}')
            else:
                s.o(f'and {x}, {x}, #{hex(~(1 << b.val) & (1 << w) - 1)}')
        else:
            t = s.tr()[one]
            s.o(f'mov {t}, #1')
            s.o(f'lsl {t}, {t}, {s.rn(b.i, w)}')
            s.o(f'{z} {x}, {x}, {t}')
        if d.kind == 'm':
            if a:
                s.o(f'str {x}, {a}')
            else:
                s.store(x, d, w)
    i_bts = i_btr = i_bt

    def one(s, b):
        e = s.expr(b.text)
        return f'#(1 << {e})' if e and not e.isdigit() else f'#{hex(1 << b.val)}'

    def i_bsf(s, n):
        d, a = n.ops
        if s.fl:
            s.note('flags of bsf')
        t = s.tr()[0 if d.w == 64 else 1]
        s.o(f'rbit {t}, {s.val(a, d.w)}')
        s.o(f'clz {s.rn(d.i, d.w)}, {t}')

    def i_bsr(s, n):
        d, a = n.ops
        if s.fl:
            s.note('flags of bsr')
        r = s.rn(d.i, d.w)
        s.o(f'clz {r}, {s.val(a, d.w)}')
        s.o(f'eor {r}, {r}, #{d.w - 1}')

    def i_xchg(s, n):
        a, b = n.ops
        if a.kind == b.kind == 'r':
            w = a.w
            if w < 32:
                s.note('BY HAND')
            t = s.tr()[0 if w == 64 else 1]
            s.o(f'mov {t}, {s.rn(a.i, w)}')
            s.o(f'mov {s.rn(a.i, w)}, {s.rn(b.i, w)}')
            s.o(f'mov {s.rn(b.i, w)}, {t}')
            return
        m, r = (a, b) if a.kind == 'm' else (b, a)
        if r.w < 32:
            s.note('BY HAND')
        s.o(f'swpal {s.rn(r.i, r.w)}, {s.rn(r.i, r.w)}, {s.addr(m, 0, True)}')

    def i_xchg_al_ah(s, n):
        s.o('rev16 eax, eax')
        if n.lout & G(RAX, 12):
            s.note('the upper half of eax after xchg al, ah')

    def i_stc(s, n):
        if n.lout & FLAGS & ~C:
            s.note('stc and other flags')
        s.o('cmn xzr, xzr')

    def i_clc(s, n):
        if n.lout & FLAGS & ~C:
            s.note('clc and other flags')
        s.o('cmp xzr, xzr')

    def i_cmc(s, n):
        t = s.tr()[0]
        s.o(f'cset {t}, hs')
        s.o(f'cmp xzr, {t}')

    def i_prefetcht0(s, n):
        s.o(f'prfm pldl1keep, {s.addr(n.ops[0], 8)}')

    def i_rdtsc(s, n):
        t = s.tr()[0]
        s.o(f'mrs {t}, cntvct_el0')
        s.o(f'mov eax, {t}w')
        s.o(f'lsr rdx, {t}, #32')

    def i_stosb(s, n):
        s.o('strb eax, [rdi], #1')

    def i_stosq(s, n):
        s.o('str rax, [rdi], #8')

    def i_lodsb(s, n):
        if s.upper(RAX, 8):
            t = s.tr()[1]
            s.o(f'ldrb {t}, [rsi], #1')
            s.put(Reg(RAX, 8), 8, t)
        else:
            s.o('ldrb eax, [rsi], #1')

    def rep(s, n):
        x = n.op.split()[1]
        if x[:4] != 'cmps' and n.lout & FLAGS:
            s.note('flags over a rep')
        k = {'movsb': 'REP_MOVSB', 'movsw': 'REP_MOVSW', 'movsq': 'REP_MOVSQ', 'movsd': 'REP_MOVSD', 'stosb': 'REP_STOSB',
             'stosq': 'REP_STOSQ', 'stosd': 'REP_STOSD', 'cmpsb': 'REPE_CMPSB', 'cmpsq': 'REPE_CMPSQ',
             'cmpsd': 'REPE_CMPSD'}[x]
        if x == 'stosb' and n.w[RAX] == ('c', 0) or x in ('stosq', 'stosd') and n.w[RAX] == ('c', 0):
            pass
        s.o(k)

    # -- the stack, calls and jumps ---------------------------------------------------------
    def stackptr(s, n):
        op, a = n.op, n.ops[1]
        if op == 'and':
            t = s.tr()[0]
            s.o(f'mov {t}, sp')
            s.o(f'and sp, {t}, #{a.val}')
            return
        r16 = lambda v: -(-v // 16) * 16
        if op == 'sub':
            s.addi('sp', 'sp', -r16(a.val), 64)
            return
        k, y = a.val, 0
        for t, z in reversed(n.st[1:]):
            if k <= 0:
                break
            if z <= k:
                y += r16(z)
                k -= z
            else:
                y += r16(z) - r16(z - k)
                k = 0
        if k > 0:
            if n.st[0] == 'R':
                if n.saved:
                    y += 16
                k -= 8
            if k:
                s.note('the stack is dropped past the return address')
        if y:
            s.addi('sp', 'sp', y, 64)

    def i_push(s, n):
        a = n.ops[0]
        s.o(f'PUSH {s.val(a, 64)}')

    def i_pop(s, n):
        d = n.ops[0]
        if n.st == ('R',):
            s.note('pops the return address')
        if d.kind == 'r':
            s.o(f'POP {N64[d.i]}')
        else:
            t = s.tr()[0]
            s.o(f'POP {t}')
            n2 = n.st
            n.st = n.st[:-1]
            s.store(t, d, 64)
            n.st = n2

    def i_ret(s, n):
        if n.saved:
            s.o('POP x30')
        s.o('ret')

    def i_call(s, n):
        a = n.ops[0]
        if a.kind == 'l':
            s.o(f'bl {a.name}')
        else:
            s.o(f'blr {s.val(a, 64)}')

    def leave(s, n):
        """How a jump out of a routine finds the return address: (text before, label)."""
        a = n.ops[0]
        t = n.target
        if t is None:
            return n.saved, a.name
        if t.n in s.p.entries and t.st == ('R',) and s.p.push(n) == ('R',):
            e = s.p.entries[t.n]
            if n.saved and e.saved and t.fsrc is n.fsrc and t.sec == n.sec:
                return False, s.inner(t)
            if n.saved:
                return True, a.name
        return False, a.name

    def distances(s, f, text):
        """A line of a table of distances, `.long label - table`.  The jump through it leaves x30 where it
        is, so a target that is a routine of its own is entered behind its PUSH x30 when the jump stands
        behind one, as by a jump to its name (leave)."""
        jumps = next((v for (name, tab), v in s.p.tables.items()
                      if name == f.name and re.search(r'- *' + re.escape(tab) + r'\b', text)), None)     # (as table)
        if not jumps:
            return text
        for x in dict.fromkeys(a.split('-')[0].strip() for a in split_args(text[5:])):
            t = s.p.ins_at(jumps[0], x)
            if t.n not in s.p.entries or t.st != ('R',):
                continue
            saved = s.p.entries[t.n].saved
            for n in jumps:
                if n.saved != jumps[0].saved or n.saved and not (saved and t.fsrc is f and t.sec == n.sec):
                    s.p.note(n, f'BY HAND: the table leads to {x}, which has the return address elsewhere')
            if saved and jumps[0].saved:
                text = re.sub(rf'(?<![\w.$]){re.escape(x)}(?=\s*-)', lambda _: s.inner(t), text)
        return text

    def inner(s, t):
        t.inner = True
        nm = [l for l, _ in t.labels if not l.isdigit()]
        if not nm:
            raise PortError(f'{t.file}:{t.line}: a routine without a name')
        return ('' if nm[0].startswith('.L') else '.L') + nm[0] + '_in'

    def i_jmp(s, n):
        a = n.ops[0]
        if a.kind == 'l':
            pop, l = s.leave(n)
            if pop:
                s.o('POP x30')
            s.o(f'b {l}')
        else:
            r = s.val(a, 64)
            if n.saved and not n.succ:
                s.o('POP x30')
            s.o(f'br {r}')

    def jcc(s, n, c):
        pop, l = s.leave(n)
        if n.fused == 'done':
            q = n.prev
            k = q.fused[0]
            if k in ('cbz', 'cbnz'):
                f = (k, q.freg)
                g = ('cbnz' if k == 'cbz' else 'cbz', q.freg)
            else:
                b = getattr(q, 'fbit', q.fused[1])
                f = (k, f'{q.freg}, #{b}')
                g = ('tbnz' if k == 'tbz' else 'tbz', f'{q.freg}, #{b}')
            if pop:
                s.o(f'{g[0]} {g[1]}, 199f')
                s.o('POP x30')
                s.o(f'b {l}')
                s.o('199:')
            else:
                s.o(f'{f[0]} {f[1]}, {l}')
            return
        if n.fk == 2 and c in ('ne', 'nz') and not pop:     # (not taken for a NaN)
            s.o('b.vs 199f')
            s.o(f'b.ne {l}')
            s.o('199:')
            return
        cc = s.cc(n, c)
        for x in cc[:-1]:
            if pop:
                s.note('BY HAND')
            s.o(f'b.{x} {l}')
        if pop:
            s.o(f'b.{INV[cc[-1]]} 199f')
            s.o('POP x30')
            s.o(f'b {l}')
            s.o('199:')
        else:
            s.o(f'b.{cc[-1]} {l}')

    def cc(s, n, c):
        if n.fk == 3:
            s.note('flags of two kinds')
        if n.fk == 2:
            if c in FCC:
                return [FCC[c]]
            if c in ('e', 'z'):
                return ['eq', 'vs']
            if c in ('ne', 'nz'):
                s.note('BY HAND: the flag of unequal floats')
                return ['ne']
            s.note('condition after a float compare')
        if c in ('p', 'np'):
            s.note('parity')
            return ['vs']
        if n.fused == 'A':
            if COND[c] == C:
                return [INV[CC[c]]]
            s.note('condition after an addition')
        return [CC[c]]

    def setcc(s, n, c):
        d = n.ops[0]
        cc = s.cc(n, c)
        if d.kind == 'r' and not s.upper(d.i, 8):
            r = N32[d.i]
        else:
            r = s.tr()[1]
        if len(cc) == 1:
            s.o(f'cset {r}, {cc[0]}')
        else:
            s.o(f'cset {r}, {cc[0]}')
            s.o(f'csinc {r}, {r}, wzr, {INV[cc[1]]}')
        if d.kind == 'm' or r != N32[d.i]:
            s.put(d, 8, r)

    def cmov(s, n, c):
        d, a = n.ops
        cc = s.cc(n, c)
        x, y = s.val(a, d.w), s.rn(d.i, d.w)
        for k in cc:
            s.o(f'csel {y}, {x}, {y}, {k}')

    def i_syscall(s, n):
        nr = n.sys
        if nr == 56:
            s.note('clone: its fourth and fifth argument change places')
        if nr in SYSM:
            s.o(SYSM[nr])
        elif nr in SYS:
            s.o(f'SYSCALL SYS_{SYS[nr]}')
        else:
            s.note(f'BY HAND (system call {nr})')

    # -- vectors ----------------------------------------------------------------------------
    def vt(s):
        """A vector register nobody needs now."""
        use = s.n.lout | s.n.use
        for d, x in s.n.cp:
            use |= x
        use |= s.n.df & ALLV
        for k in list(range(31, 15, -1)) + list(range(15, -1, -1)):
            if k in s.vused:
                continue
            if not use & (V(k - 16, 8) if k > 15 else V(k, 7)):
                s.vused.add(k)
                return k
        raise PortError('no vector register left')

    def vsrc(s, o, y):
        """The numbers of the registers with the 128 or 256 bits of o."""
        if o.kind == 'v':
            return (o.i, o.i + 16) if y else (o.i,)
        a = s.vt()
        if not y:
            s.o(f'ldr q{a}, {s.addr(o, 16)}')
            return (a,)
        b = s.vt()
        s.o(f'ldp q{a}, q{b}, {s.addr(o, 16, True)}')
        return (a, b)

    def ssrc(s, o, w):
        if o.kind == 'v':
            return o.i
        a = s.vt()
        s.o(f'ldr {"s" if w == 32 else "d"}{a}, {s.addr(o, w // 8)}')
        return a

    def top(s, d):
        """The upper half that an instruction on an xmm register clears."""
        if s.n.lout & V(d, 8):
            s.o(f'movi v{d + 16}.4s, #0')

    def vec(s, n):
        s.vused = set()
        op, a = n.op, n.ops
        d = a[0]
        if op in ('vxorps', 'vxorpd', 'vpxor') and all(x.kind == 'v' for x in a) and a[1].i == a[2].i:
            s.o(f'movi v{d.i}.4s, #0')
            if d.w == 256:
                s.o(f'movi v{d.i + 16}.4s, #0')
            else:
                s.top(d.i)
            return
        if op in ('vucomiss', 'vucomisd'):
            w = 32 if op[-2:] == 'ss' else 64
            b = s.ssrc(a[1], w)
            c = 's' if w == 32 else 'd'
            s.o(f'fcmp {c}{d.i}, {c}{b}')
            return
        if op in ('vmovaps', 'vmovups', 'vmovapd', 'vmovupd', 'vmovdqa', 'vmovdqu', 'vmovntps'):
            return s.vmov(n)
        if op in ('vmovss', 'vmovsd') or op == 'vmovlps' and d.kind == 'm':
            w, c = (32, 's') if op == 'vmovss' else (64, 'd')
            if len(a) == 3:
                if n.lout & V(d.i, 6 if w == 32 else 4):
                    s.note('the upper lanes of a scalar move')
                s.o(f'fmov {c}{d.i}, {c}{a[2].i}')
                s.top(d.i)
            elif d.kind == 'm':
                s.o(f'str {c}{a[1].i}, {s.addr(d, w // 8)}')
            else:
                s.o(f'ldr {c}{d.i}, {s.addr(a[1], w // 8)}')
                s.top(d.i)
            return
        if op in ('vmovd', 'vmovq'):
            w, c = (32, 's') if op == 'vmovd' else (64, 'd')
            if d.kind == 'v':
                if a[1].kind == 'm':
                    s.o(f'ldr {c}{d.i}, {s.addr(a[1], w // 8)}')
                elif a[1].kind == 'v':
                    s.o(f'fmov {c}{d.i}, {c}{a[1].i}')
                else:
                    s.o(f'fmov {c}{d.i}, {s.rn(a[1].i, w)}')
                s.top(d.i)
            elif d.kind == 'm':
                s.o(f'str {c}{a[1].i}, {s.addr(d, w // 8)}')
            else:
                s.o(f'fmov {s.rn(d.i, w)}, {c}{a[1].i}')
            return
        m = re.fullmatch(r'v(add|sub|mul|div|max|min|sqrt)(ss|sd)', op)
        if m:
            f, t = m.groups()
            w, c = (32, 's') if t == 'ss' else (64, 'd')
            if n.lout & V(d.i, 6 if w == 32 else 4):
                s.note('the upper lanes of a scalar result')
            x, y = a[1].i, s.ssrc(a[2], w)
            if f in ('max', 'min'):
                if n.lout & FLAGS:
                    s.note('flags over a scalar max')
                s.o(f'fcmp {c}{x}, {c}{y}')
                s.o(f'fcsel {c}{d.i}, {c}{x}, {c}{y}, {"gt" if f == "max" else "mi"}')
            elif f == 'sqrt':
                s.o(f'fsqrt {c}{d.i}, {c}{y}')
            else:
                s.o(f'f{f} {c}{d.i}, {c}{x}, {c}{y}')
            s.top(d.i)
            return
        m = re.fullmatch(r'v(add|sub|mul|div)(ps|pd)', op)
        if m:
            f, t = 'f' + m.group(1), '4s' if m.group(2) == 'ps' else '2d'
            return s.each(n, lambda q, x, y: s.o(f'{f} v{q}.{t}, v{x}.{t}, v{y}.{t}'))
        if op in ('vmaxps', 'vminps'):
            t = s.vt()

            def f(q, x, y):
                p, r = (x, y) if op == 'vmaxps' else (y, x)
                s.o(f'fcmgt v{t}.4s, v{p}.4s, v{r}.4s')
                if q == y:
                    s.o(f'bit v{q}.16b, v{x}.16b, v{t}.16b')
                else:
                    if q != x:
                        s.o(f'mov v{q}.16b, v{x}.16b')
                    s.o(f'bif v{q}.16b, v{y}.16b, v{t}.16b')
            return s.each(n, f)
        B = {'vandps': 'and', 'vandpd': 'and', 'vpand': 'and', 'vorps': 'orr', 'vpor': 'orr', 'vxorps': 'eor',
             'vpxor': 'eor', 'vxorpd': 'eor'}
        if op in B:
            return s.each(n, lambda q, x, y: s.o(f'{B[op]} v{q}.16b, v{x}.16b, v{y}.16b'))
        I = {'vpaddd': ('add', '4s'), 'vpsubd': ('sub', '4s'), 'vpcmpgtd': ('cmgt', '4s'), 'vhaddps': ('faddp', '4s'),
             'vpaddb': ('add', '16b'), 'vpcmpeqb': ('cmeq', '16b'), 'vphaddd': ('addp', '4s'), 'vhaddpd': ('faddp', '2d'),
             'vunpcklps': ('zip1', '4s'), 'vunpckhps': ('zip2', '4s')}
        if op in I:
            f, t = I[op]
            return s.each(n, lambda q, x, y: s.o(f'{f} v{q}.{t}, v{x}.{t}, v{y}.{t}'))
        if op == 'vpandn':
            return s.each(n, lambda q, x, y: s.o(f'bic v{q}.16b, v{y}.16b, v{x}.16b'))
        if op == 'vaddsubps':               # the even places less, the odd ones more
            t, u = s.vt(), s.vt()

            def f(q, x, y):
                s.o(f'fadd v{u}.4s, v{x}.4s, v{y}.4s')
                s.o(f'fsub v{t}.4s, v{x}.4s, v{y}.4s')
                s.o(f'rev64 v{u}.4s, v{u}.4s')
                s.o(f'trn1 v{q}.4s, v{t}.4s, v{u}.4s')
            return s.each(n, f)
        if op == 'vpsrldq' and d.w == 128:
            t = s.vt()
            s.o(f'movi v{t}.4s, #0')
            s.o(f'ext v{d.i}.16b, v{a[1].i}.16b, v{t}.16b, #{a[2].val}')
            return s.top(d.i)
        if op == 'vpmovsxwd' and d.w == 128:
            s.o(f'sxtl v{d.i}.4s, v{s.ssrc(a[1], 64)}.4h')
            return s.top(d.i)
        if op == 'vcvtps2pd' and d.w == 256:
            (x,) = s.vsrc(a[1], False)
            s.o(f'fcvtl2 v{d.i + 16}.2d, v{x}.4s')
            s.o(f'fcvtl v{d.i}.2d, v{x}.2s')
            return
        if op == 'vperm2f128' and a[2].kind == 'v' and a[3].val in (0x20, 0x31):
            h = 16 if a[3].val == 0x31 else 0
            x, y = a[1].i + h, a[2].i + h
            if y == d.i:                    # the first move would overwrite it
                t = s.vt()
                s.o(f'mov v{t}.16b, v{y}.16b')
                y = t
            if x != d.i:
                s.o(f'mov v{d.i}.16b, v{x}.16b')
            if y != d.i + 16:
                s.o(f'mov v{d.i + 16}.16b, v{y}.16b')
            return
        if op == 'vpermilps' and a[2].kind == 'i' and a[2].val in (0x4e, 0xb1):
            for h in (0, 16) if d.w == 256 else (0,):
                x = a[1].i + h
                s.o(f'rev64 v{d.i + h}.4s, v{x}.4s' if a[2].val == 0xb1 else f'ext v{d.i + h}.16b, v{x}.16b, v{x}.16b, #8')
            if d.w == 128:
                s.top(d.i)
            return
        if op in ('vpackssdw', 'vpackuswb') and d.w == 128:
            f, t1, t2, t3 = ('sqxtn', '4h', '8h', '4s') if op == 'vpackssdw' else ('sqxtun', '8b', '16b', '8h')
            x, (y,) = a[1].i, s.vsrc(a[2], False)
            q = d.i
            if y == q and x != q or x == y:
                q = s.vt()
            s.o(f'{f} v{q}.{t1}, v{x}.{t3}')
            s.o(f'{f}2 v{q}.{t2}, v{y}.{t3}')
            if q != d.i:
                s.o(f'mov v{d.i}.16b, v{q}.16b')
            return s.top(d.i)
        if op in ('vpsllw', 'vpsrlw', 'vpslld', 'vpsrld') and a[2].kind == 'i' and d.w == 128:
            s.o(f'{"shl" if op[3] == "l" and op[4] == "l" else "ushr"} v{d.i}.{"8h" if op[-1] == "w" else "4s"}, '
                f'v{a[1].i}.{"8h" if op[-1] == "w" else "4s"}, #{a[2].val}')
            return s.top(d.i)
        if op == 'vpshufb' and d.w == 128:
            (y,) = s.vsrc(a[2], False)
            s.note('pshufb as tbl: an index of 16 to 127 gives 0 there')
            s.o(f'tbl v{d.i}.16b, {{v{a[1].i}.16b}}, v{y}.16b')
            return s.top(d.i)
        if op == 'vpblendvb' and d.w == 128:
            t = s.vt()
            s.o(f'cmlt v{t}.16b, v{a[3].i}.16b, #0')
            (y,) = s.vsrc(a[2], False)
            if d.i != a[1].i:
                s.o(f'mov v{d.i}.16b, v{a[1].i}.16b')
            s.o(f'bit v{d.i}.16b, v{y}.16b, v{t}.16b')
            return s.top(d.i)
        if op in ('vcmpps', 'vcmpneqps'):
            k = a[3].val if op == 'vcmpps' else 4

            def f(q, x, y):
                if k in (0, 4):
                    s.o(f'fcmeq v{q}.4s, v{x}.4s, v{y}.4s')
                    if k == 4:
                        s.o(f'mvn v{q}.16b, v{q}.16b')
                elif k in (0x1e, 0x0e):
                    s.o(f'fcmgt v{q}.4s, v{x}.4s, v{y}.4s')
                elif k in (0x1d, 0x0d):
                    s.o(f'fcmge v{q}.4s, v{x}.4s, v{y}.4s')
                else:
                    s.note('BY HAND')
            return s.each(n, f)
        if op == 'vbroadcastss':
            if a[1].kind == 'm':
                s.o(f'ld1r {{v{d.i}.4s}}, {s.addr(a[1], 0, True)}')
            else:
                s.o(f'dup v{d.i}.4s, v{a[1].i}.s[0]')
            if d.w == 256:
                s.o(f'mov v{d.i + 16}.16b, v{d.i}.16b')
            else:
                s.top(d.i)
            return
        if op == 'vextractf128':
            h = a[1].i + (16 if a[2].val else 0)
            if d.kind == 'm':
                s.o(f'str q{h}, {s.addr(d, 16)}')
            else:
                if h != d.i:
                    s.o(f'mov v{d.i}.16b, v{h}.16b')
                s.top(d.i)
            return
        if op == 'vinsertf128':
            (y,) = s.vsrc(a[2], False)
            if a[3].val:
                s.o(f'mov v{d.i + 16}.16b, v{y}.16b')
                if a[1].i != d.i:
                    s.o(f'mov v{d.i}.16b, v{a[1].i}.16b')
            else:
                s.note('BY HAND')
            return
        if op == 'vcvtph2ps':
            if d.w == 128:
                x = a[1].i if a[1].kind == 'v' else s.ssrc(a[1], 64)
                s.o(f'fcvtl v{d.i}.4s, v{x}.4h')
                return s.top(d.i)
            (x,) = s.vsrc(a[1], False)
            s.o(f'fcvtl2 v{d.i + 16}.4s, v{x}.8h')
            s.o(f'fcvtl v{d.i}.4s, v{x}.4h')
            return
        if op == 'vcvtps2ph':
            if a[2].val != 0:
                s.note('rounding of vcvtps2ph')
            y = a[1].w == 256
            t = d.i if d.kind == 'v' and not y else s.vt()
            s.o(f'fcvtn v{t}.4h, v{a[1].i}.4s')
            if y:
                s.o(f'fcvtn2 v{t}.8h, v{a[1].i + 16}.4s')
            if d.kind == 'm':
                s.o(f'str {"q" if y else "d"}{t}, {s.addr(d, 16 if y else 8)}')
            else:
                if t != d.i:
                    s.o(f'mov v{d.i}.16b, v{t}.16b')
                s.top(d.i)
            return
        U = {'vcvtps2dq': 'fcvtns', 'vcvttps2dq': 'fcvtzs', 'vcvtdq2ps': 'scvtf', 'vsqrtps': 'fsqrt'}
        if op in U:
            if op in ('vcvtps2dq', 'vcvttps2dq'):
                s.note('a number out of range or NaN gives another integer')
            x = s.vsrc(a[1], d.w == 256)
            for k, q in enumerate(x):
                s.o(f'{U[op]} v{d.i + 16 * k}.4s, v{q}.4s')
            if d.w == 128:
                s.top(d.i)
            return
        if op in ('vcvtsi2ss', 'vcvtsi2sd'):
            c = 's' if op[-1] == 's' and op[-2] == 's' else 'd'
            if n.lout & V(d.i, 6 if c == 's' else 4):
                s.note('the upper lanes of a scalar result')
            b = a[2]
            w = b.w or 32
            s.o(f'scvtf {c}{d.i}, {s.val(b, w)}')
            return s.top(d.i)
        if op in ('vcvtss2sd', 'vcvtsd2ss'):
            w = 32 if op == 'vcvtss2sd' else 64
            if n.lout & V(d.i, 6 if w == 64 else 4):
                s.note('the upper lanes of a scalar result')
            x = s.ssrc(a[2], w)
            s.o(f'fcvt {"ds"[w == 64]}{d.i}, {"sd"[w == 64]}{x}')
            return s.top(d.i)
        if op in ('vcvtss2si', 'vcvttss2si', 'vcvtsd2si', 'vcvttsd2si'):
            w = 32 if 'ss2' in op else 64
            x = s.ssrc(a[1], w)
            f = "fcvtzs" if "tt" in op else "fcvtns"
            if w == 64 and d.w != 64:
                s.note('2^31 - 1 gives the integer of a number out of range')
            r, v = s.rn(d.i, d.w), f'{"s" if w == 32 else "d"}{x}'
            if n.lout & FLAGS:
                s.note('a number out of range or NaN gives another integer')
                s.o(f'{f} {r}, {v}')
            else:
                a, b = s.tr(), s.tr()
                k = d.w != 64
                s.o(f'F2I {f}, {r}, {v}, {a[k]}, {b[k]}')
            return
        if op == 'vroundsd':
            x = s.ssrc(a[2], 64)
            s.o(f'{ {1: "frintm", 9: "frintm", 2: "frintp", 0: "frintn", 3: "frintz"}[a[3].val]} d{d.i}, d{x}')
            return s.top(d.i)
        if op in ('vshufps', 'vpshufd') and d.w == 128 or op == 'vshufps' and a[3].val in (0, 0x4e, 0xb1):
            k = a[-1].val
            x = a[1].i
            if op == 'vshufps' and (a[2].kind != 'v' or a[2].i != x):
                s.note('BY HAND')
                return
            for h in ((0, 16) if d.w == 256 else (0,)):
                if k in (0, 0x55, 0xaa, 0xff):
                    s.o(f'dup v{d.i + h}.4s, v{x + h}.s[{k & 3}]')
                elif k == 0x4e:
                    s.o(f'ext v{d.i + h}.16b, v{x + h}.16b, v{x + h}.16b, #8')
                elif k == 0xb1:
                    s.o(f'rev64 v{d.i + h}.4s, v{x + h}.4s')
                elif k < 4:
                    if n.lout & V(d.i, 6):
                        s.note('the upper lanes of a shuffle')
                    s.o(f'mov s{d.i}, v{x}.s[{k}]')
                else:
                    s.note('BY HAND')
            if d.w == 128:
                s.top(d.i)
            return
        if op == 'vmovmskps':
            t = s.vt()
            if a[1].w == 256:
                s.o(f'MOVMSK8 {N32[d.i]}, v{a[1].i}, v{a[1].i + 16}, v{t}, b{t}, t{s.t()}')
            else:
                s.o(f'MOVMSK4 {N32[d.i]}, v{a[1].i}, v{t}, h{t}, t{s.t()}')
            return
        if op == 'vpextrw':
            s.o(f'umov {N32[d.i]}, v{a[1].i}.h[{a[2].val}]')
            return
        if op == 'vptest':
            s.note('vptest: only the flag Z')
            t = s.vt()
            s.o(f'and v{t}.16b, v{a[0].i}.16b, v{a[1].i}.16b')
            s.o(f'umaxv s{t}, v{t}.4s')
            u = s.tr()[1]
            s.o(f'fmov {u}, s{t}')
            s.o(f'cmp {u}, #0')
            return
        s.note('BY HAND')
        s.o(f'.error "{n.raw}"')

    def vmov(s, n):
        d, a = n.ops
        if d.kind == a.kind == 'v':
            if d.i != a.i:
                s.o(f'mov v{d.i}.16b, v{a.i}.16b')
                if d.w == 256:
                    s.o(f'mov v{d.i + 16}.16b, v{a.i + 16}.16b')
            if d.w == 128:
                s.top(d.i)
            return
        r, m, f = (d, a, 'ld') if d.kind == 'v' else (a, d, 'st')
        if r.w == 128:
            s.o(f'{f}r q{r.i}, {s.addr(m, 16)}')
            if f == 'ld':
                s.top(r.i)
        else:
            s.o(f'{f}p q{r.i}, q{r.i + 16}, {s.addr(m, 16, True)}')

    def each(s, n, f):
        a = n.ops
        d = a[0]
        y = d.w == 256
        p, q = s.vsrc(a[1], y), s.vsrc(a[2], y)
        for k in range(2 if y else 1):
            f(d.i + 16 * k, p[k], q[k])
        if not y:
            s.top(d.i)
