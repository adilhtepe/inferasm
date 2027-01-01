#!/usr/bin/env python3
"""T-PORT: the files of a64/ that tools/a64/port.py makes from src/ are those of the sources as
they are.  A change to one of those that nobody carried over to the AArch64 port ends here: run
`python3 tools/a64/port.py`, look at what it reports and at the difference in a64/, and commit
both.  The other files of src/ have a counterpart written by hand or none; port.py never reads
them: BY_HAND below names them, and what holds the port to them is that both engines write the
same (the other checks of check-a64).  Of a change to one of them only this is seen here: a
constant of src/defs.inc in it that its counterpart has not, as the number of a new kind of
tokenizer.  A file of src/ that is in neither list fails.  That the check can fail is tried too: in a copy of the sources with one more instruction,
in one with another file of a64/, and in one whose a64/defs.inc lacks a constant that another is made of, it must.  No model and no tools for AArch64 needed.

usage: port_check.py
"""
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BY_HAND = {                             # file of src/: what a64/ has for it
    **{f: f"{f}.s" for f in "dequant gguf io lora math math2 qdot thread tok util vec".split()},
    "ztok": "tok.s", "zzio": "io.s", "zzblk": "dequant.s",
    **dict.fromkeys("zk_avx zk_avx2 zk_vnni zk_zen4".split(), "qdot.s and qdotf.s: one level of kernels"),
    "macos": "nothing: a system of x86-64 machines",
    "zzroam": "nothing: the threads of a64/thread.s stay on their cpus (D144)",
}
TABLE = """.intel_syntax noprefix
.include "defs.inc"
.globl _start
.text
_start:
    lea rdx, [rip+calls]
    movsxd rax, dword ptr [rdx+rax*4]
    add rax, rdx
    call rax
    ud2
below:                              # from a routine that has saved its own
    lea rdx, [rip+calls2]
    movsxd rax, dword ptr [rdx+rax*4]
    add rax, rdx
    call rax
    ret
three:
    call two
    ret
four:                               # goes to another routine or on into the next one
    call two
    test rax, rax
    jnz two
five:
    call two
    ret
one:
    call below
    call four
    call five
    call two
    ret
two:
    ret
.section .rodata
.balign 4
calls:
    .long one-calls
calls2:
    .long three-calls2
"""
# What of the translation is looked for: a routine called through a table keeps its return address, also where the call stands
# in a routine that keeps its own, and is entered at its name; and the way on into `five` does not save it twice.
KEPT = ("one:\n    PUSH x30", "three:\n    PUSH x30", ".long three-calls2",
        "199:\n    b .Lfive_in\nfive:\n    PUSH x30\n.Lfive_in:\n")
NOT_THERE = {"SYS_open", "TK_QWEN4"}      # the port opens files with openat; this kind is 0, and compared as that


def port(root):
    done = subprocess.run([sys.executable, root / "tools" / "a64" / "port.py", "--check"], capture_output=True, text=True)
    return done.returncode, done.stdout + done.stderr


def files():
    """Every file of src/ is made into one of a64/ or named above, and none is both."""
    made = {p.name[:-2] for p in (ROOT / "a64").glob("*.s") if "Written by tools/a64/port.py" in p.read_text()[:400]}
    there = {p.name[:-2] for p in (ROOT / "src").glob("*.s")}
    for what, names in (("neither made into a file of a64/ nor named in tests/port_check.py", there - made - set(BY_HAND)),
                        ("made into a file of a64/ and named here as written by hand", made & set(BY_HAND)),
                        ("named here and not there", set(BY_HAND) - there)):
        if names:
            sys.exit(f"T-PORT: src/{', src/'.join(sorted(names))}: {what}")


def words(path, comment):
    return set(re.findall(r"\w+", re.sub(comment + ".*", "", path.read_text())))


def constants(root):
    """What the files written by hand lack: [(file of src/, constant)]."""
    names = set(re.findall(r"^\.equ\s+(\w+)", (root / "src" / "defs.inc").read_text(), re.M)) - NOT_THERE
    lack = []
    for name, there in BY_HAND.items():
        port = set().union(*(words(root / "a64" / f, "//") for f in re.findall(r"\w+\.s\b", there)))
        if port:
            lack += [(name, c) for c in sorted(words(root / "src" / f"{name}.s", "#") & names - port)]
    return lack


def main():
    files()
    for name, constant in constants(ROOT):
        sys.exit(f"T-PORT: src/{name}.s has {constant}, and a64/{BY_HAND[name]}, written by hand, has not: carry the change over")
    status, said = port(ROOT)
    if status:
        sys.exit(said + "T-PORT: a64/ is not what src/ gives: python3 tools/a64/port.py")
    with tempfile.TemporaryDirectory() as tmp:
        for name, old, new in (("src/zver.s", "\nver_env:", "\nver_env:\n    xor eax, eax"), ("a64/zver.s", "\nver_env:", "\nver_env:\n")):
            copy = Path(tmp) / name.replace("/", "-")
            for d in ("src", "a64", "tools/a64"):
                shutil.copytree(ROOT / d, copy / d, ignore=shutil.ignore_patterns("__pycache__"))
            text = (copy / name).read_text()
            if text.count(old) != 1:
                sys.exit(f"T-PORT: {name} has no {old.strip()} to change")
            (copy / name).write_text(text.replace(old, new))
            bad, message = port(copy)
            if bad != 1 or "a64/zver.s is not what" not in message:
                sys.exit(f"T-PORT: a changed {name} was not seen: status {bad}, {message}")
        defs = copy / "a64" / "defs.inc"        # a constant from which another is made, and the port has not
        text = defs.read_text()
        for name in ("JC_DEPTH", "TS_SB"):       # (one in another constant, one in an address)
            defs.write_text(text.replace(f".equ {name},", ".equ NO_SUCH,"))
            bad, message = port(copy)
            if text == defs.read_text() or not bad or f"{name} of src/defs.inc, which a64/defs.inc has not" not in message:
                sys.exit(f"T-PORT: {name} left out of a64/defs.inc was not seen: status {bad}, {message}")
        defs.write_text(text)
        beside = copy / "src" / "zzzjinja.inc"  # and one in a file that another includes
        whole = beside.read_text()
        beside.write_text(whole + ".byte '\"', JC_WS, '\"'\n")
        bad, message = port(copy)
        beside.write_text(whole)
        if not bad or "JC_WS of src/defs.inc, which a64/defs.inc has not" not in message:
            sys.exit(f"T-PORT: a constant of an include file that a64/defs.inc has not was not seen: status {bad}, {message}")
        # The driver of a check: a routine that is called through a table keeps its return address, and a call that no
        # routine has is refused.
        for source, want in ((TABLE, KEPT), (TABLE.replace("    call rax\n", "    nop\n"), ())):
            (copy / "x_driver.s").write_text(source)
            done = subprocess.run([sys.executable, copy / "tools" / "a64" / "port.py", "--driver", copy / "x_driver.s", copy / "x.s"], capture_output=True, text=True)
            if done.returncode if want else not done.returncode or "in no routine" not in done.stderr:
                sys.exit(f"T-PORT: a driver with a table of routines: status {done.returncode}, {done.stderr}")
            for text in want:
                if text not in re.sub(r" *#.*", "", (copy / "x.s").read_text()):
                    sys.exit(f"T-PORT: a driver with tables of routines and a routine that goes on into another: no {text!r}")
        by_hand = copy / "a64" / "tok.s"
        by_hand.write_text(by_hand.read_text().replace("TK_TEKKEN", "TK_GPT2"))
        if constants(copy) != [("ztok", "TK_TEKKEN")]:
            sys.exit(f"T-PORT: a constant left out of a64/tok.s was not seen: {constants(copy)}")
    print("T-PORT: " + said.strip() + "; a64/ is what they give, and a change to either is seen")


if __name__ == "__main__":
    main()
