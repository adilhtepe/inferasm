#!/usr/bin/env python3
"""T-PLACE, second part: no code runs into the bytes that only keep a place.

The `.skip n, 0xcc` of src/ are never to be reached.  One that is ends the program with SIGTRAP, and
where only a pass of the model comes to it no check without the model sees that (D165: the end
of a pass for several sequences).  So in front of every run of RUN or more int3 the last instruction must be
one that does not go on: jmp, ret, ud2 or hlt.  Alignment
(nop) between the two is passed over.  Data in front of filler is listed in KNOWN, by symbol: code
behind such data, under the same symbol, is not judged.  Runs shorter than RUN are not looked at.  It says whether it finds the mistake in a small object first.

Usage: fall_check.py <inferasm> ...
Exit status: 0 nothing found, 1 code that runs into filler.
"""
import os
import re
import subprocess
import sys
import tempfile

RUN = 8
ENDS = ("jmp", "ret", "ud2", "hlt")
KNOWN = {      # data in .text (strings, tables, constants) with filler behind it
    "th_tab", "gn_sig", "n4_eight", "s_localize", "s_opt_t", "r_unk", "zr_dev", "zr_m5", "zr_t6", "sv_m2", "sv_m5", "v_env", "dc_jm", "dm_ends",
    "de_extra", "dl_ltens"}


def falls(path):
    out, last, run, symbol, found = subprocess.check_output(["objdump", "-d", "--no-show-raw-insn", path], text=True), None, 0, "", []
    for line in out.split("\n"):
        m = re.match(r"[0-9a-f]+ <(.+)>:", line)
        if m:
            symbol = m[1]
            continue
        part = line.split("\t")
        if len(part) < 2:
            continue
        if part[1].split()[:1] == ["int3"]:
            run += 1
            if run == RUN and last and last[1].split()[0] not in ENDS:
                found.append(last)
        elif not re.search(r"\bnop|^xchg +%ax,%ax", part[1]):
            last, run = (symbol, part[1].strip(), part[0].strip(" :")), 0
    return found


with tempfile.TemporaryDirectory() as d:
    src = os.path.join(d, "a.s")
    open(src, "w").write(".intel_syntax noprefix\nbad: mov eax, 1\n.skip 9, 0xcc\ngood: jmp bad\n.skip 9, 0xcc\nend: ret\n.skip 9, 0xcc\n")
    subprocess.check_call(["as", "-o", src + ".o", src])
    if [f[0] for f in falls(src + ".o")] != ["bad"]:
        sys.exit("T-PLACE: objdump does not show filler the way this check reads it")
wrong = 0
for program in sys.argv[1:]:
    for symbol, text, address in falls(program):
        if symbol not in KNOWN:
            print(f"T-PLACE: {program}: {symbol} runs into filler behind {address}: {text}")
            wrong += 1
if wrong:
    sys.exit(1)
print("T-PLACE: no code runs into filler")
