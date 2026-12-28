#!/bin/bash
# Runs install.sh on x86-64 Linux, with stand-ins for the commands of macOS and with the
# Linux builds of the same programs: everything but the Mac itself.
#
#     try.sh <bash 3.2> <folder> prepare <llama bin folder> <inferasm> <Python for Linux .tar.gz>
#     try.sh <bash 3.2> <folder> <arguments of install.sh>            from the kit
#     try.sh <bash 3.2> <folder> q4mac <arguments>                    the installed script
#
# <folder>/home is the home folder (the installed folder is q4asm-mac, the name of before
# D107, which stays).  Models put into <folder>/home/q4asm-mac/models before,
# whole or in part (.part), are checked and gone on with.  FAKE_* change what the machine
# says of itself.
set -eu
[ $# -ge 2 ] || { sed -n '2,12p' "$0" >&2; exit 2; }
sh32=$1; top=$2; shift 2
mkdir -p "$top/home" "$top/bin"; top=$(cd "$top" && pwd)
src=$(cd "$(dirname "$0")" && pwd)

if [ "${1:-}" = prepare ]; then
    kit=$top/kit; mkdir -p "$kit/bin"
    cp "$src"/{install.sh,fetch.py,chat_check.py,webui.py,re2.py,webui.lock,models.txt,README.md} "$kit/"
    cp "$2/llama-server" "$kit/bin/"; cp "$3" "$kit/bin/inferasm"; cp "$4" "$kit/python.tar.gz"
    (cd "$kit" && find . -type f ! -name SHA256SUMS | sort | xargs sha256sum > SHA256SUMS)
    cat > "$top/bin/uname" <<'X'
#!/bin/sh
case $1 in -m) echo "${FAKE_MACHINE:-x86_64}" ;; *) echo "${FAKE_SYSTEM:-Darwin}" ;; esac
X
    cat > "$top/bin/sw_vers" <<'X'
#!/bin/sh
echo "${FAKE_MACOS:-10.14.6}"
X
    cat > "$top/bin/sysctl" <<'X'
#!/bin/sh
case $2 in
    hw.optional.avx2_0) echo "${FAKE_AVX2:-1}" ;; hw.optional.fma) echo 1 ;;
    hw.memsize) echo "${FAKE_MEMORY:-8589934592}" ;; hw.physicalcpu) echo 4 ;; hw.logicalcpu) echo 8 ;;
    machdep.cpu.brand_string) echo "stand-in" ;; *) exit 1 ;;
esac
X
    for c in xattr caffeinate; do printf '#!/bin/sh\nexit 0\n' > "$top/bin/$c"; done
    cat > "$top/bin/open" <<'X'
#!/bin/sh
echo "open $*" >> "$TRY_TOP/opened"
X
    cat > "$top/bin/defaults" <<'X'
#!/bin/sh
cat "$(dirname "$2")/version"
X
    cat > "$top/bin/hdiutil" <<'X'
#!/bin/sh
# attach -quiet -nobrowse -readonly -mountpoint <folder> <image>
[ "$1" = attach ] && { mkdir -p "$6/Firefox.app/Contents"; echo 115.47.0 > "$6/Firefox.app/Contents/version"; exit 0; }
rm -r "${3:?}/Firefox.app"
X
    printf '#!/bin/sh\nexec cp -R "$1" "$2"\n' > "$top/bin/ditto"
    # launchd: one process group for each agent, its number in agents/<label>.
    cat > "$top/bin/launchctl" <<'X'
#!/usr/bin/env python3
import os, plistlib, signal, subprocess, sys, time
d = os.path.join(os.environ["TRY_TOP"], "agents"); os.makedirs(d, exist_ok=True)
def pid(label):
    try: p = int(open(os.path.join(d, label)).read())
    except OSError: return None
    return p
c, a = sys.argv[1], sys.argv[2:]
label = a[0].split("/")[-1]
if c == "print": sys.exit(0 if pid(label) else 113)
if c == "bootstrap":
    p = plistlib.load(open(a[1], "rb"))
    if pid(p["Label"]): sys.exit(5)
    args = [os.environ["TRY_BASH"] if x == "/bin/bash" else x for x in p["ProgramArguments"]]
    env = {"HOME": os.environ["HOME"], "PATH": os.environ["PATH"], "TRY_TOP": os.environ["TRY_TOP"], **p.get("EnvironmentVariables", {})}
    q = subprocess.Popen(["nice", "-n", "19"] + args, env=env, cwd="/", start_new_session=True,
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    open(os.path.join(d, p["Label"]), "w").write(str(q.pid))
if c == "bootout":
    p = pid(label)
    if not p: sys.exit(113)
    try:
        os.killpg(p, signal.SIGTERM)
        for _ in range(100):
            os.killpg(p, 0); time.sleep(0.1)
        os.killpg(p, signal.SIGKILL)
    except ProcessLookupError: pass
    os.remove(os.path.join(d, label))
X
    chmod +x "$top"/bin/*
    exit 0
fi

export HOME=$top/home TRY_TOP=$top TRY_BASH=$sh32 PATH=$top/bin:/usr/bin:/bin
if [ "${1:-}" = q4mac ]; then shift; exec "$sh32" "$HOME/q4asm-mac/q4mac" "$@"; fi
exec "$sh32" "$top/kit/install.sh" "$@"
