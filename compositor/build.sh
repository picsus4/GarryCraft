#!/bin/sh
# Compile le compositeur GarryCraft (add-on ReShade 64 bits pour Garry's Mod) depuis Linux,
# avec clang + lld, sans bibliothèque C ni Visual Studio.
#
# Dépendances (dans $DEPS) :
#   sysroot/include : en-têtes Windows de mingw-w64 (_mingw.h généré depuis _mingw.h.in)
#   sysroot/lib     : libkernel32.a, générée par llvm-dlltool depuis kernel32.def de mingw-w64-crt
#   shim/           : cstdint, cstddef, cfloat, charconv, Windows.h minimaux
#   reshade/include : API add-on de ReShade 6.8.0 (même version que le ReShade installé)
set -e
DEPS=${DEPS:-/home/claude/deps}
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${OUT:-$HERE/build}
mkdir -p "$OUT"
FLAGS="--target=x86_64-w64-windows-gnu -std=c++17 -O2 -fno-exceptions -fno-rtti -fno-threadsafe-statics
  -nostdinc -nostdinc++ -isystem /usr/lib/llvm-18/lib/clang/18/include -isystem $DEPS/shim
  -isystem $DEPS/sysroot/include -I$DEPS/reshade/include
  -D_WIN32_WINNT=0x0A00 -DNOMINMAX -DWIN32_LEAN_AND_MEAN -Wno-unknown-attributes"
clang++ $FLAGS -c "$HERE/src/compositor.cpp" -o "$OUT/compositor.o"
clang --target=x86_64-w64-windows-gnu -c "$HERE/src/chkstk.S" -o "$OUT/chkstk.o"
clang --target=x86_64-w64-windows-gnu -shared -nostdlib -fuse-ld=lld -Wl,-e,DllMain \
  "$OUT/compositor.o" "$OUT/chkstk.o" -L"$DEPS/sysroot/lib" -lkernel32 \
  -o "$OUT/GarryCraft.addon64"
echo "OK : $OUT/GarryCraft.addon64"
