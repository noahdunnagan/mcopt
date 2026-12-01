#!/bin/sh
# tools/backend_ab.sh — builds the native backend and runs the pixel-parity test for both paths.
set -e
CD=$(cd "$(dirname "$0")/.." && pwd)
N="$CD/metal/src/main/native"
OUT=${TMPDIR:-/tmp}/backend_ab
mkdir -p "$OUT"
CF="clang -fno-objc-arc -O2 -arch arm64 -mmacosx-version-min=26.0 -Wall -I$N"
FRAMEWORKS="-framework CoreGraphics -framework CoreVideo -framework Foundation -framework Metal -framework QuartzCore"
$CF -dynamiclib -install_name @rpath/libmcmetal_ab.dylib $FRAMEWORKS -o "$OUT/libmcmetal_ab.dylib" \
	"$N/mcmetal.m" "$N/mclod.m" "$N/lodseam.m" "$N/lodmesh.c" "$N/lodnoise.c" "$N/rec.m" "$N/mcown.m" "$N/mccap.m" 2>/dev/null
$CF "$CD/tools/backend_ab.m" "$OUT/libmcmetal_ab.dylib" $FRAMEWORKS -o "$OUT/backend_ab"
DYLD_LIBRARY_PATH="$OUT" "$OUT/backend_ab" classic | grep -v '^\[mcopt' | sed -E 's/^classic: //' > "$OUT/classic.txt"
DYLD_LIBRARY_PATH="$OUT" "$OUT/backend_ab" m4 | grep -v '^\[mcopt' | sed -E 's/^m4: //' > "$OUT/m4.txt"
echo "classic: $(cat "$OUT/classic.txt")"
echo "m4:      $(cat "$OUT/m4.txt")"
A=$(cat "$OUT/classic.txt")
B=$(cat "$OUT/m4.txt")
if [ "$A" = "$B" ]; then echo "PARIDADE: sim"; else echo "PARIDADE: NAO"; exit 1; fi
