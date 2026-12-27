#!/bin/bash
# Builds llama-server for macOS 10.14 (Intel, AVX2 and FMA) on x86-64
# Linux, for make-kit.sh.  Needs cmake, ninja, git, curl and about 2 GB; no Mac and no SDK.
#
#     build-llama.sh <new folder>     the program is <folder>/out/bin/llama-server
#
# zig brings a C++ library that is linked in and still supports 10.14: that of zig 0.14
# and 0.16 does, that of 0.17 calls aligned_alloc, which 10.14 does not have.  The upstream
# releases have no Intel Mac program any more, and their last ones asked for macOS 13.3.
set -eu
ZIG=0.14.1
ZIG_SUM=24aeeec8af16c381934a6cd7d95c807a8cb2cf7df9fa40d359aa884195c4716c
LLAMA=v1.2.0
LLAMA_COMMIT=7b923e60af99239b876f33c192b736623ab573cf

[ $# = 1 ] || { echo "usage: build-llama.sh <new folder>" >&2; exit 2; }
mkdir "$1"; cd "$1"; here=$PWD
curl -sfLO "https://ziglang.org/download/$ZIG/zig-x86_64-linux-$ZIG.tar.xz"
echo "$ZIG_SUM  zig-x86_64-linux-$ZIG.tar.xz" | sha256sum -c --quiet
tar xf "zig-x86_64-linux-$ZIG.tar.xz"
git clone -q --depth 1 --branch "$LLAMA" https://github.com/ggml-org/llama.cpp
[ "$(git -C llama.cpp rev-parse HEAD)" = "$LLAMA_COMMIT" ] || { echo "$LLAMA is another commit now" >&2; exit 1; }

mkdir tc
for t in cc c++; do
    printf '#!/bin/sh\nexec %s/zig-x86_64-linux-%s/zig %s -target x86_64-macos.10.14 -mcpu=haswell "$@"\n' "$here" "$ZIG" "$t" > "tc/$t"
done
for t in ar ranlib; do printf '#!/bin/sh\nexec %s/zig-x86_64-linux-%s/zig %s "$@"\n' "$here" "$ZIG" "$t" > "tc/$t"; done
printf '#!/bin/sh\nexit 0\n' > tc/install_name_tool     # cmake asks for one; a static build has no use for it
chmod +x tc/*
cat > tc/mac.cmake <<CMAKE
set(CMAKE_SYSTEM_NAME Darwin)
set(CMAKE_SYSTEM_PROCESSOR x86_64)
set(CMAKE_OSX_DEPLOYMENT_TARGET "" CACHE STRING "" FORCE)
set(CMAKE_OSX_SYSROOT "" CACHE STRING "" FORCE)
set(CMAKE_C_COMPILER $here/tc/cc)
set(CMAKE_CXX_COMPILER $here/tc/c++)
set(CMAKE_AR $here/tc/ar)
set(CMAKE_RANLIB $here/tc/ranlib)
set(CMAKE_C_COMPILER_WORKS 1)
set(CMAKE_CXX_COMPILER_WORKS 1)
set(CMAKE_INSTALL_NAME_TOOL $here/tc/install_name_tool)
CMAKE
export ZIG_GLOBAL_CACHE_DIR=$here/cache ZIG_LOCAL_CACHE_DIR=$here/cache
# Each extension by name: a cross build does not look at the processor and leaves them off.
cmake -S llama.cpp -B out -G Ninja -DCMAKE_TOOLCHAIN_FILE="$here/tc/mac.cmake" -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=OFF -DGGML_NATIVE=OFF -DGGML_AVX=ON -DGGML_AVX2=ON -DGGML_FMA=ON -DGGML_F16C=ON -DGGML_BMI2=ON \
    -DGGML_METAL=OFF -DGGML_ACCELERATE=OFF -DGGML_BLAS=OFF -DGGML_OPENMP=OFF -DLLAMA_OPENSSL=OFF \
    -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_APP=OFF -DLLAMA_BUILD_IS_DEV=OFF
nice ninja -C out llama-server
