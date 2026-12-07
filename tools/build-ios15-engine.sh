#!/usr/bin/env bash
# 第二关构建脚本：编译兼容 iOS 15.0 (arm64) 的纯 CPU Fotufilm Swift 引擎
# （FotufilmCore / FotufilmImaging / FotufilmEditModel / FotufilmStockMatch + 纯 CPU Halide AOT）。
set -euo pipefail
cd "$(cd "$(dirname "$0")" && pwd -P)/.."

STAGE_DIR="${1:-build/ios15-arm64-engine-artifact}"
IOS_DEPLOYMENT_TARGET="${IOS_DEPLOYMENT_TARGET:-15.0}"

SWIFT_WORK="build/ios15-arm64-engine-work"
OBJ_DIR="$SWIFT_WORK/obj"
MOD_DIR="$STAGE_DIR/modules"

# 步骤 1：构建（或复用）第一关的纯 CPU Halide AOT 静态库、头文件与胶片资源
if [[ "${REUSE_IOS15_AOT:-0}" == "1" && -f "$STAGE_DIR/lib/libfotufilm_ios15_cpu_aot.a" ]]; then
  echo "Reusing existing iOS 15 CPU AOT artifact in $STAGE_DIR"
else
  CREATE_XCFRAMEWORK=0 bash tools/build-ios15-cpu-aot.sh "$STAGE_DIR"
fi

IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
IOS_SDK_VERSION="$(xcrun --sdk iphoneos --show-sdk-version)"
TARGET="arm64-apple-ios${IOS_DEPLOYMENT_TARGET}"

rm -rf "$SWIFT_WORK" "$MOD_DIR"
mkdir -p "$OBJ_DIR" "$MOD_DIR" "$STAGE_DIR/lib"

SWIFT_COMMON_FLAGS=(
  -sdk "$IOS_SDK"
  -target "$TARGET"
  -swift-version 5
  -O
  -whole-module-optimization
  -parse-as-library
  -DFOTUFILM_CPU_ONLY
  -file-prefix-map "$PWD=Fotufilm"
)

echo "=== Swift Engine Step 1: Compiling FotufilmCore ($TARGET, CPU-only) ==="
xcrun swiftc "${SWIFT_COMMON_FLAGS[@]}" \
  -I"$STAGE_DIR/include" \
  -module-name FotufilmCore \
  -emit-module -emit-module-path "$MOD_DIR/FotufilmCore.swiftmodule" \
  -emit-object -o "$OBJ_DIR/FotufilmCore.o" \
  Sources/FotufilmCore/*.swift
xcrun libtool -static -o "$STAGE_DIR/lib/libFotufilmCore.a" "$OBJ_DIR/FotufilmCore.o"

echo "=== Swift Engine Step 2: Compiling FotufilmImaging ($TARGET, CPU-only) ==="
xcrun swiftc "${SWIFT_COMMON_FLAGS[@]}" \
  -I"$MOD_DIR" \
  -I"$STAGE_DIR/include" \
  -module-name FotufilmImaging \
  -emit-module -emit-module-path "$MOD_DIR/FotufilmImaging.swiftmodule" \
  -emit-object -o "$OBJ_DIR/FotufilmImaging.o" \
  Sources/FotufilmImaging/*.swift
xcrun libtool -static -o "$STAGE_DIR/lib/libFotufilmImaging.a" "$OBJ_DIR/FotufilmImaging.o"

echo "=== Swift Engine Step 3: Compiling FotufilmEditModel ($TARGET, CPU-only) ==="
xcrun swiftc "${SWIFT_COMMON_FLAGS[@]}" \
  -I"$MOD_DIR" \
  -I"$STAGE_DIR/include" \
  -module-name FotufilmEditModel \
  -emit-module -emit-module-path "$MOD_DIR/FotufilmEditModel.swiftmodule" \
  -emit-object -o "$OBJ_DIR/FotufilmEditModel.o" \
  Sources/FotufilmEditModel/*.swift
xcrun libtool -static -o "$STAGE_DIR/lib/libFotufilmEditModel.a" "$OBJ_DIR/FotufilmEditModel.o"

echo "=== Swift Engine Step 4: Compiling FotufilmStockMatch ($TARGET, CPU-only) ==="
xcrun swiftc "${SWIFT_COMMON_FLAGS[@]}" \
  -I"$MOD_DIR" \
  -I"$STAGE_DIR/include" \
  -module-name FotufilmStockMatch \
  -emit-module -emit-module-path "$MOD_DIR/FotufilmStockMatch.swiftmodule" \
  -emit-object -o "$OBJ_DIR/FotufilmStockMatch.o" \
  Sources/FotufilmStockMatch/*.swift
xcrun libtool -static -o "$STAGE_DIR/lib/libFotufilmStockMatch.a" "$OBJ_DIR/FotufilmStockMatch.o"

echo "=== Swift Engine Step 5: Archiving combined libFotufilmIOS15Engine.a ==="
xcrun libtool -static -o "$STAGE_DIR/lib/libFotufilmIOS15Engine.a" \
  "$STAGE_DIR/lib/libFotufilmCore.a" \
  "$STAGE_DIR/lib/libFotufilmImaging.a" \
  "$STAGE_DIR/lib/libFotufilmEditModel.a" \
  "$STAGE_DIR/lib/libFotufilmStockMatch.a" \
  "$STAGE_DIR/lib/libfotufilm_ios15_cpu_aot.a"

python3 tools/redact-binary-paths.py \
  "$STAGE_DIR/lib/libFotufilmCore.a" \
  "$STAGE_DIR/lib/libFotufilmImaging.a" \
  "$STAGE_DIR/lib/libFotufilmEditModel.a" \
  "$STAGE_DIR/lib/libFotufilmStockMatch.a" \
  "$STAGE_DIR/lib/libFotufilmIOS15Engine.a"

echo "=== Swift Engine Step 6: Appending engine checksums to BUILD-MANIFEST.txt ==="
{
  echo ""
  echo "Swift iOS 15 Engine Modules ($TARGET, SDK $IOS_SDK_VERSION, -DFOTUFILM_CPU_ONLY)"
  echo "------------------------------------------------------"
  shasum -a 256 \
    "$STAGE_DIR/lib/libFotufilmIOS15Engine.a" \
    "$STAGE_DIR/lib/libFotufilmCore.a" \
    "$STAGE_DIR/lib/libFotufilmImaging.a" \
    "$STAGE_DIR/lib/libFotufilmEditModel.a" \
    "$STAGE_DIR/lib/libFotufilmStockMatch.a" \
    "$MOD_DIR"/*.swiftmodule
} >> "$STAGE_DIR/BUILD-MANIFEST.txt"

echo "Swift iOS 15 CPU Engine build complete: $STAGE_DIR"
