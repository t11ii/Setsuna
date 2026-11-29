#!/bin/sh
set -eu
umask 077
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/sumiIdentity.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
openssl=${OPENSSL:-openssl}
sh "$root/tests/macos/makeTestIdentity.sh" "$scratch/valid"
sh "$root/tests/macos/makeTestIdentity.sh" "$scratch/badUsage" keyEncipherment
sh "$root/tests/macos/makeTestIdentity.sh" "$scratch/badPurpose" digitalSignature serverAuth
# This end-entity certificate has no KU/EKU restriction; use the installed OpenSSL's default PBE.
sed '/^keyUsage/d; /^extendedKeyUsage/d' "$scratch/valid/request.cnf" > "$scratch/unrestricted.cnf"
"$openssl" req -new -x509 -key "$scratch/valid/key.pem" -days 2 -sha256 \
    -config "$scratch/unrestricted.cnf" -out "$scratch/unrestricted.pem"
"$openssl" pkcs12 -export -in "$scratch/unrestricted.pem" -inkey "$scratch/valid/key.pem" \
    -passout pass:sumi-test -out "$scratch/unrestricted.p12"
"$openssl" pkcs12 -export -nokeys -in "$scratch/valid/cert.pem" -passout pass:sumi-test \
    -certpbe PBE-SHA1-3DES -macalg sha1 -out "$scratch/publicOnly.p12"
printf 'invalid' > "$scratch/invalid.p12"
touch "$scratch/empty.p12"
# A second signer uses a hardware-key-compatible ECDSA algorithm and an intermediate CA.
cat > "$scratch/ca.cnf" <<'EOF'
[req]
distinguished_name = dn
[dn]
[ca]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
EOF
for key in root intermediate ec; do
    "$openssl" ecparam -name prime256v1 -genkey -noout -out "$scratch/$key.key"
done
"$openssl" req -x509 -new -key "$scratch/root.key" -days 2 -sha256 -subj '/CN=Setsuna Test Root' \
    -config "$scratch/ca.cnf" -extensions ca -out "$scratch/root.pem"
"$openssl" req -new -key "$scratch/intermediate.key" -subj '/CN=Setsuna Test Issuer' -out "$scratch/intermediate.csr"
"$openssl" x509 -req -in "$scratch/intermediate.csr" -CA "$scratch/root.pem" -CAkey "$scratch/root.key" \
    -set_serial 3 -days 2 -sha256 -extfile "$scratch/ca.cnf" -extensions ca -out "$scratch/intermediate.pem"
"$openssl" req -new -key "$scratch/ec.key" -config "$scratch/valid/request.cnf" -out "$scratch/ec.csr"
"$openssl" x509 -req -in "$scratch/ec.csr" -CA "$scratch/intermediate.pem" -CAkey "$scratch/intermediate.key" \
    -set_serial 0xf801 -days 2 -sha256 -extfile "$scratch/valid/request.cnf" -extensions extensions -out "$scratch/ec.pem"
cat "$scratch/intermediate.pem" "$scratch/root.pem" > "$scratch/chain.pem"
"$openssl" pkcs12 -export -in "$scratch/ec.pem" -inkey "$scratch/ec.key" -certfile "$scratch/chain.pem" \
    -name fixtureEC -passout pass:sumi-test -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -out "$scratch/ec.p12"
# OpenSSL writes one private key per PKCS#12. Java's keytool can put both independent keys in one file.
keytool=${KEYTOOL:-keytool}
if "$keytool" -help >/dev/null 2>&1; then
    for pfx in valid/signer.p12 ec.p12; do
        "$keytool" -importkeystore -noprompt -srckeystore "$scratch/$pfx" -srcstoretype PKCS12 \
            -srcstorepass sumi-test -destkeystore "$scratch/multi.p12" -deststoretype PKCS12 -deststorepass sumi-test
    done
else
    echo "JDK keytool unavailable; multi-identity fixture skipped." >&2
fi
xcrun clang -fobjc-arc -mmacosx-version-min=15.0 -Wall -Wextra \
    -I "$root/src/macos" "$root/tests/macos/IdentityTests.m" "$root/src/macos/identity.m" "$root/src/macos/detached_cms.m" \
    -framework Foundation -framework Security -o "$scratch/identityTests"
fingerprint=$("$openssl" x509 -in "$scratch/valid/cert.pem" -noout -fingerprint -sha1 | sed 's/.*=//;s/://g')
"$scratch/identityTests" "$scratch" "$fingerprint"
"$openssl" cms -verify -binary -inform DER -in "$scratch/signature.der" -content "$scratch/content.bin" \
    -certfile "$scratch/valid/cert.pem" -nointern -noverify -out "$scratch/verified.bin"
cmp "$scratch/content.bin" "$scratch/verified.bin"
"$openssl" cms -verify -binary -inform DER -in "$scratch/ec.der" -content "$scratch/content.bin" \
    -CAfile "$scratch/root.pem" -purpose any -out "$scratch/ecVerified.bin"
cmp "$scratch/content.bin" "$scratch/ecVerified.bin"
"$openssl" pkcs7 -inform DER -in "$scratch/ec.der" -print_certs > "$scratch/ecChain.txt"
test "$(grep -c 'BEGIN CERTIFICATE' "$scratch/ecChain.txt")" = 2
"$openssl" cms -inform DER -in "$scratch/signature.der" -cmsout -print > "$scratch/cms.txt"
grep -q 'algorithm: sha256' "$scratch/cms.txt"
grep -q 'eContent: <ABSENT>' "$scratch/cms.txt"
printf 'changed' >> "$scratch/content.bin"
if "$openssl" cms -verify -binary -inform DER -in "$scratch/signature.der" -content "$scratch/content.bin" \
    -noverify -out /dev/null 2>/dev/null; then
    echo "CMS verification accepted changed content" >&2
    exit 1
fi
echo "Synthetic PFX, RSA/ECDSA detached SHA-256 CMS, intermediate chain and tamper detection passed."
