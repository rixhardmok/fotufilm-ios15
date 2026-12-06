#!/usr/bin/env bash
# 自动验收 iOS 15 (arm64) 纯 CPU AOT 静态库与头文件产物。
set -euo pipefail
cd "$(cd "$(dirname "$0")" && pwd -P)/.."

STAGE_DIR="${1:-build/ios15-arm64-cpu-artifact}"
MAX_MINOS="${IOS_DEPLOYMENT_TARGET:-15.0}"

[[ -d "$STAGE_DIR" ]] || { echo "error: stage dir not found: $STAGE_DIR" >&2; exit 1; }
COMBINED_LIB="$STAGE_DIR/lib/libfotufilm_ios15_cpu_aot.a"
[[ -f "$COMBINED_LIB" ]] || { echo "error: missing combined static library: $COMBINED_LIB" >&2; exit 1; }

echo "============================================================"
echo "1. Artifact File List & Sizes"
echo "============================================================"
ls -lh "$STAGE_DIR/lib/"
echo "--- kernels (*.a) ---"
ls -lh "$STAGE_DIR/kernels/"*.a
echo "--- include (*.h / modulemap) ---"
ls -lh "$STAGE_DIR/include/"
if [[ -d "$STAGE_DIR/xcframework" ]]; then
  echo "--- xcframework ---"
  find "$STAGE_DIR/xcframework" -maxdepth 4 -exec ls -ldh {} +
fi
STOCK_COUNT="$(find "$STAGE_DIR/resources/Stocks" -maxdepth 1 -type f -name '*.json' | wc -l | tr -d ' ')"
echo "--- film profiles ---"
echo "Stocks JSON count: $STOCK_COUNT"
if (( STOCK_COUNT < 47 )); then
  echo "error: expected at least 47 film stock JSON files, found $STOCK_COUNT" >&2
  exit 1
fi
echo "--- total size ---"
du -sh "$STAGE_DIR" "$STAGE_DIR/lib" "$STAGE_DIR/kernels" "$STAGE_DIR/include" "$STAGE_DIR/resources"

echo "============================================================"
echo "2. Architecture Verification (lipo -info)"
echo "============================================================"
check_arm64_only() {
  local archive="$1"
  local info archs
  info="$(xcrun lipo -info "$archive")"
  echo "  $info"
  archs="$(xcrun lipo -archs "$archive")"
  if [[ "$archs" != "arm64" ]]; then
    echo "error: expected strictly arm64 in $archive, got '$archs'" >&2
    exit 1
  fi
}

check_arm64_only "$COMBINED_LIB"
for lib in "$STAGE_DIR/kernels"/*.a; do
  check_arm64_only "$lib"
done
if [[ -f "$STAGE_DIR/xcframework/FotufilmIOS15CpuAOT.xcframework/ios-arm64/libfotufilm_ios15_cpu_aot.a" ]]; then
  check_arm64_only "$STAGE_DIR/xcframework/FotufilmIOS15CpuAOT.xcframework/ios-arm64/libfotufilm_ios15_cpu_aot.a"
fi

echo "============================================================"
echo "3. Object File Platform & minos Check (vtool / otool)"
echo "============================================================"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/fotufilm-ios15-verify.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

ABS_STAGE_DIR="$(cd "$STAGE_DIR" && pwd -P)"
mkdir -p "$TMP_DIR/combined" "$TMP_DIR/develop" "$TMP_DIR/print"
(cd "$TMP_DIR/combined" && xcrun ar x "$ABS_STAGE_DIR/lib/libfotufilm_ios15_cpu_aot.a")
(cd "$TMP_DIR/develop" && xcrun ar x "$ABS_STAGE_DIR/kernels/fotufilm_halide_ios_cpu_develop.a")
(cd "$TMP_DIR/print" && xcrun ar x "$ABS_STAGE_DIR/kernels/fotufilm_halide_ios_cpu_print.a")

echo "--- Sample vtool -show-build & otool -l on fotufilm_ios_cpu_shim.o ---"
if [[ -f "$TMP_DIR/combined/fotufilm_ios_cpu_shim.o" ]]; then
  xcrun vtool -show-build "$TMP_DIR/combined/fotufilm_ios_cpu_shim.o" || true
  xcrun otool -l "$TMP_DIR/combined/fotufilm_ios_cpu_shim.o" | grep -E -A 4 'LC_BUILD_VERSION|LC_VERSION_MIN' || true
fi

echo "--- Sample vtool -show-build & otool -l on Halide kernel object ---"
KERNEL_SAMPLE="$(find "$TMP_DIR/print" -maxdepth 1 -type f -name '*.o' | head -n 1)"
echo "Sample kernel object: $(basename "$KERNEL_SAMPLE")"
xcrun vtool -show-build "$KERNEL_SAMPLE" || true
xcrun otool -l "$KERNEL_SAMPLE" | grep -E -A 4 'LC_BUILD_VERSION|LC_VERSION_MIN' || true

echo "--- Sample vtool -show-build & otool -l on Halide runtime object ---"
RUNTIME_SAMPLE="$(find "$TMP_DIR/develop" -maxdepth 1 -type f -name '*runtime*.o' | head -n 1 || true)"
if [[ -z "$RUNTIME_SAMPLE" ]]; then
  RUNTIME_SAMPLE="$(find "$TMP_DIR/develop" -maxdepth 1 -type f -name '*.o' | sort | head -n 1)"
fi
echo "Sample runtime object: $(basename "$RUNTIME_SAMPLE")"
xcrun vtool -show-build "$RUNTIME_SAMPLE" || true
xcrun otool -l "$RUNTIME_SAMPLE" | grep -E -A 4 'LC_BUILD_VERSION|LC_VERSION_MIN' || true

python3 - "$TMP_DIR/combined" "$MAX_MINOS" "${STRICT_OBJECT_BUILD_VERSION:-0}" <<'PY'
import pathlib
import re
import subprocess
import sys

obj_dir = pathlib.Path(sys.argv[1])
max_minos = tuple(int(p) for p in sys.argv[2].split("."))
strict_obj = sys.argv[3] == "1"

objects = sorted(obj_dir.glob("*.o"))
if not objects:
    raise SystemExit("error: no object files extracted from combined archive")

def parse_ver(s: str) -> tuple[int, ...]:
    return tuple(int(p) for p in s.strip().split("."))

checked = 0
with_build_ver = 0
without_build_ver = 0

for obj in objects:
    archs = subprocess.check_output(["xcrun", "lipo", "-archs", str(obj)], text=True).strip()
    if archs != "arm64":
        raise SystemExit(f"error: object {obj.name} has non-arm64 arch: {archs}")

    otool_out = subprocess.check_output(["xcrun", "otool", "-l", str(obj)], text=True)
    vtool_out = subprocess.run(["xcrun", "vtool", "-show-build", str(obj)],
                               capture_output=True, text=True).stdout

    if "LC_VERSION_MIN_MACOSX" in otool_out or "platform MACOS" in vtool_out or "IOSSIMULATOR" in vtool_out:
        raise SystemExit(f"error: object {obj.name} targets macOS or iOS Simulator:\n{vtool_out}\n{otool_out}")

    if "LC_BUILD_VERSION" in otool_out:
        with_build_ver += 1
        plat = re.search(r"platform\s+(\S+)", vtool_out)
        minos = re.search(r"minos\s+([0-9]+(?:\.[0-9]+)*)", vtool_out)
        if not plat or plat.group(1) != "IOS":
            raise SystemExit(f"error: object {obj.name} platform is not IOS: {vtool_out}")
        if not minos or parse_ver(minos.group(1)) > max_minos:
            raise SystemExit(f"error: object {obj.name} minos {minos.group(1) if minos else '?'} > {sys.argv[2]}")
    elif "LC_VERSION_MIN_IPHONEOS" in otool_out:
        with_build_ver += 1
        ver = re.search(r"version\s+([0-9]+(?:\.[0-9]+)*)", otool_out)
        if not ver or parse_ver(ver.group(1)) > max_minos:
            raise SystemExit(f"error: object {obj.name} min iOS version {ver.group(1) if ver else '?'} > {sys.argv[2]}")
    else:
        without_build_ver += 1
    checked += 1

print(f"Inspected {checked} arm64 objects: {with_build_ver} carry explicit IOS build-version <= {sys.argv[2]}, "
      f"{without_build_ver} omit LC_BUILD_VERSION (validated via iOS {sys.argv[2]} smoke link below).")
if strict_obj and without_build_ver:
    raise SystemExit("error: STRICT_OBJECT_BUILD_VERSION=1 and some objects omit LC_BUILD_VERSION")
PY

echo "============================================================"
echo "4. Exported Symbol & No-Metal Audit"
echo "============================================================"
DEFINED_SYMS="$(xcrun nm -gU "$COMBINED_LIB" 2>/dev/null || true)"
REQUIRED_SYMS=(
  fotufilm_halide_available
  fotufilm_halide_metal_available
  fotufilm_halide_set_film_tiles
  fotufilm_halide_set_extra_donor_lut
  fotufilm_halide_develop
  fotufilm_halide_print
  fotufilm_halide_process
  fotufilm_halide_process_strip
  fotufilm_halide_process_tile
  fotufilm_halide_process_tile_with_exposure
  fotufilm_halide_process_region
)
for sym in "${REQUIRED_SYMS[@]}"; do
  if ! grep -Eq "[[:space:]]_${sym}$" <<<"$DEFINED_SYMS"; then
    echo "error: missing required symbol _${sym} in $COMBINED_LIB" >&2
    exit 1
  fi
  echo "  OK: _${sym}"
done

ALL_SYMS="$(xcrun nm "$COMBINED_LIB" 2>/dev/null || true)"
# Note: Halide's iOS CPU runtime itself uses libobjc/Foundation (e.g. NSLog / autorelease pool),
# which is unrelated to Metal GPU. Only forbid Metal runtime/API symbols here.
for forbidden in halide_metal_device_interface MTLCreateSystemDefaultDevice halide_metal_acquire_context halide_metal_run; do
  if grep -Fq "$forbidden" <<<"$ALL_SYMS"; then
    echo "error: forbidden Metal symbol '$forbidden' found in CPU-only archive!" >&2
    exit 1
  fi
done
echo "  OK: zero Metal runtime/API references found."

echo "============================================================"
echo "5. iOS 15.0 Device Smoke Link (No Metal.framework)"
echo "============================================================"
cat > "$TMP_DIR/smoke.cpp" <<'CPP'
#include "FotufilmHalide.h"
#include <cstdio>

int main() {
    const int avail = fotufilm_halide_available();
    const int metal = fotufilm_halide_metal_available();
    std::printf("halide=%d metal=%d\n", avail, metal);
    return (avail == 1 && metal == 0) ? 0 : 1;
}
CPP

IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
xcrun --sdk iphoneos clang++ -std=c++17 -O2 \
  -arch arm64 \
  -target "arm64-apple-ios${MAX_MINOS}" \
  -miphoneos-version-min="${MAX_MINOS}" \
  -isysroot "$IOS_SDK" \
  -I"$STAGE_DIR/include" \
  "$TMP_DIR/smoke.cpp" \
  "$COMBINED_LIB" \
  -lc++ -lobjc -framework Foundation \
  -o "$TMP_DIR/smoke_ios15"

echo "--- Smoke binary lipo -info ---"
xcrun lipo -info "$TMP_DIR/smoke_ios15"
echo "--- Smoke binary vtool -show-build ---"
SMOKE_VTOOL="$(xcrun vtool -show-build "$TMP_DIR/smoke_ios15")"
echo "$SMOKE_VTOOL"
echo "--- Smoke binary otool -L ---"
SMOKE_OTOOL="$(xcrun otool -L "$TMP_DIR/smoke_ios15")"
echo "$SMOKE_OTOOL"

grep -Eq 'platform[[:space:]]+IOS$' <<<"$SMOKE_VTOOL" || {
  echo "error: smoke binary platform is not IOS" >&2
  exit 1
}
grep -Eq "minos[[:space:]]+${MAX_MINOS}$" <<<"$SMOKE_VTOOL" || {
  echo "error: smoke binary minos is not ${MAX_MINOS}" >&2
  exit 1
}
if grep -Eiq '(Metal\.framework|libHalide)' <<<"$SMOKE_OTOOL"; then
  echo "error: smoke binary unexpectedly links Metal or libHalide!" >&2
  exit 1
fi

echo "ALL VERIFICATION CHECKS PASSED."
