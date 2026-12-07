#!/usr/bin/env bash
# 第三关自动验收脚本：解包校验 Fotufilm-iOS15-SE1.ipa 的架构、iOS 15.0 minos、零 Metal、资源完整性与签名。
set -euo pipefail
cd "$(cd "$(dirname "$0")" && pwd -P)/.."

OUT_DIR="${1:-build/ios15-se1-ipa-artifact}"
MAX_MINOS="${IOS_DEPLOYMENT_TARGET:-15.0}"
IPA_PATH="$OUT_DIR/Fotufilm-iOS15-SE1.ipa"

[[ -f "$IPA_PATH" ]] || { echo "error: IPA not found at $IPA_PATH" >&2; exit 1; }

UNZIP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/fotufilm-ipa-verify.XXXXXX")"
trap 'rm -rf "$UNZIP_DIR"' EXIT

echo "=== Extracting $IPA_PATH ==="
ditto -x -k "$IPA_PATH" "$UNZIP_DIR"

APP_DIR="$UNZIP_DIR/Payload/FotufilmSE.app"
BIN_PATH="$APP_DIR/FotufilmSE"
PLIST_PATH="$APP_DIR/Info.plist"

[[ -d "$APP_DIR" ]] || { echo "error: missing Payload/FotufilmSE.app" >&2; exit 1; }
[[ -x "$BIN_PATH" ]] || { echo "error: missing executable $BIN_PATH" >&2; exit 1; }
[[ -f "$PLIST_PATH" ]] || { echo "error: missing Info.plist" >&2; exit 1; }

echo "=== 1. Checking binary architecture (strictly arm64) ==="
LIPO_INFO="$(xcrun lipo -info "$BIN_PATH")"
ARCHS="$(xcrun lipo -archs "$BIN_PATH")"
echo "  $LIPO_INFO"
if [[ "$ARCHS" != "arm64" ]]; then
  echo "error: expected strictly arm64 in FotufilmSE, got '$ARCHS'" >&2
  exit 1
fi

echo "=== 2. Checking vtool platform IOS and minos ${MAX_MINOS} ==="
VTOOL_OUT="$(xcrun vtool -show-build "$BIN_PATH")"
echo "$VTOOL_OUT"
grep -Eq 'platform[[:space:]]+IOS$' <<<"$VTOOL_OUT" || {
  echo "error: FotufilmSE platform is not IOS" >&2
  exit 1
}
grep -Eq "minos[[:space:]]+${MAX_MINOS}$" <<<"$VTOOL_OUT" || {
  echo "error: FotufilmSE minos is not ${MAX_MINOS}" >&2
  exit 1
}

echo "=== 3. Auditing linked frameworks (zero Metal.framework / libHalide) ==="
OTOOL_OUT="$(xcrun otool -L "$BIN_PATH")"
echo "$OTOOL_OUT"
if grep -Eiq '(Metal\.framework|libHalide)' <<<"$OTOOL_OUT"; then
  echo "error: FotufilmSE unexpectedly links Metal.framework or libHalide!" >&2
  exit 1
fi

echo "=== 4. Auditing binary symbols for forbidden Metal symbols ==="
BIN_SYMS="$(xcrun nm "$BIN_PATH" 2>/dev/null || true)"
for forbidden in halide_metal_device_interface MTLCreateSystemDefaultDevice halide_metal_acquire_context halide_metal_run; do
  if grep -Fq "$forbidden" <<<"$BIN_SYMS"; then
    echo "error: forbidden Metal symbol '$forbidden' found in FotufilmSE!" >&2
    exit 1
  fi
done
echo "  OK: zero Metal symbols found in FotufilmSE."

echo "=== 5. Auditing Info.plist keys ==="
plutil -lint "$PLIST_PATH"
python3 - "$PLIST_PATH" "$MAX_MINOS" <<'PY'
import plistlib
import sys

plist_path, expected_minos = sys.argv[1], sys.argv[2]
with open(plist_path, "rb") as f:
    info = plistlib.load(f)

assert info.get("MinimumOSVersion") == expected_minos, f"MinimumOSVersion={info.get('MinimumOSVersion')}"
assert "UILaunchScreen" in info, "missing UILaunchScreen (needed for 4-inch SE full screen)"
assert info.get("NSCameraUsageDescription"), "missing NSCameraUsageDescription"
assert info.get("NSPhotoLibraryAddUsageDescription"), "missing NSPhotoLibraryAddUsageDescription"
caps = [c.lower() for c in info.get("UIRequiredDeviceCapabilities", [])]
assert "arm64" in caps, f"arm64 missing from UIRequiredDeviceCapabilities: {caps}"
assert "metal" not in caps, f"forbidden metal capability in UIRequiredDeviceCapabilities: {caps}"
print("  Info.plist checks passed:", info.get("CFBundleIdentifier"), info.get("CFBundleDisplayName"))
PY

echo "=== 6. Auditing bundled resources (47 stocks, reflectance prior, CameraProfiles, AppIcons) ==="
[[ -f "$APP_DIR/rec2020-reflectance-prior.coeff" ]] || { echo "error: missing rec2020-reflectance-prior.coeff" >&2; exit 1; }
[[ -d "$APP_DIR/CameraProfiles" ]] || { echo "error: missing CameraProfiles directory" >&2; exit 1; }
[[ -f "$APP_DIR/AppIcon60x60@2x.png" ]] || { echo "error: missing AppIcon60x60@2x.png" >&2; exit 1; }
[[ -f "$APP_DIR/AppIcon60x60@3x.png" ]] || { echo "error: missing AppIcon60x60@3x.png" >&2; exit 1; }
python3 tools/verify-film-profiles.py "$APP_DIR/Stocks"

echo "=== 7. Verifying ad-hoc code signature ==="
codesign --verify --deep --strict --verbose=2 "$APP_DIR"

echo "=== IPA size summary ==="
ls -lh "$IPA_PATH"
du -sh "$APP_DIR" "$APP_DIR/Stocks" "$APP_DIR/CameraProfiles"

echo "ALL LEVEL-3 IPA VERIFICATION CHECKS PASSED."
