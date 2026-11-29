#!/usr/bin/env bash
# Build a universal APK with the Android SDK, NDK and Rust. Signing keys stay outside the tree.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
sdk=${ANDROID_HOME:-${ANDROID_SDK_ROOT:?Set ANDROID_HOME to the Android SDK}}
ndk=${ANDROID_NDK_HOME:-"$sdk/ndk/28.2.13676358"}
bin_dirs=("$ndk"/toolchains/llvm/prebuilt/*/bin)
bin=${bin_dirs[0]}
bt="$sdk/build-tools/${ANDROID_BUILD_TOOLS:-36.0.0}"
android_jar="$sdk/platforms/${ANDROID_PLATFORM:-android-36}/android.jar"
[[ -f "$android_jar" && -x "$bt/apksigner" ]] || { echo "Check ANDROID_PLATFORM and ANDROID_BUILD_TOOLS." >&2; exit 1; }
build=${SETSUNA_ANDROID_BUILD:-"$root/target/androidBuild"}
out="$root/target/distribution"
mkdir -p "$build" "$out"
stage=$(mktemp -d "$build/apk.XXXXXX")
trap 'rm -rf "$stage"' EXIT
assets="$stage/assets"
mkdir -p "$stage"/{classes,dex,generated} "$assets/licenses" "$stage/empty"
version=$(sed -n 's/^version = "\([^"]*\)"/\1/p' Cargo.toml | head -1)
IFS=. read -r major minor patch <<< "$version"
version_code=$((major * 1000000 + minor * 1000 + patch))

for abi in arm64-v8a x86_64; do
    case "$abi" in
      arm64-v8a) triple=aarch64-linux-android ;;
      x86_64) triple=x86_64-linux-android ;;
    esac
    cc="$bin/${triple}26-clang"
    cxx="$bin/${triple}26-clang++"
    src=$(bash scripts/prepareAndroidMupdf.sh "$abi")
    libs="$src/build/$abi/release"
    cargo build --locked --offline --release --target "$triple" --target-dir "$build/rust" --manifest-path android/core/Cargo.toml
    dest="$stage/lib/$abi"
    mkdir -p "$dest"
    for unit in pdf viewport; do
        "$cc" -std=c11 -D_POSIX_C_SOURCE=200809L -O2 -fPIC -fvisibility=hidden -Wall -Werror -I"$src/include" \
            -c "android/jni/$unit.c" -o "$stage/$unit.o"
    done
    "$cxx" -shared -static-libstdc++ -Wl,-soname,libsetsuna.so,-z,defs,-z,max-page-size=16384,--gc-sections \
        -Wl,--exclude-libs,ALL "$stage/pdf.o" "$stage/viewport.o" -Wl,--start-group \
        "$build/rust/$triple/release/libsetsuna_viewport.a" "$libs/libmupdf.a" "$libs/libmupdf-third.a" \
        -Wl,--end-group -ljnigraphics -landroid -llog -ldl -lm -lz -o "$dest/libsetsuna.so"
    "$bin/llvm-strip" --strip-unneeded "$dest/libsetsuna.so"
done
cp LICENSE THIRD-PARTY-NOTICES.md "$assets/"
uv run --no-project --offline python scripts/macNotices.py "$src" "$stage/empty" "$assets/licenses"
mkdir -p "$assets/licenses/ndk" "$assets/licenses/rust"
cp "$ndk/NOTICE" "$ndk/NOTICE.toolchain" "$assets/licenses/ndk/"
cp "$(rustc --print sysroot)/share/doc/rust/COPYRIGHT-library.html" "$assets/licenses/rust/"
"$bt/aapt2" compile --dir android/res -o "$stage/res.zip"
"$bt/aapt2" link -I "$android_jar" --manifest android/AndroidManifest.xml "$stage/res.zip" \
    -A "$assets" --java "$stage/generated" --min-sdk-version 26 --target-sdk-version 35 \
    --version-name "$version" --version-code "$version_code" -o "$stage/base.apk"
find android/src "$stage/generated" -name '*.java' > "$stage/java-files"
javac -encoding UTF-8 --release 8 -Xlint:-options -classpath "$android_jar" -d "$stage/classes" @"$stage/java-files"
jar cf "$stage/classes.jar" -C "$stage/classes" .
"$bt/d8" --min-api 26 --lib "$android_jar" --output "$stage/dex" "$stage/classes.jar"
mv "$stage/dex/classes.dex" "$stage/"
(cd "$stage" && zip -q -0 base.apk classes.dex lib/*/libsetsuna.so)
"$bt/zipalign" -P 16 -f 4 "$stage/base.apk" "$stage/aligned.apk"
if [[ -n "${SETSUNA_ANDROID_KEYSTORE:-}" ]]; then
    pass=${SETSUNA_ANDROID_STORE_PASS_FILE:?Set the path of the keystore password file}
    key_args=()
    if [[ -n "${SETSUNA_ANDROID_KEY_PASS_FILE:-}" && "$SETSUNA_ANDROID_KEY_PASS_FILE" != "$pass" ]]; then
        key_args=(--key-pass "file:$SETSUNA_ANDROID_KEY_PASS_FILE")
    fi
    "$bt/apksigner" sign --ks "$SETSUNA_ANDROID_KEYSTORE" --ks-key-alias "${SETSUNA_ANDROID_KEY_ALIAS:-setsuna}" \
        --ks-pass "file:$pass" ${key_args[@]+"${key_args[@]}"} \
        --out "$stage/SetsunaAndroid.apk" "$stage/aligned.apk"
    "$bt/apksigner" verify --verbose "$stage/SetsunaAndroid.apk"
    name=SetsunaAndroid.apk
else
    name=SetsunaAndroidUnsigned.apk
    mv "$stage/aligned.apk" "$stage/$name"
fi
"$bt/zipalign" -c -P 16 4 "$stage/$name"
mv "$stage/$name" "$out/$name"
printf '%s\n' "$out/$name"
