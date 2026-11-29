#!/bin/bash
# Cross-build the Windows x64 GUI on macOS using the Rust x86_64-pc-windows-gnu
# target, GNU make and the x86_64-w64-mingw32 GCC/binutils toolchain. The
# Windows CI uses prepareMupdf.ps1 and MSVC. The corresponding-source ZIP
# includes the pinned MuPDF tarball and the locked Rust crates for offline use.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
target_dir=${CARGO_TARGET_DIR:-"$root/target"}
mkdir -p "$target_dir"
target_dir=$(cd "$target_dir" && pwd)
work=$(mktemp -d "$target_dir/crossWindows.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

archive_name=mupdf-1.28.7-source.tar.gz
archive=${SUMIPDF_MUPDF_SOURCE_ARCHIVE:-"$root/vendor/$archive_name"}
if [[ ! -f "$archive" ]]; then
    if [[ -n "${SUMIPDF_MUPDF_SOURCE_ARCHIVE:-}" ]]; then
        echo "Missing MuPDF source archive at $archive" >&2
        exit 1
    fi
    archive="$work/$archive_name"
    curl --fail --location --retry 3 --output "$archive" "https://mupdf.com/downloads/archive/$archive_name"
fi
expected=4052527c5064dc15033f8c2d842665afd409be520c9f52945ef703e5dec9d3ea
read -r actual _ < <(shasum -a 256 < "$archive")
if [[ "$actual" != "$expected" ]]; then
    echo "Unexpected SHA-256 for $archive" >&2
    exit 1
fi
tar -xzf "$archive" -C "$work"
export SUMIPDF_MUPDF_DIR="$work/mupdf-1.28.7-source"

# This builds the unmodified MuPDF sources. The portable C implementation
# avoids GCC assuming SSE4.1 intrinsics on every supported x64 processor.
make -C "$SUMIPDF_MUPDF_DIR" -j "${JOBS:-8}" OS=MINGW build=release \
    CC=x86_64-w64-mingw32-gcc CXX=x86_64-w64-mingw32-g++ \
    AR=x86_64-w64-mingw32-ar RANLIB=x86_64-w64-mingw32-ranlib LD=x86_64-w64-mingw32-ld \
    USE_SYSTEM_LIBS=no HAVE_GLUT=no HAVE_X11=no HAVE_TESSERACT=no HAVE_LIBARCHIVE=no \
    HAVE_CURL=no HAVE_ZINT=no HAVE_LEPTONICA=no HAVE_LIBCRYPTO=no mujs=no extract=no \
    XCFLAGS="-DARCH_HAS_SSE=0 -DOCR_DISABLED -DFZ_ENABLE_OCR_OUTPUT=0 -DTOFU_CJK_LANG=1" libs
cargo build --target-dir "$target_dir" --release --locked --offline --target x86_64-pc-windows-gnu --bin Setsuna
printf '%s\n' "$target_dir/x86_64-pc-windows-gnu/release/Setsuna.exe"
