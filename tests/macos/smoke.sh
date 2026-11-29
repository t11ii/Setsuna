#!/bin/bash
# Exercise the executable as installed in its app bundle.
set -euo pipefail
app=${1:?Pass the path to Setsuna.app}
bin="$app/Contents/MacOS/Setsuna"
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/codesign --verify --deep --strict "$app"
version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist")
[[ "$("$bin" --version)" == "Setsuna $version" ]]
uv run --offline --no-project python "$here/makeFixture.py" "$work/book.pdf" 240
"$bin" --inspect "$work/book.pdf" >"$work/info.json"
[[ "$(plutil -extract pages raw -o - "$work/info.json")" == 240 ]]
"$bin" --preview "$work/book.pdf" --page 240 --out "$work/page.png"
test -s "$work/page.png"
sh "$here/makeTestIdentity.sh" "$work/identity"
openssl pkcs12 -export -inkey "$work/identity/key.pem" -in "$work/identity/cert.pem" \
    -name 'Setsuna test' -out "$work/test.p12" -passout pass:fixture
sign() {
    printf 'fixture\n' | "$bin" --sign "$1" --out "$2" --page "$3" --rect .1,.2,.8,.35 \
        --pfx "$work/test.p12" --password-stdin
}
sign "$work/book.pdf" "$work/signed.pdf" 1
sign "$work/signed.pdf" "$work/twice.pdf" 240
if sign "$work/book.pdf" "$work/signed.pdf" 1; then exit 1; fi
if printf 'wrong\n' | "$bin" --sign "$work/book.pdf" --out "$work/rejected.pdf" --page 1 \
    --rect .1,.2,.8,.35 --pfx "$work/test.p12" --password-stdin; then exit 1; fi
test ! -e "$work/rejected.pdf"
mkdir "$work/nss"
certutil -N -d "sql:$work/nss" --empty-password
pdfsig -nssdir "sql:$work/nss" -nocert "$work/twice.pdf" >"$work/verified.txt"
[[ "$(grep -c 'Signature Validation: Signature is Valid' "$work/verified.txt")" == 2 ]]
uv run --offline --no-project python -c 'import pathlib,sys; a,b,c=map(lambda s:pathlib.Path(s).read_bytes(),sys.argv[1:]); assert b.startswith(a) and c.startswith(b)' "$work/book.pdf" "$work/signed.pdf" "$work/twice.pdf"
echo "Verified 240-page preview, two detached signatures, preserved revisions and exclusive saves."
