#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
: "${SUMIPDF_MUPDF_DIR:?Set SUMIPDF_MUPDF_DIR to a prepared MuPDF 1.28.7 tree.}"
export MACOSX_DEPLOYMENT_TARGET=15.0
export CARGO_TARGET_DIR="$root/target/macWindowTest"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
uv run --offline --no-project python tests/macos/makeFixture.py "$scratch/book.pdf" 240
uv run --offline --no-project python tests/macos/makeFixture.py "$scratch/second.pdf" 3
clang -fobjc-arc -fblocks -Wall -Werror -c tests/macos/WindowProbe.m -o "$scratch/probe.o"
cargo rustc --release --locked --bin Setsuna -- -C "link-arg=$scratch/probe.o"
"$CARGO_TARGET_DIR/release/Setsuna" "$scratch/book.pdf"
