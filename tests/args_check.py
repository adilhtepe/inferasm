#!/usr/bin/env python3
"""T-ARGS: the command line: what is refused, how, and what must still run.

Refused with the whole usage text on standard error and exit status 1, never with a
signal (an option that is the last word of the line has nothing after it to read):
a line that names no command or one that does not exist, an option without its value or
without a command after it, an option given twice, a value that is not what the option
takes (no number, a number with something behind it, one outside the limits), every
command without its arguments or with one too few, and a number of a command that is no
whole number or one the command cannot use (0 rounds of bench-mv, 0 rows of
test-linear-at), before a file is opened.
Refused with a message of their own and exit status 1: a count of threads outside 1 to
48, a port of `serve` that is not a number from 1 to 65535 (before a file is opened), a
ninth adapter, and every command with its arguments and a model file that does not
exist, which shows that the engine knows the command and takes its numbers.
The usage text names the commands and the options of docs/usage.md, no more and no
fewer: it is compared with the two lists below, which are written from that page by hand
(the page itself is not read).
Lines that are complete must run their command (`test-exp`: exit status 0 and the size
of its output), with the options in the order of docs/usage.md and in others; `env`
prints its eight lines (and one each for a limit of the control group on memory and time), and `version` the build that the last of them names.  What an option does is not checked here, but for `-t` and `-b`
behind other options, whose limits still hold there.
What an option stores is read from the program itself while it waits for a file (a FIFO that
nobody writes to): its variable has the value, and the variables of the others what they have
without an option.
The three variables of the environment are taken under the program's name, INFERASM_ISA,
INFERASM_MEM and INFERASM_TEST, and under its name of before D107, Q4ASM_...; where both
are set the name of now counts, in either order, and a name that is only like one of them
changes nothing (`env` shows the choice).  No model needed.

Usage: args_check.py <inferasm>
"""
import os
import glob
import platform
import re
import struct
import subprocess
import sys
import tempfile
import time

if len(sys.argv) != 2:
    sys.exit(__doc__)
BATCH = 128 if "a64" in sys.argv[1] else int(os.environ.get("BATCH") or 128)      # tokens a batch of this build has at most (Makefile; the port: 128)
BINARY = sys.argv[1]
NM_BINARY = BINARY                                                        # the file nm reads symbol addresses from
if _run := re.match(rb'#!/bin/sh\nexec +"([^"]+)"', open(BINARY, "rb").read(4096)):
    NM_BINARY = os.fsdecode(_run[1])                                      # build/a64/run is a script; nm needs the binary it execs
FLAGS = ["-l", "-P", "-w", "-G"]                                          # options without a value
VALUED = [["-t", "2"], ["-b", "2"], ["-s", "0"], ["-q", "6"], ["-e", "4"], ["-E", "8"], ["-R", "2"], ["-k", "f"], ["-K", "9"],
          ["-c", "3"], ["-M", "f"], ["-F", "f"], ["-L", "d"], ["--lora", "f"]]    # in the order of docs/usage.md
SCALED = ["--lora-scaled", "f", "1.5"]
# The options and the commands that docs/usage.md documents.  A command: the words
# between it and the model files; None: it takes no model.
OPTIONS = ["-t", "-b", "-s", "-q", "-e", "-E", "-R", "-l", "-k", "-K", "-c", "-M", "-F", "-L", "-G", "-P", "-w", "--lora",
           "--lora-scaled"]
COMMANDS = {
    "env": None, "version": None, "serve": ["8197"], "tokenize": ["text"], "gen2": ["1", "a", "b"],
    "gen2s": ["1", "a", "b"], "gen4": ["1", "a", "b", "c", "d"], "gen4s": ["1", "a", "b", "c", "d"], "gen": ["1", "text"], "fwd": ["-", "1,2"],
    "fwd-route": ["-", "1,2", "experts"], "render": ["request"], "toolcall": ["request", "text"],
    "decide": ["request"], "embed": ["text"], "template": ["template"],
    "bench-mv": ["tensor", "1"], "list": [], "dequant": ["tensor", "256"],
    "test-linear": ["tensor"], "test-exp": None, "test-math": None,
    "test-linear-at": ["tensor", "0", "1"], "test-lookup": ["tensor", "0"],
}
E_THREADS = b"inferasm: thread count must be 1 to 48\n"
E_PORT = b"inferasm: the port of serve must be a number from 1 to 65535\n"
E_ADAPTERS = b"inferasm: at most eight LoRA adapters may be loaded\n"
E_MODEL = b"inferasm: cannot open or map the model file\n"
E_FILE = b"inferasm: cannot open or map the file\n"
EXP = ["test-exp"]
EXP_BYTES = 18001 * 4

failures = 0
total = 0


def run(line):
    return subprocess.run([BINARY, *line], capture_output=True, timeout=120)


def fail(line, got, what):
    global failures
    failures += 1
    print(f"T-ARGS: inferasm {' '.join(line)}: status {got.returncode}, {len(got.stdout)} bytes, "
          f"stderr {got.stderr[:60]!r}; expected {what}")


# The usage text: what a line without words prints.
USAGE = run([]).stderr
total += 1
if (not USAGE.startswith(b"usage: inferasm")
        or not USAGE.endswith(b"       inferasm test-math <file of f32>\n")):
    failures += 1
    print(f"T-ARGS: the usage text begins {USAGE[:40]!r} and ends {USAGE[-40:]!r}")
total += 1
named = sorted(c.decode() for c in re.findall(rb"^ +inferasm ([a-z][a-z0-9-]*)", USAGE, re.M))
if named != sorted(COMMANDS):
    failures += 1
    print("T-ARGS: the usage text and the list of this script differ in the commands:",
          " ".join(sorted(set(named) ^ set(COMMANDS))) or "one is named twice")
total += 1
named = sorted(o.decode() for o in re.findall(rb"\[(--?[A-Za-z][A-Za-z-]*)", USAGE))
if named != sorted(OPTIONS):
    failures += 1
    print("T-ARGS: the usage text and the list of this script differ in the options:",
          " ".join(sorted(set(named) ^ set(OPTIONS))) or "one is named twice")
if sorted(OPTIONS) != sorted(FLAGS + [option[0] for option in VALUED] + SCALED[:1]):
    sys.exit("T-ARGS: the lists of this script name different options")

# Lines that end with the usage text.
usage = [[]]
for flag in FLAGS:
    usage.append([flag])
usage += [FLAGS[:2], FLAGS, ["-t", "2", "-l"], ["-b", "2", "-P"], ["-l", "-k", "f", "-P"],
          ["-P", "-G"], ["-l", "-G"]]
for option in VALUED:
    usage.append(option[:1])            # the option alone
    usage.append(option)                # with its value and no command
usage += [SCALED[:1], SCALED[:2], SCALED, [o for option in VALUED[:13] for o in option],
          ["no-such-command"], ["-l", "no-such-command"], ["list"]]
# A value that is not what the option takes.  (The last ones of -t, -b, -K and of NO_NUMBER are numbers
# that a multiplication or an addition without a look at its carry would take for a small one.)
for option, values in [("-t", ["x", "2x", "", "-1", "4294967296", "18446744073709551620", "184467440737095516180"]),
                       ("-b", ["0", str(BATCH + 1), "x", "2x", "", "18446744073709551617", "18446744073709551620"]),
                       ("-s", ["x", "1x", "", "autox", "gains", "codex", "cod", "hermesx", "herme"]),
                       ("-q", ["7", "3", "x", "6x", ""]),
                       ("-e", ["0", "9", "x", "4x", "", "-1"]), ("-E", ["0", "65", "x", "8x", ""]), ("-R", ["0", "5", "x", "4x", "", "-1"]),
                       ("-K", ["x", "9x", "", "2147484", "18446744073709551620"]), ("-c", ["0", "17", "x", "3x", "", "-1"])]:
    usage += [[option, value] + EXP for value in values]
usage += [SCALED[:2] + [value] + EXP for value in ["x", "1.5x", "", "nan", "1e999", "-1e999"]]
# An option twice; one that the engine puts in front itself (-t) twice behind another.
usage += [[flag, flag] + EXP for flag in FLAGS]
usage += [option + option + EXP for option in VALUED[:13]]
usage += [["-t", "2", "-b", "2", "-t", "2"] + EXP, ["-b", "2", "-t", "2", "-t", "2"] + EXP,
          ["-l", "-b", "2", "-G", "-l"] + EXP, ["-s", "auto", "-P", "-s", "gain"] + EXP]
# The limits of a value hold wherever the option stands; a word that begins like an option.
usage += [["-G", "-b", str(BATCH + 1)] + EXP, ["-P", "-q", "7"] + EXP, ["-l", "-t", "2x"] + EXP,
          ["-tx", "2"] + EXP, ["-lP"] + EXP, ["--lorax", "f"] + EXP, ["-"] + EXP, ["--"] + EXP]
# Every command alone and with one word too few.
for command, words in COMMANDS.items():
    if command in ("env", "version", "test-exp"):
        continue
    usage.append([command])
    if words:
        usage.append([command] + words)                 # no model file
        usage.append([command] + words[:-1] + ["m"])    # a word too few before it
usage += [["-l", "env"], ["-l", "version"]]             # (without options)
# The numbers of a command, wherever they stand; the files are not opened.
NO_NUMBER = ["x", "1x", "", "-1", "+1", " 1", "1.5", "0x10", "18446744073709551616", "18446744073709551620", "99999999999999999999999"]
IDS = ["x", "1x", "", "-1", ",", ",1", "1,,2", "1,x", "1,2x", "1, 2", "1,2,,", "4294967296", "1,4294967296"]
for command, before, values, behind in [
        ("gen", [], NO_NUMBER, ["text"]), ("gen2", [], NO_NUMBER, ["a", "b"]),
        ("gen2s", [], NO_NUMBER, ["a", "b"]), ("gen4", [], NO_NUMBER, ["a", "b", "c", "d"]), ("dequant", ["tensor"], NO_NUMBER, []),
        ("bench-mv", ["tensor"], NO_NUMBER + ["0", "00"], []), ("test-lookup", ["tensor"], NO_NUMBER, []),
        ("test-linear-at", ["tensor"], NO_NUMBER, ["1"]),
        ("test-linear-at", ["tensor", "0"], NO_NUMBER + ["0"], []),
        ("fwd", ["-"], IDS, []), ("fwd-route", ["-"], IDS, ["experts"])]:
    usage += [[command] + before + [value] + behind + ["m"] for value in values]
usage += [["-t", "2", "-l", "gen", "1x", "text", "m"], ["-P", "bench-mv", "tensor", "0", "m"]]
for line in usage:
    got = run(line)
    total += 1
    if got.returncode != 1 or got.stderr != USAGE or got.stdout:
        fail(line, got, "the usage text and status 1")

# Lines that end with a message of their own.
with tempfile.TemporaryDirectory() as empty:
    missing = empty + "/missing.gguf"
    messages = [(["-t", "0"] + EXP, E_THREADS), (["-t", "49"] + EXP, E_THREADS),
                (["-b", "2", "-t", "0"] + EXP, E_THREADS), (["-l", "-G", "-t", "49"] + EXP, E_THREADS),
                (["--lora", "f"] * 9 + EXP, E_ADAPTERS),
                (["--lora", "f"] * 4 + ["-l"] + SCALED * 5 + EXP, E_ADAPTERS)]
    for port in ["0", "65536", "x", "80x", "", "-1", "8197.5", "18446744073709551617", "18446744073709551700"]:
        messages.append((["serve", port, missing], E_PORT))
    for port in ["1", "65535"]:
        messages.append((["serve", port, missing], E_MODEL))
    for command, words in COMMANDS.items():
        if command in ("fwd-route", "template"):    # the file of experts is opened first; the other has no model
            messages.append(([command] + words[:-1] + [missing, missing], E_FILE))
        elif words is not None:
            messages.append(([command] + words + [missing], E_MODEL))
    # Numbers that are taken: the ends of what a command takes, zeros in front, one id, and
    # a comma behind the last.
    for line in [["gen", "0", "text"], ["gen", "18446744073709551615", "text"], ["gen2", "007", "a", "b"],
                 ["dequant", "tensor", "0"], ["bench-mv", "tensor", "18446744073709551615"],
                 ["test-lookup", "tensor", "255"], ["test-linear-at", "tensor", "3", "01"],
                 ["fwd", "-", "0"], ["fwd", "-", "4294967295"], ["fwd", "-", "1,002,3,"]]:
        messages.append((line + [missing], E_MODEL))
    messages += [(["test-math", missing], E_FILE),
                 (["-G", "-b", "2", "-t", "2", "list", missing], E_MODEL)]
    for line, message in messages:
        got = run(line)
        total += 1
        if got.returncode != 1 or got.stderr != message or got.stdout:
            fail(line, got, f"{message!r} and status 1")

# Complete lines: the options are read and the command runs.  Every option also stands
# directly before the command, where it has the fewest words after it that it may ask for.
complete = [EXP, FLAGS + EXP, ["-t", "2", "-b", "2", "-l", "-P", "-G"] + EXP]
complete += [[flag] + EXP for flag in FLAGS]
complete += [option + EXP for option in VALUED] + [SCALED + EXP]
# The ends of the limits, and the kinds of -s.
complete += [[option, value] + EXP for option, value in
             [("-t", "1"), ("-t", "48"), ("-b", "1"), ("-b", str(BATCH)), ("-b", f"0{BATCH}"), ("-q", "4"),
              ("-q", "6"), ("-e", "1"), ("-e", "8"), ("-E", "1"), ("-E", "64"), ("-R", "1"), ("-R", "4"), ("-K", "0"), ("-K", "2147483"), ("-c", "1"), ("-c", "16"), ("-s", "1"), ("-s", "4"), ("-s", "9"),
              ("-s", "auto"), ("-s", "gain"), ("-s", "code"), ("-s", "hermes")]]
# Other orders: all options from the last to the first, every option before the one that
# docs/usage.md lists above it, the adapters among the others, and as many adapters as fit.
groups = VALUED[:13] + [[flag] for flag in FLAGS]
everything = groups + [VALUED[13], SCALED]
complete.append([word for group in reversed(everything) for word in group] + EXP)
complete.append([word for group in everything[1::2] + everything[0::2] for word in group] + EXP)
complete += [later + earlier + EXP for earlier, later in zip(everything, everything[1:])]
complete += [["-b", "2", "-t", "2"] + EXP, ["-G", "-t", "2", "-l"] + EXP,
             VALUED[13] + ["-l"] + SCALED + ["-t", "2"] + VALUED[13] + ["-b", "2"] + EXP,
             ["--lora", "f"] * 8 + EXP, SCALED * 4 + ["-P"] + ["--lora", "f"] * 4 + EXP]
for line in complete:
    got = run(line)
    total += 1
    if got.returncode != 0 or len(got.stdout) != EXP_BYTES:
        fail(line, got, f"status 0 and {EXP_BYTES} bytes")

# What the options store.
NUMBERS = {"-b": "batch_n", "-q": "lossy_bits", "-e": "few_e", "-E": "few_ref", "-R": "fb_most", "-K": "keep_secs", "-c": "n_park"}
WORDS = {"-k": "keep_path", "-M": "mtp_path", "-F": "mtp_list", "-L": "req_dir"}
SET = {"-l": "dump_logits_only", "-P": "tab_mem", "-w": "lock_on", "-G": "smp_plain"}
SPEC = {"spec_on": 8, "sp_mode": 4, "sp_depth": 8, "gn_code": 4}
VARIABLES = {"pool_n": 8, "lora_count": 8, "lora_paths": 64, "lora_scales": 32, **SPEC,
             **{v: 8 for names in (NUMBERS, WORDS, SET) for v in names.values()}}


def stored(line, places, fifo):
    """-> name: bytes of the variables once the options are read, the words of paths as words."""
    p = subprocess.Popen([BINARY, *line, "test-math", fifo], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    try:
        end = time.time() + 60
        while open(f"/proc/{p.pid}/syscall").read().split()[0] not in ("2", "56", "257"):       # in open or openat
            if p.poll() is not None or time.time() > end:
                raise RuntimeError(f"it does not wait for the file: status {p.poll()}")
            time.sleep(0.002)
        with open(f"/proc/{p.pid}/mem", "rb", buffering=0) as memory:
            def at(place, size):
                memory.seek(place)
                return memory.read(size)

            def word(place):                # (it can lie across the border of a page, and the last page ends the memory)
                text = b""
                while b"\0" not in text:
                    text += at(place + len(text), 4096 - (place + len(text)) % 4096)
                return text.split(b"\0")[0].decode()
            got = {name: at(places[name], size) for name, size in VARIABLES.items()}
            for name in [*WORDS.values(), "lora_paths"]:
                got[name] = [word(a) if a else None for a, in struct.iter_unpack("<Q", got[name])]
        return got
    finally:
        p.kill()
        p.communicate()


def readable():
    """Whether this system lets a program read the memory of one that it started."""
    p = subprocess.Popen(["sleep", "60"])
    try:
        open(f"/proc/{p.pid}/mem", "rb").close()
        return bool(open(f"/proc/{p.pid}/syscall").read())
    except OSError:
        return False
    finally:
        p.kill()
        p.wait()


ARM = b"ARM" in run(["env"]).stdout
if ARM != (platform.machine() == "aarch64") or not readable():
    print("T-ARGS: what the options store: the memory of the program cannot be read here, not tested")
else:
    places = {}
    for line in subprocess.run(["nm", NM_BINARY], capture_output=True, text=True, check=True).stdout.splitlines():
        words = line.split()
        if len(words) == 3 and words[2] in VARIABLES:
            if words[2] in places:
                sys.exit(f"T-ARGS: two variables have the name {words[2]}")
            places[words[2]] = int(words[0], 16)
    if missing := set(VARIABLES) - set(places):
        sys.exit(f"T-ARGS: no variable with the name {', '.join(sorted(missing))}")
    eight, four = (lambda v: struct.pack("<Q", v)), (lambda v: struct.pack("<I", v))
    asked = [([o, v], {NUMBERS[o]: eight(int(v))}) for o, v in (
        ("-b", "1"), ("-b", str(BATCH)), ("-b", "0077"), ("-q", "4"), ("-q", "5"), ("-e", "3"), ("-e", "8"), ("-E", "1"), ("-E", "64"),
        ("-R", "1"), ("-R", "3"), ("-K", "0"), ("-K", "2147483"), ("-c", "1"), ("-c", "16"))]
    asked += [(["-t", v], {"pool_n": eight(int(v))}) for v in ("1", "3", "48")]
    asked += [([o, "some path " + o], {v: ["some path " + o]}) for o, v in WORDS.items()] + [([o], {v: eight(1)}) for o, v in SET.items()]
    asked += [(["-s", "0"], {"spec_on": eight(0)}), (["-s", "1"], {"spec_on": eight(1), "sp_depth": eight(1)}),
              (["-s", "3"], {"spec_on": eight(3), "sp_depth": eight(3)}), (["-s", "9"], {"spec_on": eight(9), "sp_depth": eight(3)}),
              (["-s", "auto"], {"sp_mode": four(1)}), (["-s", "gain"], {"sp_mode": four(2)}),
              (["-s", "code"], {"sp_mode": four(2), "gn_code": four(1)}), (["-s", "hermes"], {"sp_mode": four(2), "gn_code": four(2)})]
    asked += [(["--lora", "a", "--lora-scaled", "b b", "-0.375", "--lora", "c"],
               {"lora_count": eight(3), "lora_paths": ["a", "b b", "c"] + [None] * 5, "lora_scales": struct.pack("<8f", 1, -0.375, 1, *[0] * 5)})]
    together = [(["-K", "9"], {"keep_secs": eight(9)}), (["-w"], {"lock_on": eight(1)}), (["-b", "77"], {"batch_n": eight(77)}),   # all of them
                (["-E", "7"], {"few_ref": eight(7)}), (["-s", "2"], {"spec_on": eight(2), "sp_depth": eight(2)}), (["-c", "5"], {"n_park": eight(5)}),
                (["-F", "list"], {"mtp_list": ["list"]}), (["-t", "4"], {"pool_n": eight(4)}), (["-P"], {"tab_mem": eight(1)}),
                (["-e", "2"], {"few_e": eight(2)}), (["-L", "dir"], {"req_dir": ["dir"]}), (["-q", "6"], {"lossy_bits": eight(6)}),
                (["-l"], {"dump_logits_only": eight(1)}), (["-M", "block"], {"mtp_path": ["block"]}), (["-R", "2"], {"fb_most": eight(2)}),
                (["-k", "kept"], {"keep_path": ["kept"]}), (["-G"], {"smp_plain": eight(1)}), asked[-1]]
    asked.append(([w for line, _ in together for w in line], {k: v for _, want in together for k, v in want.items()}))
    with tempfile.TemporaryDirectory() as folder:
        fifo = folder + "/fifo"
        os.mkfifo(fifo)
        plainly = stored(["-t", "2"], places, fifo)
        for line, want in asked:
            total += 1
            full = line if "-t" in line else ["-t", "2", *line]
            try:
                got = stored(full, places, fifo)
            except RuntimeError as e:
                got = {"-": e}
            wrong = {k: (got.get(k), v) for k, v in {**plainly, **want}.items() if got.get(k) != v}
            if wrong:
                failures += 1
                print(f"T-ARGS: inferasm {' '.join(full)}: stores something else (found, expected): {wrong}")

# env: the eight lines, one more each where the control group has a quota (D187) or may have less
# memory (D188), and a count of threads that -t takes; the last is the build, which
# `version` names too (T-VERSION asks whether it is the right one).
got = run(["env"])
total += 1
labels = [line.split(b":")[0] for line in got.stdout.splitlines()]
for behind, more in (b"memory", b"limit"), (b"threads", b"quota"):
    at = labels.index(behind) + 1 if behind in labels else len(labels)
    if labels[at:at + 1] == [more]:
        del labels[at]
threads = re.search(rb"^threads: +(\d+)$", got.stdout, re.M)
if (got.returncode != 0 or got.stderr
        or labels != [b"processor", b"kernels", b"memory", b"weights", b"nodes", b"threads", b"cpus", b"build"]
        or not threads or not 1 <= int(threads.group(1)) <= 48):
    fail(["env"], got, "status 0 and the eight lines")
pinned = b"not pinned" not in got.stdout
got_env = got.stdout
build = re.search(rb"^build: +([0-9a-f]{16}.*)$", got.stdout, re.M)
got = run(["version"])
total += 1
if got.returncode != 0 or got.stderr or not build or got.stdout != b"inferasm build " + build.group(1) + b"\n":
    fail(["version"], got, "status 0 and the build that env names")

# The variables of the environment under both names of the program (D107).  `env` shows what
# they chose: the level avx, which every processor the program starts on has (the AArch64 port:
# neon, the only one), in the line of the kernels, and the form of the weights in its own line.
ISA, MUST = "avx", b"inferasm: INFERASM_ISA must be avx, avx2, vnni or avx512\n"
if b"ARM" in got_env:
    ISA, MUST = "neon", b"inferasm: INFERASM_ISA must be neon\n"
plain = {k: v for k, v in os.environ.items() if not k.startswith(("INFERASM_", "Q4ASM_"))}
AVX, FILE, COPY, AUTO = b"kernels:   %s (" % ISA.encode(), b"INFERASM_MEM=file:", b"INFERASM_MEM=copy:", b"decided when a model is loaded"
for env, want, status in (
        ({"INFERASM_ISA": ISA}, [AVX], 0),
        ({"Q4ASM_ISA": ISA}, [AVX], 0),
        ({"INFERASM_MEM": "file"}, [FILE], 0),
        ({"Q4ASM_MEM": "file"}, [FILE], 0),
        ({"INFERASM_MEM": "copy", "INFERASM_ISA": ISA}, [COPY, AVX], 0),
        ({"Q4ASM_MEM": "copy", "INFERASM_MEM": "file"}, [FILE], 0),     # both: the name of now,
        ({"INFERASM_MEM": "file", "Q4ASM_MEM": "copy"}, [FILE], 0),     # wherever the two stand
        ({"Q4ASM_ISA": "sse", "INFERASM_ISA": ISA}, [AVX], 0),        # the old one is not read then
        ({"INFERASM_ISA": ISA, "Q4ASM_ISA": "sse"}, [AVX], 0),
        ({"Q4ASM_MEM": "file", "INFERASM_ISA": ISA}, [FILE, AVX], 0), # one variable under each name
        ({"INFERASM_MEMORY": "file", "XINFERASM_MEM": "file", "INFERASM_": "file", "Q4ASM_MEMO": "file",
          "INFERASM_Q4ASM_MEM": "file", "inferasm_mem": "file"}, [AUTO], 0),
        ({"INFERASM_TEST": "localize"}, [AUTO], 0),
        ({"Q4ASM_TEST": "localize"}, [AUTO], 0),
        ({"INFERASM_ISA": "sse"}, [MUST], 1),
        ({"Q4ASM_ISA": "sse"}, [MUST], 1),
        ({"INFERASM_ISA": ""}, [MUST], 1),
        ({"INFERASM_MEM": "all"}, [b"inferasm: INFERASM_MEM must be copy or file\n"], 1),
        ({"Q4ASM_MEM": "all"}, [b"inferasm: INFERASM_MEM must be copy or file\n"], 1),
        ({"INFERASM_TEST": "x"}, [b"inferasm: INFERASM_TEST must be localize\n"], 1),
        ({"Q4ASM_TEST": "x"}, [b"inferasm: INFERASM_TEST must be localize\n"], 1),
        ({"Q4ASM_TEST": "x", "INFERASM_TEST": "localize"}, [AUTO], 0),
        ({"INFERASM_MEMORY": "copy", "Q4ASM_MEM": "file"}, [FILE], 0),  # a name that is only like the one of now
        ({"Q4ASM_MEM": "file", "INFERASM_MEMORY": "copy"}, [FILE], 0)): # does not take the old one's place
    got = subprocess.run([BINARY, "env"], capture_output=True, timeout=120, env={**plain, **env})
    total += 1
    said = got.stdout if status == 0 else got.stderr
    if got.returncode != status or not all(w in said for w in want) or (status and (got.stdout or said != want[0])):
        fail([f"{k}={v}" for k, v in env.items()] + ["env"], got, f"status {status} and {b' ... '.join(want)!r}")

# The same with a command behind an option: the environment then lies further behind the
# arguments, where the routine that looks for the name of now has to find it.
for env, status in (({"Q4ASM_ISA": "sse"}, 1), ({"Q4ASM_ISA": "sse", "INFERASM_ISA": ISA}, 0)):
    got = subprocess.run([BINARY, "-t", "2", "test-exp"], capture_output=True, timeout=120, env={**plain, **env})
    total += 1
    if (got.returncode != status or (status == 0 and len(got.stdout) != EXP_BYTES)
            or (status == 1 and (got.stdout or got.stderr != MUST))):
        fail([f"{k}={v}" for k, v in env.items()] + ["-t", "2", "test-exp"], got,
             "the refusal of the old name alone" if status else f"status 0 and {EXP_BYTES} bytes")

# On an AMD processor with one memory node and two third-level caches (D102) the halves of the
# threads take a cache each; where the caches have unlike numbers of cpus or of cores, the
# order is one list, the second hardware threads last.  The shape is asked of the system.
allowed, caches, first = os.sched_getaffinity(0), {}, set()
for cpu in allowed:
    base = f"/sys/devices/system/cpu/cpu{cpu}"
    try:
        caches.setdefault(int(open(base + "/cache/index3/id").read()), set()).add(cpu)
        if int(re.match(r"\d+", open(base + "/topology/thread_siblings_list").read()).group()) == cpu:
            first.add(cpu)
    except OSError:
        pass
nodes = [n for n in glob.glob("/sys/devices/system/node/node[0-9]*") if open(n + "/cpulist").read().strip()]
info = open("/proc/cpuinfo").read()
halves = sorted(caches.values(), key=min)
if (pinned and len(nodes) == 1 and len(halves) == 2 and "AuthenticAMD" in info
        and " topoext" in info and len(halves[0]) == len(halves[1])
        and len(halves[0] & first) == len(halves[1] & first)):
    shapes = [(allowed, halves), (allowed - {max(allowed)}, None)]
    if len(first) < len(allowed) and len(halves[0] & first) >= 4:
        cores = sorted(halves[1] & first)       # as many cpus of each cache, half the cores of one
        less = set(cores[:len(cores) // 2])
        less |= {c for c in halves[1] - first
                 if int(re.match(r"\d+", open(f"/sys/devices/system/cpu/cpu{c}/topology/thread_siblings_list")
                                 .read()).group()) in less}
        shapes.append((set(sorted(halves[0] & first)[:len(less)]) | less, None))
    for some, want in shapes:
        os.sched_setaffinity(0, some)
        got = run(["env"])
        total += 1
        order = [list(map(int, part.split())) for part in got.stdout.split(b"cpus:")[1].splitlines()[0].split(b"|")]
        if b"nodes:     1\n" not in got.stdout or (
                [set(part) for part in order] != want if want
                else len(order) != 1 or order[0] != sorted(some & first) + sorted(some - first)):
            fail(["env"], got, f"one node and the cpus {want or 'in one list, cores first'}")
    os.sched_setaffinity(0, allowed)
else:
    print("T-ARGS: threads on two third-level caches: not a machine that shows it, not tested")

print(f"T-ARGS: {total - failures}/{total} command lines handled as expected")
sys.exit(1 if failures else 0)
