"""Download one file, go on where an earlier try stopped, and check it.

    python3 -I fetch.py <url> <bytes> <sha256> <destination>

The file has its name only when its size and checksum are right; until then it is
<destination>.part.  <destination>.ok holds the checksum, so that a second run does not
read the whole file again.  Uses the authorities that come with pip, not the system's.
"""
import errno
import hashlib
import os
import ssl
import sys
import time
import urllib.error
import urllib.request

from pip._vendor import certifi

BLOCK = 1 << 20
TRIES = 30          # in a row without a byte


def length(path):
    return os.path.getsize(path) if os.path.exists(path) else 0


def digest(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            b = f.read(8 * BLOCK)
            if not b:
                return h.hexdigest()
            h.update(b)


def progress(have, size, start, since):
    rate = (have - start) / max(time.time() - since, 0.001)
    left = (size - have) / rate / 60 if rate > 0 else 0
    sys.stderr.write("\r   %6.0f of %.0f MB, %5.1f MB/s, %3d min left  " % (have / 1e6, size / 1e6, rate / 1e6, left))
    sys.stderr.flush()


def fetch(url, size, part, context):
    """One connection.  True when the file has its size."""
    have = length(part)
    if have > size:
        os.remove(part)
        have = 0
    if have == size:
        return True
    request = urllib.request.Request(url, headers={"Range": "bytes=%d-" % have, "User-Agent": "inferasm-mac-kit"})
    with urllib.request.urlopen(request, timeout=60, context=context) as r:
        if r.status == 206:
            if not r.headers.get("Content-Range", "").startswith("bytes %d-" % have):
                raise OSError("the server sent another part of the file")
        else:
            have = 0        # the server does not send parts: from the start
        start, since, shown = have, time.time(), 0
        with open(part, "ab" if have else "wb") as f:
            while have < size:
                b = r.read(min(BLOCK, size - have))
                if not b:
                    break
                f.write(b)
                have += len(b)
                if time.time() - shown > 1 or have == size:
                    shown = time.time()
                    progress(have, size, start, since)
    sys.stderr.write("\n")
    return have == size


def download(url, size, part, context):
    """Connection after connection.  True when the file has its size."""
    idle = 0
    while True:
        before = length(part)
        try:
            if fetch(url, size, part, context):
                return True
            why = "the connection ended early"
        except urllib.error.HTTPError as e:
            why = "the server answers %d" % e.code
            if e.code in (401, 403, 404, 410):
                print("   %s for %s" % (why, url), file=sys.stderr)
                return False
        except OSError as e:
            why = str(e)
            if e.errno == errno.ENOSPC:
                print("\n   the disk is full", file=sys.stderr)
                return False
        except Exception as e:      # http.client's: a connection cut in the middle of an answer
            why = "%s: %s" % (type(e).__name__, e)
        idle = 0 if length(part) > before else idle + 1
        if idle >= TRIES:
            print("\n   given up: %s; run the command again to go on" % why, file=sys.stderr)
            return False
        print("\n   %s; trying again" % why, file=sys.stderr)
        time.sleep(min(2 * idle + 1, 30))


def main():
    url, size, want, dest = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
    ok, part = dest + ".ok", dest + ".part"
    if length(dest) == size:
        if os.path.exists(ok) and open(ok).read().strip() == want:
            print("   here and checked")
            return 0
        os.replace(dest, part)
    context = ssl.create_default_context(cafile=certifi.where())
    for attempt in (1, 2):          # a file with a wrong checksum is downloaded once more
        if not download(url, size, part, context):
            return 1
        print("   checking")
        if digest(part) == want:
            os.replace(part, dest)
            with open(ok, "w") as f:
                f.write(want + "\n")
            return 0
        print("   the checksum is wrong", file=sys.stderr)
        os.remove(part)
    return 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print("\n   stopped; run the command again to go on", file=sys.stderr)
        sys.exit(130)
