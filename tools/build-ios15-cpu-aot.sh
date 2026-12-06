#!/usr/bin/env bash
# 构建兼容 iOS 15.0 (arm64) 的 Fotufilm 纯 CPU AOT 静态库与头文件（第一关产物，不含 Metal）。
set -euo pipefail
cd "$(cd "$(dirname "$0")" && pwd -P)/.."

STAGE_DIR="${1:-build/ios15-arm64-cpu-artifact}"
IOS_DEPLOYMENT_TARGET="${IOS_DEPLOYMENT_TARGET:-15.0}"
CREATE_XCFRAMEWORK="${CREATE_XCFRAMEWORK:-1}"

WORK_DIR="build/ios15-arm64-cpu-work"
KERNELS_DIR="$WORK_DIR/kernels"

HALIDE_PREFIX="$(bash tools/resolve-halide-toolchain.sh)"
HALIDE_PREFIX="$(cd "$HALIDE_PREFIX" && pwd -P)"

HOST_SDK="$(xcrun --sdk macosx --show-sdk-path)"
HOST_ARCH="$(uname -m)"
HOST_TARGET="${HOST_ARCH}-apple-macos"
IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
IOS_SDK_VERSION="$(xcrun --sdk iphoneos --show-sdk-version)"

echo "=== Toolchain Info ==="
xcodebuild -version
echo "Host target:       $HOST_TARGET"
echo "iOS SDK path:      $IOS_SDK"
echo "iOS SDK version:   $IOS_SDK_VERSION"
echo "Deployment target: iOS $IOS_DEPLOYMENT_TARGET (arm64)"
echo "Halide prefix:     $HALIDE_PREFIX"
echo "Stage directory:   $STAGE_DIR"

rm -rf "$WORK_DIR" "$STAGE_DIR"
mkdir -p "$WORK_DIR" "$KERNELS_DIR" "$STAGE_DIR/lib" "$STAGE_DIR/kernels" "$STAGE_DIR/include"

echo "=== Step 1: Building host Halide CPU AOT generator ==="
env -u SDKROOT -u IPHONEOS_DEPLOYMENT_TARGET -u MACOSX_DEPLOYMENT_TARGET \
  clang++ -std=c++17 -O2 \
    -isysroot "$HOST_SDK" -target "$HOST_TARGET" \
    -I"$HALIDE_PREFIX/include" -ISources/FotufilmHalide/include \
    tools/generate_halide_ios_cpu.cpp \
    -L"$HALIDE_PREFIX/lib" -lHalide \
    -Wl,-rpath,"$HALIDE_PREFIX/lib" \
    -o "$WORK_DIR/generate-halide-ios-cpu"

echo "=== Step 2: Generating arm64-apple-ios CPU-only AOT kernels ==="
"$WORK_DIR/generate-halide-ios-cpu" "$KERNELS_DIR"

cp "$HALIDE_PREFIX/include/HalideBuffer.h" \
   "$HALIDE_PREFIX/include/HalideRuntime.h" \
   "$KERNELS_DIR/"

echo "=== Step 3: Compiling C-ABI CPU shim for arm64-apple-ios${IOS_DEPLOYMENT_TARGET} ==="
xcrun --sdk iphoneos clang++ -std=c++17 -O2 \
  -arch arm64 \
  -target "arm64-apple-ios${IOS_DEPLOYMENT_TARGET}" \
  -miphoneos-version-min="${IOS_DEPLOYMENT_TARGET}" \
  -isysroot "$IOS_SDK" \
  -ffile-prefix-map="$PWD=Fotufilm" \
  -I"$KERNELS_DIR" \
  -ISources/FotufilmHalide/include \
  -ISources/FotufilmHalide \
  -c tools/fotufilm_ios_cpu_shim.cpp \
  -o "$WORK_DIR/fotufilm_ios_cpu_shim.o"

echo "=== Step 4: Staging headers, kernels, and combined static library ==="
cp "$KERNELS_DIR"/*.a "$STAGE_DIR/kernels/"
cp "$KERNELS_DIR"/*.h "$STAGE_DIR/kernels/"
cp Sources/FotufilmHalide/include/* "$STAGE_DIR/include/"
cp "$KERNELS_DIR"/*.h "$STAGE_DIR/include/"

xcrun libtool -static \
  -o "$STAGE_DIR/lib/libfotufilm_ios15_cpu_aot.a" \
  "$WORK_DIR/fotufilm_ios_cpu_shim.o" \
  "$KERNELS_DIR"/*.a

python3 tools/redact-binary-paths.py \
  "$STAGE_DIR/lib/libfotufilm_ios15_cpu_aot.a" \
  "$STAGE_DIR/kernels"/*.a

if [[ "$CREATE_XCFRAMEWORK" == "1" ]]; then
  echo "=== Step 5: Creating ios-arm64 XCFramework ==="
  mkdir -p "$STAGE_DIR/xcframework"
  xcodebuild -create-xcframework \
    -library "$STAGE_DIR/lib/libfotufilm_ios15_cpu_aot.a" \
    -headers "$STAGE_DIR/include" \
    -output "$STAGE_DIR/xcframework/FotufilmIOS15CpuAOT.xcframework"
fi

echo "=== Step 6: Copying film profiles and camera profiles ==="
bash tools/copy-shipping-resources.sh "$STAGE_DIR/resources" --camera-profiles >/dev/null

echo "=== Step 7: Writing BUILD-MANIFEST.txt ==="
GIT_COMMIT="$(git rev-parse HEAD 2>/dev/null || echo 'unknown')"
XCODE_VERSION_LINE="$(xcodebuild -version | tr '\n' ' ' | sed 's/  */ /g')"
{
  echo "Fotufilm iOS 15 (arm64) CPU-only AOT Artifact Manifest"
  echo "======================================================"
  echo "Git commit:          $GIT_COMMIT"
  echo "Build timestamp UTC: $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  echo "Xcode:               $XCODE_VERSION_LINE"
  echo "iOS SDK version:     $IOS_SDK_VERSION"
  echo "Deployment target:   arm64-apple-ios${IOS_DEPLOYMENT_TARGET}"
  echo "Backend mode:        CPU-only (Metal disabled)"
  echo "Halide prefix:       $HALIDE_PREFIX"
  echo ""
  echo "Static library SHA-256 checksums:"
  shasum -a 256 "$STAGE_DIR/lib/libfotufilm_ios15_cpu_aot.a" "$STAGE_DIR/kernels"/*.a
} > "$STAGE_DIR/BUILD-MANIFEST.txt"

echo "Build complete: $STAGE_DIR"
