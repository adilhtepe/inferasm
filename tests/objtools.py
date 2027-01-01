"""The assembler's tools for the checks that link the objects of a build with a part of their
own in assembly (tests/*_driver.s, tests/serve_stub.s): those of the machine, and for the
objects of the AArch64 port (build/a64) the ones of that target.

    sh = objtools.tools(objects)
    sh("as", "--64", "-I", "src", "--defsym", "N=3", "-o", out, "tests/hc_driver.s")
    sh("ld", "-static", "-o", program, ...)

For the port the x86-64 source of the driver goes through tools/a64/port.py --driver first, and
where the machine is no AArch64 one the program is a script that starts qemu-aarch64-static.
"""
import os
import platform
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
AARCH64 = 183                           # e_machine


def machine(objects):
    for o in sorted(Path(objects).glob("*.o")):
        with open(o, "rb") as f:
            return int.from_bytes(f.read(20)[18:20], "little")
    sys.exit(f"{objects}: no objects")


def emulated(objects):
    return machine(objects) == AARCH64 and platform.machine() != "aarch64"


def tools(objects):
    port = machine(objects) == AARCH64
    native = platform.machine() == "aarch64"
    prefix = "aarch64-linux-gnu-" if port and not native else ""

    def sh(*command, **more):
        command = [str(c) for c in command]
        if command[0] == "as" and not port and os.environ.get("BATCH") == "256":     # as the Makefile assembles the objects
            command[1:1] = ["--defsym", "BATCH_256=1"]
        if port and command[0] == "as":
            out, source = Path(command[command.index("-o") + 1]), command[-1]
            names = [command[i + 1] for i, c in enumerate(command) if c == "--defsym"]
            made = out.with_suffix(".s")
            subprocess.run([sys.executable, ROOT / "tools" / "a64" / "port.py", "--driver", source, made, *names], check=True)
            command = ["as", "-march=armv8.2-a+dotprod", "-I", ROOT / "a64", "-I", ROOT / "src",
                       *(w for n in names for w in ("--defsym", n)), "-o", out, made]
        run = None
        if port and not native and command[0] == "ld":
            at = command.index("-o") + 1
            run, command[at] = Path(command[at]), command[at] + ".elf"
        if port and command[0] == "ld" and not any(c.endswith("page.o") for c in command):
            command.append(str(Path(objects) / "page.o"))       # (what a64/page.s says)
        done = subprocess.run([prefix + command[0], *command[1:]], check=True, **more)
        if run:
            run.write_text(f'#!/bin/sh\nexec qemu-aarch64-static "{run.resolve()}.elf" "$@"\n')
            run.chmod(0o755)
        return done
    return sh
