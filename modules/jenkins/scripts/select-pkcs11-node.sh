#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2022-2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0

set -euo pipefail

if [[ $# -ne 1 || $1 == -* ]]; then
  echo "Usage: select-pkcs11-node PURPOSE" >&2
  echo "Use secure-ab to select both UEFI and OTA keys on one endpoint." >&2
  echo "Try JENKINS_SIGNING_KEYS_FILE URIs in order across JENKINS_PKCS11_ENDPOINTS_FILE endpoints." >&2
  echo "SOCKET_TIMEOUT: timeout per probe (default: 75s)." >&2
  exit 1
fi

purpose=$1
ota_keys=
if [[ $purpose == secure-ab ]]; then
  purpose=uefi
  ota_keys=$(jq -er '.ota | if length > 0 then .[] else error("no OTA signing keys") end' "$JENKINS_SIGNING_KEYS_FILE")
fi

keys=$(jq -er --arg purpose "$purpose" '
  .[$purpose] | if length > 0 then .[] else error("no keys for signing purpose") end
' "$JENKINS_SIGNING_KEYS_FILE")
endpoints=
direct_certificates=null
if [[ -n ${JENKINS_PKCS11_ENDPOINTS_FILE:-} ]]; then
  endpoints=$(jq -ce '
    if length > 0 then .[] else error("no proxy endpoints") end
  ' "$JENKINS_PKCS11_ENDPOINTS_FILE")
elif [[ -n ${JENKINS_SIGNING_CERTIFICATES_FILE:-} ]]; then
  direct_certificates=$(<"$JENKINS_SIGNING_CERTIFICATES_FILE")
fi

if [[ -n ${YUBIHSM_PIN:-} ]]; then
  signing_pin=$YUBIHSM_PIN
elif [[ -n ${JENKINS_SIGNING_PIN_FILE:-} ]]; then
  signing_pin=$(<"$JENKINS_SIGNING_PIN_FILE")
else
  signing_pin=
fi
# Allow time for Nebula tunnels to recover while bounding how long an
# unreachable proxy delays selection.
SOCKET_TIMEOUT="${SOCKET_TIMEOUT:-75s}"

probe_key() {
  local uri=$1 socket=$2 objects
  echo "[>] Checking $uri${socket:+ on $socket}" >&2
  objects=$(GNUTLS_PIN="$signing_pin" PKCS11_PROXY_SOCKET="$socket" \
    timeout "$SOCKET_TIMEOUT" p11tool --provider "$JENKINS_PKCS11_MODULE" \
    --login --list-all-privkeys --only-urls "$uri") &&
    [[ $objects == pkcs11:* ]]
}

select_key() {
  local uri=$1 endpoint=${2:-null} certificates=null socket ota_uri='' candidate
  socket=$(jq -r '.socket // ""' <<<"$endpoint") || return 1
  if [[ $purpose == uefi ]]; then
    certificates=$(jq -ce --argjson direct "$direct_certificates" --arg otaKeys "$ota_keys" '
      (if . == null then $direct else .certificates end)
      | select(.uefi.db and ($otaKeys == "" or (.uefi.pk and .uefi.kek and .ota)))
    ' <<<"$endpoint") || return 1
  fi
  if ! probe_key "$uri" "$socket"; then
    return 1
  fi

  if [[ -n $ota_keys ]]; then
    while IFS= read -r candidate; do
      if probe_key "$candidate" "$socket"; then
        ota_uri=$candidate
        break
      fi
    done <<<"$ota_keys"
    [[ -n $ota_uri ]] || return 1
  fi

  jq \
    --arg uri "$uri" --argjson certificates "$certificates" --arg otaUri "$ota_uri" '
      {uri: $uri, socket, region: .name, certificates: $certificates, otaUri: $otaUri}
      | with_entries(select(.value != null and .value != ""))
    ' <<<"$endpoint"
}

while IFS= read -r uri; do
  if [[ -n $endpoints ]]; then
    while IFS= read -r endpoint; do
      if select_key "$uri" "$endpoint"; then
        exit 0
      fi
    done <<<"$endpoints"
  elif select_key "$uri"; then
    exit 0
  fi
done <<<"$keys"

echo "No available signing key for '$1'" >&2
exit 1
