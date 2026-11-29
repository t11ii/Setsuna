#!/bin/sh
# Create a synthetic private key, signing certificate and PKCS#12 in a temporary test directory.
set -eu
umask 077
dir=${1:?pass a temporary output directory}
usage=${2:-digitalSignature}
purpose=${3:-1.3.6.1.5.5.7.3.36}
openssl=${OPENSSL:-openssl}
mkdir -p "$dir"
cat > "$dir/request.cnf" <<EOF
[req]
distinguished_name = subject
prompt = no
utf8 = yes
x509_extensions = extensions
[subject]
CN = 署名 試験
[extensions]
basicConstraints = critical,CA:FALSE
keyUsage = critical,$usage
extendedKeyUsage = $purpose
EOF
"$openssl" req -new -x509 -newkey rsa:2048 -nodes -sha256 -days 2 \
    -config "$dir/request.cnf" -keyout "$dir/key.pem" -out "$dir/cert.pem" 2>"$dir/keygen.log"
"$openssl" pkcs12 -export -inkey "$dir/key.pem" -in "$dir/cert.pem" \
    -name fixtureRSA -passout pass:sumi-test -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES \
    -macalg sha1 -out "$dir/signer.p12"
