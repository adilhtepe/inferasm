#!/usr/bin/env python3
"""T-VERSION: which build a program says it is (src/zver.s, build/build-id.inc).

The identity is calculated here a second time: the beginning of the SHA-256 over what
sha256sum prints for the sources, in the order in which they were linked, and for the
.inc files, and over the options of the link.  Asked is:

- that `version`, the last line of `env` and the bytes of the file (which deploy/install
  reads) name this identity: the Linux build and inferasm-macemu, which also says what it is;
  of inferasm-macos, which does not run here, the bytes;
- in a copy of the sources in another directory, without git: the same program byte for
  byte, also with make -j; `make build-id` prints the identity and builds nothing; a
  second make assembles and links nothing; a comment changed, a file added and one taken
  away each give another identity, in the three programs and from `make build-id`; so does a
  file replaced by another one of an older time, whose code is then in the program; the old
  sources again, the old program; without sha256sum, or when a source changes while make
  runs, there is no program.

With --a64 the same of the AArch64 port (a64/, build/a64/build-id.inc): what the program and its bytes
name; a copy built elsewhere, the same program; a source that changes while make runs, and the old
one put back with its old time: no program, then the old program.

What it does not show: the versions of as and ld are not in the identity.  No model needed.

Usage: version_check.py <inferasm> <inferasm-macemu> <inferasm-macos>    (built from this tree)
       version_check.py --a64 <what starts the port> <inferasm-a64>
"""
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
faults = checks = 0


def expect(what, holds, more=""):
    global faults, checks
    checks += 1
    if not holds:
        faults += 1
        print(f"T-VERSION: {what}: {str(more)[-600:]}")


def said(*words):
    got = subprocess.run(words, capture_output=True, text=True)
    return got.stdout if got.returncode == 0 and not got.stderr else f"status {got.returncode}: {got.stdout}{got.stderr}"


def address(program, name):
    found = re.search(rf"^([0-9a-f]+) T {name}$", said("nm", program), re.M)
    return int(found[1], 16) if found else sys.exit(f"T-VERSION: {program} has no code symbol {name}")


def identity(root, program):
    """The identity of the sources below root, in the order of the link of the program: the
    names in the order of their bytes, or, where math2.o stands before math.o, in the order
    of their letters and digits (the locale of the shell that built)."""
    names = sorted(n for n in os.listdir(root + "/src") if n.endswith(".s"))
    if address(program, "sigmoidf") < address(program, "expf"):
        names.sort(key=lambda n: re.sub("[^a-z0-9]", "", n))
    names += sorted(n for n in os.listdir(root + "/src") if n.endswith(".inc"))
    text = ""
    for n in names:
        with open(f"{root}/src/{n}", "rb") as f:
            text += f"{hashlib.sha256(f.read()).hexdigest()}  src/{n}\n"
    with open(root + "/Makefile") as f:
        text += re.search(r"^LDFLAGS := (.*)$", f.read(), re.M)[1]
    text += " --defsym BATCH_256=1\n" if os.environ.get("BATCH") == "256" else "\n"      # (make BATCH=256)
    return hashlib.sha256(text.encode()).hexdigest()[:16]


def in_bytes(program):
    with open(program, "rb") as f:
        return re.findall(rb"inferasm build ([^\n\0]*)\n\0", f.read())


def a64(run, program):
    with tempfile.TemporaryDirectory(prefix="inferasm-version-") as d:
        d = os.path.realpath(d)
        for name in ("src", "a64"):
            shutil.copytree(os.path.join(HERE, "..", name), f"{d}/{name}")
        shutil.copy(os.path.join(HERE, "..", "Makefile"), d)
        env = {k: v for k, v in os.environ.items() if k not in ("MAKEFLAGS", "MFLAGS", "MAKELEVEL", "MAKEOVERRIDES", "GNUMAKEFLAGS")}

        def make(*words):
            got = subprocess.run(["make", *words, "inferasm-a64"], cwd=d, capture_output=True, text=True, env=env)
            return got.stdout if got.returncode == 0 else f"make: status {got.returncode}: {got.stdout}{got.stderr}"

        def whole(name):
            if not os.path.exists(name):
                return None
            with open(name, "rb") as f:
                return f.read()
        text = make("-j4")
        expect("the port elsewhere: the same program", whole(d + "/inferasm-a64") == whole(program), text)
        with open(d + "/build/a64/build-id.inc") as f:
            want = re.findall(r'"([0-9a-f]{16})"', f.read())
        # every source of the port and every .inc file, and the options
        with open(d + "/Makefile") as f:
            makefile = f.read()
        left = re.search(r"^A64SRC := .*filter-out (\S+),", makefile, re.M)[1]
        names = sorted(f"a64/{n}" for n in os.listdir(d + "/a64") if n.endswith(".s") and f"a64/{n}" != left)
        names += ["a64/defs.inc", "a64/zztpl.inc", "a64/zzzjinja.inc"] + sorted(f"src/{n}" for n in os.listdir(d + "/src") if n.endswith(".inc"))
        lines = "".join(f"{hashlib.sha256(whole(f'{d}/{n}')).hexdigest()}  {n}\n" for n in names)
        lines += re.search(r"^A64LDFLAGS := (.*)$", makefile, re.M)[1] + "\n"
        expect("the identity of the port", want == [hashlib.sha256(lines.encode()).hexdigest()[:16]], want)
        want = (want or ["?"])[0]
        expect("the port: version", said(run, "version") == f"inferasm build {want}\n", said(run, "version"))
        expect("the port: env", said(run, "env").endswith(f"\nbuild:     {want}\n"), said(run, "env"))
        expect("the bytes of the port", in_bytes(program) == [want.encode()], in_bytes(program))

        # an assembler that changes a64/znum.s while make runs, before it is read
        tool = re.search(r"^\S*as(?= )", subprocess.run(["make", "-n", "-B", "build/a64/util.o"], cwd=d, capture_output=True,
                                                       text=True, env=env).stdout, re.M)[0]
        os.mkdir(d + "/as")
        with open(d + "/as/as", "w") as f:
            f.write(f'#!/bin/sh\ncase "$*" in *a64/blas.s) echo "    nop" >> a64/znum.s;; esac\nexec {shutil.which(tool)} "$@"\n')
        os.chmod(d + "/as/as", 0o755)
        shutil.copy2(d + "/a64/znum.s", d + "/znum")
        with open(d + "/a64/defs.inc", "a") as f:       # (so that all are assembled again)
            f.write("# changed\n")
        text = make("-j1", f"A64AS={d}/as/as")
        expect("the port, a source that changes while make runs: no program, and it is said",
               text.startswith("make: status") and "a source changed while make ran" in text, text)
        shutil.copy2(d + "/znum", d + "/a64/znum.s")    # the old one, with its old time
        shutil.copy2(os.path.join(HERE, "..", "a64", "defs.inc"), d + "/a64/defs.inc")
        text = make("-j4")
        expect("the port, the old source again: the old program", whole(d + "/inferasm-a64") == whole(program), text)
    if faults:
        sys.exit(f"T-VERSION: {faults} of {checks} checks failed")
    print(f"T-VERSION: {checks} checks passed: build {want} in the port and in a copy of its sources, no other code under that name")


def main():
    if sys.argv[1:2] == ["--a64"] and len(sys.argv) == 4:
        return a64(*map(os.path.abspath, sys.argv[2:]))
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    linux, macemu, macos = map(os.path.abspath, sys.argv[1:])
    want = identity(os.path.join(HERE, ".."), linux)
    for program, more in ((linux, ""), (macemu, " (macOS, on the stand-in for its kernel)")):
        name = os.path.basename(program)
        expect(f"{name} version", said(program, "version") == f"inferasm build {want}{more}\n", f"{said(program, 'version')} not {want}")
        expect(f"{name} env", said(program, "env").endswith(f"\nbuild:     {want}{more}\n"), said(program, "env"))
        expect(f"the bytes of {name}", in_bytes(program) == [(want + more).encode()], in_bytes(program))
    expect("the bytes of inferasm-macos", in_bytes(macos) == [(want + " (macOS)").encode()], in_bytes(macos))

    env = {k: v for k, v in os.environ.items() if k not in ("MAKEFLAGS", "MFLAGS", "MAKELEVEL", "MAKEOVERRIDES", "GNUMAKEFLAGS")}
    with tempfile.TemporaryDirectory(prefix="inferasm-version-") as d:
        d = os.path.realpath(d)
        shutil.copytree(os.path.join(HERE, "..", "src"), d + "/src")
        shutil.copy(os.path.join(HERE, "..", "Makefile"), d)
        os.mkdir(d + "/tests")
        os.mkdir(d + "/tools")
        shutil.copy(os.path.join(HERE, "darwin_emu.s"), d + "/tests")
        shutil.copy(os.path.join(HERE, "..", "tools", "elf2macho.py"), d + "/tools")
        program = d + "/inferasm"

        def make(*words):
            got = subprocess.run(["make", *words], cwd=d, capture_output=True, text=True, env=env)
            return got.stdout if got.returncode == 0 else f"make: status {got.returncode}: {got.stdout}{got.stderr}"

        def put(name, text):
            with open(f"{d}/src/{name}", "w") as f:
                f.write(text)

        def step(what):
            """Builds the three programs, and asks for another identity in each."""
            old = said(program, "version")
            now = make("-s", "build-id")
            text = make("-j4", "inferasm", "inferasm-macemu", "inferasm-macos")
            expect(f"{what}: another identity", said(program, "version") == f"inferasm build {identity(d, program)}\n" != old,
                   said(program, "version") + text)
            expect(f"{what}: from make build-id, before the build", now == identity(d, program) + "\n", now)
            for name, more in (("inferasm-macemu", " (macOS, on the stand-in for its kernel)"), ("inferasm-macos", " (macOS)")):
                expect(f"{what}: {name}", in_bytes(f"{d}/{name}") == [now.strip().encode() + more.encode()],
                       in_bytes(f"{d}/{name}"))

        expect("make build-id in a copy", make("-s", "build-id") == make("-s", "build-id") and not os.path.exists(d + "/build"),
               make("-s", "build-id"))
        text = make("-j4", "inferasm")
        with open(linux, "rb") as f:
            whole = f.read()

        def same():
            if not os.path.exists(program):
                return False
            with open(program, "rb") as f:
                return f.read() == whole
        expect("the same sources elsewhere, with -j: the same program", same(), text)
        if not same():
            sys.exit(1)
        when = os.stat(program).st_mtime_ns
        text = make("-j4", "inferasm")
        expect("again: nothing is assembled or linked", not re.search(r"^(as|ld) ", text, re.M) and
               os.stat(program).st_mtime_ns == when, text)
        with open(d + "/src/util.s") as f:
            util = f.read()
        put("util.s", util + "# a comment\n")
        step("a comment")
        put("util.s", util + "\n.section .rodata\n.ascii \"T-VERSION was here\"\n")
        os.utime(d + "/src/util.s", (1, 1))              # older than its object
        step("a file with an older time")
        with open(program, "rb") as f:
            expect("a file with an older time: its code is in the program", b"T-VERSION was here" in f.read())
        put("util.s", util)
        make("-j4", "inferasm")
        expect("the old sources again: the old program", same())
        put("zzz.s", "")
        step("a file more")
        os.remove(d + "/src/zzz.s")
        step("the file gone")
        expect("and the old program", same())
        # an assembler that changes src/util.s while make runs, before it is read
        os.mkdir(d + "/as")
        with open(d + "/as/as", "w") as f:
            f.write(f'#!/bin/sh\ncase "$*" in *src/chat.s) echo "# changed" >> src/util.s;; esac\nexec {shutil.which("as")} "$@"\n')
        os.chmod(d + "/as/as", 0o755)
        put("zzz.s", "")
        env["PATH"], path = d + "/as:" + env["PATH"], env["PATH"]
        text = make("-j1", "inferasm")
        env["PATH"] = path
        expect("a source that changes while make runs: no program, and it is said",
               text.startswith("make: status") and "a source changed while make ran" in text and same(), text)
        os.remove(d + "/src/zzz.s")
        put("util.s", util)
        make("-j4", "inferasm")
        expect("then make again: the old program", same())
        os.mkdir(d + "/bin")
        for tool in ("sh", "cut", "cat", "echo", "mv", "mkdir", "wc", "as", "ld", "test", "size", "awk"):
            if shutil.which(tool):
                os.symlink(shutil.which(tool), f"{d}/bin/{tool}")
        env["PATH"], path = d + "/bin", env["PATH"]
        got = subprocess.run([shutil.which("make"), "build-id"], cwd=d, capture_output=True, text=True, env=env)
        expect("without sha256sum: no identity and an error", got.returncode != 0 and "no build identity" in got.stderr,
               got)
        env["PATH"] = path
    if faults:
        print(f"T-VERSION: {faults} of {checks} checks failed")
        sys.exit(1)
    print(f"T-VERSION: {checks} checks passed: build {want} in the three builds and in a copy of the sources, "
          "another one after every change")


if __name__ == "__main__":
    main()
