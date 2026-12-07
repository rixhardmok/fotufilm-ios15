#!/usr/bin/env bash
# 第三关构建脚本：编译 iPhone SE 1 代 (iOS 15.0 / arm64 / 纯 CPU) 极简胶片相机并打包免签 .ipa。
set -euo pipefail
cd "$(cd "$(dirname "$0")" && pwd -P)/.."

OUT_DIR="${1:-build/ios15-se1-ipa-artifact}"
ENGINE_STAGE="${ENGINE_STAGE:-build/ios15-arm64-engine-artifact}"
IOS_DEPLOYMENT_TARGET="${IOS_DEPLOYMENT_TARGET:-15.0}"

WORK_DIR="build/ios15-se1-ipa-work"
PAYLOAD_DIR="$WORK_DIR/Payload"
APP_DIR="$PAYLOAD_DIR/FotufilmSE.app"
IPA_PATH="$OUT_DIR/Fotufilm-iOS15-SE1.ipa"

# 步骤 1：构建（或复用）第二关的 iOS 15.0 纯 CPU Swift + Halide AOT 引擎
if [[ "${REUSE_IOS15_ENGINE:-0}" == "1" \
   && -f "$ENGINE_STAGE/lib/libFotufilmCore.a" \
   && -f "$ENGINE_STAGE/lib/libfotufilm_ios15_cpu_aot.a" \
   && -f "$ENGINE_STAGE/modules/FotufilmCore.swiftmodule" ]]; then
  echo "Reusing existing iOS 15 Swift Engine in $ENGINE_STAGE"
else
  bash tools/build-ios15-engine.sh "$ENGINE_STAGE"
fi

IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
IOS_SDK_VERSION="$(xcrun --sdk iphoneos --show-sdk-version)"
TARGET="arm64-apple-ios${IOS_DEPLOYMENT_TARGET}"

rm -rf "$WORK_DIR" "$OUT_DIR"
mkdir -p "$APP_DIR" "$OUT_DIR"

echo "=== Level 3 Step 1: Compiling FotufilmSE executable ($TARGET, CPU-only, no Metal) ==="
xcrun swiftc \
  -sdk "$IOS_SDK" \
  -target "$TARGET" \
  -swift-version 5 \
  -O \
  -whole-module-optimization \
  -parse-as-library \
  -DFOTUFILM_CPU_ONLY \
  -file-prefix-map "$PWD=Fotufilm" \
  -I"$ENGINE_STAGE/modules" \
  -I"$ENGINE_STAGE/include" \
  ios15-app/Sources/*.swift \
  "$ENGINE_STAGE/lib/libFotufilmCore.a" \
  "$ENGINE_STAGE/lib/libfotufilm_ios15_cpu_aot.a" \
  -framework UIKit \
  -framework AVFoundation \
  -framework CoreImage \
  -framework Photos \
  -framework PhotosUI \
  -framework CoreGraphics \
  -framework ImageIO \
  -framework QuartzCore \
  -framework UniformTypeIdentifiers \
  -framework Foundation \
  -Xlinker -lc++ \
  -Xlinker -dead_strip \
  -o "$APP_DIR/FotufilmSE"

chmod 0755 "$APP_DIR/FotufilmSE"

echo "=== Level 3 Step 2: Installing Info.plist, PkgInfo, and AppIcons ==="
cp ios15-app/Info.plist "$APP_DIR/Info.plist"
plutil -lint "$APP_DIR/Info.plist"
plutil -convert binary1 "$APP_DIR/Info.plist"
printf 'APPL????' > "$APP_DIR/PkgInfo"
python3 tools/generate-app-icon.py "$APP_DIR"

echo "=== Level 3 Step 3: Bundling all 47 film profiles, camera spectral profiles, and notices ==="
bash tools/copy-shipping-resources.sh "$APP_DIR" --camera-profiles

echo "=== Level 3 Step 4: Redacting local build paths and ad-hoc signing FotufilmSE.app ==="
python3 tools/redact-binary-paths.py "$APP_DIR/FotufilmSE"
codesign --force --sign - --timestamp=none "$APP_DIR"

echo "=== Level 3 Step 5: Packaging Fotufilm-iOS15-SE1.ipa ==="
ditto -c -k --sequesterRsrc --keepParent "$PAYLOAD_DIR" "$IPA_PATH"

{
  echo "Fotufilm SE iOS 15.0 (arm64 CPU-only) IPA Build"
  echo "Target: $TARGET (iOS SDK $IOS_SDK_VERSION)"
  shasum -a 256 "$IPA_PATH"
} > "$OUT_DIR/SHA256SUMS.txt"

cat > "$OUT_DIR/安装说明-爱思助手与巨魔.txt" <<'TXT'
============================================================
  胶片机 Fotufilm SE（iOS 15.0+ / iPhone SE 1 代纯 CPU 离线版）
============================================================

一、支持设备与特性
- 适用机型：iPhone SE（第 1 代，Apple A9，arm64）及所有 iOS 15.0+ 的 iPhone
- 渲染引擎：纯 CPU 离线物理显影（零 Metal / 零网络依赖 / 2GB 内存分块防闪退）
- 内置胶卷：全部 47 款真实物理校准胶卷（含柯达 Portra 400、Gold 200、CineStill 800T、富士 Pro 400H、Velvia 50 等）
- 默认画质：快拍 2MP 档（SE 1 代约 3~6 秒极速出片），可在右上角齿轮设置切换清晰 5MP / 12MP 原片档；内置暗房多图相册防丢图并支持从系统相册导入冲印

二、安装方法（把 Fotufilm-iOS15-SE1.ipa 下载到电脑后）
1. 【已越狱设备（推荐 · 爱思助手）】
   - 手机越狱状态下用数据线连电脑（建议先在越狱环境中确认已装 AppSync Unified 插件）；
   - 打开「爱思助手」→「应用游戏」→ 点击「导入安装」→ 选择 Fotufilm-iOS15-SE1.ipa；
   - 安装完成直接打开即可使用（如未装 AppSync Unified，请优先用下方 TrollStore 或爱思个人签名）。

2. 【TrollStore 巨魔永久安装（iOS 15.0 ~ 15.8.3 / 16.x 支持）】
   - 若手机已装 TrollStore，直接把 Fotufilm-iOS15-SE1.ipa 用微信/隔空投送/爱思传进手机「文件」App，选择用 TrollStore 打开即可永久免签使用、永不掉签。

3. 【未越狱 / 临时使用（爱思助手 Apple ID 个人签名）】
   - 打开「爱思助手」→「工具箱」→「IPA 签名」→ 导入 Fotufilm-iOS15-SE1.ipa → 用自己的 Apple ID 签名后安装（7 天有效期，到期在爱思里点一下重签即可，照片全部保存在系统相册中不会丢失）。
TXT

ls -lh "$IPA_PATH"
echo "Level 3 IPA build complete: $IPA_PATH"
