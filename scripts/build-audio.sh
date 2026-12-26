#!/usr/bin/env bash
set -euo pipefail

OUT_DIR="${1:-dist/arm64-v8a}"
AUDIO_REF="${AUDIO_REF:-v0.9.9}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

mkdir -p /tmp/native-build "$OUT_DIR"
rm -rf /tmp/native-build/audiocpp

echo "Cloning 0xShug0/audio.cpp (${AUDIO_REF})..."
git clone --depth 1 --branch "$AUDIO_REF" --recurse-submodules --shallow-submodules \
  https://github.com/0xShug0/audio.cpp.git /tmp/native-build/audiocpp

AUDIO_SHA="$(git -C /tmp/native-build/audiocpp rev-parse HEAD)"
AUDIO_SHORT="$(git -C /tmp/native-build/audiocpp rev-parse --short HEAD)"
AUDIO_DATE="$(git -C /tmp/native-build/audiocpp log -1 --format=%cI)"
echo "Checked out audio.cpp (${AUDIO_REF}): ${AUDIO_SHORT} (${AUDIO_DATE})"

{
  echo "export AUDIO_REF=${AUDIO_REF}"
  echo "export AUDIO_SHA=${AUDIO_SHA}"
  echo "export AUDIO_SHORT=${AUDIO_SHORT}"
  echo "export AUDIO_DATE=${AUDIO_DATE}"
} > /tmp/kora-audio-versions.env

if [ -n "${GITHUB_ENV:-}" ]; then
  {
    echo "AUDIO_REF=${AUDIO_REF}"
    echo "AUDIO_SHA=${AUDIO_SHA}"
    echo "AUDIO_SHORT=${AUDIO_SHORT}"
    echo "AUDIO_DATE=${AUDIO_DATE}"
  } >> "$GITHUB_ENV"
fi

# Patch CMakeLists.txt on Android cross-compile: drop -pedantic-errors so NDK/bionic headers never abort compilation,
# and ensure unbuffered stdout/stderr in CLI and server mains for clean Android ProcessBuilder log capture.
python3 - << 'PY_PATCH'
from pathlib import Path

cm = Path("/tmp/native-build/audiocpp/CMakeLists.txt")
src = cm.read_text(encoding="utf-8")
if "-pedantic-errors" in src:
    src = src.replace("    $<$<COMPILE_LANG_AND_ID:CXX,GNU,Clang>:-pedantic-errors>\n", "")
    cm.write_text(src, encoding="utf-8")
    print("Patched CMakeLists.txt: removed -pedantic-errors for Android NDK Clang compatibility")

for rel in ("app/cli/main.cpp", "app/server/main.cpp"):
    p = Path("/tmp/native-build/audiocpp") / rel
    if not p.is_file():
        continue
    s = p.read_text(encoding="utf-8")
    if "setvbuf(stderr" in s:
        continue
    for sig in ("int main(int argc, char** argv) {", "int main(int argc, char ** argv) {", "int main(int argc, char* argv[]) {"):
        if sig in s:
            s = "#include <cstdio>\n" + s.replace(
                sig,
                sig + "\n    std::setvbuf(stdout, nullptr, _IONBF, 0);\n    std::setvbuf(stderr, nullptr, _IONBF, 0);",
                1,
            )
            p.write_text(s, encoding="utf-8")
            print(f"Patched {rel} with unbuffered stdio")
            break
PY_PATCH

BUILD_DIR="/tmp/native-build/audiocpp/build-android-arm64"
rm -rf "$BUILD_DIR"

cmake -S /tmp/native-build/audiocpp -B "$BUILD_DIR" -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$ANDROID_NDK_HOME/build/cmake/android.toolchain.cmake" \
  -DANDROID_ABI=arm64-v8a \
  -DANDROID_PLATFORM=android-31 \
  -DANDROID_STL=c++_static \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_FLAGS="-O3 -march=armv8.2-a+fp16+dotprod -D_GNU_SOURCE" \
  -DCMAKE_CXX_FLAGS="-O3 -march=armv8.2-a+fp16+dotprod -D_GNU_SOURCE" \
  -DCMAKE_EXE_LINKER_FLAGS="-Wl,-z,max-page-size=16384 -Wl,-z,common-page-size=16384" \
  -DCMAKE_SHARED_LINKER_FLAGS="-Wl,-z,max-page-size=16384 -Wl,-z,common-page-size=16384" \
  -DBUILD_SHARED_LIBS=OFF \
  -DGGML_STATIC=ON \
  -DGGML_BACKEND_DL=OFF \
  -DGGML_NATIVE=OFF \
  -DGGML_OPENMP=OFF \
  -DGGML_LLAMAFILE=OFF \
  -DENGINE_ENABLE_NATIVE_CPU=OFF \
  -DENGINE_ENABLE_OPENMP=OFF \
  -DENGINE_ENABLE_LLAMAFILE=OFF \
  -DENGINE_ENABLE_NEON=ON \
  -DENGINE_ENABLE_CUDA=OFF \
  -DENGINE_ENABLE_HIP=OFF \
  -DENGINE_ENABLE_VULKAN=OFF \
  -DENGINE_ENABLE_WEBGPU=OFF \
  -DENGINE_ENABLE_SYCL=OFF \
  -DENGINE_ENABLE_METAL=OFF \
  -DENGINE_ENABLE_RKNN=OFF \
  -DENGINE_ENABLE_CPU_ALL_VARIANTS=OFF \
  -DENGINE_BUILD_TESTS=OFF \
  -DENGINE_BUILD_EXTENDED_TESTS=OFF \
  -DENGINE_BUILD_MODEL_TESTS=OFF \
  -DENGINE_BUILD_EXAMPLES=OFF \
  -DAUDIOCPP_DEPLOYMENT_BUILD=ON \
  -DAUDIOCPP_MODEL_SET=custom \
  -DAUDIOCPP_MODELS=zonos3 \
  -DAUDIOCPP_STATIC_ESPEAK=OFF \
  -DAUDIOCPP_BUILD_NATIVE_MODEL_MANAGER=OFF \
  -DAUDIOCPP_ZONOS3_TEXTNORM=OFF \
  -DAUDIOCPP_BUILD_C_API=OFF \
  -DAUDIOCPP_VERSION="${AUDIO_REF}"

cmake --build "$BUILD_DIR" --target audiocpp_cli audiocpp_server -j"$(nproc)"

CLI_BIN="$(find "$BUILD_DIR/bin" -maxdepth 2 -type f -name "audiocpp_cli" | head -n 1 || true)"
SRV_BIN="$(find "$BUILD_DIR/bin" -maxdepth 2 -type f -name "audiocpp_server" | head -n 1 || true)"

if [ -z "$CLI_BIN" ] || [ ! -f "$CLI_BIN" ]; then
  echo "ERROR: audiocpp_cli binary not produced" >&2
  exit 1
fi
cp -f "$CLI_BIN" "$OUT_DIR/libaudio_cli.so"

if [ -n "$SRV_BIN" ] && [ -f "$SRV_BIN" ]; then
  cp -f "$SRV_BIN" "$OUT_DIR/libaudio_server.so"
fi

STRIP_BIN="$(find "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" -name llvm-strip | head -n 1 || true)"
if [ -n "$STRIP_BIN" ]; then
  for so in "$OUT_DIR"/*.so; do
    "$STRIP_BIN" "$so" || true
  done
fi

chmod +x "$OUT_DIR"/*.so
ls -lh "$OUT_DIR"

python3 "$SCRIPT_DIR/verify_elf_16kb.py" "$OUT_DIR"
