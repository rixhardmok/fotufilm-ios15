#!/usr/bin/env bash
# 第二关自动验收脚本：校验 iOS 15.0 (arm64) 纯 CPU Swift 引擎静态库、模块、无 Metal 依赖与全模块干链接。
set -euo pipefail
cd "$(cd "$(dirname "$0")" && pwd -P)/.."

STAGE_DIR="${1:-build/ios15-arm64-engine-artifact}"
MAX_MINOS="${IOS_DEPLOYMENT_TARGET:-15.0}"

[[ -d "$STAGE_DIR" ]] || { echo "error: stage dir not found: $STAGE_DIR" >&2; exit 1; }

echo "============================================================"
echo "Phase A: Verifying underlying Halide CPU AOT layer"
echo "============================================================"
IOS_DEPLOYMENT_TARGET="$MAX_MINOS" bash tools/verify-ios15-cpu-aot.sh "$STAGE_DIR"

echo "============================================================"
echo "Phase B: Verifying Swift Engine Libraries & Modules"
echo "============================================================"
REQUIRED_LIBS=(
  "$STAGE_DIR/lib/libFotufilmIOS15Engine.a"
  "$STAGE_DIR/lib/libFotufilmCore.a"
  "$STAGE_DIR/lib/libFotufilmImaging.a"
  "$STAGE_DIR/lib/libFotufilmEditModel.a"
  "$STAGE_DIR/lib/libFotufilmStockMatch.a"
)
REQUIRED_MODS=(
  "$STAGE_DIR/modules/FotufilmCore.swiftmodule"
  "$STAGE_DIR/modules/FotufilmImaging.swiftmodule"
  "$STAGE_DIR/modules/FotufilmEditModel.swiftmodule"
  "$STAGE_DIR/modules/FotufilmStockMatch.swiftmodule"
)

for lib in "${REQUIRED_LIBS[@]}"; do
  [[ -f "$lib" ]] || { echo "error: missing library: $lib" >&2; exit 1; }
  info="$(xcrun lipo -info "$lib")"
  archs="$(xcrun lipo -archs "$lib")"
  echo "  $info"
  if [[ "$archs" != "arm64" ]]; then
    echo "error: expected strictly arm64 in $lib, got '$archs'" >&2
    exit 1
  fi
done

for mod in "${REQUIRED_MODS[@]}"; do
  [[ -f "$mod" ]] || { echo "error: missing swiftmodule: $mod" >&2; exit 1; }
done

echo "--- Libraries & modules size summary ---"
ls -lh "$STAGE_DIR/lib/" "$STAGE_DIR/modules/"
du -sh "$STAGE_DIR" "$STAGE_DIR/lib" "$STAGE_DIR/modules" "$STAGE_DIR/resources"

echo "--- Auditing combined Swift engine for forbidden Metal symbols ---"
ALL_ENGINE_SYMS="$(xcrun nm "$STAGE_DIR/lib/libFotufilmIOS15Engine.a" 2>/dev/null || true)"
for forbidden in halide_metal_device_interface MTLCreateSystemDefaultDevice halide_metal_acquire_context halide_metal_run; do
  if grep -Fq "$forbidden" <<<"$ALL_ENGINE_SYMS"; then
    echo "error: forbidden Metal symbol '$forbidden' found in libFotufilmIOS15Engine.a!" >&2
    exit 1
  fi
done
echo "  OK: zero Metal symbols found in libFotufilmIOS15Engine.a."

echo "--- Auditing expanded CPU AOT symbols in libFotufilmIOS15Engine.a ---"
DEFINED_ENGINE_SYMS="$(xcrun nm -gU "$STAGE_DIR/lib/libFotufilmIOS15Engine.a" 2>/dev/null || true)"
for sym in fotufilm_negative_scan fotufilm_scan_prepare fotufilm_trichromatic_layer \
           fotufilm_trichromatic_merge fotufilm_transport_available \
           fotufilm_transport_component fotufilm_transport_frame_begin \
           fotufilm_film_tile_build; do
  if ! grep -Eq "[[:space:]]_${sym}$" <<<"$DEFINED_ENGINE_SYMS"; then
    echo "error: missing expected C symbol _${sym} in libFotufilmIOS15Engine.a" >&2
    exit 1
  fi
  echo "  OK: _${sym}"
done

echo "============================================================"
echo "Phase C: iOS 15.0 Device Swift Full-Engine Smoke Link"
echo "============================================================"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/fotufilm-ios15-swift-verify.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/smoke.swift" <<'SWIFT'
import Foundation
import FotufilmCore
import FotufilmImaging
import FotufilmEditModel
import FotufilmStockMatch

@main
struct SmokeCheck {
    static func main() {
        let halideOK = FotufilmEngine.isHalideBackendAvailable
        let opts = FotufilmEngine.Options()
        _ = PlainDevelop(options: opts)
        let recipe = RawDecode.Recipe()
        let lights = EditorControlCatalogue.sourceLights.count
        let scene = StockMatch.SceneDescription(
            regionStops: [0.0, -1.0, 1.0],
            chromaMedian: 0.2,
            chromaHigh: 0.5,
            specularFraction: 0.01,
            textureEnergy: 0.1
        )
        print("ok halide=\(halideOK) lights=\(lights) edr=\(recipe.extendedDynamicRangeAmount) stops=\(scene.sortedStops.count)")
    }
}
SWIFT

IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
xcrun swiftc \
  -sdk "$IOS_SDK" \
  -target "arm64-apple-ios${MAX_MINOS}" \
  -swift-version 5 \
  -parse-as-library \
  -I"$STAGE_DIR/modules" \
  -I"$STAGE_DIR/include" \
  "$TMP_DIR/smoke.swift" \
  "$STAGE_DIR/lib/libFotufilmIOS15Engine.a" \
  -Xlinker -lc++ \
  -o "$TMP_DIR/smoke_swift_ios15"

echo "--- Swift smoke binary lipo -info ---"
xcrun lipo -info "$TMP_DIR/smoke_swift_ios15"
echo "--- Swift smoke binary vtool -show-build ---"
SMOKE_VTOOL="$(xcrun vtool -show-build "$TMP_DIR/smoke_swift_ios15")"
echo "$SMOKE_VTOOL"
echo "--- Swift smoke binary otool -L ---"
SMOKE_OTOOL="$(xcrun otool -L "$TMP_DIR/smoke_swift_ios15")"
echo "$SMOKE_OTOOL"

grep -Eq 'platform[[:space:]]+IOS$' <<<"$SMOKE_VTOOL" || {
  echo "error: Swift smoke binary platform is not IOS" >&2
  exit 1
}
grep -Eq "minos[[:space:]]+${MAX_MINOS}$" <<<"$SMOKE_VTOOL" || {
  echo "error: Swift smoke binary minos is not ${MAX_MINOS}" >&2
  exit 1
}
if grep -Eiq '(Metal\.framework|libHalide)' <<<"$SMOKE_OTOOL"; then
  echo "error: Swift smoke binary unexpectedly links Metal.framework or libHalide!" >&2
  exit 1
fi

echo "ALL LEVEL-2 SWIFT ENGINE VERIFICATION CHECKS PASSED."
