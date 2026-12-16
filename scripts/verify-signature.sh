#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2022-2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0

set -euo pipefail

usage() {
  cat <<EOF
Usage: $(basename "$0") MODE ARTIFACT SIGNATURE SIGNING_KEY
       $(basename "$0") certificate SHA256 SIGNING_KEY

Verify the signature of image, provenance, or release attestation file with the
configured certificates named after the PKCS#11 key object in the manifest.
The certificate mode checks the SHA-256 digest of a trusted certificate.

Options:
  MODE: either 'provenance', 'release', or 'image'.
  ARTIFACT: the original file to verify.
  SIGNATURE: the signature file to verify against.
  SIGNING_KEY: PKCS#11 URI from the signature's signing_key manifest field.
EOF
  exit 1
}

case "${1:-}:$#" in
image:4 | provenance:4 | release:4)
  ARTIFACT=$2
  SIGNATURE=$3
  SIGNING_KEY=$4
  ;;
certificate:3)
  [[ $2 =~ ^[0-9a-f]{64}$ ]] || usage
  SIGNING_KEY=$3
  ;;
*) usage ;;
esac

if [[ $SIGNING_KEY != pkcs11:* ]]; then
  echo "Invalid signing key URI: $SIGNING_KEY" >&2
  exit 1
fi

parameters=";${SIGNING_KEY#pkcs11:};"
if [[ $parameters =~ \;token=([^\;]+)\; ]]; then
  token="${BASH_REMATCH[1]}"
else
  echo "Signing key URI has no token: $SIGNING_KEY" >&2
  exit 1
fi
if [[ $parameters =~ \;object=([^\;]+)\; ]]; then
  object="${BASH_REMATCH[1]}"
else
  echo "Signing key URI has no object: $SIGNING_KEY" >&2
  exit 1
fi
if [[ ! $object =~ ^[[:alnum:]_.-]+$ ]]; then
  echo "Invalid signing key object: $object" >&2
  exit 1
fi

directories=$(jq -er --arg token "$token" '
  .[$token] | if length > 0 then .[] else error("no certificate directories for token: " + $token) end
' "$SIGNATURE_CERTIFICATE_DIRECTORIES_FILE")

certificate_found=false
while IFS= read -r directory; do
  CERT="$directory/$object.pem"
  [[ -f $CERT ]] || continue
  certificate_found=true

  case "$1" in
  certificate)
    if ! digest=$(sha256sum <"$CERT") || [[ ${digest%% *} != "$2" ]]; then
      continue
    fi
    echo "Verified certificate digest: $CERT"
    exit 0
    ;;
  image)
    if ! openssl dgst -sha256 \
      -verify <(openssl x509 -pubkey -noout -in "$CERT" 2>/dev/null) \
      -signature "$SIGNATURE" "$ARTIFACT" >/dev/null 2>&1; then
      continue
    fi
    ;;
  provenance | release)
    if ! openssl pkeyutl -verify -inkey "$CERT" -certin \
      -sigfile "$SIGNATURE" -in "$ARTIFACT" -rawin >/dev/null 2>&1; then
      continue
    fi
    ;;
  esac
  echo "Verified signature using certificate: $CERT"
  exit 0
done <<<"$directories"

if [[ $certificate_found == false ]]; then
  echo "Certificate not found in configured directories: $object.pem (token=$token)" >&2
elif [[ $1 == certificate ]]; then
  echo "No trusted certificate matches the digest for: $SIGNING_KEY" >&2
else
  echo "No trusted certificate verified the signature for: $SIGNING_KEY" >&2
fi
exit 1
