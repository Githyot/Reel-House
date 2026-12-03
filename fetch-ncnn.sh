#!/usr/bin/env bash
# Fetches the prebuilt ncnn library (Tencent/ncnn, BSD 3-Clause) that the phone builds use to upscale manga pages
# inside the app (qt/src/pageupscale.cpp). Usage:
#   bash fetch-ncnn.sh android <abi>     arm64-v8a | x86_64 | armeabi-v7a | x86  -> qt/third_party/ncnn/android/<abi>/
#   bash fetch-ncnn.sh ios               device (arm64)                         -> qt/third_party/ncnn/ios/
#   bash fetch-ncnn.sh ios-simulator     simulator                              -> qt/third_party/ncnn/ios-simulator/
# Android takes the Vulkan build (the phone's own libvulkan.so; the processor when there is no usable device). iOS
# takes the processor-only build: ncnn's Vulkan path brings its own glslang, which clashes at link time with the
# glslang inside MPVKit's shaderc (448 duplicate symbols), so the iPhone runs the network on its CPU cores.
set -euo pipefail
NCNN_TAG="${NCNN_TAG:-20250916}"
ROOT="$(cd "$(dirname "$0")" && pwd)"
KIND="${1:?android <abi> | ios | ios-simulator}"
case "$KIND" in
  android) ABI="${2:?abi}"; PKG="android-vulkan"; DEST="$ROOT/qt/third_party/ncnn/android/$ABI" ;;
  ios) PKG="ios"; DEST="$ROOT/qt/third_party/ncnn/ios" ;;
  ios-simulator) PKG="ios-simulator"; DEST="$ROOT/qt/third_party/ncnn/ios-simulator" ;;
  *) echo "unknown kind $KIND"; exit 1 ;;
esac
STAMP="$DEST/.ncnn-$NCNN_TAG"
if [ -f "$STAMP" ]; then echo "ncnn $NCNN_TAG ($KIND ${ABI:-}) already in $DEST"; exit 0; fi
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
URL="https://github.com/Tencent/ncnn/releases/download/$NCNN_TAG/ncnn-$NCNN_TAG-$PKG.zip"
echo "ncnn: $URL"
curl -fsSL --retry 3 --retry-delay 5 -o "$TMP/ncnn.zip" "$URL"
unzip -q "$TMP/ncnn.zip" -d "$TMP/x"
rm -rf "$DEST"
mkdir -p "$DEST"
if [ "$KIND" = android ]; then
  SRC="$(find "$TMP/x" -maxdepth 2 -type d -name "$ABI" | head -1)"
  [ -n "$SRC" ] || { echo "no $ABI in the ncnn package"; exit 1; }
  cp -R "$SRC/." "$DEST/"
else
  # ncnn.framework and openmp.framework (static libraries inside)
  SRC="$(dirname "$(find "$TMP/x" -maxdepth 3 -type d -name ncnn.framework | head -1)")"
  cp -R "$SRC/." "$DEST/"
fi
touch "$STAMP"
echo "ncnn $NCNN_TAG ready in $DEST"
