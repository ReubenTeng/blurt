#!/bin/bash
set -euo pipefail

# Run from your interactive login session. Keychain Access may ask you
# to unlock the login keychain or approve access to the signing key.
keychain=$(security login-keychain | sed -E 's/^[[:space:]]*"([^"]+)"[[:space:]]*$/\1/')
if security find-identity -v -p codesigning "$keychain" | grep '"Blurt Dev"$' >/dev/null; then
    printf '%s\n' 'Blurt Dev already exists.'
    exit 0
fi

umask 077
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cat > "$scratch/openssl.cnf" <<'CONF'
[req]
distinguished_name = dn
x509_extensions = extensions
prompt = no
[dn]
CN = Blurt Dev
[extensions]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CONF
openssl req -x509 -newkey rsa:3072 -nodes -days 3650 -config "$scratch/openssl.cnf" \
    -keyout "$scratch/key.pem" -out "$scratch/cert.pem"
password=$(openssl rand -hex 24)
openssl pkcs12 -export -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES \
    -inkey "$scratch/key.pem" -in "$scratch/cert.pem" -out "$scratch/blurt.p12" -passout "pass:$password"
security import "$scratch/blurt.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign
security add-trusted-cert -r trustRoot -p codeSign -k "$keychain" "$scratch/cert.pem"
security find-identity -v -p codesigning "$keychain"
