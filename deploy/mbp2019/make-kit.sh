#!/bin/bash
# Puts the kit for the Mac together, on x86-64 Linux, from the repository's root:
#
#     make inferasm-macos
#     deploy/mbp2019/build-llama.sh /some/new/folder
#     deploy/mbp2019/make-kit.sh /some/new/folder/out/bin <output folder>
#
# Writes <output folder>/inferasm-mac-kit.tar.gz.
set -eu
PYTHON=https://github.com/astral-sh/python-build-standalone/releases/download/20241219/cpython-3.11.11+20241219-x86_64-apple-darwin-install_only_stripped.tar.gz
# The build of 2024-12-19 is the last for macOS 10.9 and later; from 2025-01-06 on they ask for 10.15.
PYTHON_SUM=d33b1ee09b2a9fe692cbc6e3ed0fbadb23c430233ce92e2954522c5594c6b274

[ $# = 2 ] || { echo "usage: make-kit.sh <folder of llama-server> <output folder>" >&2; exit 2; }
from=$(cd "$1" && pwd); mkdir -p "$2"; out=$(cd "$2" && pwd)
src=$(cd "$(dirname "$0")" && pwd); root=$(cd "$src/../.." && pwd)
kit=$out/inferasm-mac-kit
[ ! -e "$kit" ] || { echo "$kit exists" >&2; exit 1; }
mkdir -p "$kit/bin"
cp "$src"/{install.sh,fetch.py,chat_check.py,webui.py,re2.py,webui.lock,models.txt,README.md} "$kit/"
cp "$root/inferasm-macos" "$kit/bin/inferasm"
cp "$from/llama-server" "$kit/bin/"
! grep -n "@[A-Z_]*@" "$kit"/*.* >&2 || { echo "a placeholder is left" >&2; exit 1; }
[ -f "$out/python.tar.gz" ] || curl -sfL -o "$out/python.tar.gz" "$PYTHON"
echo "$PYTHON_SUM  $out/python.tar.gz" | sha256sum -c --quiet
cp "$out/python.tar.gz" "$kit/python.tar.gz"
for f in inferasm llama-server; do
    [ "$(head -c 4 "$kit/bin/$f" | od -An -tx1 | tr -d ' ')" = cffaedfe ] || { echo "$f is no 64-bit Mach-O file" >&2; exit 1; }
done
chmod 755 "$kit/install.sh" "$kit"/bin/*
(cd "$kit" && find . -type f ! -name SHA256SUMS | LC_ALL=C sort | xargs sha256sum > SHA256SUMS)
tar -C "$out" --owner=0 --group=0 --sort=name -czf "$out/inferasm-mac-kit.tar.gz" inferasm-mac-kit
ls -l "$out/inferasm-mac-kit.tar.gz"
