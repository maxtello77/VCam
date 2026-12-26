#!/usr/bin/env bash
# ============================================================
#  VCam build_all.sh — construye TODO el proyecto en un comando
#  Uso:  ./build_all.sh [--skip-ffmpeg] [--only-apk] [--only-module]
#  Salida:
#    out/vcam-v1.0.0-module.zip   → instalar en Magisk/KernelSU
#    out/VCam-1.0.0-release.apk  → app de control
# ============================================================
set -euo pipefail

VERSION="1.0.0"
ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="$ROOT/out"
NDK_DIR="${NDK_DIR:-$HOME/Android/Sdk/ndk/26.2.11394342}"
SDK_DIR="${SDK_DIR:-$HOME/Android/Sdk}"
FFMPEG_VER="6.1.1"
FF_BRANCH="n$FFMPEG_VER"
API_MIN=29
ABIS=("arm64-v8a" "armeabi-v7a")

SKIP_FFMPEG=false; ONLY_APK=false; ONLY_MODULE=false
for arg in "$@"; do
    case $arg in
        --skip-ffmpeg) SKIP_FFMPEG=true ;;
        --only-apk)    ONLY_APK=true ;;
        --only-module) ONLY_MODULE=true ;;
    esac
done

c()  { echo -e "\033[1;36m▶ $*\033[0m"; }
ok() { echo -e "\033[1;32m✓ $*\033[0m"; }
err(){ echo -e "\033[1;31m✗ $*\033[0m"; exit 1; }

command -v cmake  >/dev/null || err "cmake no instalado"
command -v ninja  >/dev/null || err "ninja no instalado (apt install ninja-build)"
[ -d "$NDK_DIR" ] || err "NDK no encontrado en $NDK_DIR (export NDK_DIR=...)"
[ -d "$SDK_DIR" ] || err "SDK no encontrado en $SDK_DIR (export SDK_DIR=...)"

mkdir -p "$OUT" "$ROOT/prebuilt" "$ROOT/module/engine"

# ============================================================
# FASE 1 — FFmpeg (una vez por ABI; cacheado en prebuilt/)
# ============================================================
build_ffmpeg() {
    local ABI=$1
    local PREFIX="$ROOT/prebuilt/ffmpeg/$ABI"
    [ -d "$PREFIX/lib" ] && { ok "ffmpeg $ABI cacheado"; return; }
    c "Compilando FFmpeg $FFMPEG_VER para$ABI (~10 min primera vez)"

    [ -d "$ROOT/ffmpeg-src" ] || \
        git clone --depth 1 -b "$FF_BRANCH" https://git.ffmpeg.org/ffmpeg.git "$ROOT/ffmpeg-src"

    local HOSTTAG="linux-x86_64"
    local CC CXX
    case $ABI in
        arm64-v8a)
            CC="$NDK_DIR/toolchains/llvm/prebuilt/$HOSTTAG/bin/aarch64-linux-android${API_MIN}-clang"
            EXTRA="--arch=aarch64" ;;
        armeabi-v7a)
            CC="$NDK_DIR/toolchains/llvm/prebuilt/$HOSTTAG/bin/armv7a-linux-androideabi${API_MIN}-clang"
            EXTRA="--arch=arm --cpu=armv7-a" ;;
    esac
    CXX="${CC}++"

    pushd "$ROOT/ffmpeg-src" >/dev/null
    make distclean 2>/dev/null || true
    ./configure \
        --cc="$CC" --cxx="$CXX" $EXTRA \
        --target-os=android --enable-cross-compile \
        --prefix="$PREFIX" \
        --enable-shared --disable-static --disable-programs --disable-doc \
        --disable-avdevice --disable-avfilter --disable-postproc \
        --disable-iconv --disable-sdl2 --disable-zlib \
        --disable-everything \
        --enable-avcodec --enable-avformat --enable-swscale \
        --enable-swresample --enable-avutil \
        --enable-decoder=h264,hevc,mjpeg,png,vp8,vp9 \
        --enable-parser=h264,hevc,mjpeg,vp8,vp9 \
        --enable-demuxer=rtsp,rtmp,flv,image2,mov,mp4,mjpeg \
        --enable-protocol=file,rtmp,rtmpt,rtmps,rtsp,http,https,tcp,udp \
        >/dev/null
    make -j"$(nproc)" >/dev/null
    make install >/dev/null STRIP="echo"
    popd >/dev/null
    ok "ffmpeg $ABI → $PREFIX"
}

if [ "$ONLY_APK" = false ]; then
    if [ "$SKIP_FFMPEG" = false ]; then
        for ABI in "${ABIS[@]}"; do build_ffmpeg "$ABI"; done
    fi
fi

# ============================================================
# FASE 2 — Motor nativo C++ (CMake + NDK, por ABI)
# ============================================================
build_engine() {
    local ABI=$1
    local BUILDDIR="$OUT/native-$ABI"
    local SDK_LEVEL=29
    if [ "$ABI" = "arm64-v8a" ]; then
        SDK_LEVEL=34
    fi
    c "Compilando motor C++ ($ABI)"
    cmake -G Ninja -B "$BUILDDIR" -S "$ROOT/native" \
        -DCMAKE_TOOLCHAIN_FILE="$NDK_DIR/build/cmake/android.toolchain.cmake" \
        -DANDROID_ABI="$ABI" \
        -DANDROID_PLATFORM=android-$API_MIN \
        -DANDROID_SDK=$SDK_LEVEL \
        -DCMAKE_BUILD_TYPE=Release \
        -DFFMPEG_ROOT="$ROOT/prebuilt/ffmpeg/$ABI" \
        > /dev/null

    local ENGDIR="$ROOT/module/engine/$ABI"
    mkdir -p "$ENGDIR"

    # Compilar apenas o core e HIDL (sem AIDL que precisa de headers AOSP)
    if ninja -C "$BUILDDIR" vcam_hidl vcam_core || ninja -C "$BUILDDIR" all; then
        cp -f "$BUILDDIR/"*.so                        "$ENGDIR/" 2>/dev/null || true
        cp -f "$BUILDDIR
