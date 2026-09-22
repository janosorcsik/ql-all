#!/bin/bash
#
# Builds the FFmpeg that QLAllVideoKit links: arm64 only, static, video-only.
#
# This project decodes single frames (Finder thumbnail, contact sheet) and
# reads container headers. It never plays anything, so there is
# no audio, no subtitle rendering, no filters, no encoders, no network. The
# result is ~8 MB against the ~45 MB of a general-purpose build.
#
# Output: Vendor/FFmpeg/{include,lib}  (gitignored; run once per machine via
# `make bootstrap`). Prereqs: brew install nasm meson ninja pkg-config
#
set -euo pipefail

FFMPEG_VERSION="8.1.3"
DAV1D_VERSION="1.5.4"
MACOS_MIN_VERSION="26.0"
ARCH="arm64"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
BUILD_DIR="$ROOT_DIR/build/ffmpeg"
OUTPUT_DIR="$ROOT_DIR/Vendor/FFmpeg"
INSTALL_DIR="$BUILD_DIR/install"
JOBS="$(sysctl -n hw.ncpu)"

# Containers worth previewing. Matroska covers webm and mk3d; mov covers
# mp4/m4v/3gp; asf is wmv; mpegps is vob; mpegts is m2t/ts.
DEMUXERS=(matroska avi mov asf flv mpegts mpegps mpegvideo ogg mxf rm nsv nuv wtv yuv4mpegpipe ivf dv m4v h264 hevc)
# Video codecs found in those containers. AV1 comes from dav1d. mjpeg/png
# also decode cover art when a container stores it as a video stream.
DECODERS=(h264 hevc vp8 vp9 libdav1d mpeg4 mpeg2video mpeg1video msmpeg4v1 msmpeg4v2 msmpeg4v3 wmv1 wmv2 wmv3 vc1 h263 theora mjpeg png rv10 rv20 rv30 rv40 flv vp6 vp6f vp6a dvvideo prores huffyuv ffv1 cinepak svq1 svq3 vp3 msvideo1 rawvideo indeo3 indeo4 indeo5 mpeg4video)
PARSERS=(h264 hevc vp8 vp9 av1 mpeg4video mpegvideo vc1 mjpeg png h263 dvdsub)

for tool in nasm meson ninja pkg-config; do
    command -v "$tool" >/dev/null || { echo "missing $tool: brew install nasm meson ninja pkg-config"; exit 1; }
done

mkdir -p "$BUILD_DIR"
cd "$BUILD_DIR"

# --- sources ---------------------------------------------------------------
if [ ! -d "ffmpeg-$FFMPEG_VERSION" ]; then
    echo "==> downloading ffmpeg $FFMPEG_VERSION"
    curl -fL -o ffmpeg.tar.xz "https://ffmpeg.org/releases/ffmpeg-${FFMPEG_VERSION}.tar.xz"
    tar xf ffmpeg.tar.xz && rm ffmpeg.tar.xz
fi
if [ ! -d "dav1d-$DAV1D_VERSION" ]; then
    echo "==> downloading dav1d $DAV1D_VERSION"
    curl -fL -o dav1d.tar.bz2 "https://code.videolan.org/videolan/dav1d/-/archive/${DAV1D_VERSION}/dav1d-${DAV1D_VERSION}.tar.bz2"
    tar xf dav1d.tar.bz2 && rm dav1d.tar.bz2
fi

# --- dav1d -----------------------------------------------------------------
if [ ! -f "$INSTALL_DIR/lib/libdav1d.a" ]; then
    echo "==> building dav1d"
    rm -rf dav1d-build && mkdir dav1d-build
    cat > dav1d-build/cross.txt <<EOF
[binaries]
c = 'clang'
cpp = 'clang++'
ar = 'ar'
strip = 'strip'

[built-in options]
c_args = ['-arch', '$ARCH', '-mmacosx-version-min=$MACOS_MIN_VERSION']
c_link_args = ['-arch', '$ARCH', '-mmacosx-version-min=$MACOS_MIN_VERSION']

[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
EOF
    meson setup dav1d-build "dav1d-$DAV1D_VERSION" \
        --prefix="$INSTALL_DIR" --cross-file=dav1d-build/cross.txt \
        --default-library=static --buildtype=release \
        -Denable_tools=false -Denable_tests=false -Denable_examples=false
    ninja -C dav1d-build
    ninja -C dav1d-build install
fi

# --- ffmpeg ----------------------------------------------------------------
echo "==> configuring ffmpeg"
rm -rf ffmpeg-build && mkdir ffmpeg-build && cd ffmpeg-build
export PKG_CONFIG_PATH="$INSTALL_DIR/lib/pkgconfig"

enable_list() { local kind=$1; shift; for item in "$@"; do printf -- "--enable-%s=%s " "$kind" "$item"; done; }

# shellcheck disable=SC2046
"../ffmpeg-$FFMPEG_VERSION/configure" \
    --prefix="$INSTALL_DIR" \
    --arch="$ARCH" --target-os=darwin --enable-cross-compile \
    --cc=clang --cxx=clang++ \
    --pkg-config-flags="--static" \
    --extra-cflags="-arch $ARCH -mmacosx-version-min=$MACOS_MIN_VERSION" \
    --extra-ldflags="-arch $ARCH -mmacosx-version-min=$MACOS_MIN_VERSION" \
    --enable-static --disable-shared --enable-pic \
    --enable-gpl --enable-version3 \
    --disable-programs --disable-doc \
    --disable-debug --disable-network \
    --disable-everything \
    --disable-avdevice --disable-avfilter --disable-swresample \
    --disable-encoders --disable-muxers --disable-hwaccels \
    --disable-audiotoolbox --disable-videotoolbox \
    --disable-iconv --disable-securetransport --disable-sdl2 --disable-xlib \
    --enable-libdav1d \
    --enable-protocol=file \
    $(enable_list demuxer "${DEMUXERS[@]}") \
    $(enable_list decoder "${DECODERS[@]}") \
    $(enable_list parser "${PARSERS[@]}")

echo "==> building ffmpeg"
make -j"$JOBS"
make install

# --- output ----------------------------------------------------------------
# Only the two gitignored directories: module.modulemap and shim.h next to
# them are tracked, and wiping the whole folder took them along.
rm -rf "$OUTPUT_DIR/lib" "$OUTPUT_DIR/include"
mkdir -p "$OUTPUT_DIR/lib" "$OUTPUT_DIR/include"
cp -R "$INSTALL_DIR/include/"* "$OUTPUT_DIR/include/"
for lib in libavcodec libavformat libavutil libswscale libdav1d; do
    cp "$INSTALL_DIR/lib/$lib.a" "$OUTPUT_DIR/lib/"
done
echo ""
echo "==> $OUTPUT_DIR"
du -sh "$OUTPUT_DIR/lib"/*.a
