#!/usr/bin/env bash
# Print the verified source directory. Build the two static libraries for one ABI.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
version=1.28.7
name="mupdf-$version-source"
cache=${SETSUNA_ANDROID_BUILD:-"$root/target/androidBuild"}
archive=${SUMIPDF_MUPDF_SOURCE_ARCHIVE:-"$root/vendor/$name.tar.gz"}
mkdir -p "$cache"
if [[ ! -f "$archive" ]]; then
    if [[ -n "${SUMIPDF_MUPDF_SOURCE_ARCHIVE:-}" ]]; then echo "Missing $archive" >&2; exit 1; fi
    archive="$cache/$name.tar.gz"
    if [[ ! -f "$archive" ]]; then
        download=$(mktemp "$cache/download.XXXXXX")
        trap 'rm -f "$download"' EXIT
        curl -fLsS --retry 3 "https://mupdf.com/downloads/archive/$name.tar.gz" -o "$download"
        mv "$download" "$archive"
    fi
fi
printf '%s  %s\n' 4052527c5064dc15033f8c2d842665afd409be520c9f52945ef703e5dec9d3ea "$archive" | shasum -a 256 -c - >&2
if [[ ! -d "$cache/$name" ]]; then
    temp=$(mktemp -d "$cache/.extract.XXXXXX")
    tar -xzf "$archive" -C "$temp"
    mv "$temp/$name" "$cache/$name"
    rmdir "$temp"
fi
case "${1:-}" in
  arm64-v8a) triple=aarch64-linux-android ;;
  x86_64) triple=x86_64-linux-android ;;
  *) echo "Expected arm64-v8a or x86_64" >&2; exit 1 ;;
esac
sdk=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}
ndk=${ANDROID_NDK_HOME:-"$sdk/ndk/28.2.13676358"}
tools=("$ndk"/toolchains/llvm/prebuilt/*/bin)
bin=${tools[0]}
[[ -x "$bin/${triple}26-clang" ]] || { echo "Android NDK r28c is required at $ndk" >&2; exit 1; }
make -C "$cache/$name" -j "${JOBS:-8}" OS=Android build=release "build_prefix=$1/" \
    CC="$bin/${triple}26-clang" CXX="$bin/${triple}26-clang++" AR="$bin/llvm-ar" RANLIB="$bin/llvm-ranlib" \
    USE_SYSTEM_LIBS=no HAVE_OBJCOPY=no HAVE_GLUT=no HAVE_X11=no HAVE_TESSERACT=no HAVE_LIBARCHIVE=no \
    HAVE_CURL=no HAVE_ZINT=no HAVE_LEPTONICA=no HAVE_LIBCRYPTO=no \
    XCFLAGS="-fPIC -ffunction-sections -fdata-sections -DFZ_ENABLE_JS=0 -DFZ_ENABLE_OCR_OUTPUT=0" libs >&2
printf '%s\n' "$cache/$name"
