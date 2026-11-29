#!/usr/bin/env bash
# Run against a booted, dedicated emulator with ANDROID_SERIAL set explicitly.
set -euo pipefail
if [[ $# != 1 || ! -f $1 ]]; then
    echo 'Usage: ANDROID_SERIAL=emulator-5554 bash tests/android/smoke.sh path/to/SetsunaAndroidUnsigned.apk' >&2
    exit 2
fi
sdk=${ANDROID_HOME:-${ANDROID_SDK_ROOT:?Set ANDROID_HOME to the Android SDK}}
adb=("$sdk/platform-tools/adb" -s "${ANDROID_SERIAL:?Set ANDROID_SERIAL to your test emulator}")
signer="$sdk/build-tools/${ANDROID_BUILD_TOOLS:-36.0.0}/apksigner"
root=$(cd "$(dirname "$0")/../.." && pwd)
pkg=io.github.t11ii.setsuna
if [[ $("${adb[@]}" shell pm path "$pkg") == package:* ]]; then
    echo "Choose a clean test emulator. $pkg is already installed on $ANDROID_SERIAL." >&2
    exit 1
fi
stage=$(mktemp -d "${TMPDIR:-/tmp}/setsunaSmoke.XXXXXX")
name="${stage##*/}.pdf"
remote_xml="/data/local/tmp/${stage##*/}.xml"
media=content://media/external_primary/downloads
uri=''
installed=false
cleanup() {
    if $installed; then "${adb[@]}" uninstall "$pkg" >/dev/null || true; fi
    if [[ -n $uri ]]; then "${adb[@]}" shell content delete --uri "$uri" >/dev/null || true; fi
    "${adb[@]}" shell rm -f "$remote_xml" >/dev/null || true
    rm -rf "$stage"
}
trap cleanup EXIT

openssl rand -hex 24 > "$stage/pass"
keytool -genkeypair -noprompt -keystore "$stage/smoke.p12" -storetype PKCS12 \
    -storepass:file "$stage/pass" -alias smoke -keyalg RSA -keysize 2048 -validity 1 -dname 'CN=Setsuna CI'
"$signer" sign --ks "$stage/smoke.p12" --ks-key-alias smoke --ks-pass "file:$stage/pass" \
    --out "$stage/test.apk" "$1"
"$signer" verify "$stage/test.apk"
"${adb[@]}" install "$stage/test.apk"
installed=true
"${adb[@]}" shell wm dismiss-keyguard

wait_for_ui() {
    local expected=$1 attempt
    for attempt in {1..12}; do
        if "${adb[@]}" shell uiautomator dump "$remote_xml" >/dev/null 2>&1 &&
                "${adb[@]}" exec-out cat "$remote_xml" > "$stage/window.xml" &&
                grep -Fq "package=\"$pkg\"" "$stage/window.xml" && grep -Fq "$expected" "$stage/window.xml"; then
            return 0
        fi
        if ! "${adb[@]}" shell pidof "$pkg" >/dev/null; then break; fi
        sleep 0.5
    done
    echo "The emulator did not show $expected." >&2
    [[ ! -s "$stage/window.xml" ]] || cat "$stage/window.xml" >&2
    "${adb[@]}" logcat -b crash -d -t 60 >&2 || true
    return 1
}
"${adb[@]}" shell am start -W -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n "$pkg/.MainActivity"
wait_for_ui 'text="Open PDF"'

# The shell owns this test file in MediaStore and can grant its URI to the reader.
uv run --offline --no-project python "$root/tests/macos/makeFixture.py" "$stage/three.pdf" 3
"${adb[@]}" shell content insert --uri "$media" --bind "_display_name:s:$name" --bind mime_type:s:application/pdf
row=$("${adb[@]}" shell "content query --uri '$media' --projection _id --where \"_display_name='$name'\"")
id=$(printf '%s\n' "$row" | sed -n 's/^Row: 0 _id=\([0-9][0-9]*\)\r*$/\1/p')
[[ $id =~ ^[0-9]+$ ]] || { echo "Could not locate $name in MediaStore: $row" >&2; exit 1; }
uri="$media/$id"
"${adb[@]}" shell -T content write --uri "$uri" < "$stage/three.pdf"
"${adb[@]}" shell am start -W --grant-read-uri-permission -a android.intent.action.VIEW \
    -d "$uri" -t application/pdf -n "$pkg/.MainActivity"
wait_for_ui 'content-desc="PDF document, page 1 of 3, zoom 100%"'

# The fixture puts black text at (55, 700) on a white 600-by-800-point first page.
for attempt in {1..12}; do
    "${adb[@]}" exec-out screencap > "$stage/screen.raw"
    if uv run --offline --no-project python - "$stage/window.xml" "$stage/screen.raw" <<'PY'
import re
import struct
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

view = next(n for n in ET.parse(sys.argv[1]).iter('node') if n.get('content-desc', '').startswith('PDF document, page '))
left, top, right, bottom = map(int, re.findall(r'\d+', view.attrib['bounds']))
raw = Path(sys.argv[2]).read_bytes()
width, height, fmt = struct.unpack_from('<III', raw)
header = len(raw) - width * height * 4
if fmt != 1 or header not in (12, 16):
    sys.exit(f'Unexpected screencap format {fmt}, header {header} bytes')
scale = (right - left) / 600
x0, x1 = left + round(48 * scale), min(right, left + round(350 * scale))
y0, y1 = top + round(68 * scale), min(bottom, top + round(108 * scale))
assert 0 <= x0 < x1 <= width and 0 <= y0 < y1 <= height
ink = paper = 0
for y in range(y0, y1, 2):
    for x in range(x0, x1, 2):
        offset = header + (width * y + x) * 4
        rgb = raw[offset:offset + 3]
        ink += max(rgb) < 95
        paper += min(rgb) > 220
sys.exit(0 if ink >= 12 and paper > ink else 1)
PY
    then
        echo 'Launcher, three-page PDF and rendered first-page text passed.'
        exit 0
    fi
    sleep 0.5
done
echo 'The three-page document opened, but its first-page text did not render.' >&2
exit 1
