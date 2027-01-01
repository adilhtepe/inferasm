#!/usr/bin/env python3
"""T-CLOBBER: the registers that a routine changes, against what its comment says (docs/standards.md, R3).

Nothing holds the contract between two routines of an assembly program but the comment above the one that is called.  This
reads the machine code of the objects and finds for every routine which general registers can differ from what they were
when it returns: what is pushed and popped again, or kept in the frame, is followed, and so are the routines it calls.
Then it asks for these things:

- every routine that is exported says what it clobbers or what it keeps, or that it does not return;
- a register that a routine changes is named in its comment, or is among those the comment speaks of together ("all
  caller-saved registers", "as find_kv"), or is one that the head of the file says all its routines move on ("In this file
  r15 = ...: it moves on with that, and the comments do not say it again.");
- no code reads a register after a call that changes it, also where the next routine does it or a system call, unless the
  comment gives that register as a result: behind "->", or as what "advances", "moves on", "grows" or "goes behind"
  something.  A routine that says nothing hands on what the ones it calls leave, and one that ends in another has its results
  from there;
- a routine returns with the stack as it found it on every way through it, takes nothing off that it did not put there, and
  sets rsp only in ways that can be followed.

It judges some small routines first (CASES), with one fault each or with none.

What it cannot see:
- vector registers and the flags, and a comment that names more than is changed (that is allowed);
- what a routine does that is reached through an address in a register or a variable: it is taken to change all caller-saved
  registers, no other (but for those of MORE_THAN), and to give back rax;
- a register to which a routine that says nothing gives a value on one way, and which a call changes on another; and a result
  that a routine promises and that a call in it, behind which it returns, has changed;
- whether a routine that is reached through a variable, is not exported and says nothing keeps what it has to;
- a write into the frame of the caller ([rsp+n] behind the last word pushed), and the time of a futex that waits (r10);
- what comes after a routine of LEAVES: its path ends where it takes the return address of its caller off the stack;
- that only a part of a register was written after a call (mov al, 1), and the rest is read; that a saved register is written
  over through an address other than [rsp+n];
- a register of "In this file r15 = ..." that one of these routines overwrites in place of moving it on;
- a routine that is not exported and whose comment says nothing: it is followed, not judged.

Every exception stands below with its reason, and one that nothing needs is a fault.

No model needed.  Usage: clobber_check.py <directory with the objects> [--show <routine> ...]
"""
import collections
import re
import subprocess
import sys
import tempfile
from pathlib import Path

REGS = "rax rcx rdx rbx rsp rbp rsi rdi r8 r9 r10 r11 r12 r13 r14 r15".split()
CALLER = frozenset("rax rcx rdx rsi rdi r8 r9 r10 r11".split())
NAMES = {}                              # every name of a general register -> the register, its bytes
for number, full in enumerate(REGS):
    NAMES[full] = (number, 8)
    if number < 8:
        NAMES["e" + full[1:]] = (number, 4)
        NAMES[full[1:]] = (number, 2)
        NAMES[full[1] + "l" if full[2] == "x" else full[1:] + "l"] = (number, 1)
        if full[2] == "x":
            NAMES[full[1] + "h"] = (number, 1)
    else:
        NAMES.update({full + "d": (number, 4), full + "w": (number, 2), full + "b": (number, 1)})
RSP = REGS.index("rsp")
RAX, RCX, RDX, RBX, RSI, RDI, R11 = (REGS.index(r) for r in ("rax", "rcx", "rdx", "rbx", "rsi", "rdi", "r11"))
EXITS = (60, 231)                       # exit, exit_group
ARGUMENTS = [REGS.index(x) for x in ("rdi", "rsi", "rdx", "r10", "r8", "r9")]
# How many arguments each takes.  futex: as many as the one that wakes, which leaves the rest as they are.
SYSCALLS = {15: 0, 0: 3, 1: 3, 2: 3, 3: 1, 5: 2, 7: 3, 8: 3, 9: 6, 11: 2, 13: 4, 17: 4, 18: 4, 20: 3, 24: 0, 25: 5, 27: 3, 28: 3, 35: 2, 39: 0, 41: 3, 43: 3, 44: 6, 45: 6,
            48: 2, 49: 3, 50: 2, 54: 5, 56: 2, 60: 1, 72: 3, 74: 1, 77: 2, 82: 2, 87: 1, 99: 1, 149: 2, 152: 0, 186: 0, 201: 1, 202: 3, 203: 3, 204: 3,
            228: 2, 231: 1, 234: 3, 237: 6, 257: 4, 309: 2}

# Read by hand, because the code says it in a way that is not followed here.
BY_HAND = {
    ("zzroam", "ro_begin"): CALLER,     # pushes digits in one loop and takes them back in the next
}
# The same, and only what is left on the stack at the end is not followed.
DIGITS = {"hp_dec"}
# They take more off the stack than they put there, with these instructions.
LEAVES = {name: what for names, *what in (
    # parts of a routine of another file, which jumps to them with its own registers on the stack
    ("chat_answer dc_no jj_leave jr_leave mtp_follow tf_emit", "pop r15"),
    ("fwd_go loc_skip model_init_go tok_long", "pop r13"),
    ("dc_valid dh_forced dn_aout dn_moe mt_forced pl_valid", "pop rbx"),
    ("sv_431", "pop r14"), ("loc_next", "add rsp, 0x58"), ("tg_nofit", "add rsp, 0x18"),
    # they do not return to where they were called but end the caller, or go on at another place of it
    ("dh_again dh_find dnc_prompt env_loc_pick gn_504 gn_find gn_hook jc_step sb_msgs sv_reply sv_switch sy_stop xc_find", "add rsp, 0x8"),
    ("sy_cmd", "add rsp, 0x8", "add rsp, 0x8"), ("tk_pre", "add rsp, 0x8", "add rsp, 0x8", "add rsp, 0x8"),
    ("hp_dec", "pop rax"),              # (as above: the loop that takes the digits back)
) for name in names.split()}
# System calls whose number comes from elsewhere, with what it is.
NUMBERS = {"keep_io": "pread64 or pwrite64, from its caller", "handle": "HANDLE"}
# Calls through a variable that always holds the same routine.
HOLDS = {"keep_poll": "conn_waits"}     # set once, by serve (http.s)
# Variables whose routines change more than the caller-saved registers.
MORE_THAN = {"mv_kern": frozenset("rbx r12 r14 r15".split()),           # the kernels of a product
             "tp_fn": frozenset("rbx rbp r12 r13 r14 r15".split())}     # the body of a parallel part: every register
# What a routine gives back that is called through a register, other than rax: (the caller, the register) -> what.
THROUGH = {("hp_cmp", "rdi"): "the end of the text that hp_num and its like have written"}
# They set rsp to what another place has kept; their path ends there.
OTHER_STACK = {"fb_switch": "the stack of the fiber it goes to", "env_start": "the arguments with two more in front", "jr_fail": "where a template that cannot be read is given up",
               "jj_failn": "where one that fails is given up"}
# Read after a call that changes it, and it does not matter: (the reader, the routine called, the register) -> why.
UNUSED = {(reader, called, r): why for reader, routines, registers, why in (
    ("mt_find", "mem_find js_get", "rsi", "the begin of a text of no bytes"),
    ("chat_answer", "client_check sse_end pf_ckend", "r10", "tool_expect has set it where it has counted one tool"),
    ("chat_answer", "client_check sse_end sy_stop", "r11", "the same"),
    ("dn_gen", "dn_batch", "rcx", "how far the next result is from the first, for one that is alone"),
    ("dc_ready", "now_ms", "rcx", "the same"),
    ("jv_known_by", "jv_quoted jv_word", "rdx", "what goes with the value V_UNDEF, at which nothing looks"),
) for called in routines.split() for r in registers.split()}
LATER = {"roam_env"}                    # says nothing yet: another change is at work in its file

READS_FIRST = set("""add sub and or xor adc sbb inc dec neg not shl shr sar rol ror bt bts btr btc xchg cmp test mul div idiv
    imul bswap shld shrd cmpxchg xadd""".split())
WRITES_NOTHING = re.compile(r"cmp$|test$|bt$|prefetch|nop|pause|ud2|[lsm]fence|int3|vzero|cld|std|stc|clc|cmc|endbr|clflush|"
                            r"v?ptest|v?u?comis|kortest|ktest|movnt|wbinvd|xsave|xrstor")
CODE = {}                               # (object, section, place) -> (operation, operands, next place, target)
SYMBOLS = {}                            # name, and (object, name) -> place
TABLES = {}                             # the place of a jump through a register -> where it can go, as far as the table shows it


def split(text):
    out, depth, word = [], 0, ""
    for c in text:
        if c == "," and not depth:
            out.append(word.strip())
            word = ""
            continue
        depth += (c in "[{") - (c in "]}")
        word += c
    return out + [word.strip()] if word.strip() else out


MOVED = set()                           # (object, register): all its routines move it on, which the head of the file says
BYTES = {}                              # (object, section) -> its bytes
USED = set()                            # the variables through which something is called
VIA = {}                                # the place of such a call -> what it changes besides the caller-saved registers


def table_at(o, section, at, lines, jump):
    """The places that a table of distances in the section itself gives: to the first of them that lies behind the table,
    or as far as they are beginnings of instructions."""
    if (o.stem, section) not in BYTES:
        text = subprocess.run(["objdump", "-s", "-j", section, o], capture_output=True, text=True, check=True).stdout
        BYTES[o.stem, section] = bytes.fromhex("".join(m[1] for l in text.splitlines() if (m := re.match(r" [0-9a-f]+ ((?:[0-9a-f]+ ){1,4}) ", l))))
    data, here = BYTES[o.stem, section], at
    end, out, close = len(data), [], at - jump < 16             # right behind the jump: then instructions were read into it
    while here + 4 <= end:
        target = at + int.from_bytes(data[here:here + 4], "little", signed=True)
        if (o.stem, section, target) not in lines and not (close and 0 <= target < len(data)):
            break
        out.append((o.stem, section, target))
        here += 4
        end = min(end, target) if target > at else end
    return out


def disassembled(o, *options):
    """-> place -> [instruction, the place behind it, what the linker puts in]"""
    lines, section, last = {}, None, None
    for l in subprocess.run(["objdump", "-dr", "--no-show-raw-insn", "-M", "intel", *options, o], capture_output=True, text=True, check=True).stdout.splitlines():
        if m := re.match(r"Disassembly of section (.*):", l):
            section, last = m[1], None
        elif m := re.match(r"\s*([0-9a-f]+):\t(.*)", l):
            place = (o.stem, section, int(m[1], 16))
            if last:
                lines[last][1] = place
            lines[place] = [m[2], None, None]
            last = place
        elif (m := re.match(r"\s*[0-9a-f]+: R_\S+\s+(\S+)", l)) and last:
            lines[last][2] = m[1]
    return lines


def read_objects(where, sources="src"):
    """Fills CODE and SYMBOLS."""
    lines = {}
    for o in sorted(Path(where) / (p.stem + ".o") for p in Path(sources).glob("*.s")):
        for l in subprocess.run(["objdump", "-t", o], capture_output=True, text=True, check=True).stdout.splitlines():
            if m := re.match(r"([0-9a-f]{16}) (.{7}) (\S+)\t[0-9a-f]+\s+(?:\.hidden )?(\S+)$", l):
                if m[3] != "*UND*":
                    place = (o.stem, m[3], int(m[1], 16))
                    SYMBOLS[o.stem, m[4]] = place
                    if m[2][0] == "g":
                        SYMBOLS[m[4]] = place
        lines.update(disassembled(o))
        entries = {}                                            # .rodata: place of a word -> what it is the distance to
        for l in subprocess.run(["objdump", "-r", "-j", ".rodata", o], capture_output=True, text=True).stdout.splitlines():
            if m := re.match(r"([0-9a-f]+) R_X86_64_PC32\s+(\S+?)\+0x([0-9a-f]+)$", l):
                entries[int(m[1], 16)] = (m[2], int(m[3], 16))
        behind = near = None                                    # the last table whose address was loaded: .rodata, among the code
        for place in [x for x in lines if x[0] == o.stem]:
            if place not in lines:
                continue
            text, _, reloc = lines[place]
            if text.startswith("lea") and reloc:
                m = re.match(r"(.+?)([+-]0x[0-9a-f]+)?$", reloc)
                base = SYMBOLS.get((o.stem, m[1])) or (o.stem, m[1], 0)
                behind, near = base[2] + int(m[2] or "0", 16) + 4 if base[1] == ".rodata" else behind, None
            elif m := re.match(r"lea\s.*\[rip[+-].*#\s*([0-9a-f]+)", text):
                near = int(m[1], 16)
            elif re.match(r"jmp\s+r\w+$", text) and near is not None:
                targets = table_at(o, place[1], near, lines, place[2])
                TABLES[place] = targets
                for target in sorted({t for t in targets if t not in lines}):
                    upto = min((q[2] for q in SYMBOLS.values() if q[:2] == place[:2] and q[2] > target[2]), default=len(BYTES[place[:2]]))
                    for q in [q for q in lines if q[:2] == place[:2] and target[2] <= q[2] < upto]:
                        del lines[q]
                    lines.update(disassembled(o, "-j", place[1], f"--start-address={target[2]}", f"--stop-address={upto}"))
            elif re.match(r"jmp\s+r\w+$", text) and behind in entries:
                at, targets = behind, []
                while at in entries:
                    section, off = entries[at]
                    targets.append((o.stem, section, off - (at - behind)))
                    at += 4
                if targets[0] in lines:
                    TABLES[place] = [t for t in targets if t in lines]
    held = {n[1]: p for n, p in SYMBOLS.items() if isinstance(n, tuple) and n[1] in HOLDS.values()}
    named = {p: n[1] for n, p in SYMBOLS.items() if isinstance(n, tuple)}
    for place, (text, following, reloc) in lines.items():
        text = re.sub(r"^(?:(?:lock|bnd|notrack|data16|cs|ds) )+", "", text.split("#")[0].strip())
        operation, rest = (text.split(None, 1) + ["", ""])[:2]
        if operation in ("rep", "repz", "repnz"):
            operation, rest = (rest.split() or [""])[0], "*"            # ("*": repeated, rcx counts)
            operation = "ret" if operation.startswith("ret") else operation
        target = None
        if operation == "call" or operation[:1] == "j" or operation.startswith("loop"):
            if re.match(r"[0-9a-f]+( |$)", rest) and rest not in NAMES:
                target = (*place[:2], int(rest.split()[0], 16))
                if reloc:
                    name, offset = re.match(r"(.+?)([+-]0x[0-9a-f]+)?$", reloc).groups()
                    base = SYMBOLS.get((place[0], name)) or SYMBOLS.get(name) or (place[0], name, 0)
                    target = (*base[:2], base[2] + int(offset or "0", 16) + 4)
            elif operation == "call" and (m := re.match(r"(\.?\w+)([+-]0x[0-9a-f]+)", reloc or "")):
                variable = named.get((place[0], m[1], int(m[2], 16) + 4), m[1])
                if variable in HOLDS:
                    target = held[HOLDS[variable]]
                elif variable in MORE_THAN:
                    VIA[place] = MORE_THAN[variable]
                USED.add(variable)
        CODE[place] = (operation, [] if rest == "*" else split(rest), following, target, rest == "*")


def left(value):
    """Is it what a call left in a register?"""
    return isinstance(value, tuple) and value[0] == "left"


def met(a, b):
    """The value of a register where two ways meet.  What a call left there on one of them stays: reading it is a fault."""
    if a == b:
        return a
    return ("left", frozenset().union(*(v[1] for v in (a, b) if left(v)))) if left(a) or left(b) else None


def moved(value, by):
    """A value with a constant added to it: what a register held at the start can come back that way."""
    register, off = (value, 0) if isinstance(value, int) else value[1:] if value and value[0] == "plus" else (None, 0)
    off = (off + by) & (1 << 64) - 1
    return None if register is None else ("plus", register, off) if off else register


class Routines:
    """What every routine changes, and what it reads of what it is given.  A value is the number of the register that held it at
    the start, ("plus", that, a constant), None = anything else, or ("left", {(routine called, register), ..}): what a call
    left there."""

    def __init__(self, heads):
        self.heads, self.changed, self.callers, self.reads, self.taken = heads, {}, collections.defaultdict(set), None, None
        self.unknown = {}                   # system calls whose number is not seen, or not known here
        self.odd = {}                       # places that set rsp in a way that is not followed
        self.uneven = {}                    # places where two ways with different stacks of 64 words and more meet
        self.left = {}                      # places that return with something on the stack -> how many words
        self.parts, self.ends = set(), collections.defaultdict(set)     # those that take what their caller pushed; who ends in whom
        self.under = {}                     # places that take more off the stack than was put there
        self.origin = {}                    # (routine, register) -> the calls that left there what it is at a return
        self.given = set()                  # (routine, register): at some return it has a value the routine put there
        self.by_hand = {SYMBOLS[n]: frozenset(r) for n, r in BY_HAND.items() if n in SYMBOLS}
        self.joins = {c[3] for c in CODE.values() if c[3]}.union(*TABLES.values())
        for h in heads:
            if h not in self.changed:
                self.first(h)
        again = set(self.changed)
        while again:
            h = again.pop()
            new = self.run(h)
            if new is not None and not (self.changed[h] is not None and new <= self.changed[h]):
                self.changed[h] = new | (self.changed[h] or frozenset())
                again |= self.callers[h]
            again |= {x for x in self.wanted if x not in self.changed}
            self.changed.update({x: None for x in self.wanted if x not in self.changed})
        self.taken = collections.defaultdict(set)               # routine -> the registers it reads as they were given
        again = set(self.changed)
        while again:
            h = again.pop()
            before = len(self.taken[h])
            self.run(h)
            if len(self.taken[h]) > before:
                again |= self.callers[h]
        again = set(self.parts)
        while again:
            again = {h for p in again for h in self.ends[p]} - self.parts
            self.parts |= again
        self.reads, self.origin, self.given = collections.defaultdict(set), {}, set()       # (what was noted before all was known: again)
        for h in self.changed:
            self.run(h)

    def first(self, head):
        """Once through a routine and all it calls, those first: most of the work is done then."""
        stack = [head]
        while stack:
            h = stack[-1]
            self.changed.setdefault(h, None)
            new = self.run(h)
            if new is not None:
                self.changed[h] = new | (self.changed[h] or frozenset())
            missing = [x for x in self.wanted if x not in self.changed]
            if missing:
                stack += missing[:1]
            else:
                stack.pop()

    def run(self, entry):
        """-> the registers that differ at a return, None when there is none (yet)."""
        self.wanted = set()
        if entry in self.by_hand:
            return self.by_hand[entry]
        out, seen, work = None, {}, [(entry, list(range(16)), [])]
        while work:
            place, regs, stack = work.pop()
            while place in CODE:
                if place in self.joins or place == entry:
                    way = place, min(len(stack), 64)        # (each depth for itself: a loop that pushes ends at some depth)
                    if way in seen:
                        old_regs, old_stack = seen[way]
                        if len(stack) != len(old_stack):        # (from 64 words on they are one way: then they may not differ)
                            self.uneven[place] = len(stack), len(old_stack)
                        depth = min(len(stack), len(old_stack))
                        regs = [met(a, b) for a, b in zip(regs, old_regs)]
                        stack = [met(a, b) for a, b in zip(stack[:depth], old_stack)]
                        if regs == old_regs and stack == old_stack:
                            break
                    seen[way] = regs[:], stack[:]
                operation, args, following, target, repeated = CODE[place]
                if self.taken is not None:
                    self.look(entry, place, regs, stack, operation, args, repeated)
                if operation == "ret":
                    if stack:
                        self.left[place] = len(stack)
                    out = (out or frozenset()) | {REGS[i] for i in range(16) if i != RSP and regs[i] != i}
                    self.trace(entry, regs)
                    break
                if operation in ("ud2", "hlt"):
                    break
                if place in TABLES:
                    work += [(t, regs[:], stack[:]) for t in TABLES[place]]
                    break
                if operation == "jmp" and not target:
                    out = (out or frozenset()) | CALLER | {REGS[i] for i in range(16) if i != RSP and regs[i] != i}
                    self.trace(entry, [i if REGS[i] in CALLER else v for i, v in enumerate(regs)])
                    for x in CALLER - {"rax"}:
                        self.origin.setdefault((entry, REGS.index(x)), set()).add((None, REGS.index(x)))
                    break
                if operation == "call" or target in self.heads and target != entry and not stack:
                    changes = self.call(target, entry) if target else CALLER | VIA.get(place, frozenset())
                    if self.taken is not None:
                        self.note(entry, place, regs, self.taken.get(target, ()))
                    if operation == "call":
                        if changes is None:
                            break
                        for r in changes:
                            regs[REGS.index(r)] = ("left", frozenset({(target, REGS.index(r))}))
                        if target is None:                      # (what it gives back, as far as is known here)
                            regs[RAX] = None
                    else:                                       # the end of this routine is that one
                        self.ends[target].add(entry)
                        self.trace(entry, [i if REGS[i] in (changes or ()) else v for i, v in enumerate(regs)])
                        for x in changes or ():                 # what that one leaves, this one does
                            self.origin.setdefault((entry, REGS.index(x)), set()).add((target, REGS.index(x)))
                        if changes is not None:
                            out = (out or frozenset()) | changes | {REGS[i] for i in range(16) if i != RSP and regs[i] != i}
                        if operation == "jmp":
                            break
                elif operation == "jmp":
                    place = target
                    continue
                elif target:
                    if operation.startswith("loop"):
                        regs[RCX] = None
                    work.append((target, regs[:], stack[:]))
                elif (on := self.step(regs, stack, operation, args, repeated)) is not True:
                    if on is None:
                        self.odd[place] = True
                    elif operation != "syscall":
                        self.parts.add(entry)
                        self.under[place] = True
                    break
                place = following
        return out

    def trace(self, entry, regs):
        """Notes what calls left in the registers at a return, and which ones it gave a value of its own at one."""
        for i, value in enumerate(regs):
            if left(value):
                self.origin.setdefault((entry, i), set()).update(value[1])
            elif value != i:
                self.given.add((entry, i))

    def call(self, target, entry):
        self.callers[target].add(entry)
        if target not in self.changed:
            self.wanted.add(target)
        return self.changed.get(target)

    @staticmethod
    def step(regs, stack, operation, args, repeated):
        """One instruction that is no jump.  -> False: the path ends here; None: on another stack."""
        full = [NAMES[a][0] if a in NAMES and NAMES[a][1] == 8 else None for a in args]
        frame = [re.fullmatch(r"(?:QWORD PTR )?\[rsp(?:\+0x([0-9a-f]+))?\]", a) for a in args]
        at = [-1 - int(m[1] or "0", 16) // 8 if m and int(m[1] or "0", 16) % 8 == 0 else None for m in frame]
        if operation == "push":
            stack.append(regs[full[0]] if full[0] is not None else None)
        elif operation == "pop":
            if not stack:
                return False
            value = stack.pop()
            if full[0] is not None:
                regs[full[0]] = value
        elif operation == "syscall":
            if regs[RAX] in {("is", n) for n in EXITS}:
                return False
            regs[RAX] = None
            regs[RCX], regs[R11] = (("left", frozenset({("syscall", r)})) for r in (RCX, R11))
        elif operation in ("movs", "stos", "cmps", "scas", "lods"):
            for r in {"movs": (RSI, RDI), "stos": (RDI,), "cmps": (RSI, RDI), "scas": (RDI,), "lods": (RSI, RAX)}[operation]:
                regs[r] = None
            if repeated:
                regs[RCX] = None
        elif operation in ("rdtsc", "rdtscp", "xgetbv", "cpuid"):
            regs[RAX] = regs[RDX] = None
            if operation in ("rdtscp", "cpuid"):
                regs[RCX] = None
            if operation == "cpuid":
                regs[RBX] = None
        elif operation in ("cqo", "cdq", "cwd"):
            regs[RDX] = None
        elif operation in ("cdqe", "cwde", "cbw"):
            regs[RAX] = None
        elif operation in ("mul", "div", "idiv") or operation == "imul" and len(args) == 1:
            regs[RAX] = regs[RDX] = None
        elif args and args[0] == "rsp":
            number = re.fullmatch(r"0x([0-9a-f]+)", args[1])
            less = re.fullmatch(r"\[rsp([+-])0x([0-9a-f]+)\]", args[1])
            if operation in ("and", "cmp", "test"):
                return True
            if operation == "sub" and full[1] is not None:      # so much room as a register says: it is given back by mov
                stack += [None] * 64
                return True
            value = regs[full[1]] if full[1] is not None else stack[at[1]] if at[1] is not None and -at[1] <= len(stack) else None
            if operation in ("add", "sub") and number:
                words = int(number[1], 16)
                words = (words - (1 << 64) if words >> 63 else words) // 8 * (1 if operation == "sub" else -1)
            elif operation == "lea" and less:
                words = int(less[2], 16) // 8 * (1 if less[1] == "-" else -1)
            elif operation == "mov" and isinstance(value, tuple) and value[0] == "depth":
                words = value[1] - len(stack)
            else:
                return None
            if words >= 0:
                stack += [None] * words
            elif -words > len(stack):
                return False                                    # without its return address: it leaves its caller
            else:
                del stack[words:]
        elif operation == "xchg" and None not in full:
            regs[full[0]], regs[full[1]] = regs[full[1]], regs[full[0]]
        elif operation in ("xchg", "xadd", "cmpxchg", "mulx"):
            for a in args[:2] if operation != "cmpxchg" else args[:1]:
                if a in NAMES:
                    regs[NAMES[a][0]] = None
            if operation == "cmpxchg":
                regs[RAX] = None
        elif operation == "mov" and at[0] is not None:
            if -at[0] <= len(stack):
                stack[at[0]] = regs[full[1]] if full[1] is not None else None
        elif operation == "mov" and full[0] is not None:
            if at[1] is not None:
                regs[full[0]] = stack[at[1]] if -at[1] <= len(stack) else None
            elif args[1] == "rsp":
                regs[full[0]] = ("depth", len(stack))
            else:
                regs[full[0]] = regs[full[1]] if full[1] is not None else None
        elif operation in ("xor", "sub") and args[0] == args[1] == "eax":
            regs[RAX] = ("is", 0)
        elif operation == "mov" and args[0] == "eax" and re.fullmatch(r"0x[0-9a-f]+", args[1]):
            regs[RAX] = ("is", int(args[1], 16))
        elif operation in ("add", "sub", "lea", "inc", "dec") and full[0] is not None and (
                by := re.fullmatch(r"(?:\[(\w+))?([+-]?)(?:0x([0-9a-f]+))?\]?", args[1] if args[1:] else "0x1")) and (
                by[3] if operation != "lea" else by[1] in NAMES and NAMES[by[1]][1] == 8):
            number = int(by[3] or "0", 16) * (-1 if (by[2] == "-") != (operation in ("sub", "dec")) else 1)
            regs[full[0]] = moved(regs[NAMES[by[1]][0] if operation == "lea" else full[0]], number)
        elif args and args[0] in NAMES and not WRITES_NOTHING.match(operation):
            value = regs[NAMES[args[0]][0]]
            regs[NAMES[args[0]][0]] = value if operation.startswith("cmov") and left(value) else None
        elif args and not WRITES_NOTHING.match(operation) and (m := re.search(r"\[rsp(?:\+0x([0-9a-f]+))?\]", args[0])):
            size = {"BYTE": 1, "WORD": 2, "DWORD": 4, "QWORD": 8, "XMMWORD": 16, "YMMWORD": 32, "ZMMWORD": 64}.get(args[0].split()[0], 8)
            first = int(m[1] or "0", 16)                        # a part of a word, or several, or a vector register
            for word in range(first // 8, (first + size - 1) // 8 + 1):
                if word < len(stack):
                    stack[-1 - word] = None
        return True

    def note(self, entry, place, regs, read):
        """These registers are read: as the routine was given them, or as a call left them."""
        for r in read:
            value = regs[r]
            if left(value) and self.reads is not None:
                for one in value[1]:
                    self.reads[one].add(place)
            elif isinstance(value, int) or value and value[0] == "plus":
                self.taken[entry].add(value if isinstance(value, int) else value[1])

    def look(self, entry, place, regs, stack, operation, args, repeated):
        """Notes the registers that an instruction reads."""
        read = set()
        if operation in ("push", "pop") or "nop" in operation or operation == "xchg" and args[0] == args[1]:
            return
        if operation in ("call", "jmp") and args and args[0] in NAMES:
            read.add(NAMES[args[0]][0])
        if operation == "cmpxchg":
            read.add(RAX)
        for i, a in enumerate(args):
            if (m := re.fullmatch(r"\w+ PTR \[rsp(?:\+0x([0-9a-f]+))?\]|\[rsp(?:\+0x([0-9a-f]+))?\]", a)) and operation not in ("mov", "lea") and (
                    i or operation in READS_FIRST) and (word := int(m[1] or m[2] or "0", 16) // 8) < len(stack) and left(stack[-1 - word]):
                self.note(entry, place, {0: stack[-1 - word]}, {0})
            if "[" in a:
                read |= {NAMES[w][0] for w in re.findall(r"\b[a-z][a-z0-9]*\b", a) if w in NAMES}
            elif a in NAMES and (i or operation in READS_FIRST and not (operation == "imul" and len(args) == 3)):
                read.add(NAMES[a][0])
        if operation in ("xor", "sub") and args[0] == args[-1] or operation == "lea" and re.fullmatch(rf"\[{args[0]}(?:\+[er]iz\*1)?(?:\+0x0)?\]", args[1]):
            return
        if operation in ("movs", "stos", "cmps", "scas", "lods"):
            read |= {"movs": {RSI, RDI}, "stos": {RAX, RDI}, "cmps": {RSI, RDI}, "scas": {RAX, RDI}, "lods": {RSI}}[operation]
            if repeated:
                read.add(RCX)
        if operation in ("mul", "imul") and len(args) == 1 or operation in ("div", "idiv", "cqo", "cdq", "cwd", "cdqe", "cwde", "cbw"):
            read.add(RAX)
        if operation in ("div", "idiv"):
            read.add(RDX)
        if operation.startswith("loop") or operation in ("jrcxz", "jecxz"):
            read.add(RCX)
        if operation == "mov" and re.fullmatch(r"(?:QWORD PTR )?\[rsp(?:\+0x[0-9a-f]+)?\]", args[0]):
            return                                              # kept in the frame, as with push
        if operation == "syscall":
            number = regs[RAX][1] if isinstance(regs[RAX], tuple) and regs[RAX][0] == "is" else None
            if number not in SYSCALLS:
                self.unknown[place] = number
            read = {RAX, *ARGUMENTS[:SYSCALLS.get(number, 0)]}
        self.note(entry, place, regs, read - {RSP})


class Comment:
    """What stands above a label and behind it."""
    REGISTER = re.compile(r"\b(" + "|".join(sorted(NAMES, key=len, reverse=True)) + r")\b")
    RANGE = re.compile(r"\br(\d+)d?\s*(?:-|\.\.|to)\s*r(\d+)")
    GROUP = re.compile(r"caller-saved")

    NEVER = re.compile(r"\b[Dd]oes not return\b|\b[Nn](ever|either) returns\b|\bNo return\b|\b[Ee]nds the program\b|\bexits with status\b|\bforever\b")
    ABOUT = re.compile(r"\b(?:at|in|of|from|by|behind|than|on|to|with|for|under|above|below|as)\s+(?:the\s+)?(" + "|".join(sorted(NAMES, key=len, reverse=True)) + r")\b")
    GIVES = re.compile(r"(?:->|\bout:|\b[Rr]eturns\b)(?:\.\.|[^.]|\.(?=\w))*")
    # behind a semicolon a result is named with what it is, or it is the other case
    FURTHER = re.compile(r";(?!\s*(?:else|or|otherwise)\b)[^;]*")
    NAMED = re.compile(r"\b(" + "|".join(sorted(NAMES, key=len, reverse=True)) + r")\b(?= =|, \w+ =| and \w+ =)")
    # a register that is part of a value, or of which it is said that it is as before, is no result
    AS_IT_WAS = re.compile(r"(?<=[=+*/-]) (?:" + "|".join(sorted(NAMES, key=len, reverse=True)) + r")\b|(?:\b\w+(?:, | and ))*\b\w+ (?:is |are |stays? )?(?:unchanged|kept|as (?:it|they) (?:was|were))\b")
    WHEN = re.compile(r"\b(?:when|where|if|unless|while|until|whether|for which)\b(?:(?!->|\bor\b|\belse\b)[^,.;:])*")
    MOVES = re.compile(r"(?:\b(\w+) and )?\b(\w+),? (?:which |that )?(?:advances?|moves? on|grows?|goes behind)\b")
    OTHERS = re.compile(r"\b(all|the) others?\b|\bthe (others|rest)\b|\ball but\b")
    STAYS = re.compile(r"\b(?:kept|keeps?|leaves?|left|alone|preserves?d?|unchanged|stays?)\b")
    EVERY = re.compile(r"\b(every|all) (general )?registers?\b(?! that| of)")

    def __init__(self, lines, exported, where):
        self.text, self.exported, self.where = " ".join(lines), exported, where
        text = re.sub(r"\.\.", "..", self.text)
        # the sentences that say what is clobbered: to a full stop or a semicolon
        self.clobbers = re.findall(r"\b(?:[Cc]lobbers?|[Cc]hanges(?= (?:only |no |nothing|all|every|\b(?:r|e)[a-ds0-9]\w*)))\b(?:\.\.|[^.;]|\.(?=\w))*", text)
        keeps = re.findall(r"\b(?<!that )(?<!which )(?<!to )[Kk]eeps?\b(?:\.\.|(?!clobber)[^.;:]|\.(?=\w))*", text)
        self.kept = set().union(*(self.registers(self.ABOUT.sub(" ", re.split(r"\b(?:but|except)\b", k)[0])) for k in keeps))
        if any(re.search(r"\b(every|all|the)\b( other)?( general)? registers?\b", k) for k in keeps):
            self.kept = set(REGS) - (self.registers(text) - self.kept)
        self.says = bool(self.clobbers or self.kept)
        self.never = bool(self.NEVER.search(text))
        rest = text
        for c in self.clobbers:
            rest = rest.replace(c, " ")
        self.results = self.registers(" ".join(w for m in self.MOVES.findall(rest) for w in m)) | self.given(" . ".join(self.GIVES.findall(rest)))
        self.listed = self.results.union(self.registers(" ".join(self.clobbers)),
                                         *(self.registers(" ".join(re.split(r"\b(?:but|except)\b", k)[1:])) for k in keeps))

    @classmethod
    def given(cls, text):
        """The registers that what stands behind "->" gives as results."""
        text = cls.ABOUT.sub(" ", cls.WHEN.sub(" ", cls.AS_IT_WAS.sub(" ", text)))      # ("-> rax = the byte at rsi": rax)
        return cls.registers(cls.FURTHER.sub(lambda m: " " + " ".join(cls.NAMED.findall(m[0])), text))

    @classmethod
    def registers(cls, text):
        found = {REGS[NAMES[w][0]] for w in cls.REGISTER.findall(text)}
        for a, b in cls.RANGE.findall(text):
            found |= {f"r{i}" for i in range(int(a), int(b) + 1)}
        return found

    def allowed(self, changed_by):
        """The registers it may change."""
        if not self.clobbers:
            return (CALLER | self.listed) - self.kept
        allowed = self.listed - self.kept
        for c in self.clobbers:
            if (self.EVERY.search(c) or self.OTHERS.search(c)) and not self.GROUP.search(c) and not self.STAYS.search(c):
                said, _, but = re.sub(r"\bexcept\b", "but", c).partition(" but ")
                return set(REGS) - self.kept - self.registers(but) | self.registers(said)
            if self.GROUP.search(c):
                allowed |= CALLER
            for word in re.findall(r"\b[a-z]\w*", c):           # "as find_kv", "what out_u64 clobbers"
                allowed |= changed_by(word)
        return allowed


def comments(sources):
    """-> routine -> its comment, for the labels of the sources that begin code."""
    data = re.compile(r"\s*\.(long|quad|ascii|asciz|zero|skip|float|double|word|short|space|fill|incbin|include|octa|byte(?! 0x66))\b")
    macros = {}                                             # name -> what stands in it

    def holds_data(lines, k):
        """Is it data that line k gives?  A macro and a repetition give what stands first in them."""
        while k < len(lines):
            line = re.sub(r"^\w+:", "", lines[k])
            word = re.match(r"\s*([.\w]*)", line)[1]
            if data.match(line):
                return True
            if word in macros:
                return holds_data(macros[word], 0)
            if word not in ("", ".irp", ".irpc", ".rept", ".if", ".ifb", ".ifnb", ".set", ".equ", ".balign"):
                return False
            k += 1
        return False

    found = {}
    for p in [*sorted(Path(sources).glob("*.inc")), *sorted(Path(sources).glob("*.s"))]:
        lines = p.read_text().split("\n")
        for i, l in enumerate(lines):
            if m := re.match(r"\s*\.macro\s+(\w+)", l):
                macros[m[1]] = [x for x in lines[i + 1:next(k for k in range(i, len(lines)) if re.match(r"\s*\.endm", lines[k]))] if x.strip()]
        for l in re.findall(r"^# In this file (r\d+) = .*(?:\n# .*)*?do not say it again", p.read_text(), re.M):
            MOVED.add((p.stem, l))
        exported = {n.strip() for l in lines if (m := re.match(r"\s*\.globl\s+([^#]*)", l)) for n in m[1].split(",")}
        for i, l in enumerate(lines):
            m = re.match(r"([A-Za-z_]\w*):\s*(?:#\s*(.*))?(.*)", l)
            place = SYMBOLS.get((p.stem, m[1])) if m else None
            if not place or place not in CODE or holds_data([m[3], *lines[i + 1:]], 0):
                continue
            j = i - 1
            while j >= 0 and re.match(r"\s*#|\s*\.(?!endm|macro)\w|[A-Za-z_]\w*:\s*(\.\w.*|#.*)?$", lines[j]):
                j -= 1
            found[place, m[1]] = Comment([x.lstrip("# ") for x in lines[j + 1:i] if x.lstrip().startswith("#")] + [m[2] or ""],
                                         m[1] in exported, f"{p}:{i + 1}")
    return found


def spoken(registers):
    return " ".join(r for r in REGS if r in registers) or "nothing"


def judge(where, sources, show=()):
    """-> what is wrong: kind -> lines; the routines; how many comments say what is clobbered."""
    for table in CODE, SYMBOLS, TABLES, BYTES, MOVED, USED, VIA:
        table.clear()
    read_objects(where, sources)
    said = comments(sources)
    routines = Routines(sorted({place for place, _ in said}))
    names = {name: place for place, name in said}
    changed_by = lambda word: routines.changed.get(names.get(word)) or frozenset()
    faults = collections.defaultdict(list)
    for (place, name), c in said.items():
        changed = routines.changed[place]
        if name in show:
            print(f"{c.where} {name}: changes " + (spoken(changed) if changed is not None else
                  "-, it leaves its caller" if place in routines.parts else "-, it never returns"))
        if c.exported and not (c.never or place in routines.parts if changed is None else c.says) and name not in LATER:
            faults["says nothing of what it clobbers"].append(
                f"{c.where}: {name}: " + ("does not return" if changed is None else f"changes {spoken(changed)}"))
        if changed is None:
            continue
        if c.says:
            more = changed - c.allowed(changed_by) - {r for f, r in MOVED if f == place[0]}
            if more:
                faults["changes more than it says"].append(f"{c.where}: {name}: {spoken(more)}")
    back = collections.defaultdict(list)
    for (place, name), c in said.items():
        back[place].append((name, c))
    heads = sorted(routines.heads)
    around = lambda a: back[max((h for h in heads if h[:2] == a[:2] and h[2] <= a[2]), default=heads[0])][0][0]
    idle = set()                            # exceptions that are met
    # a routine that says nothing hands on what the ones it calls leave, unless one of them or itself gives the register a value
    gives, more = {k for k in routines.given if not any(c.says for _, c in back.get(k[0], []))}, True
    while more:
        new = {k for k, at in routines.origin.items() if k not in gives and not any(c.says for _, c in back.get(k[0], []))
               and any(one in gives or any(c.says and REGS[one[1]] in c.results for _, c in back.get(one[0], [])) for one in at)}
        more, gives = bool(new), gives | new
    reads, again = collections.defaultdict(set), [(k, frozenset(at)) for k, at in routines.reads.items()]
    while again:
        (place, r), at = again.pop()
        if at <= reads[place, r]:
            continue
        reads[place, r] |= at
        if not any(c.says for _, c in back.get(place, [])) and (place, r) not in gives:
            again += [(k, at) for k in routines.origin.get((place, r), ())]
    # and a routine that promises a result and ends in another one has it from there
    for target, entries in routines.ends.items():
        for entry in entries:
            for name, c in back.get(entry, []):
                for r in c.results & (routines.changed.get(target) or frozenset()):
                    if c.says and entry != target:
                        reads[target, REGS.index(r)].add(entry)
    for (place, r), at in reads.items():
        if place is None:
            idle |= {(around(a), REGS[r]) for a in at} & set(THROUGH)
            for a in sorted(at):
                if (around(a), REGS[r]) not in THROUGH:
                    faults["is read after a call through a register"].append(f"{around(a)}+{a[2] - names[around(a)][2]:#x}: {REGS[r]}")
            continue
        if place == "syscall":
            faults["is read after a system call, which clobbers it"] += [f"{around(a)}+{a[2] - names[around(a)][2]:#x}: {REGS[r]}" for a in sorted(at)]
            continue
        for name, c in back.get(place, []):
            if c.says and REGS[r] not in c.results and (place[0], REGS[r]) not in MOVED:
                readers = {(around(a), a) for a in at}
                idle |= {(n, name, REGS[r]) for n, _ in readers} & set(UNUSED)
                readers = sorted(f"{n}+{a[2] - names[n][2]:#x}" for n, a in readers if (n, name, REGS[r]) not in UNUSED)
                if readers:
                    faults["is read after a call that clobbers it"].append(f"{c.where}: {name}: {REGS[r]}, in " + ", ".join(readers[:3]))
    spell = lambda a: f"{around(a)}: {a[0]}.o {a[1]}+{a[2]:#x}: {CODE[a][0]} {', '.join(CODE[a][1])}"
    for a in sorted(routines.odd):
        if around(a) in OTHER_STACK:
            idle.add(around(a))
        else:
            faults["sets rsp in a way that is not followed"].append(spell(a))
    for a, words in sorted(routines.left.items()):
        if around(a) in DIGITS:
            idle.add(around(a))
            continue
        faults["returns with something on the stack"].append(f"{spell(a)}: {words} words")
    for a, (one, other) in sorted(routines.uneven.items()):
        if around(a) in DIGITS:
            continue
        faults["returns with something on the stack"].append(f"{spell(a)}: ways with {one} and {other} words meet here")
    places, leaves = collections.defaultdict(list), lambda a: f"{CODE[a][0]} {', '.join(CODE[a][1])}".strip()
    for a in sorted(routines.under):
        places[around(a)].append(leaves(a))
    for a in sorted(routines.under):
        if sorted(places[around(a)]) != LEAVES.get(around(a)):
            faults["takes more off the stack than it put there"].append(spell(a))
    for a, number in sorted(routines.unknown.items()):
        if around(a) in NUMBERS:
            idle.add(around(a))
        else:
            faults["calls the system with a number that is not known here"].append(f"{spell(a)}: {number}")
    idle |= {n for n in LEAVES if places[n]} | {n for n in BY_HAND if SYMBOLS.get(n) in routines.changed} | ({*HOLDS, *MORE_THAN} & USED)
    idle |= {n for n in LATER if any(m == n and not c.says for (_, m), c in said.items())}
    for one in sorted(map(str, {*UNUSED, *THROUGH, *OTHER_STACK, *LEAVES, *NUMBERS, *BY_HAND, *HOLDS, *MORE_THAN, *DIGITS, *LATER} - idle)):
        faults[NEEDLESS].append(one)
    return faults, len(routines.heads), sum(c.says for c in said.values())


# Small routines with one fault each, or with none: what has to be said of them.  (the source, [(the kind of the fault, the routine, a register)])
NEEDLESS = "is an exception that nothing needs"
UNDER, SYSTEM, NUMBER, THERE = ("takes more off the stack than it put there", "is read after a system call, which clobbers it",
                                "calls the system with a number that is not known here", "is read after a call through a register")
SILENT, MORE, READ, ODD, LEFT = ("says nothing of what it clobbers", "changes more than it says", "is read after a call that clobbers it",
                                 "sets rsp in a way that is not followed", "returns with something on the stack")
CASES = [
    ("# Clobbers rax.\na: push rbx\nmov ebx, 1\nmov eax, ebx\npop rbx\nret", []),
    ("# Clobbers rax.\na: push rbx\nmov ebx, 1\nmov eax, ebx\nret", [(MORE, "a", "rbx"), (LEFT, "a", "")]),
    ("# Clobbers rax.\na: push rbx\npush r12\nxor ebx, ebx\nxor r12d, r12d\npop rbx\npop r12\nret", [(MORE, "a", "rbx r12")]),
    ("# Clobbers rax.\na: test eax, eax\njz 1f\nmov cl, 1\n1: ret", [(MORE, "a", "rcx")]),
    (".globl a\na: ret", [(SILENT, "a", "")]),
    (".globl a\na: ud2", [(SILENT, "a", "")]),
    (".globl a\n# Does not return.\na: ud2", []),
    # the frame
    ("# Clobbers rax.\na: sub rsp, 24\nmov [rsp+8], rbx\nxor ebx, ebx\nmov rbx, [rsp+8]\nadd rsp, 24\nret", []),
    ("# Clobbers rax.\na: sub rsp, 24\nmov [rsp+8], rbx\nxor ebx, ebx\nmov byte ptr [rsp+9], 0\nmov rbx, [rsp+8]\nadd rsp, 24\nret", [(MORE, "a", "rbx")]),
    ("# Clobbers rax.\na: push rbx\nmov rax, rsp\nsub rsp, 64\nand rsp, -64\nxor ebx, ebx\nmov rsp, rax\npop rbx\nret", []),
    ("# Clobbers rax.\na: push rbp\nmov rbp, rsp\nsub rsp, rax\ncmp rsp, rax\nmov rsp, rbp\npop rbp\nret", []),
    ("# Clobbers rax.\na: mov rsp, [rax]\nret", [(ODD, "a", "")]),
    # the routines that it calls, and the one it ends in
    ("# Clobbers rax.\na: call b\nret\n# Clobbers rcx.\nb: xor ecx, ecx\nret", [(MORE, "a", "rcx")]),
    ("# Clobbers rax.\na: jmp b\n# Clobbers rcx.\nb: xor ecx, ecx\nret", [(MORE, "a", "rcx")]),
    ("# Clobbers rcx, as b.\na: call b\nret\n# Clobbers rcx, rdx.\nb: xor ecx, ecx\ncdq\nret", []),
    ("# Clobbers all caller-saved registers.\na: xor ebx, ebx\njmp rax", [(MORE, "a", "rbx")]),
    ("# Clobbers rax, rcx.\na: lea rcx, [rip+t]\nmovsxd rax, dword ptr [rcx+rax*4]\nadd rax, rcx\njmp rax\n.balign 4\nt: .long 1f-t, 2f-t\n1: ret\n2: xor edx, edx\nret", [(MORE, "a", "rdx")]),
    # two ways of different depth that meet: in both orders
    ("# Clobbers rax.\na: push rbx\ntest eax, eax\njz 1f\npop rbx\n1: ret", [(LEFT, "a", "")]),
    ("# Clobbers rax.\na: push rbx\ntest eax, eax\njnz 1f\nret\n1: pop rbx\nret", [(LEFT, "a", "")]),
    ("# Clobbers rax.\na: push rbx\nxor ebx, ebx\ntest eax, eax\njz 1f\npop rbx\njmp 2f\n1: pop rbx\n2: ret", []),
    ("# Clobbers rax.\na: test eax, eax\njz 1f\npush rbx\n1: pop rbx\nret", [(UNDER, "a", "")]),
    ("# Clobbers rax.\na: pop rax\nret", [(UNDER, "a", "")]),
    ("# Clobbers rax.\na: sub rsp, 8\nadd rsp, 16\nret", [(UNDER, "a", "")]),
    ("# Clobbers rax.\na: sub rsp, 1024\npush rbx\ntest eax, eax\njz 1f\npop rbx\n1: add rsp, 1024\nret", [(LEFT, "a", "")]),
    ("# Clobbers rax.\na: sub rsp, 1024\ntest eax, eax\njz 1f\npush rbx\n1: add rsp, 1024\nret", [(LEFT, "a", "")]),
    # what is read after a call
    ("# Clobbers rax.\na: call b\nmov rax, rcx\nret\n# Clobbers rcx.\nb: xor ecx, ecx\nret", [(MORE, "a", "rcx"), (READ, "b", "rcx")]),
    ("# Clobbers rax, rcx.\na: call b\nmov rax, rcx\nret\n# -> rcx = 0.\n# Clobbers nothing else.\nb: xor ecx, ecx\nret", []),
    ("# Clobbers rax, rcx.\na: test eax, eax\njz 1f\ncall b\n1: mov rax, rcx\nret\n# Clobbers rcx.\nb: xor ecx, ecx\nret", [(READ, "b", "rcx")]),
    ("# Clobbers rax, rcx.\na: call b\ncall c\nret\n# Clobbers rcx.\nb: xor ecx, ecx\nret\n# Clobbers rax.\nc: mov rax, rcx\nret", [(READ, "b", "rcx")]),
    ("# Clobbers rax, rcx.\na: call b\njmp c\n# Clobbers rcx.\nb: xor ecx, ecx\nret\n# Clobbers rax.\nc: push rcx\npop rax\nmov rax, rcx\nret", [(READ, "b", "rcx")]),
    ("# Clobbers rax, rcx, rdi, r11.\na: call b\nmov eax, 3\nsyscall\nret\n# Clobbers rdi.\nb: xor edi, edi\nret", [(READ, "b", "rdi")]),
    ("# Clobbers rax, rcx, rsi, r11.\na: call b\nmov eax, 3\nsyscall\nret\n# Clobbers rsi.\nb: xor esi, esi\nret", []),
    ("# Clobbers rax, rcx.\na: call 1f\nret\n1: call b\nmov al, cl\nret\n# Clobbers rcx.\nb: xor ecx, ecx\nret", [(READ, "b", "rcx")]),
    ("# Clobbers rax, rcx.\na: call b\nlea rcx, [rcx+1]\nret\n# Clobbers rcx.\nb: xor ecx, ecx\nret", [(READ, "b", "rcx")]),
    ("# Clobbers rax, rdx.\na: call b\nmul r8\nret\n# Clobbers rax.\nb: xor eax, eax\nret", [(READ, "b", "rax")]),
    ("# Clobbers rax, rdx.\na: call b\ndiv r8\nret\n# Clobbers rdx.\nb: xor edx, edx\nret", [(READ, "b", "rdx")]),
    ("# Clobbers rax, rdx.\na: call b\ncqo\nret\n# Clobbers rax.\nb: xor eax, eax\nret", [(READ, "b", "rax")]),
    ("# Clobbers rax, rcx.\na: call b\n1: dec eax\nloop 1b\nret\n# Clobbers rcx.\nb: xor ecx, ecx\nret", [(READ, "b", "rcx")]),
    ("# Clobbers rax, rcx.\na: call b\ncmovz rcx, rax\nmov rax, rcx\nret\n# Clobbers rcx.\nb: xor ecx, ecx\nret", [(READ, "b", "rcx")]),
    ("# Clobbers rax, rcx.\na: call b\npush rcx\nadd rax, [rsp]\npop rcx\nret\n# Clobbers rcx.\nb: xor ecx, ecx\nret", [(READ, "b", "rcx")]),
    ("# Clobbers rax, rcx, r11.\na: mov eax, 39\nsyscall\nmov rax, rcx\nret", [(SYSTEM, "a", "rcx")]),
    ("# Clobbers rax, rcx, r11.\na: mov eax, 999\nsyscall\nret", [(NUMBER, "a", "")]),
    ("# Clobbers all caller-saved registers, rdi.\na: call b\nxor eax, eax\nsyscall\nret\n# Clobbers rdi.\nb: xor edi, edi\nret", [(READ, "b", "rdi")]),
    ("# Clobbers all caller-saved registers.\na: call rax\nmov rax, rcx\nret", [(THERE, "a", "rcx")]),
    # where it comes from: through a routine that says nothing, and into a promised result
    ("# Clobbers rax, rcx.\na: call b\nmov rax, rcx\nret\nb: call c\nret\n# Clobbers rcx.\nc: xor ecx, ecx\nret", [(READ, "c", "rcx")]),
    ("# -> rcx = 0.  Clobbers rax.\na: jmp b\n# Clobbers rcx.\nb: xor ecx, ecx\nret", [(READ, "b", "rcx")]),
    ("# -> rcx = 0.  Clobbers rax.\na: jmp b\n# -> rcx = 0.  Clobbers rax.\nb: xor ecx, ecx\nret", []),
    # (b leaves rcx as c does, whatever it puts there before)
    ("# Clobbers rax, rcx.\na: call b\nmov rax, rcx\nret\nb: mov ecx, 5\njmp c\n# Clobbers rcx.\nc: xor ecx, ecx\nret", [(READ, "c", "rcx")]),
    ("# Clobbers all caller-saved registers.\na: call b\nmov rax, rcx\nret\nb: mov ecx, 5\njmp rax", [(THERE, "a", "rcx")]),
    ("# Clobbers all caller-saved registers.\na: call b\ncall rax\nret\n# Clobbers rax.\nb: xor eax, eax\nret", [(READ, "b", "rax")]),
    ("# Clobbers all caller-saved registers.\na: call b\njmp rcx\n# Clobbers rcx.\nb: xor ecx, ecx\nret", [(READ, "b", "rcx")]),
    ("# Clobbers rax, rcx.\na: call b\nlock cmpxchg [rdi], rcx\nret\n# Clobbers rax.\nb: xor eax, eax\nret", [(READ, "b", "rax")]),
    # how a comment is read
    ("# -> rax = rcx + 1.\na: lea rax, [rcx+1]\nxor ecx, ecx\nret", []),
    ("# -> rax = rcx + 1.  Clobbers rdx.\na: lea rax, [rcx+1]\nxor ecx, ecx\ncdq\nret", [(MORE, "a", "rcx")]),
    ("# -> rax = 1, rcx unchanged.  Clobbers rdx.\na: xor eax, eax\nxor ecx, ecx\nret", [(MORE, "a", "rcx")]),
    ("# Clobbers all other caller-saved registers.\na: xor ebx, ebx\nret", [(MORE, "a", "rbx")]),
    ("# Clobbers rax; the rest is kept.\na: xor ebx, ebx\nret", [(MORE, "a", "rbx")]),
    ("# Clobbers rax, leaves the others alone.\na: xor ebx, ebx\nret", [(MORE, "a", "rbx")]),
    ("# -> rax = 1 when rcx fits.  Clobbers rdx.\na: xor eax, eax\nxor ecx, ecx\nret", [(MORE, "a", "rcx")]),
    ("# -> eax = 1; rcx = the bytes.  Clobbers rdx.\na: xor eax, eax\nxor ecx, ecx\nret", []),
    ("# -> eax = 1; rcx must not be 0.  Clobbers rdx.\na: xor eax, eax\nxor ecx, ecx\nret", [(MORE, "a", "rcx")]),
    (".globl a\n# Keeps the text at rsi for later.\na: xor eax, eax\nret", [(SILENT, "a", "")]),
    ("# The byte at rcx -> rax.\n# Clobbers rdx.\na: xor eax, eax\nxor ecx, ecx\ncdq\nret", [(MORE, "a", "rcx")]),
    ("# -> rax = the byte at rcx.  Clobbers rdx.\na: xor eax, eax\nxor ecx, ecx\ncdq\nret", [(MORE, "a", "rcx")]),
    ("# A byte to rdi, which moves on.  Clobbers nothing else.\na: inc rdi\nret", []),
    ("# Keeps rcx.\na: xor ecx, ecx\nxor eax, eax\nret", [(MORE, "a", "rcx")]),
    ("# Keeps rcx.\na: xor ebx, ebx\nret", [(MORE, "a", "rbx")]),
    ("# Keeps all registers but rcx.\na: xor ecx, ecx\nxor edx, edx\nret", [(MORE, "a", "rdx")]),
    ("# In this file r15 = the end: it moves on,\n# and the comments do not say it again.\n\n# Clobbers rax.\na: inc r15\ninc rbx\nret", [(MORE, "a", "rbx")]),
]


def try_cases():
    """-> the cases of which something else is said."""
    wrong = []
    with tempfile.TemporaryDirectory() as tmp:
        for source, want in CASES:
            Path(tmp, "x.s").write_text(".intel_syntax noprefix\n\n" + re.sub(r"(?m)^([a-c]):", r"\1:\n", source) + "\n")
            subprocess.run(["as", "--64", "-o", f"{tmp}/x.o", f"{tmp}/x.s"], check=True)
            faults, _, _ = judge(Path(tmp), tmp)
            got = {(kind, m[1], m[2] or "") for kind, lines in faults.items() for l in lines
                   if (m := re.match(r"(?:\S+\.s:\d+: )?(\w+)(?:\+0x\w+)?:(?: ((?:r\w+ ?)+)(?:$|,))?", l)) and kind != NEEDLESS}
            if got != set(want):
                wrong.append(f"{source!r}: {sorted(got)}, not {want}")
    return wrong


def main():
    wrong = try_cases()
    if wrong:
        sys.exit("\n".join(wrong) + "\nT-CLOBBER: the check itself is at fault")
    faults, routines, told = judge(Path(sys.argv[1]), "src", sys.argv[3:])
    for what, lines in faults.items():
        print(f"{what}: {len(lines)}")
        print("".join(f"  {l}\n" for l in lines), end="")
    if faults:
        sys.exit(f"T-CLOBBER: {sum(map(len, faults.values()))} faults")
    print(f"T-CLOBBER: {routines} routines, {told} comments that say what is clobbered or kept: no register that is changed "
          f"without a word, and none that is read after a call that clobbers it; {len(CASES)} small routines judged as they should be")


if __name__ == "__main__":
    main()
