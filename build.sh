#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
[[ $(uname -sm) == "Linux x86_64" && $(mojo --version) == *"1.1.0.dev2026081105"* ]] ||
    { echo "The tiny runtime requires Linux x86-64 and Mojo 1.1.0.dev2026081105" >&2; exit 1; }
mkdir -p .build
mojo build --emit object -O3 main.mojo -o .build/mash.o
# Link the serial entry point without spinning up Mojo's AsyncRT pool.
objcopy --redefine-sym mash_entry=main \
        --redefine-sym KGEN_CompilerRT_AlignedAlloc=mash_alloc \
        --redefine-sym KGEN_CompilerRT_AlignedFree=free \
        --redefine-sym KGEN_CompilerRT_GetStackTrace=mash_trace \
        --redefine-sym KGEN_CompilerRT_fprintf=fprintf \
        .build/mash.o .build/serial.o
cc .build/serial.o -o mash
