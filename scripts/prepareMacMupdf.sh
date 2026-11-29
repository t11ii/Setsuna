#!/bin/bash
# Print the prepared source directory to stdout. Build output goes to stderr.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
version=1.28.7
archiveName="mupdf-$version-source.tar.gz"
checksum=4052527c5064dc15033f8c2d842665afd409be520c9f52945ef703e5dec9d3ea
export MACOSX_DEPLOYMENT_TARGET=15.0
cache="$root/target/mupdf/mac-$(uname -m)-$MACOSX_DEPLOYMENT_TARGET"
src="$cache/mupdf-$version-source"
mkdir -p "$cache"
archive=${SUMIPDF_MUPDF_SOURCE_ARCHIVE:-"$root/vendor/$archiveName"}
if [[ ! -f "$archive" ]]; then
    if [[ -n "${SUMIPDF_MUPDF_SOURCE_ARCHIVE:-}" ]]; then echo "Missing $archive" >&2; exit 1; fi
    archive="$cache/$archiveName"
    if [[ ! -f "$archive" ]]; then
        download=$(mktemp "$cache/download.XXXXXX")
        trap 'rm -f "$download"' EXIT
        curl --fail --location --retry 3 --output "$download" "https://mupdf.com/downloads/archive/$archiveName"
        [[ "$(shasum -a 256 "$download" | cut -d ' ' -f 1)" == "$checksum" ]]
        mv "$download" "$archive"
    fi
fi
[[ "$(shasum -a 256 "$archive" | cut -d ' ' -f 1)" == "$checksum" ]] || { echo "MuPDF archive checksum mismatch" >&2; exit 1; }
if [[ ! -f "$src/Makefile" ]]; then
    extract=$(mktemp -d "$cache/extract.XXXXXX")
    tar -xzf "$archive" -C "$extract"
    mv "$extract/mupdf-$version-source" "$src"
    rmdir "$extract"
fi
make -C "$src" -j "${JOBS:-8}" build=release USE_SYSTEM_LIBS=no HAVE_GLUT=no HAVE_X11=no \
    HAVE_TESSERACT=no HAVE_LIBARCHIVE=no HAVE_CURL=no HAVE_ZINT=no HAVE_LEPTONICA=no \
    XCFLAGS="-DFZ_ENABLE_JS=0 -DFZ_ENABLE_OCR_OUTPUT=0" libs >&2
printf '%s\n' "$src"
