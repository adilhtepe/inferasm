#!/usr/bin/env python3
"""T-DAY: the dates in the prompts of the chat templates (dc_today in src/zzchat.s, and strftime_now of the
interpreter, jj_date in src/zzzjwalk.s), on every day from
1970-01-02 to 2200-12-31, against Python's calendar (D136).

usage: day_check.py <directory of the engine's objects>

The checks of the prompts (T-DNCHAT) have the day they run on alone.  tests/day_driver.s calls the
routine for the others, in a program linked with the engine's objects.
"""
import datetime
import os
import subprocess
import sys
import tempfile
from pathlib import Path

import objtools

HERE = Path(__file__).resolve().parent
FIRST = datetime.date(1970, 1, 1)
DAYS = (datetime.date(2201, 1, 1) - FIRST).days
MONTHS = "January February March April May June July August September October November December".split()


def forms(day):
    time = datetime.datetime.combine(day, datetime.time()) + datetime.timedelta(seconds=(day - FIRST).days * 977 % 86400)
    names = "Monday Tuesday Wednesday Thursday Friday Saturday Sunday".split()[day.weekday()]
    month, before = MONTHS[day.month - 1], day - datetime.timedelta(1)
    return (f"{day.day:02d} {month[:3]} {day.year}", f"{month} {day.day:02d}, {day.year}", f"{day.day:02d} {month} {day.year}",
            day.isoformat(), before.isoformat(),
            f"{day.isoformat()} {month[:3]} {month} {names[:3]} {names} {(day.weekday() + 1) % 7} {time:%H:%M:%S} %")


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    objects = Path(sys.argv[1])
    sh = objtools.tools(objects)
    with tempfile.TemporaryDirectory() as tmp:
        driver, program = os.path.join(tmp, "day_driver.o"), os.path.join(tmp, "day")
        sh("as", "--64", "-I", HERE.parent / "src", "--defsym", f"DAYS={DAYS}", "-o", driver, HERE / "day_driver.s")
        sh("ld", "-static", "-e", "day_start", "-o", program, *sorted(objects.glob("*.o")), driver)
        r = subprocess.run([program], capture_output=True, timeout=300)
    got = r.stdout.decode(errors="replace").splitlines()
    want = [(n, w) for n in range(1, DAYS) for w in forms(FIRST + datetime.timedelta(n))]
    wrong = [(FIRST + datetime.timedelta(n), w, g) for (n, w), g in zip(want, got) if w != g]
    for day, w, g in wrong[:20]:
        print(f"T-DAY: {day}: {g!r}, not {w!r}")
    if r.returncode or len(got) != len(want):
        sys.exit(f"T-DAY: status {r.returncode}, {len(got)} lines, not {len(want)}")
    print(f"T-DAY: {len(want)} dates of {DAYS - 1} days, {len(wrong)} wrong")
    return len(wrong) > 0


sys.exit(main())
