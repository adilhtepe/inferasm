#!/usr/bin/env python3
"""T-WAKE: what src/zzwake.s asks for when experts or the private copy are not in memory (D111).

usage: wake_check.py <directory of the engine's objects>

tests/wake_driver.s calls wake_ffn for two blocks of a small model whose expert stacks lie in a
file this check writes, with the file in memory or not.  Checked by the pages of the file that
were in memory at one of the driver's looks (mincore, ten a second: a busy system takes pages
back), by what the helpers noted, and by the registers that wake_ffn has to keep.  A file system
without a page cache of its own (tmpfs, ZFS) cannot show it: there the check says so and passes.
qemu does not pass the advice (madvise, MADV_WILLNEED) on to the kernel: under it the pages
counted are those the port asks for.  With the model, by hand: tests/wake_live.py.
"""
import ctypes
import mmap
import os
import re
import struct
import subprocess
import sys
import tempfile

import objtools

PAGES = 40 * 3 * 256
BLOCK = 3 * 256
MOST = PAGES * 95 // 100


def asked_for(calls):
    """Pages of the file that the calls qemu writes down (QEMU_STRACE) ask for."""
    at = int(re.search(r"mmap\([^,]*,%d,.* = (0x[0-9a-f]+)" % (PAGES * 4096), calls).group(1), 16) >> 12
    pages = set()
    for start, size in re.findall(r"madvise\((0x[0-9a-f]+),(\d+),MADV_WILLNEED\) = 0", calls):
        first = int(start, 16) >> 12
        pages.update(range(first, first + (int(size) + 4095 >> 12)))
    return len(pages & set(range(at, at + PAGES)))


def main():
    objects = sys.argv[1]
    file = os.path.join(objects, "wake.bin")    # (on the disk of the build; the driver elsewhere: other
    scratch = tempfile.TemporaryDirectory()     # checks link every object of that directory)
    driver = os.path.join(scratch.name, "wake_driver")
    here = os.path.dirname(os.path.abspath(__file__))
    sh = objtools.tools(objects)
    sh("as", "--64", "-I", os.path.join(here, "..", "src"), "-o", driver + ".o", os.path.join(here, "wake_driver.s"))
    sh("ld", "-static", "-o", driver, driver + ".o", os.path.join(objects, "zzwake.o"))
    emulated = objtools.emulated(objects)
    env = {**os.environ, "QEMU_STRACE": "1"} if emulated else None
    fails = cases = 0
    fd = os.open(file, os.O_RDWR | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        for _ in range(PAGES // 256):
            os.write(fd, os.urandom(1 << 20))

        def drop():
            os.fsync(fd)
            os.posix_fadvise(fd, 0, 0, os.POSIX_FADV_DONTNEED)

        def run(copy, first, room):
            drop()
            r = subprocess.run([driver, file, copy, first, room], capture_output=True, timeout=60, env=env)
            if r.returncode:
                return (r.returncode,)
            got = struct.unpack("<5Q", r.stdout)
            return (*got[:4], asked_for(r.stderr.decode(errors="replace"))) if emulated else got

        # can this file system show it?
        drop()
        libc = ctypes.CDLL(None, use_errno=True)
        libc.mincore.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_char_p]
        m = mmap.mmap(fd, PAGES * 4096)
        at = ctypes.addressof(ctypes.c_char.from_buffer(m))
        vec = ctypes.create_string_buffer(PAGES)
        libc.mincore(at, PAGES * 4096, vec)
        before = sum(b & 1 for b in vec.raw)
        m.madvise(mmap.MADV_WILLNEED, 0, 64 << 10)
        subprocess.run(["sleep", "0.3"])
        libc.mincore(at, PAGES * 4096, vec)
        if before or not sum(b & 1 for b in vec.raw):
            print("T-WAKE: not run: the file system of the build directory does not show its pages to mincore")
            return 0
        # name, arguments, then: helper of the copy, of the stacks, exp_ahead at least, pages after (least, most);
        # a system short of memory may leave out a few of the pages it is asked for
        for name, args, copy, stacks, asked, least, most in (
                ("all in memory but the stacks", "101", False, True, 1, MOST, PAGES),
                ("the first block in memory, the rest not", "111", False, True, 1, MOST, PAGES),
                ("the private copy too is gone", "001", True, True, 1, MOST, PAGES),
                ("the private copy and all blocks but the first", "011", True, True, 1, MOST, PAGES),
                ("no room for the stacks", "110", False, True, 1, 0, 2 * BLOCK)):
            cases += 1
            got = run(*args)
            ok = len(got) == 5 and bool(got[0]) == copy and bool(got[1]) == stacks and got[2] >= asked and least <= got[4] <= most
            if not ok:
                fails += 1
                print(f"T-WAKE: {name}: {got}")
        # everything in memory: nothing is asked for
        cases += 1
        for off in range(0, PAGES * 4096, 4096):
            m[off]
        r = subprocess.run([driver, file, "1", "1", "1"], capture_output=True, timeout=60)
        got = struct.unpack("<5Q", r.stdout) if r.returncode == 0 else (r.returncode,)
        if got[:3] != (0, 0, 0):
            fails += 1
            print(f"T-WAKE: everything in memory: {got}")
    finally:
        os.close(fd)
        os.unlink(file)
    print(f"T-WAKE: {cases} states of the memory, {fails} failures")
    return fails > 0


sys.exit(main())
