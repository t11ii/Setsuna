#!/bin/bash
# Build a native app, its distribution ZIP, and the matching offline source ZIP.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
[[ "$(uname -s)" == Darwin ]] || { echo "Run this script on macOS." >&2; exit 1; }
export MACOSX_DEPLOYMENT_TARGET=15.0
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$root/target/macBuild}"
export SUMIPDF_MUPDF_DIR
SUMIPDF_MUPDF_DIR=$(bash scripts/prepareMacMupdf.sh)
archiveName=mupdf-1.28.7-source.tar.gz
archive=${SUMIPDF_MUPDF_SOURCE_ARCHIVE:-"$root/vendor/$archiveName"}
[[ -f "$archive" ]] || archive="$(dirname "$SUMIPDF_MUPDF_DIR")/$archiveName"
cargo build --locked --release --bin Setsuna
out="$root/target/distribution"
mkdir -p "$out"
stage=$(mktemp -d "$out/.mac-build.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Setsuna.app"
source="$stage/source"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$source/vendor" "$source/dist"
version=$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)
sed "s/@VERSION@/$version/g" assets/Info.plist > "$app/Contents/Info.plist"
cp "$CARGO_TARGET_DIR/release/Setsuna" "$app/Contents/MacOS/Setsuna"
cp assets/Setsuna.icns LICENSE THIRD-PARTY-NOTICES.md "$app/Contents/Resources/"
cp -R Cargo.toml Cargo.lock build.rs .cargo .github src scripts tests assets LICENSE README.md THIRD-PARTY-NOTICES.md "$source/"
mkdir -p "$source/android" "$source/docs/viewerArchitecture"
cp docs/viewerArchitecture/{rustViewerArchitecture.html,rustViewerArchitecture.json,reviewReceipt.json} "$source/docs/viewerArchitecture/"
rsync -a --exclude target --exclude .DS_Store android/ "$source/android/"
cp dist/signingGuide.md "$source/dist/"
cp "$archive" "$source/vendor/$archiveName"
vendor=${SUMIPDF_RUST_VENDOR:-"$root/vendor/rust"}
if [[ -d "$vendor" ]]; then
    cp -R "$vendor" "$source/vendor/rust"
else
    cargo vendor --locked --versioned-dirs "$source/vendor/rust" >/dev/null
fi
if ! grep -qF '[source.crates-io]' "$source/.cargo/config.toml"; then
    cat >> "$source/.cargo/config.toml" <<'TOML'

[source.crates-io]
replace-with = "vendored-sources"
[source.vendored-sources]
directory = "vendor/rust"
TOML
fi
(cd "$source" && cargo metadata --offline --locked --format-version 1 >/dev/null)
uv run --offline --no-project python scripts/macNotices.py "$SUMIPDF_MUPDF_DIR" "$source/vendor/rust" "$app/Contents/Resources/licenses"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - --identifier io.github.t11ii.Setsuna "$app"
codesign --verify --strict --deep "$app"
arch=$(uname -m)
case "$arch" in arm64) label=Arm64 ;; x86_64) label=X64 ;; *) echo "Unknown architecture $arch" >&2; exit 1 ;; esac
zip="SetsunaMac$label.zip"
ditto -c -k --norsrc --noextattr --noqtn --keepParent "$app" "$stage/$zip"
(cd "$source" && /usr/bin/zip -q -r -X "$stage/SetsunaSource.zip" . -x '*/.DS_Store' '.DS_Store' '*/__pycache__/*')
if [[ -e "$out/Setsuna.app" ]]; then mv "$out/Setsuna.app" "$stage/previous.app"; fi
mv "$app" "$out/Setsuna.app"
mv "$stage/$zip" "$stage/SetsunaSource.zip" "$out/"
printf '%s\n' "$out/Setsuna.app" "$out/$zip" "$out/SetsunaSource.zip"
