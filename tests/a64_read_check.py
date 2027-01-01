#!/usr/bin/env python3
"""T-A64READ: the files of a64/ read as an assembler, a linker and the processor would take them, on a machine that has none of the three.

An ARM machine is not always at hand, and what only the assembler or a run there would say has gone unseen for days: constants
that nobody defined, and a return address saved twice (D179).  Two things are asked here of the whole program, a64/*.s without
dense.s, as the Makefile links it:

- What GNU as or ld would refuse: a name that is defined nowhere, or twice; an immediate, an offset or a shift that its instruction
  cannot hold; a load through :lo12: whose address is not a multiple of its size; a branch that does not reach; registers of two
  widths in one instruction, or one that does not exist; sp where it cannot stand.  Of vector and floating-point instructions only
  the names, the numbers and how many operands there are.
- Where a routine returns to.  From where the program begins, and from every label that a `bl` calls, or whose address stands in a table or is loaded, all ways are
  followed through the whole program with what lies on the stack: x30 is saved only while it is the routine's own return address,
  and at a `ret` it is that again and sp is what it was.  sp is a multiple of 16 all the way, and nobody writes above its own frame.

It is no assembler: what it does not know it says (an instruction with an operand that it cannot read is a fault).
That the check can fail is tried each time on small faults put into copies of the lines (`FAULTS`).

usage: a64_read_check.py
"""
import concurrent.futures
import operator
import re
import subprocess
import sys
import tempfile
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LINKER = re.compile(r"__(start|stop)_\w+$")     # names that ld makes for a section
COND = set("eq ne cs hs cc lo mi pl vs vc hi ls ge lt gt le al".split())
CODE = (".text", "zcode", "zzcode")
SIZE = {".byte": 1, ".hword": 2, ".short": 2, ".word": 4, ".long": 4, ".int": 4, ".float": 4, ".quad": 8, ".double": 8}
ESCAPES = {"n": 10, "t": 9, "r": 13, "b": 8, "f": 12, "0": 0}
NAME = r"[A-Za-z_.$][\w.$]*"


def split(text, by=","):
    """Operands: cut at commas outside of brackets and strings."""
    out, depth, cur, k = [], 0, "", 0
    while k < len(text):
        c = text[k]
        if quoted := re.match(r'"(?:\\.|[^"\\])*"' + r"|'\\?.'?", text[k:]) if c in "\"'" else None:
            cur += quoted[0]
            k += len(quoted[0])
            continue
        depth += (c in "([{") - (c in ")]}")
        if c == by and not depth:
            out.append(cur.strip())
            cur = ""
        else:
            cur += c
        k += 1
    return out + [cur.strip()] if cur.strip() or out else []


def bare(line):
    """A line without its comment."""
    if line.lstrip().startswith("#"):
        return ""
    return re.match(r"(?:" + r'"(?:\\.|[^"\\])*"' + r"|'\\?.'?|(?!//).)*", line)[0].strip()


class Value:
    """A number, or the address of a label and a number: at = (file, section)."""
    def __init__(self, n, at=None):
        self.n, self.at = n, at

    def __add__(self, o):
        if self.at and o.at:
            raise ValueError("two addresses added")
        return Value(self.n + o.n, self.at or o.at)

    def __sub__(self, o):
        if o.at and o.at != self.at:
            raise ValueError("a distance between two sections")
        return Value(self.n - o.n, None if o.at else self.at)


def number(op):
    def f(a, b):
        if a.at or b.at:
            raise ValueError("an address where a number has to be")
        return Value(op(a.n, b.n))
    return f


def cut(a, b):
    """The quotient, cut toward zero."""
    return abs(a) // abs(b) * (1 if (a < 0) == (b < 0) else -1)


for name, op in (("mul", int.__mul__), ("floordiv", cut), ("lshift", int.__lshift__), ("rshift", lambda a, b: (a & (1 << 64) - 1) >> b),
                 ("and", int.__and__), ("or", int.__or__), ("xor", int.__xor__), ("mod", lambda a, b: a - b * cut(a, b))):
    setattr(Value, f"__{name}__", number(op))
for name in "eq ne lt le gt ge".split():
    setattr(Value, f"__{name}__", number(lambda a, b, f=getattr(int, f"__{name}__"): -int(f(a, b))))
RANK = {"*": 8, "/": 8, "%": 8, "<<": 8, ">>": 8, "|": 7, "&": 7, "^": 7, "+": 5, "-": 5,
        "==": 4, "!=": 4, "<": 4, "<=": 4, ">=": 4, ">": 4, "&&": 3, "||": 2}        # what GNU as takes first (op_rank in gas/expr.c): a shift before a sum
TWO = {"*": operator.mul, "/": operator.floordiv, "%": operator.mod, "<<": operator.lshift, ">>": operator.rshift, "|": operator.or_,
       "&": operator.and_, "^": operator.xor, "+": operator.add, "-": operator.sub, "==": operator.eq, "!=": operator.ne,
       "<": operator.lt, "<=": operator.le, ">=": operator.ge, ">": operator.gt,
       "&&": number(lambda a, b: int(bool(a and b))), "||": number(lambda a, b: int(bool(a or b)))}


def worth(words, least=1):
    """The Value of the expression at the head of the list, which is taken from it: numbers, signs and brackets."""
    x = words.pop(0) if words else ")"
    if isinstance(x, str) and x == "(":
        x = worth(words)
        if not words or not isinstance(words[0], str) or words.pop(0) != ")":
            raise ValueError("no expression")
    elif isinstance(x, str) and x in ("-", "~", "+", "!"):
        y = worth(words, 9)
        x = Value(int(not y.n)) if x == "!" else Value(0) - y if x == "-" else Value(-1) - y if x == "~" else y
    elif isinstance(x, str):
        raise ValueError("no expression")
    while words and isinstance(words[0], str) and RANK.get(words[0], 0) >= least:
        op = words.pop(0)
        x = TWO[op](x, worth(words, RANK[op] + 1))
    return x


class Ins:
    def __init__(self, at, op, text, place, clock, fills=False):
        self.clock, self.fills = clock, fills           # the number of its line; is it what fills an alignment?
        self.at, self.op, self.a, self.place, self.next = at, op, split(text), place, None
        self.text = f"{op} {text}"

    def __str__(self):
        return f"{self.at}: {self.text}"


class File:
    """One source file, its macros written out and its lines laid into sections."""
    def __init__(self, name, text, includes, faults, ahead=None):
        """`ahead`: the constants of the file, which may stand behind the line that uses them; without them the file is read twice."""
        if ahead is None:
            ahead = File(name, text, includes, [], {}).equ
        self.name, self.includes, self.faults, self.ahead = name, includes, faults, ahead
        self.regs, self.macros, self.equ, self.labels, self.numbered = {}, {}, {}, {}, defaultdict(list)
        self.globals, self.weak, self.size, self.align = set(), set(), defaultdict(int), defaultdict(lambda: 1)
        self.first = {}                                 # a constant -> how many instructions stand before it
        self.late = {}                                  # a constant that is made of one further down -> its expression
        self.clock, self.worths = 0, defaultdict(list)  # and every value it gets, each with the number of its line
        self.ins, self.data, self.sec, self.stack, self.count = [], [], ".text", [], 0
        self.lines(self.read(text, f"a64/{name}"))

    @staticmethod
    def read(text, name):
        text = re.sub(r"/\*.*?\*/", lambda m: " " + "\n" * m[0].count("\n"), text, flags=re.S)
        return [(bare(l), f"{name}:{n}") for n, l in enumerate(text.split("\n"), 1)]

    def fault(self, at, what):
        self.faults.append(f"{at}: {what}")

    def here(self):
        return Value(self.size[self.sec], (self.name, self.sec))

    def value(self, text, at=None, program=None, clock=None, early=False):
        """What an expression is worth, a Value, or a string that says why not.  `at`: the number of the instruction, for 1f and 1b;
        `clock`: that of a line of data; `early`: only what stands before the line counts."""
        if at is not None:
            clock = self.ins[at].clock
        out = []
        for k in re.findall(r"'\\?.'?|0[xX][\da-fA-F]+|0[bB][01]+\b|\d+[bf]\b|\d+|" + NAME + r"|<<|>>|&&|\|\||[<>=!]=|[-+*/~|&^%()<>!]|\S", text):
            if k[0] == "'":
                out.append(Value(ESCAPES.get(k[2], ord(k[2])) if k[1] == "\\" else ord(k[1])))
            elif re.match(r"\d+[bf]$", k):
                near = [v for n, v in self.numbered[k[:-1]] if at is None or (n <= at) == (k[-1] == "b")]
                if not near:
                    return f"no label {k}"
                out.append(near[-1 if k[-1] == "b" else 0])
            elif k[0].isdigit():
                out.append(Value(int(k, 8) if re.match(r"0\d+$", k) else int(k, 0)))
            elif k == ".":
                out.append(self.here())
            elif re.match(NAME, k):
                v = next((v for n, v in reversed(self.worths.get(k, ())) if clock is not None and n <= clock), None)
                if early and k in self.late and isinstance(self.value(self.late[k], early=True), str):
                    return f"{k} is made of what stands further down"
                v = v or self.equ.get(k) or self.labels.get(k) or (None if early else self.ahead.get(k)) or (program.names.get(k) if program else None)
                if v is None and program and LINKER.match(k) and any(k.split("_", 3)[3] in f.size for f in program.files):
                    v = Value(0, ("ld", k))
                if v is None:
                    return f"{k} is defined nowhere"
                out.append(v)
            else:
                out.append(k)
        try:
            v = worth(out)
            return "no expression" if out else v
        except (ValueError, ZeroDivisionError) as e:
            return str(e)

    def whole(self, text, at, early=False):
        """The number of an expression; a fault where it is none."""
        v = self.value(text, early=early)
        if isinstance(v, str) or v.at:
            self.fault(at, f"{text!r}: {v if isinstance(v, str) else 'an address where a number has to be'}")
            return None
        return v.n

    def define(self, name, v, at):
        if name.isdigit():
            self.numbered[name].append((len(self.ins), v))
        elif name in self.labels or name in self.equ:
            self.fault(at, f"{name} is defined twice")
        else:
            self.labels[name] = v

    def block(self, lines, k, begins, end):
        """The lines up to the `end` that belongs to the line k -> they, and the number of the line behind."""
        depth, out = 1, []
        while depth:
            k += 1
            word = (lines[k][0].split() or [""])[0]
            depth += (word in begins) - (word == end)
            out.append(lines[k])
        return out[:-1], k + 1

    def lines(self, lines):
        k = 0
        while k < len(lines):
            try:
                k = self.line(lines, k)
            except (KeyError, IndexError, AttributeError, TypeError, ValueError, StopIteration):
                self.fault(lines[k][1], f"{lines[k][0]}: not understood")
                k += 1

    def line(self, lines, k):
        """The line k, or the block that begins there -> the number of the line behind."""
        text, at = lines[k]
        self.clock += 1
        while m := re.match(r"([\w.$]+):\s*(.*)$", text):
            self.define(m[1], self.here(), at)
            text = m[2]
        word, _, rest = text.partition(" ")
        rest = rest.strip()
        k += 1
        if not text:
            return k
        if m := re.match(r"(\w+)\s+\.req\s+(\w+)$", text):
            self.regs[m[1]] = m[2]
        elif word == ".macro":
            body, k = self.block(lines, k - 1, (".macro",), ".endm")
            name, *parts = re.split(r"[\s,]+", rest)
            if name in self.macros:
                self.fault(at, f"the macro {name} is defined twice")
            self.macros[name] = [p.partition("=")[::2] for p in parts], body
        elif word in (".rept", ".irp"):
            body, k = self.block(lines, k - 1, (".rept", ".irp"), ".endr")
            name, *values = re.split(r"[\s,]+", rest) if word == ".irp" else ["", *[""] * (self.whole(rest, at, True) or 0)]
            for v in values:
                self.lines([(re.sub(rf"\\{name}\b(?:\\\(\))?", v, l) if name else l, a) for l, a in body])
        elif word in (".if", ".ifdef", ".ifndef"):
            body, k = self.block(lines, k - 1, (".if", ".ifdef", ".ifndef"), ".endif")
            depth, other = 0, len(body)
            for n, (l, _) in enumerate(body):
                first = (l.split() or [""])[0]
                depth += first.startswith(".if") - (first == ".endif")
                if first == ".else" and not depth:
                    other = n
            yes = self.whole(rest, at, True) if word == ".if" else (rest in self.equ or rest in self.labels) == (word == ".ifdef")
            self.lines(body[:other] if yes else body[other + 1:])
        elif word in self.macros:
            params, body = self.macros[word]
            given = split(rest)
            named = dict(m.groups() for x in given if (m := re.match(r"(\w+)=(.*)$", x)) and m[1] in dict(params))
            given = [x for x in given if not (re.match(r"\w+=", x) and x.partition("=")[0] in named)]
            if len(given) < len(params):                # (they may stand with blanks between them)
                given = [y for x in given for y in (x.split() if re.match(r"[\w\s]+$", x) else [x])]
            if len(given) > len(params):
                self.fault(at, f"{word} takes {len(params)} arguments")
            of = {name: default for name, default in params} | {name: v[1:-1] if v[:1] == '"' else v for (name, _), v in zip(params, given) if v} | named
            self.count += 1
            self.lines([(re.sub(r"\\(\w+|@)(?:\\\(\))?", lambda m: str(self.count) if m[1] == "@" else of.get(m[1], m[0]), l), f"{at} ({a.split('/')[-1]})")
                        for l, a in body])
        elif word[0] == ".":
            self.directive(word, rest, at)
        else:
            i = Ins(at, word, rest, self.here(), self.clock)
            if i.place.n % 4:
                self.fault(at, f"an instruction at an address that is no multiple of 4: {i.text}")
            self.ins.append(i)
            self.size[self.sec] += 4
        return k

    def directive(self, word, rest, at):
        args = split(rest)
        if word == ".include":
            self.lines(self.read(self.includes(args[0][1:-1]), args[0][1:-1]))
        elif word in (".globl", ".weak"):
            (self.globals if word == ".globl" else self.weak).update(args)
        elif word in (".equ", ".set"):
            if args[0] in self.labels:                      # (a constant may get another value further down)
                self.fault(at, f"{args[0]} is defined twice")
            v = self.value(args[1])
            if isinstance(self.value(args[1], early=True), str):
                self.late[args[0]] = args[1]
            if isinstance(v, str):
                self.fault(at, f"{args[0]}: {v}")
            else:
                self.equ[args[0]] = v
                self.first.setdefault(args[0], len(self.ins))
                self.worths[args[0]].append((self.clock, v))
        elif word in (".text", ".data", ".bss", ".section", ".pushsection"):
            if word == ".pushsection":
                self.stack.append(self.sec)
            self.sec = args[0].split()[0] if args else word
        elif word == ".popsection":
            self.sec = self.stack.pop()
        elif word == ".balign":
            n = self.whole(args[0], at, True) or 1
            if n < 1 or n & n - 1:
                self.fault(at, f".balign {n}")
                n = 1
            self.align[self.sec] = max(self.align[self.sec], n)
            while self.sec in CODE and self.ins and self.size[self.sec] % n and self.size[self.sec] % 4 == 0:     # (filled with nop)
                self.ins.append(Ins(at, "nop", "", self.here(), self.clock, True))
                self.size[self.sec] += 4
            self.size[self.sec] += -self.size[self.sec] % n
        elif word in (".skip", ".space", ".zero"):
            n = self.whole(args[0], at) or 0
            if n < 0:
                self.fault(at, f"{word} {n}")
            self.size[self.sec] += n
        elif word == ".fill":
            n = [self.whole(x, at) or 0 for x in args]
            self.size[self.sec] += n[0] * (n[1] if n[1:] else 1)
        elif word in (".ascii", ".asciz", ".string"):
            for x in args:
                if not re.fullmatch(r'"(?:\\(?:[0-7]{1,3}|x[\da-fA-F]+|[bfnrt\\"])|[^"\\])*"', x):
                    self.fault(at, f"no string: {x}")
                self.size[self.sec] += len(re.sub(r"\\(?:[0-7]{1,3}|x[\da-fA-F]+|.)", "?", x[1:-1]).encode()) + (word != ".ascii")
        elif word in SIZE:
            for x in args:
                if word not in (".float", ".double"):
                    self.data.append((at, word, x, self.here(), self.clock))
                elif not re.match(r"[-+]?(0[xX][\da-fA-F]+|(\d+\.?\d*|\.\d+)([eE][-+]?\d+)?|inf|nan)$", x):
                    self.fault(at, f"{word} {x}: no number")
                if self.sec.startswith(".bss") and x != "0":
                    self.fault(at, f"{word} {x} where all is 0")
                self.size[self.sec] += SIZE[word]
        elif word == ".lcomm":
            n, sec = self.whole(args[1], at, True) or 0, ".bss"
            if args[2:]:
                self.fault(at, ".lcomm takes no alignment here")
            a = next(a for a in (8, 4, 2, 1) if n >= a or a == 1)   # (never more than 8: TC_IMPLICIT_LCOMM_ALIGNMENT in gas/read.c)
            self.align[sec] = max(self.align[sec], a)
            self.size[sec] += -self.size[sec] % a
            self.define(args[0], Value(self.size[sec], (self.name, sec)), at)
            self.size[sec] += n
        elif word != ".ltorg":
            self.fault(at, f"{word} is not known here")


def bits(v, width):
    """Can v stand in an `and`, `orr`, `eor`: a run of ones, turned, and repeated every 2, 4, .. 64 bits?"""
    if v >> width not in (0, -1):
        return False
    v &= (1 << width) - 1
    for e in (2, 4, 8, 16, 32, 64):
        part = v & ((1 << e) - 1)
        if e <= width and 0 < part < (1 << e) - 1 and all(v >> k & ((1 << e) - 1) == part for k in range(0, width, e)):
            return any((q := (part >> k | part << e - k) & ((1 << e) - 1)) & q + 1 == 0 for k in range(e))
    return False


def one_move(v, width):
    """Can one `mov` put v into a register?"""
    full = (1 << width) - 1
    if not -full <= v <= full:
        return False
    return any(x & ~(0xffff << k) == 0 for x in (v & full, ~v & full) for k in range(0, width, 16)) or bits(v, width)


WIDTHS = {**dict.fromkeys("mul udiv sdiv mneg sbc sbcs adc adcs umulh smulh".split(), 3), **dict.fromkeys("madd msub".split(), 4), "umull": 3, "smull": 3,
          **dict.fromkeys("clz rbit rev rev16".split(), 2)}
SHIFTS = "lsl lsr asr ror ubfx sbfx bfi bfxil ubfiz sbfiz extr".split()
CHOICES = {**dict.fromkeys("csel csinc csinv csneg".split(), 3), **dict.fromkeys("cinc cinv cneg".split(), 2), "cset": 1, "csetm": 1}
# The instructions of vectors and floats: how many operands they have.  Of these only the names, their number, and numbers are looked at.
VECTOR = {**dict.fromkeys("addv cmeq fabs fcmeq fcmp fcvt fcvtl fcvtl2 fcvtn fcvtn2 fcvtns fcvtzs fmov fneg frintm frintn frintp frintz fsqrt ins mov "
                          "dup movi mvn neg rev64 saddlv scvtf sqxtn sqxtn2 sqxtun sqxtun2 sxtl sxtl2 umaxv uminv umov uxtl xtn".split(), (2,)),
          **dict.fromkeys("add and bif bit cmgt cmlt cmtst eor facgt fadd fcmge fcmgt fdiv fmaxnm fminnm fmul fsub sdot shl shll shll2 smlal "
                          "smlal2 smull sshll sshll2 sub tbl trn1 umin ushl ushr uzp1 uzp2 zip1 zip2".split(), (3,)),
          "addp": (2, 3), "faddp": (2, 3), "cmeq": (3,), "fcmeq": (3,), "orr": (2, 3), "bic": (2, 3), "movi": (2, 3), "ext": (4,), "fcsel": (4,)}
VECTORS = re.compile(r"v([12]?\d|3[01])\.(8b|16b|4h|8h|2s|4s|1d|2d|[bhsd])(\[\d+\])?$")
ALONE = {"nop": ("",), "yield": ("",), "isb": ("", "sy"), "dmb": ("sy", "ish", "ishld", "ishst"), "udf": ("#0",), "brk": ("#0", "#1")}
SYSTEM = ("cntvct_el0", "cntfrq_el0", "tpidr_el0", "ctr_el0", "dczid_el0", "midr_el1", "fpcr", "fpsr")
AHEAD = re.compile(r"p(ld|st|li)l[123](keep|strm)$")
# The loads and stores: how many registers stand before the address.
MEMORY = {**dict.fromkeys("ldr str ldrb strb ldrh strh ldrsb ldrsh ldrsw ldur stur ldurb sturb ldurh sturh prfm ld1 st1 ld1r st4 ldar stlr "
                          "ldarb stlrb".split(), 1), **dict.fromkeys("ldp stp ldaddal ldaddalb swpal casal".split(), 2)}
# Where an instruction may have sp: as which operand, with a number as the last one, with a register as the last one.
WITH_SP = {**dict.fromkeys(("add", "sub"), ((0, 1), (0, 1))), **dict.fromkeys(("adds", "subs"), ((1,), (1,))), **dict.fromkeys(("cmp", "cmn"), ((0,), (0,))),
           **dict.fromkeys(("and", "orr", "eor"), ((0,), ())), "mov": ((), (0, 1))}
OTHERS = ("tst ands bics orn eon neg negs mvn movz movn movk ccmp ccmn uxtb uxth sxtb sxth sxtw cbz cbnz adrp br blr ret mrs svc "
          "bic").split()                                # what instruction() knows by itself
REACH = {"b": 1 << 27, "bl": 1 << 27, "tbz": 1 << 15, "tbnz": 1 << 15}


class Program:
    def __init__(self, texts, includes, rest=None):
        """`rest`: a program that the files of `texts`, a driver of a check, are linked with; any name of it can be used."""
        self.faults = []
        self.own = self.files = [File(name, text, includes, self.faults) for name, text in texts.items()]
        self.names, weakly = {}, set()
        for f in self.files:
            for g in sorted(f.globals | f.weak):
                v = f.labels.get(g) or f.equ.get(g)
                if v is None:
                    if g in f.globals:
                        f.fault(f"a64/{f.name}", f"{g} is global and not there")
                elif g not in self.names or g in weakly and g not in f.weak:    # (one that is not weak takes the place of a weak one)
                    self.names[g] = v
                    (weakly.add if g in f.weak else weakly.discard)(g)
                elif g not in f.weak:
                    f.fault(f"a64/{f.name}", f"{g} is there in another file too")
        self.at = {(i.place.at, i.place.n): i for f in self.files for i in f.ins}
        if rest:
            self.files = self.own + rest.files
            self.at = rest.at | self.at
            self.names = {n: v for f in rest.files for n, v in (f.labels | f.equ).items()} | rest.names | self.names
        for f in self.own:
            for n, i in enumerate(f.ins):
                i.file, i.n, i.next = f, n, self.at.get((i.place.at, i.place.n + 4))

    def address(self, f, i, text):
        """The address an operand names; a fault where it names none."""
        v = f.value(text, i.n, self)
        if isinstance(v, Value) and not v.at and not re.match(r"(b|bl|c?bn?z|tbn?z|b\..*)$", i.op) and (m := re.match(NAME, text)) and m[0] not in f.equ:
            return v                                    # (a number that another file gives a name: ld puts it in)
        if isinstance(v, str) or not v.at:
            f.fault(i.at, f"{i.text}: {v if isinstance(v, str) else 'a number where an address has to be'}")
            return None
        return v

    def refused(self):
        for f in self.own:
            for i in f.ins:
                try:
                    what = self.instruction(f, i)
                except (KeyError, IndexError, AttributeError, TypeError):
                    what = "not understood"
                except ValueError as e:
                    what = str(e)
                if what:
                    f.fault(i.at, f"{i.text}: {what}")
            for at, word, text, place, clock in f.data:
                v = f.value(text, None, self, clock)
                if isinstance(v, str) and (m := re.match(rf"({NAME})\s*-\s*({NAME})$", text)):
                    a, b = (f.value(x, None, self) for x in m.groups())     # (ld puts in the distance from the place itself)
                    if isinstance(a, Value) and isinstance(b, Value) and b.at == place.at and SIZE[word] >= 4:
                        continue
                if isinstance(v, str):
                    f.fault(at, f"{word} {text}: {v}")
                elif v.at and SIZE[word] < 4:
                    f.fault(at, f"{word} {text}: an address does not fit")
                elif not v.at and not -(1 << 8 * SIZE[word]) <= v.n < 1 << 8 * SIZE[word]:
                    f.fault(at, f"{word} {text}: {v.n} does not fit")

    def instruction(self, f, i):
        """What is wrong with an instruction, or None."""
        op, a = i.op, i.a

        def reg(x):
            x = f.regs.get(x, x)
            if x in ("sp", "xzr", "wsp", "wzr"):
                return ("x" if x in ("sp", "xzr") else "w", "sp" if x[-1] == "p" else 31)
            m = re.match(r"([xwqdshb])(\d+)$", x)
            return (m[1], int(m[2])) if m and int(m[2]) < (31 if m[1] in "xw" else 32) else None

        def num(x):
            v = f.value(x.lstrip("#"), i.n, self)
            if isinstance(v, str) or v.at:
                raise ValueError(v if isinstance(v, str) else "an address where a number has to be")
            return v.n

        def now(x):
            """A number that the assembler needs when it reads the line: a constant in it stands before it, in the same file."""
            names = re.findall(rf"(?<![\w.$])(?!\d){NAME}", x)
            for k in names:
                if f.first.get(k, i.n + 1) > i.n:
                    raise ValueError(f"{k} does not stand before this")
                names += re.findall(rf"(?<![\w.$])(?!\d){NAME}", f.late.get(k, ""))
            return num(x)
        if op in ("b", "bl", "cbz", "cbnz", "tbz", "tbnz") or op.startswith("b."):
            if op[:2] == "b." and op[2:] not in COND:
                return "no condition"
            to = self.address(f, i, a[-1])
            if to and to.at not in {p.at for p in (i.place,)} and (op[0] == "t" or to.at[1] not in CODE):
                return "a branch to another section"
            if to and to.at == i.place.at and not -REACH.get(op, 1 << 20) <= to.n - i.place.n < REACH.get(op, 1 << 20):
                return f"{to.n - i.place.n} bytes away"
            if len(a) != (1 if op[0] == "b" else 2 if op[0] == "c" else 3):
                return "operands"
            if op[0] in "ct" and ((x := reg(a[0]) or " ")[0] not in "xw" or x[1] == "sp"):
                return "no register"
            return "no such bit" if op[0] == "t" and not 0 <= now(a[1]) < (64 if reg(a[0])[0] == "x" else 32) else None
        if op in ("adrp", "br", "blr", "mrs") or op == "ret" and a:
            if len(a) != (2 if op in ("adrp", "mrs") else 1) or (reg(a[0]) or " ")[0] != "x" or reg(a[0])[1] == "sp":
                return "no register of 64 bits"
            if op == "adrp":
                self.address(f, i, a[1])
            return f"{a[1]} is not known here" if op == "mrs" and a[1] not in SYSTEM else None
        if op == "ret":
            return None
        if op == "svc":
            return None if len(a) == 1 and 0 <= now(a[0]) < 65536 else "the number"
        if ":lo12:" in i.text and "[" not in i.text:
            self.address(f, i, a[2].lstrip("#")[6:])
            return None if len(a) == 3 and op == "add" and reg(a[0])[0] == reg(a[1])[0] == "x" else "no address"
        if op == "ldr" and a[1][0] == "=":              # (the assembler puts the number behind the code)
            num(a[1][1:])
            return None if len(a) == 2 and (reg(a[0]) or " ")[0] in "xw" else "operands"
        if any(x[0] == "[" for x in a):
            return self.memory(f, i, op, a, reg, num, now)
        if op in ALONE:
            return None if " ".join(a) in ALONE[op] else "operands"
        r = [reg(x) for x in a]
        if op == "mov" and len(a) == 2 and r[0] and r[0][0] in "xw" and re.match(r"v\d+\.[sd]\[", a[1]):
            op = "umov"
        if None in r[:1] and not VECTORS.match(f.regs.get(a[0], a[0])) and a[0][0] != "{":
            return "no register"
        if r and r[0] is None or r and r[0][0] not in "xw" or op[0] == "f" or op in ("umov", "dup", "scvtf", "ucvtf"):   # of vectors and floats
            for x in re.findall(r"#([^,\]}]+)", i.text):
                if not re.match(r"-?[\d.]+(e-?\d+)?$", x):
                    num(x)
            if len(a) not in VECTOR.get(op, (len(a),)) or op == "movi" and a[2:] and reg(a[2]):
                return "operands"
            if op in ("fmov", "dup", "umov", "ins", "mov") and (x := next((x[0] for x in r if x and x[0] in "xw"), None)):
                y = next((VECTORS.match(f.regs.get(y, y))[2][-1] for y in a if VECTORS.match(f.regs.get(y, y))), None) or next((y[0] for y in r if y and y[0] not in "xw"), " ")
                if y != " " and (x == "x") != (y == "d") and (op != "fmov" or y in "sd"):
                    return "registers of two widths"
            for x in a:
                if x in COND and (op, len(a), x) != ("fcsel", 4, a[3] if a[3:] else ""):
                    return f"{x} is no register"
                if not (reg(x) and reg(x)[1] != "sp" or x[0] in "#{" or VECTORS.match(f.regs.get(x, x)) or x in COND or re.match(r"(lsl|msl) #", x)):
                    return f"{x} is no register"
                if x[0] == "{" and not all(VECTORS.match(y) for y in split(x[1:-1])):
                    return f"{x} is no list"
            return None if op in VECTOR else "not known here"
        wide = 64 if r and r[0][0] == "x" else 32
        if "sp" in [x[1] for x in r if x]:
            last = (r + [None, None])[1 if op in ("cmp", "cmn", "mov") else 2]
            if any(x and x[1] == "sp" and k not in WITH_SP.get(op, ((), ()))[last is not None] for k, x in enumerate(r)):
                return "sp where this instruction cannot have it"
        same = lambda n: None if len(r) >= n and None not in r[:n] and len({x[0] for x in r[:n]}) == 1 else "registers of two widths, or none"
        if op in ("add", "sub", "adds", "subs", "cmp", "cmn"):
            n = 1 if op[0] == "c" else 2
            if len(a) <= n or same(n):
                return "operands"
            if r[n]:
                if len(a) > n + 2:
                    return "operands"
                if a[n + 1:] and (m := re.match(r"[us]xt[bhw](?: (.*))?$", a[n + 1])):
                    if m[1] and not 0 <= now(m[1]) <= 4:
                        return "the shift"
                    return None if r[n][0] == "w" else "the register to be widened is none of 32 bits"
                if r[n][0] != r[0][0]:
                    return "registers of two widths"
                if "sp" in [x[1] for x in r[:n]]:           # (this one widens its last register, and shifts it by 4 at the most)
                    m = re.match(r"(?:lsl|(uxtx))(?: (.*))?$", a[n + 1]) if a[n + 1:] else None
                    return None if not a[n + 1:] or m and (m[2] and 0 <= now(m[2]) <= 4 or m[1] and not m[2]) else "the shift beside sp"
                return None if not a[n + 1:] or re.match(r"(lsl|lsr|asr) ", a[n + 1]) and 0 <= now(a[n + 1][4:]) < wide else "the shift"
            v = num(a[n])
            if 31 in (x[1] for x in r[:n]):
                return "a number beside the zero register"
            if len(a) > n + 2:
                return "operands"
            if a[n + 1:]:
                return None if a[n + 1].replace(" ", "") == "lsl#12" and 0 <= v < 4096 else "the number"
            return None if abs(v) < 4096 or abs(v) % 4096 == 0 and abs(v) < 1 << 24 else f"{v} does not fit"
        if op in ("and", "ands", "orr", "eor", "tst", "bic", "bics", "orn", "eon"):
            n = 1 if op == "tst" else 2
            if same(n):
                return same(n)
            if r[n]:
                return None if r[n][0] == r[0][0] and len(a) < n + 3 and \
                    (not a[n + 1:] or re.match(r"(lsl|lsr|asr|ror) ", a[n + 1]) and 0 <= now(a[n + 1][4:]) < wide) else "operands"
            if len(a) != n + 1:
                return "operands"
            v = num(a[n])
            if n == 2 and op != "ands" and r[0][1] == 31:
                return "the zero register as the target"
            return None if bits(~v if op in ("bic", "bics", "orn", "eon") else v, wide) else f"{v:#x} does not fit"
        if op in ("mov", "mvn", "neg", "negs"):
            if len(a) != 2 and not (op != "mov" and len(a) == 3 and re.match(r"(lsl|lsr|asr) ", a[2]) and 0 <= now(a[2][4:]) < wide):
                return "operands"
            if r[1]:
                return same(2)
            return None if op == "mov" and one_move(num(a[1]), wide) else "no number that fits"
        if op in ("movz", "movn", "movk"):
            return None if 0 <= num(a[1]) < 65536 and len(a) < 4 and (not a[2:] or a[2][:4] == "lsl " and now(a[2][4:]) in range(0, wide, 16)) else "no number that fits"
        if op in SHIFTS:
            n = 3 if op == "extr" else 2
            if same(n):
                return same(n)
            if len(a) != (3 if op in ("lsl", "lsr", "asr", "ror") else 4):
                return "operands"
            if r[n]:
                return None if r[n][0] == r[0][0] and len(a) == 3 else "registers of two widths"
            v = now(a[n])
            return None if 0 <= v < wide and (not a[n + 1:] or 1 <= now(a[n + 1]) <= wide - v) else "the shift"
        if op in CHOICES:
            n = CHOICES[op]
            return same(n) or (None if len(a) == n + 1 and a[n] in COND and (a[n] != "al" or op in ("csel", "csinc", "csinv", "csneg")) else "the condition")
        if op in ("ccmp", "ccmn"):
            return None if (r[1] and r[1][0] == r[0][0] or 0 <= now(a[1]) < 32) and len(a) == 4 and 0 <= now(a[2]) < 16 and a[3] in COND else "operands"
        if op in WIDTHS:
            if op in ("umull", "smull"):
                return None if len(a) == 3 and wide == 64 and None not in r and r[1][0] == r[2][0] == "w" else "one register of 64 bits and two of 32"
            if op in ("umulh", "smulh") and wide == 32:
                return "only of 64 bits"
            return same(WIDTHS[op]) or (None if len(r) == WIDTHS[op] else "operands")
        if op in ("uxtb", "uxth"):
            return same(2) or (None if wide == 32 and len(a) == 2 else "only of 32 bits")
        if op in ("sxtw", "sxtb", "sxth"):
            return None if len(a) == 2 and r[1] and r[1][0] == "w" and (wide == 64 or op != "sxtw") else "the second is none of 32 bits, or the first none of 64"
        return "not known here"

    def memory(self, f, i, op, a, reg, num, now):
        n = next(k for k, x in enumerate(a) if x[0] == "[")
        if MEMORY.get(op) != n or len(a) > n + 2:
            return "not known here, or operands"
        inner, behind = split(a[n].rstrip("!")[1:-1]), a[n + 1:]
        base = reg(inner[0])
        if not base or base[0] != "x" or base[1] == 31:
            return "no base"
        moves = a[n][-1] == "!" or behind
        if op in ("ld1", "st1", "ld1r", "st4"):
            names = split(a[0][1:-1]) if a[0][0] == "{" else []
            if not names or not all(VECTORS.match(x) for x in names) or len(inner) > 1 or a[n][-1] == "!":
                return "operands"
            of = names[0].split(".")[1]
            size = int(re.match(r"\d*", of)[0] or 1) * {"b": 1, "h": 2, "s": 4, "d": 8}[of[-1]] * len(names) if op != "ld1r" else {"b": 1, "h": 2, "s": 4, "d": 8}[of[-1]]
            return None if not behind or (reg(behind[0]) or " ")[0] == "x" or num(behind[0]) == size else f"only {size} can be added"
        if op == "prfm" and not AHEAD.match(a[0]):
            return f"{a[0]} is not known here"
        r = reg(a[0]) if op != "prfm" else ("x", 0)
        if r is None or any(x and x[1] == "sp" for x in map(reg, a[:n])):
            return "no register"
        if op == "ldrsw" and r[0] != "x" or op not in ("ldr", "str", "ldp", "stp", "ldur", "stur", "prfm") and r[0] not in "xw":
            return "no register for this"
        z = 8 if op == "prfm" else 4 if op.endswith("sw") else 1 if op[-1] == "b" else 2 if op[-1] == "h" else {"q": 16, "x": 8, "d": 8, "w": 4, "s": 4, "h": 2, "b": 1}[r[0]]
        if op[-1] in "bh" and r[0] != "w" and "rs" not in op:
            return "a byte or a word of 16 bits has a register of 32"
        pair = op in ("ldp", "stp")
        if n == 2 and (reg(a[1]) or " ")[0] != r[0]:
            return "registers of two widths"
        if op == "ldp" and r == reg(a[1]):
            return "one register for both"
        if moves and base[1] != "sp" and any(x and x[0] in "xw" and x[1] == base[1] for x in map(reg, a[:n])):
            return "the base is among the registers"
        if op in ("ldar", "stlr", "ldarb", "stlrb", "ldaddal", "ldaddalb", "swpal", "casal"):
            return None if len(inner) == 1 and not moves else "an offset"
        off = behind[0] if behind else inner[1] if inner[1:] else "#0"
        if (":lo12:" in off or reg(off)) and (pair or moves or re.match(r"(ld|st)ur", op)):
            return "no such address"
        if ":lo12:" in off:
            v = self.address(f, i, off.lstrip("#")[6:])
            if v and z > 1 and v.at[0] != "ld" and (v.n % z or next(x for x in self.files if x.name == v.at[0]).align[v.at[1]] % z):
                return f"the address is no multiple of {z}"
            return None
        if x := reg(off):
            if not inner[2:]:
                return None if x[0] == "x" and x[1] != "sp" else "no register of 64 bits behind the base"
            kind, _, by = inner[2].partition(" ")
            if kind not in (("lsl", "sxtx") if x[0] == "x" else ("uxtw", "sxtw")) or kind == "lsl" and not by or len(inner) > 3:
                return "the index"
            return None if (x[0] == "x") == (kind in ("lsl", "sxtx")) and x[1] != "sp" and (not by or now(by) in (0, z.bit_length() - 1)) else "the index"
        v = num(off)
        near = -256 <= v <= 255
        if pair:
            return None if v % z == 0 and -64 <= v // z <= 63 else f"{v} does not fit"
        if behind or a[n][-1] == "!" or re.match(r"(ld|st)ur", op):
            return None if near else f"{v} does not fit"
        return None if v >= 0 and v % z == 0 and v // z < 4096 or near else f"{v} does not fit"


LAST = ("die", "exit_ok", "serve")                      # nothing comes back from there
BEGINS = ("_start", "env_start", *LAST)                 # where ld has the program begin (-e env_start), what it goes on with, and its ends
SPARES = {"page_madvise": "x17", "page_mincore": "x17"}     # what a macro of defs.inc holds the return address in around the call
# The routines that take what their caller saved and return in its place, as src/ has it: a `push` that is missing looks the same,
# so that no other may.
TAKES = set(""".Lj_ws gn_504 gn_find gn_hook dh_again dh_find env_loc_pick sv_reply sv_switch sy_cmd sy_msgs sy_render sy_stop
            tk_pre""".split())
LOOPS = {"r_dec"}                                       # and those that push in a loop (tests/schema_driver.s: the digits of a number)
NOBODY = {"linear", "park_save", "sb_open"}             # nobody calls these in the program (src/ says why; a driver may)
MOST = 600_000                                          # states that are looked at (the program as it is has 228,000)
KEPT = {f"x{n}" for n in range(19, 30)}
FAR = 1 << 30                                           # so deep that only the run tells: a loop pushes, or a number of bytes is computed
ARGS = 1 << 20                                          # what lies on the stack when the program begins: it may take of that
BYTES = {"w": 4, "s": 4, "q": 16, "h": 2, "b": 1}       # of a register; the others have 8
ENDS = ("93", "94")                                     # exit and exit_group


class Ways:
    """All ways through the program from every routine.  Of a register and of a place on the stack it is known whether it holds
    "own" (the routine's own return address), ("back", d) (that of a routine that was entered with d bytes on the stack),
    ("sp", d) (what sp was with d bytes on the stack), ("at", v) (the address of the variable v) or ("of", v) (what was in it)."""
    def __init__(self, program):
        self.p, self.faults, self.seen = program, [], set()
        self.loops = set()
        self.deep = defaultdict(set)                    # instruction and routine -> how deep the stack was there
        self.names, self.tables = {}, defaultdict(list)     # a table of distances, where it begins -> what it leads to
        self.takes, self.calls = set(), defaultdict(set)    # the routines that take from the stack of their caller; who calls whom, and how
        self.left, self.back = defaultdict(set), defaultdict(set)   # variables that keep an sp: how it was put there, where it is taken
        self.direct, jumped = set(), set()
        for f in program.own:
            for at, word, text, place, _ in f.data:
                m = re.match(rf"({NAME})\s*-\s*({NAME})$", text)
                v, base = (f.value(m[k], None, program) for k in (1, 2)) if m else (f.value(text, None, program), None)
                if isinstance(v, Value) and v.at and (to := program.at.get((v.at, v.n))):
                    if m and isinstance(base, Value):
                        self.tables[base.at, base.n].append(to)
                    elif word == ".quad":
                        self.names[to] = text
            for g in sorted(f.globals) if program.own is not program.files else BEGINS:     # (a driver is called from outside)
                v = f.labels.get(g)
                if v and (to := program.at.get((v.at, v.n))):
                    self.names[to] = g
        for f in program.own:
            for i in f.ins:
                if i.op == "br":
                    jumped.add(self.table(i))
                elif i.op in ("bl", "adrp") and i.a:
                    to = self.to(f, i, i.a[-1])
                    if to:
                        self.names[to] = i.a[-1]
                        if i.op == "adrp":
                            self.direct.add(to)
        for base, to in self.tables.items():
            if base not in jumped:
                self.names.update((x, f"a routine of a table ({x.at})") for x in to)
                self.direct.update(to)
        for start, name in self.names.items():
            if start.file not in program.own:
                continue
            spare = SPARES.get(name)
            self.follow((start, name, ARGS if name in BEGINS[:2] else 0, frozenset([("x30", "own"), *([(spare, "spare")] if spare else [])]), frozenset()))
        while True:                                     # what only shows once all of them have been gone through
            n = len(self.seen)
            for start in [x for x in self.takes if self.names[x] not in self.loops]:
                for state in list(self.calls[start]):
                    self.follow(state)
            for v, places in list(self.left.items()):
                for name, depth, stack in list(places):
                    for i in list(self.back[v]):
                        self.follow((i.next, name, depth, frozenset(), stack))
            if len(self.seen) == n or len(self.seen) >= MOST:
                break
        if len(self.seen) >= MOST:
            self.faults.append(f"more than {MOST:,} states: the stack is not what it was somewhere")
        self.faults += [f"{min(map(str, places))}: sp comes from {v}, where none was put" for v, places in self.back.items() if not self.left[v]]
        self.faults += [f"{x.at}: {self.names[x]} takes from the stack of its caller, and is not one of TAKES"
                        for x in self.takes if self.names[x] not in TAKES | self.loops]
        self.faults += [f"{name} pushes in a loop, and is not one of LOOPS" for name in sorted(self.loops - LOOPS)]
        self.faults = [x for x in dict.fromkeys(self.faults) if not (" are left on " in x and x.rsplit("way from ", 1)[1] in self.loops)]

    def to(self, f, i, text):
        v = f.value(text, i.n, self.p)
        return self.p.at.get((v.at, v.n)) if isinstance(v, Value) else None

    def table(self, i):
        """The table that a `br` takes its way from: the last one whose address was loaded before it."""
        for j in reversed(i.file.ins[max(0, i.n - 40):i.n]):
            if j.op == "adrp":
                v = i.file.value(j.a[1], j.n, self.p)
                if isinstance(v, Value) and (v.at, v.n) in self.tables:
                    return v.at, v.n
        return None

    def follow(self, first):
        todo = [first] if first not in self.seen else []
        self.seen.add(first)
        while todo and len(self.seen) < MOST:
            state = todo.pop()
            try:
                ways = self.step(*state)
            except (KeyError, IndexError, AttributeError, TypeError, ValueError):
                self.faults.append(f"{state[0]}: not understood")
                continue
            for to in ways:
                if to[0] is None:
                    self.faults.append(f"{state[0]}: nothing stands where this leads, on the way from {to[1]}")
                    continue
                depths = self.deep[to[0], to[1]]
                depths.add(to[2])
                if len(depths) > 40 and to[2] < FAR:    # (and what such a routine leaves on the stack is not known)
                    self.loops.add(to[1])
                    to = *to[:2], FAR, to[3], frozenset()
                if to not in self.seen:
                    self.seen.add(to)
                    todo.append(to)

    def step(self, i, name, depth, regs, stack):
        f, op, a, r, s = i.file, i.op, i.a, dict(regs), dict(stack)
        real = lambda x: re.sub(r"^w(?=\d)", "x", f.regs.get(x, x))

        def say(what):
            self.faults.append(f"{i}: {what}, on the way from {name}")
            return []

        def go(*to):
            return [(x, name, depth, frozenset(r.items()), frozenset(s.items())) for x in to]

        def num(x):
            v = f.value(x.lstrip("#"), i.n, self.p)
            return v.n if isinstance(v, Value) and not v.at else None

        def leave():
            """A `ret`, or a jump to an address in a register: as the routine was entered."""
            x = r.get("x30")
            if r.get("round"):
                return say("what sp lost when it was rounded is still on the stack")
            if isinstance(x, tuple) and x[0] == "back":
                return [] if depth in (x[1], FAR) else say(f"{depth - x[1]} bytes are left on the stack")
            if x != "own":
                return say("x30 is not the return address")
            if name in LAST:
                return say("it comes back")
            if depth and depth != FAR:
                return say(f"{depth} bytes are left on the stack")
            return say(f"{SPARES[name]} has changed") if name in SPARES and r.get(SPARES[name]) != "spare" else []
        def lose(where, size):
            """A store of so many bytes at `where`, counted down from sp at the entry."""
            for k in [k for k in s if k - 8 < where and where - size < k]:
                del s[k]
        if op == "ret":
            return leave()
        if op in ("udf", "brk") or op in ("b", "bl") and a[0] in LAST:
            return []
        if op == "svc":
            before = f.ins[i.n - 1]
            return [] if before.op == "mov" and real(before.a[0]) == "x8" and str(num(before.a[1])) in ENDS else go(i.next)
        if op == "b":
            return go(self.to(f, i, a[0]))
        if op.startswith("b.") or op in ("cbz", "cbnz", "tbz", "tbnz"):
            return [*([] if a[-1] in LAST else go(self.to(f, i, a[-1]))), *go(i.next)]
        if op == "br":
            base = self.table(i)
            return leave() if base is None else go(*self.tables[base])
        if op in ("bl", "blr"):
            to = self.to(f, i, a[0]) if op == "bl" else None
            if to:
                r["x30"] = ("back", depth)
                self.calls[to].update(go(to))
            r = {k: v for k, v in r.items() if k in KEPT or k in ("round", SPARES.get(a[0]))}
            return go(i.next)
        m = next((x for x in a if x[0] == "["), None)
        whole = op in ("swpal", "casal", "ldaddal", "ldaddalb")     # (these load and store)
        if m and (whole or op[:2] == "st") and op not in ("str", "stp"):   # a store of less, or of vectors: what it falls on is no longer what it was
            inner = split(m.rstrip("!")[1:-1])
            v, n = ("sp", depth) if real(inner[0]) == "sp" else r.get(real(inner[0])), num(inner[1]) if inner[1:] else 0
            if isinstance(v, tuple) and v[0] == "sp" and n is not None and v[1] < FAR:
                size = 16 * (a[0].count(",") + 1) if a[0][0] == "{" else 1 if op[-1] == "b" else 2 if op[-1] == "h" else BYTES.get(f.regs.get(a[0], a[0])[0], 8)
                lose(v[1] - n, size)
                if v[1] - n < size and name not in BEGINS:
                    return say("it writes into the stack of its caller")
            if a[-1] != m or m[-1] == "!":
                if real(inner[0]) == "sp":
                    return say("sp moved by a store that is not known here")
                r.pop(real(inner[0]), None)
            for x in a[:2] if whole else ():
                r.pop(real(x), None)
        elif m and op not in ("ldr", "ldp", "str", "stp") and (a[-1] != m or m[-1] == "!") and real(split(m.rstrip("!")[1:-1])[0]) == "sp":
            return say("sp moved by a load that is not known here")
        elif m and op in ("str", "stp", "ldr", "ldp"):
            inner = split(m.rstrip("!")[1:-1])
            base, rs, behind = real(inner[0]), [real(x) for x in a[:a.index(m)]], a[-1] if a[-1] != m else None
            v = r.get(base)
            frame = depth if base == "sp" else v[1] if isinstance(v, tuple) and v[0] == "sp" else None
            if frame is None:
                v = v[1] if isinstance(v, tuple) and v[0] == "at" else None
                if inner[1:] and ":lo12:" in inner[1]:
                    v = inner[1].lstrip("#")[6:]
                for x in rs:
                    if op[0] == "l":
                        r.pop(x, None)
                        if v:
                            r[x] = ("of", v)
                    elif v and isinstance(r.get(x), tuple) and r[x][0] == "sp":
                        self.left[v].add((name, r[x][1], frozenset(y for y in s.items() if y[0] <= r[x][1])))
                if "x30" in rs and op[0] == "l":
                    return say("x30 from a place that is not known")
                if behind or m[-1] == "!":
                    r.pop(base, None)
                return go(i.next)
            off = num(inner[1]) if inner[1:] else 0
            if off is not None:
                if base == "sp" and depth == FAR:
                    off = behind = None
                elif m[-1] == "!" and base == "sp":
                    depth = frame = depth - off
                    off = 0
                elif behind or m[-1] == "!":
                    r.pop(base, None)
                z = BYTES.get(f.regs.get(a[0], a[0])[0], 8)
                for k, x in enumerate(rs if off is not None else []):
                    where = frame - off - k * z         # (counted down from sp at the entry)
                    if op[0] == "s":
                        lose(where, z)
                        if where < z and name not in BEGINS:
                            return say("it writes into the stack of its caller")
                        if x in r and z == 8:
                            s[where] = r[x]
                    else:
                        r.pop(x, None)
                        if where in s and z == 8:
                            r[x] = s[where]
            if off is None and op[0] == "l":
                for x in rs:
                    r.pop(x, None)
            depth -= num(behind) if behind and base == "sp" else 0
        elif a and real(a[0]) == "sp" and op[:2] != "cm":
            v = r.get(real(a[1])) if real(a[1]) != "sp" else ("sp", depth)
            if isinstance(v, tuple) and v[0] == "of":
                self.back[v[1]].add(i)                  # (gone on with from where it was put there)
                return []
            if name == "env_start" and op == "mov" and v is None:
                v = ("sp", ARGS)                        # (it puts a new list of arguments below the system's)
            if not isinstance(v, tuple) or v[0] != "sp":
                return say("sp from a register that is not known to hold one")
            depth = v[1]
            if op == "and":
                r["round"] = True
                if (n := num(a[2])) is None or n >= 0 or n % 16:
                    return say("sp is no multiple of 16")
            elif op == "mov":
                r.pop("round", None)
            if op in ("add", "sub"):
                n = num(a[2])
                before = f.ins[i.n - 1]
                if n is None and not (before.op == "and" and before.a[0] == a[2] and (k := num(before.a[2])) is not None and k < 0 and k % 16 == 0):
                    return say("sp is no multiple of 16, for all that is known")
                if n is None or depth == FAR:
                    depth = FAR
                else:
                    depth += (n << 12 if a[3:] else n) * (1 if op == "sub" else -1)
                    if n % 16 and not a[3:]:
                        return say("sp is no multiple of 16")
        elif a and op not in ("cmp", "cmn", "tst", "ccmp", "ccmn", "fcmp", "prfm") and op[:2] != "st":
            v = None
            if op in ("mov", "add", "sub", "and"):
                v = r.get(real(a[1])) if real(a[1]) != "sp" else ("sp", depth)
                if op == "add" and ":lo12:" in i.text:
                    v = ("at", a[2].lstrip("#")[6:])
                elif op in ("add", "sub"):
                    n = num(a[2])
                    v = ("sp", v[1] + (n << 12 if a[3:] else n) * (1 if op == "sub" else -1)) if real(a[1]) == "sp" and n is not None else None     # (not of a pointer that runs on)
                elif op == "and" and not (isinstance(v, tuple) and v[0] == "sp" and (num(a[2]) or 0) < 0):
                    v = None                            # (sp made a multiple of something: as if it had been one)
            for x in a[:2] if op == "ldp" else a[:1]:
                r.pop(real(x), None)
            if v is not None:
                r[real(a[0])] = v
        if depth % 16:
            return say("sp is no multiple of 16")
        s = {k: v for k, v in s.items() if k <= depth}
        if depth < 0:
            start = next((x for x, n in self.names.items() if n == name), None)
            self.takes.add(start)
            return say("it takes from the stack of a caller that is not known") if start in self.direct else []
        return go(i.next)


# Small sources with one fault each, and what has to be said of it; the first has none.
WHOLE = """
.include "defs.inc"
.equ HELD, 24
.text
one:
    PUSH x30
    bl two
    cbz rax, 1f
    bl two
1:  POP x30
    ret
two:
    ldr rax, [rdi, #HELD]
    adrp t0, kept
    str rax, [t0, :lo12:kept]
    ret
tk_pre:                                 // takes what its caller saved, and returns for it
    add sp, sp, #16
    POP x30
    ret
three:
    PUSH x30
    PUSH rbx
    bl tk_pre
    POP rbx
    POP x30
    ret
far:
    PUSH x30
    mov rax, sp
    sub sp, sp, #4096
    mov t0, sp
    and sp, t0, #-64
    str rax, [sp, #8]
    bl one
    bl three
    ldr t0, [sp, #8]
    mov sp, t0
    POP x30
    ret
.globl _start
_start:
    bl far
    LA rcx, table
    ldrsw rax, [rcx, rax, lsl #2]
    add rax, rax, rcx
    blr rax
    b _start
.section .rodata
.balign 4
table:
    .long one-table, two-table
.bss
.balign 8
kept:
    .skip 8
"""
FAULTS = (
    ("#HELD]", "#LOST]", "LOST is defined nowhere"),
    ("bl two\n    cbz", "bl tow\n    cbz", "tow is defined nowhere"),
    (".equ HELD, 24", ".equ HELD, LOST", "HELD: LOST is defined nowhere"),
    (".long one-table", ".long LOST, one-table", ".long LOST: LOST is defined nowhere"),
    ("two:", "one:", "one is defined twice"),
    ("HELD, 24", "HELD, 32768", "32768 does not fit"),
    ("HELD, 24", "HELD, 257", "257 does not fit"),
    (".skip 8", ".skip 4\nodd: .skip 4", None),
    ("kept:\n    .skip 8", "    .skip 4\nkept:\n    .skip 8", "the address is no multiple of 8"),
    ("sub sp, sp, #4096", "sub sp, sp, #4097", "4097 does not fit"),
    ("and sp, t0, #-64", "and sp, t0, #5", "0x5 does not fit"),
    ("add rax, rax, rcx", "add rax, rax, ecx", "registers of two widths"),
    ("cbz rax, 1f", "tbz rax, #64, 1f", "no such bit"),
    ("cbz rax, 1f", "cbz rax, 1f\n    .skip 1 << 20", "bytes away"),
    ("cbz rax, 1f", "cbz rax, 1b", "no label 1b"),
    ("cbz rax, 1f", "b.ze 1f", "no condition"),
    ("cbz rax, 1f", "mov rax, #0x12345", "no number that fits"),
    ("cbz rax, 1f", "lsl rax, rax, #64", "the shift"),
    ("cbz rax, 1f", "frob rax, rax", "not known here"),
    ("one:\n    PUSH x30", "one:\n    PUSH x30\n    PUSH x30", "16 bytes are left on the stack"),
    ("one:\n    PUSH x30", "one:\n    PUSH rbx", "x30 is not the return address"),
    ("1:  POP x30", "1:  ldr x30, [sp]", "16 bytes are left on the stack"),
    ("1:  POP x30", "1:  POP rbx\n    POP x30", "the stack of a caller that is not known"),
    ("    PUSH x30\n    PUSH rbx\n    bl tk_pre", "    PUSH rbx\n    PUSH x30\n    bl tk_pre", "x30 is not the return address"),
    ("three:\n    PUSH x30", "three:", "takes from the stack of its caller"),
    ("    ldr rax, [rdi, #HELD]", "1:  PUSH rax\n    cbz rax, 1b", "pushes in a loop"),
    ("str rax, [sp, #8]", "str rcx, [sp, #8]", "sp from a register that is not known"),
    ("sub sp, sp, #4096", "sub sp, sp, #4092\n    add sp, sp, #4", "sp is no multiple of 16"),
    ("    POP x30\n    ret\n.globl", "    POP x30\n.globl", None),
    ("    b _start\n", "", "nothing stands where this leads"),
    ("HELD, 24", "HELD, 1<<4+16", None),
    ("HELD, 24", "HELD, 1<<15+1", "32769 does not fit"),
    (".balign 4", ".balign 6", ".balign 6"),
    (".long one-table", ".set k, 0\n    .rept 256\n    .byte k\n    .set k, k+1\n    .endr\n    .float 1E-5, .5e-3, inf\n    .string \"x\"\n    .balign 4\n    .long one-table", None),
    ("    .skip 8", "    .long 1", "where all is 0"),
    (".long one-table", ".float HELD\n    .long one-table", "no number"),
    ("    .skip 8", "    .skip 8\n.lcomm wide, 16, 16", "takes no alignment"),
    *(("cbz rax, 1f", line, said) for line, said in (
        ("mov raxx, rcx", "no register"), ("add dl, edx, #1", "no register"), ("mov rax, [rcx]", "not known here"), ("str rsi, rdi, [rcx]", "not known here"),
        ("fmov d0, raxx", "raxx is no register"), ("fadd s0, s1, s32", "s32 is no register"), ("blr t0w", "no register of 64 bits"),
        ("adrp t9, kept", "no register of 64 bits"), ("mrs eax, cntvct_el0", "no register of 64 bits"), ("svc #70000", "the number"),
        ("and rax, sp, #-64", "sp where"), ("add rax, sp, rcx, lsl #5", "the shift beside sp"), ("csel rax, sp, rcx, eq", "sp where"),
        ("ldrsw eax, [rcx]", "no register for this"), ("casal rax, ecx, [rdx]", "two widths"), ("umulh eax, eax, ecx", "only of 64"),
        ("ldp rax, rcx, [rdx, rbx]", "no such address"), ("ldr rax, [rcx], rdx", "no such address"), ("str rax, [rcx, rdx]!", "no such address"),
        ("str rax, [rax], #8", "the base is among"), ("ldp rax, rax, [rcx]", "one register for both"), ("ld1r {v0.4s}, [rcx], #8", "only 4 can be added"),
        ("lsl rax, rcx", "operands"), ("fadd s0, s1", "operands"), ("fmov d0, eax", "two widths"), ("fmul s0, al, s1", "al is no register"),
        ("add raxx, t0, :lo12:kept", "not understood"),
        *((line, None) for line in ("umull t0, eax, ecx", "prfm pldl1keep, [rdi, #-64]", "fcmge v1.4s, v0.4s, v31.4s", "frintz d2, d2",
                                    ".balign 16", "mov eax, #0b1010", "mov eax, #7 && !0", "mov t0w, v4.s[1]",
                                    "ldrb eax, [rcx, edx, uxtw]")),
        ("ldrb eax, [sp], #16", "sp moved by a load"), ("swpal rax, rcx, [sp]", "x30 is not the return address"),
        ("sub sp, sp, rcx", "for all that is known"), ("mrs rax, cntvct_el", "is not known here"), ("dmb frob", "operands"), ("prfm pldl9keep, [rcx]", "is not known here"),
        ("ldrb eax, [rcx, edx, uxth]", "the index"), ("ldrb eax, [rcx, rdx, lsl]", "the index"), ("and xzr, rax, #1", "the zero register as the target"),
        ("adrp t0, __start_nowhere", "is defined nowhere"), ("add t0, #10", "operands"), ("mov t0", "not understood"), ("PUSH", "not understood"),
        ("b", "not understood"), ("bl", "not understood"), ("adrp", "no register of 64 bits"), ("add rax, sp, rcx, uxtx", None), (".popsection", "not understood"), (".include \"no.inc\"", "not understood"), (".equ FOO", "not understood"),
        (".if LATE\n    .endif\n    .equ LATE, 1", "LATE is defined nowhere"), (".lcomm wide, LATE\n    .equ LATE, 8", "LATE is defined nowhere"),
        (".equ MID, LATE\n    .rept MID\n    .endr\n    .equ LATE, 1", "made of what stands further down"),
        (".equ MID, LATE\n    .equ LATE, 1\n    .rept MID\n    nop\n    .endr\n    lsl rax, rax, #MID", None),
        (".equ MID, LATE\n    lsl rax, rax, #MID\n    .equ LATE, 1", "LATE does not stand before"),
        (".set K, 70000\n    add rax, rax, #K\n    .set K, 1", "70000 does not fit"), ("add rax, rax, #-16>>2", "does not fit"), ("cset eax, al", "the condition"), ("mov rax, #1 << 64", "no number"), ("and rax, rcx, #1 << 64", "does not fit"),
        ("lsl rax, rax, #LATE\n    .equ LATE, 3", "LATE does not stand before"),
        ("str rcx, [sp, #16]", "writes into the stack of its caller"), ("strb ecx, [sp, #3]", "x30 is not the return address"),
        ("str ecx, [sp, #4]", "x30 is not the return address"), ("sub sp, sp, #8\n    add sp, sp, #8", "no multiple of 16"),
        ("str rax, [sp, #-8]!\n    ldr rax, [sp], #8", "no multiple of 16"), ("adrp t0, kept\n    ldr t0, [t0, :lo12:kept]\n    mov sp, t0", "where none was put"))),
    ("    ldr t0, [sp, #8]\n    mov sp, t0", "    add sp, sp, #4096", "what sp lost when it was rounded"),
)
# The drivers of checks that the port has too, and what the check gives them (tests/objtools.py).
DRIVERS = "act day few hc json keep lock long prompt qsa rows sample schema wake whole".split()
GIVEN = {"N": 3, "DAYS": 16, "HC_BT": 8, "FEW_BT": 8}


def includes(name):
    if name.endswith("build-id.inc"):                   # (made by the build: 16 digits)
        return '.ascii "0123456789abcdef"'
    return next(p for p in (ROOT / "a64" / name, ROOT / "src" / name) if p.exists()).read_text()


def wrong(texts, rest=None):
    """All that is wrong with a program -> (the program, the ways, the faults)."""
    program = Program(texts, includes, rest)
    program.refused()
    ways = Ways(program)
    return program, ways, program.faults + ways.faults


def main():
    if len(sys.argv) > 1:
        sys.exit(__doc__)
    for a, b, expected in [("", "", None), *FAULTS]:
        assert not a or WHOLE.count(a) == 1, a
        said = wrong({"small.s": WHOLE.replace(a, b) if a else WHOLE})[2]
        if bool(said) != bool(expected) or expected and not any(expected in x for x in said):
            sys.exit(f"T-A64READ: {a!r} -> {b!r}: expected {expected}, said {said}")
    known = {*VECTOR, *WIDTHS, *SHIFTS, *CHOICES, *MEMORY, *WITH_SP, *ALONE, *REACH, *OTHERS}
    for p in (ROOT / "tools" / "a64").glob("*.py"):     # what the translator can write is known here
        for op in re.findall(r"""(?:\bo\(f?['"]|'v\w+': \(?')([a-z][a-z0-9]*)(?= |'[,}])""", p.read_text()):     # (in its lines, and in its tables)
            if op not in known and op not in ("vc", "vs"):  # (those two are conditions)
                sys.exit(f"T-A64READ: {p.name} writes {op}, which is not known here")
    texts = {p.name: p.read_text() for p in sorted((ROOT / "a64").glob("*.s")) if p.name != "dense.s"}
    program, ways, faults = wrong(texts)
    faults += [f"{x}, of TAKES, takes nothing from its caller any more" for x in sorted(TAKES - {ways.names[x] for x in ways.takes})]
    known = {n: v.n for f in program.files for n, v in f.equ.items() if not v.at}
    known["X_NEXT"] = 64 + known["X_HAN"]
    with tempfile.TemporaryDirectory() as tmp, concurrent.futures.ThreadPoolExecutor(4) as pool:
        def driver(name):
            source = ROOT / "tests" / f"{name}.s"
            words = set(re.findall(r"\w+", text := source.read_text())) - set(re.findall(r"\.(?:equ|set)\s+(\w+)", text))
            given = {n: known[n] for n in sorted(words & set(known)) if re.match(r"[OX]_|WS_SIZE$", n)} | {n: v for n, v in GIVEN.items() if n in words}
            made = Path(tmp) / f"{name}.s"
            subprocess.run([sys.executable, ROOT / "tools" / "a64" / "port.py", "--driver", source, made, *(f"{n}={v:#x}" for n, v in given.items())], check=True)
            return f"{name}.s", "".join(f".equ {n}, {v}\n" for n, v in given.items()) + made.read_text()
        drivers = list(pool.map(driver, [f"{d}_driver" for d in DRIVERS] + ["serve_stub"]))
    routines = len(ways.names)
    reached = {state[0] for state in ways.seen}
    dead = sum(1 for f in program.files for i in f.ins if i not in reached and not i.fills)
    for f in program.files:
        faults += [f"a64/{f.name}: no way leads to {n}" for n, v in f.labels.items()
                   if n not in NOBODY and v.at and (i := program.at.get((v.at, v.n))) and i not in reached]
    for name, text in drivers:
        _, its, more = wrong({name: text}, program)
        routines += sum(1 for i in its.names if i.file.name == name)
        faults += more
    for x in faults[:40]:
        print(f"T-A64READ: {x}")
    if faults:
        sys.exit(f"T-A64READ: {len(faults)} faults")
    print(f"T-A64READ: {len(texts)} files and {len(drivers)} drivers of checks, {sum(not i.fills for f in program.files for i in f.ins):,} instructions of the program ({dead} that no way leads to): "
          f"every name is defined and every number fits; {routines:,} routines return to where they were called from; "
          f"{sum(1 for x in FAULTS if x[2])} small faults seen")


if __name__ == "__main__":
    main()
