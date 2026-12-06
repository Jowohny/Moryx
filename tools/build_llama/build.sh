#!/usr/bin/env bash
# Builds llama.cpp (tag b13024) for iOS arm64 with Metal (embedded shader source, so no Metal toolchain),
# plus common/ (tokenizing, sampling, setup) and Moryx's C shim, into Vendor/MoryxLlama.xcframework.
set -euo pipefail
TAG="b13024"
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
WORK="$HERE/.work"
SRC="$WORK/llama.cpp"
BUILD="$WORK/build-ios"
OUT="$REPO/Vendor/MoryxLlama.xcframework"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
mkdir -p "$WORK"

# cmake + ninja from PyPI in a local venv, so nothing is installed system-wide.
if [ ! -x "$WORK/venv/bin/cmake" ]; then
  uv venv -q "$WORK/venv" && uv pip install -q --python "$WORK/venv/bin/python" cmake ninja
fi
export PATH="$WORK/venv/bin:$PATH"

[ -d "$SRC" ] || git clone --depth 1 --branch "$TAG" https://github.com/ggml-org/llama.cpp "$SRC"

cmake -S "$SRC" -B "$BUILD" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphoneos -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=27.0 -DGGML_METAL_TARGET_OS=ios \
  -DBUILD_SHARED_LIBS=OFF -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF \
  -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_BLAS_DEFAULT=ON \
  -DLLAMA_BUILD_COMMON=ON -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=OFF \
  -DLLAMA_BUILD_SERVER=OFF -DLLAMA_BUILD_APP=OFF -DLLAMA_BUILD_MTMD=OFF -DLLAMA_OPENSSL=OFF
cmake --build "$BUILD" --target llama llama-common

# The shim, against common/ and the public headers.
xcrun --sdk iphoneos clang++ -std=c++17 -O2 -arch arm64 -isysroot "$SDK" -mios-version-min=27.0 \
  -I"$SRC/include" -I"$SRC/common" -I"$SRC/ggml/include" -I"$SRC/vendor" \
  -c "$HERE/shim/moryx_llama.cpp" -o "$BUILD/moryx_llama.o"

# One static library with everything.
LIBS=()
while IFS= read -r lib; do LIBS+=("$lib"); done < <(find "$BUILD" -name "*.a" ! -path "*CMakeFiles*" ! -name "libmoryxllama.a" | sort)
printf 'merging: %s\n' "${LIBS[@]}"
xcrun libtool -static -o "$BUILD/libmoryxllama.a" "${LIBS[@]}" "$BUILD/moryx_llama.o"

HDR="$BUILD/headers"
rm -rf "$HDR" "$OUT"; mkdir -p "$HDR" "$(dirname "$OUT")"
cp "$HERE/shim/moryx_llama.h" "$HERE/shim/module.modulemap" "$HDR/"
xcodebuild -create-xcframework -library "$BUILD/libmoryxllama.a" -headers "$HDR" -output "$OUT"
nm -gU "$OUT/ios-arm64/libmoryxllama.a" 2>/dev/null | grep -E " _mx_" || true
