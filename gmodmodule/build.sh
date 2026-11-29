#!/bin/sh
# Compile le module binaire GarryCraft pour Garry's Mod 64 bits (même chaîne que le compositeur).
set -e
DEPS=${DEPS:-/home/claude/deps}
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${OUT:-$HERE/build}
mkdir -p "$OUT"
FLAGS="--target=x86_64-w64-windows-gnu -std=c++17 -O2 -fno-exceptions -fno-rtti -fno-threadsafe-statics
  -nostdinc -nostdinc++ -isystem /usr/lib/llvm-18/lib/clang/18/include -isystem $DEPS/shim
  -isystem $DEPS/sysroot/include -D_WIN32_WINNT=0x0A00 -DNOMINMAX -DWIN32_LEAN_AND_MEAN -fno-builtin"
clang++ $FLAGS -c "$HERE/src/gm_garrycraft.cpp" -o "$OUT/gm_garrycraft.o"
clang --target=x86_64-w64-windows-gnu -c "$HERE/../compositor/src/chkstk.S" -o "$OUT/chkstk.o"
clang --target=x86_64-w64-windows-gnu -shared -nostdlib -fuse-ld=lld -Wl,-e,DllMain \
  "$OUT/gm_garrycraft.o" "$OUT/chkstk.o" -L"$DEPS/sysroot/lib" -lkernel32 \
  -o "$OUT/gmcl_garrycraft_win64.dll"
cp "$OUT/gmcl_garrycraft_win64.dll" "$OUT/gmsv_garrycraft_win64.dll"
echo "OK : $OUT/gmcl_garrycraft_win64.dll"
