#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2022-2025 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0

set -e          # exit immediately if a command fails
set -E          # exit immediately if a command fails (subshells)
set -u          # treat unset variables as an error and exit
set -o pipefail # exit if any pipeline command fails

# This script is a helper to archive a ghaf release

################################################################################

TMPDIR="$(mktemp -d --suffix .tmpbuild)"
MYNAME=$(basename "$0")
RED='' NONE=''

# Expected arguments and their defaults if not passed in environment
# variables. We intentionally don't want these variables to be command-line
# options.
STORAGE_REGION="${STORAGE_REGION:-hel1}"
STORAGE_URL="${STORAGE_URL:=https://hel1.your-objectstorage.com}"
BUCKET="${BUCKET:=ghaf-artifacts-dev}"
ACCESS_KEY="${ACCESS_KEY:=}"
SECRET_KEY="${SECRET_KEY:=}"
OCI_REGISTRY="${OCI_REGISTRY:=registry.vedenemo.dev}"
OCI_REPOSITORY="${OCI_REPOSITORY:=/${OCI_NAMESPACE:-ghaf}/ghaf-release-candidate}"
REQUIRE_RELEASE_ATTESTATION="${REQUIRE_RELEASE_ATTESTATION:=true}"
RELEASE_POLICY_FILE="${RELEASE_POLICY_FILE:-/etc/jenkins/release-policy.yaml}"
PROVENANCE_POLICY_FILE="${PROVENANCE_POLICY_FILE:-/etc/jenkins/provenance-trust-policy.yaml}"

release_targets=(
  "packages.aarch64-linux.nvidia-jetson-orin-agx-debug"
  "packages.aarch64-linux.nvidia-jetson-orin-nx-debug"
  "packages.x86_64-linux.intel-laptop-debug"
  "packages.x86_64-linux.intel-laptop-debug-installer"
  "packages.x86_64-linux.intel-laptop-storeDisk-debug-installer"
  "packages.x86_64-linux.nvidia-jetson-orin-agx-debug-from-x86_64"
  "packages.x86_64-linux.nvidia-jetson-orin-nx-debug-from-x86_64"
)

################################################################################

usage() {
  cat <<EOF
Usage: $MYNAME [-h] [-v] (-a ARTIFACTS | -o OCI_TAG) -t GHAF_VERSION

Archive Ghaf release to a permanent storage.
Assumes storage credentials are exported in environment variables ACCESS_KEY and SECRET_KEY.
STORAGE_URL and STORAGE_REGION may be overridden for another Hetzner region.
RELEASE_POLICY_FILE selects the trusted local policy (default: /etc/jenkins/release-policy.yaml).
PROVENANCE_POLICY_FILE selects the provenance trust policy (default: /etc/jenkins/provenance-trust-policy.yaml).


Options:
  -h    Print this help message
  -v    Set the script verbosity to DEBUG
  -a    Specify a path to legacy v1 ARTIFACTS (v2 requires -o)
  -o    Specify an OCI tag to pull release artifacts from the registry
  -t    Specify a ghaf release tag/version name, e.g. 'ghaf-25.12.1'


Examples:

  Archive artifacts from the given path:
    $ ./$MYNAME -t ghaf-25.12.1 -a /local/path/to/artifacts/

  Archive artifacts from an OCI registry tag:
    $ ./$MYNAME -t ghaf-25.12.1 -o release-20260603_123242705-29e9ef6e98ef9a589b5814fe438ba94601df1bdc

EOF
}

################################################################################

print_err() {
  printf "${RED}Error:${NONE} %b\n" "$1" >&2
}

on_exit() {
  echo "[+] Removing tmpdir: '$TMPDIR'"
  rm -fr "$TMPDIR"
}

argparse() {
  OPTIND=1
  DEBUG="false"
  ARTIFACTS=""
  OCI_TAG=""
  GHAF_VERSION=""
  while getopts "hva:o:t:" copt; do
    case "${copt}" in
    h)
      usage
      exit 0
      ;;
    v)
      DEBUG="true"
      ;;
    a)
      ARTIFACTS="$OPTARG"
      ;;
    o)
      OCI_TAG="$OPTARG"
      ;;
    t)
      GHAF_VERSION="$OPTARG"
      ;;
    *)
      print_err "unrecognized option"
      usage
      exit 1
      ;;
    esac
  done
  shift $((OPTIND - 1))
  if [[ -n $* ]]; then
    print_err "unsupported positional argument(s): '$*'"
    exit 1
  fi
  if [[ -z $ARTIFACTS && -z $OCI_TAG ]]; then
    print_err "missing mandatory option (-a or -o)"
    usage
    exit 1
  fi
  if [[ -n $ARTIFACTS && -n $OCI_TAG ]]; then
    print_err "options -a and -o are mutually exclusive"
    usage
    exit 1
  fi
  if [[ -z $GHAF_VERSION ]]; then
    echo "missing mandatory option (-t)"
    usage
    exit 1
  fi
  if [[ -z $ACCESS_KEY || -z $SECRET_KEY ]]; then
    print_err "missing storage credential environment variables"
    usage
    exit 1
  fi
  if [[ -n $ARTIFACTS && ! -d $ARTIFACTS ]]; then
    print_err "invalid ARTIFACTS directory path (-a)"
    usage
    exit 1
  fi
}

exit_unless_command_exists() {
  if ! command -v "$1" &>/dev/null; then
    print_err "command '$1' is not installed (Hint: are you inside a nix-shell?)"
    exit 1
  fi
}

is_release_target() {
  candidate="$1"
  for target in "${release_targets[@]}"; do
    if [[ $candidate == "$target" ]]; then
      return 0
    fi
  done
  return 1
}

verify_authorized_signature() {
  if ! jq -e --arg purpose "$1" --arg key "$4" \
    '.[$purpose] | any(. == $key)' <<<"$release_signing_keys" >/dev/null; then
    print_err "signing key is not authorized for $1: $4"
    return 1
  fi
  verify-signature "$@"
}

verify_signatures() {
  dir="$1"
  manifest="$dir/manifest.json"

  if [[ ! -f $manifest ]]; then
    print_err "missing manifest: $dir"
    exit 1
  fi
  if ! image_count=$(jq -re '(.images // (if .image then [.image] else [] end)) | length' "$manifest"); then
    print_err "missing images entry in manifest: $manifest"
    exit 1
  fi
  if [[ $image_count -eq 0 ]]; then
    print_err "missing image: $dir"
    exit 1
  fi
  if ! prov_rel=$(jq -re '.attestations.provenance.path' "$manifest"); then
    print_err "missing provenance entry in manifest: $manifest"
    exit 1
  fi
  prov="$dir/$prov_rel"
  if [[ -z $prov_rel ]]; then
    print_err "missing nix_build provenance file: $dir"
    exit 1
  fi
  if ! prov_sig_rel=$(jq -re '.attestations.provenance.signature.path' "$manifest"); then
    print_err "missing provenance signature entry in manifest: $manifest"
    exit 1
  fi
  prov_sig="$dir/$prov_sig_rel"
  if [[ -z $prov_sig_rel ]]; then
    print_err "missing nix_build provenance signature: $dir"
    exit 1
  fi
  if ! prov_signing_key=$(jq -re '.attestations.provenance.signature.signing_key' "$manifest"); then
    print_err "missing provenance signing key in manifest: $manifest"
    exit 1
  fi
  while IFS=$'\t' read -r img_rel img_sig_rel img_signing_key; do
    img="$dir/$img_rel"
    if [[ -z $img_rel ]]; then
      print_err "missing image: $dir"
      exit 1
    fi
    img_sig="$dir/$img_sig_rel"
    if [[ -z $img_sig_rel ]]; then
      print_err "missing image signature: $dir"
      exit 1
    fi
    if [[ -z $img_signing_key ]]; then
      print_err "missing image signing key: $dir"
      exit 1
    fi
    echo "[+] Verifying: $img"
    if ! verify_authorized_signature image "$img" "$img_sig" "$img_signing_key"; then
      print_err "failed verifying image signature"
      print_err "  image: $img"
      print_err "  signature: $img_sig"
      exit 1
    fi
  done < <(jq -re '(.images // (if .image then [.image] else [] end))[] | [.path // "", .signature.path // "", .signature.signing_key // ""] | @tsv' "$manifest")
  if ! verify_authorized_signature provenance "$prov" "$prov_sig" "$prov_signing_key"; then
    print_err "failed verifying provenance signature"
    print_err "  provenance: $prov"
    print_err "  signature: $prov_sig"
    exit 1
  fi
  policy-checker uefi "$dir" --policy "$PROVENANCE_POLICY_FILE" \
    --release-policy "$RELEASE_POLICY_FILE" --release-target "$2"
  verify_release_attestation "$dir"
}

expected_oci_digest() {
  dir="$1"
  if [[ -f "$dir/oci-reference" ]]; then
    reference="$(<"$dir/oci-reference")"
    if [[ $reference == *@* ]]; then
      printf '%s\n' "${reference##*@}"
      return
    fi
  fi
  if [[ -f "$dir/oci-result.json" ]]; then
    jq -re '.primary.digest | select(type == "string" and length > 0)' "$dir/oci-result.json"
    return
  fi
  return 1
}

verify_release_attestation() {
  dir="$1"
  if [[ $REQUIRE_RELEASE_ATTESTATION != "true" ]]; then
    echo "[+] Skipping release attestation verification"
    return 0
  fi

  release_attestation="$dir/attestations/release-policy.json"
  release_attestation_sig="$release_attestation.sig"
  if [[ ! -f $release_attestation ]]; then
    print_err "missing release policy attestation: $release_attestation"
    exit 1
  fi
  if [[ ! -f $release_attestation_sig ]]; then
    print_err "missing release policy attestation signature: $release_attestation_sig"
    exit 1
  fi

  if ! release_signing_key=$(jq -re '.predicate.signing_key' "$release_attestation"); then
    print_err "missing release policy signing key: $release_attestation"
    exit 1
  fi
  if ! verify_authorized_signature release "$release_attestation" "$release_attestation_sig" "$release_signing_key"; then
    print_err "failed verifying release policy attestation signature"
    print_err "  attestation: $release_attestation"
    print_err "  signature: $release_attestation_sig"
    exit 1
  fi

  if ! jq -e '.predicate.passed == true' "$release_attestation" >/dev/null; then
    print_err "release policy attestation did not pass: $release_attestation"
    exit 1
  fi

  if ! digest="$(expected_oci_digest "$dir")"; then
    print_err "missing or unreadable OCI digest metadata for release attestation: $dir"
    exit 1
  fi
  if ! attested_digest="$(jq -re '.predicate.artifact.digest' "$release_attestation")"; then
    print_err "release policy attestation is missing artifact digest: $release_attestation"
    exit 1
  fi
  if [[ $attested_digest != "$digest" ]]; then
    print_err "release policy attestation digest mismatch"
    print_err "  expected: $digest"
    print_err "  attested: $attested_digest"
    exit 1
  fi
}

pull_artifacts_from_oci() {
  tag="$1"
  artifactsdir="$TMPDIR/oci-artifacts"

  if [[ $tag == */* || $tag == *@* || $tag == *:* ]]; then
    print_err "OCI release archival requires a tag, not a reference: $tag"
    exit 1
  fi

  mkdir -p "$artifactsdir"
  pulled_targets=0
  for target_name in "${release_targets[@]}"; do
    oci_target_name="${target_name#packages.}"
    oci_target_name="${oci_target_name,,}"
    target_reference="$OCI_REGISTRY$OCI_REPOSITORY/$oci_target_name:$tag"
    target_dir="$artifactsdir/$target_name"

    mkdir -p "$target_dir"
    echo "[+] Pulling release artifacts from OCI: $target_reference"
    manifest_log="$target_dir/oras-manifest-fetch.log"
    if ! resolved_digest=$(oras resolve "$target_reference" 2>"$manifest_log"); then
      if grep -Eiq "(not found|manifest unknown|name unknown)" "$manifest_log"; then
        echo "[+] Skipping missing OCI target: $target_reference"
        rm -rf "$target_dir"
        continue
      fi
      cat "$manifest_log" >&2
      print_err "failed checking OCI target: $target_reference"
      exit 1
    fi
    rm -f "$manifest_log"
    resolved_reference="$OCI_REGISTRY$OCI_REPOSITORY/$oci_target_name@$resolved_digest"
    if ! (cd "$target_dir" && ghaf-fetch --primary "$resolved_reference"); then
      print_err "failed pulling OCI target: $resolved_reference"
      exit 1
    fi
    manifest="$target_dir/manifest.json"
    if [[ ! -f $manifest ]]; then
      print_err "missing manifest pulled from OCI reference: $resolved_reference"
      exit 1
    fi

    if ! manifest_target=$(jq -re '.target' "$manifest"); then
      print_err "missing target entry in OCI manifest: $manifest"
      exit 1
    fi
    if [[ $manifest_target != "$target_name" ]]; then
      print_err "unexpected target in OCI manifest: expected '$target_name', got '$manifest_target'"
      exit 1
    fi

    # Referrers must never add to or overwrite the primary artifact's output.
    if [[ -e "$target_dir/attestations" || -L "$target_dir/attestations" ||
      -e "$target_dir/test-results" || -L "$target_dir/test-results" ]]; then
      print_err "unexpected attestation or test-result directory in primary artifact"
      exit 1
    fi
    while read -r role artifact_type referrer_files; do
      read -r -a referrer_paths <<<"$referrer_files"
      layer_args=()
      if [[ $role != - ]] && jq -e '.schema_version == 2' "$manifest" >/dev/null; then
        if ! jq -e --arg role "$role" '.attestations[$role] != null' "$manifest" >/dev/null; then
          continue
        fi
        layer_digest=$(jq -er --arg role "$role" '.attestations[$role].digest.sha256' "$manifest")
        layer_args=(--layer-digest "sha256:$layer_digest")
      fi
      referrer_dir=$(mktemp -d "$TMPDIR/referrer.XXXXXX")
      (cd "$referrer_dir" && ghaf-fetch --referrer "$artifact_type" "${layer_args[@]}" "$resolved_reference")
      [[ -n $(find "$referrer_dir" -mindepth 1 -print -quit) ]] || continue
      if [[ $artifact_type == application/vnd.ghaf.test-results.v1 ]]; then
        if [[ ! -f "$referrer_dir/test-results.tar" || -L "$referrer_dir/test-results.tar" ]]; then
          print_err "missing regular test-results.tar in referrer"
          exit 1
        fi
        test_results_dir=$(mktemp -d "$TMPDIR/test-results.XXXXXX")
        tar --extract --no-same-owner --no-same-permissions --file "$referrer_dir/test-results.tar" --directory "$test_results_dir"
        referrer_dir="$test_results_dir"
        if [[ -n $(find "$referrer_dir" ! -type f ! -type d -print -quit) ]]; then
          print_err "test results must contain only regular files and directories"
          exit 1
        fi
      fi
      for path in "${referrer_paths[@]}"; do
        [[ -e "$referrer_dir/$path" || -L "$referrer_dir/$path" ]] || continue
        if [[ -L "$referrer_dir/$path" || $(realpath "$referrer_dir/$path") != "$referrer_dir/"* ||
          ($path != test-results && ! -f "$referrer_dir/$path") ]]; then
          print_err "invalid referrer path: $path"
          exit 1
        fi
        mkdir -p "$(dirname "$target_dir/$path")"
        cp -rT -- "$referrer_dir/$path" "$target_dir/$path"
      done
    done <<'REFERRERS'
provenance application/vnd.in-toto+json attestations/provenance.json attestations/provenance.json.sig
uefi_provenance application/vnd.ghaf.uefi-provenance.v1+json attestations/uefi-provenance.json attestations/uefi-provenance.json.sig
source_vsa application/vnd.dev.sigstore.bundle.v0.3+json attestations/source-vsa.sigstore.json
sbom_cyclonedx application/vnd.cyclonedx+json attestations/sbom.cdx.json
sbom_spdx application/spdx+json attestations/sbom.spdx.json
sbom_csv text/csv attestations/sbom.csv
- application/vnd.ghaf.release-attestation.v1+json attestations/release-policy.json attestations/release-policy.json.sig
- application/vnd.ghaf.test-results.v1 test-results test-results.json
REFERRERS
    printf '%s\n' "$resolved_reference" >"$target_dir/oci-reference"
    pulled_targets=$((pulled_targets + 1))
  done

  if [[ $pulled_targets -eq 0 ]]; then
    print_err "no release targets found in OCI registry for tag: $tag"
    exit 1
  fi

  ARTIFACTS="$artifactsdir"
}

tag_oci_release_artifacts() {
  for dir in "$ARTIFACTS"/*/; do
    target_name="$(basename "$dir")"
    if ! is_release_target "$target_name"; then
      continue
    fi

    source_reference_file="$dir/oci-reference"
    if [[ ! -f $source_reference_file ]]; then
      print_err "missing resolved OCI reference for release artifact: $target_name"
      exit 1
    fi
    source_reference="$(<"$source_reference_file")"

    echo "[+] Tagging OCI release artifact: $source_reference"
    oras manifest fetch --registry-config "$OCI_REGISTRY_CONFIG" "$source_reference" >/dev/null
    oras tag \
      --registry-config "$OCI_REGISTRY_CONFIG" \
      "$source_reference" \
      "$GHAF_VERSION" \
      ghaf-latest
  done
}

prepare_artifacts() {
  artifactsdir="$1"
  for dir in "$artifactsdir"/*/; do
    target_name="$(basename "$dir")"
    # Skip unless target_name is listed in the release target list
    if ! is_release_target "$target_name"; then
      continue
    fi
    echo "[+] Release artifact: $target_name"
    manifest="$dir/manifest.json"

    if [[ -z $OCI_TAG ]] && jq -e '.schema_version == 2' "$manifest" >/dev/null; then
      print_err "full-output release archives require OCI retrieval (-o); local files are not bound to the release attestation"
      exit 1
    fi

    # verify signatures
    verify_signatures "$dir" "$target_name"

    mkdir -p "$TMPDIR/$target_name"
    ln -s "$manifest" "$TMPDIR/$target_name/manifest.json"

    if jq -e '.schema_version == 2' "$manifest" >/dev/null; then
      if ! output_path=$(jq -re '.output.path // empty' "$manifest"); then
        print_err "missing output directory in manifest: $manifest"
        exit 1
      fi
      if [[ $output_path == /* || /$output_path/ == */../* ]]; then
        print_err "output path must stay within the target directory: $output_path"
        exit 1
      fi
      mkdir -p "$(dirname "$TMPDIR/$target_name/$output_path")"
      ln -s "$dir/$output_path" "$TMPDIR/$target_name/$output_path"
    else
      while IFS=$'\t' read -r image image_sig; do
        mkdir -p "$(dirname "$TMPDIR/$target_name/$image")"
        mkdir -p "$(dirname "$TMPDIR/$target_name/$image_sig")"
        ln -s "$dir/$image" "$TMPDIR/$target_name/$image"
        ln -s "$dir/$image_sig" "$TMPDIR/$target_name/$image_sig"
      done < <(jq -re '(.images // (if .image then [.image] else [] end))[] | [.path // "", .signature.path // ""] | @tsv' "$manifest")
    fi

    # attestations
    if [[ -d "$dir/attestations" ]]; then
      ln -s "$dir/attestations" "$TMPDIR/$target_name/attestations"
    fi
    if [[ -f "$dir/oci-result.json" ]]; then
      ln -s "$dir/oci-result.json" "$TMPDIR/$target_name/oci-result.json"
    fi
    # test-results output
    if [[ -d "$dir/test-results" ]]; then
      ln -s "$dir/test-results" "$TMPDIR/$target_name/test-results"
    fi
    if [[ -f "$dir/test-results.json" ]]; then
      ln -s "$dir/test-results.json" "$TMPDIR/$target_name/test-results.json"
    fi

    # Create a release tarball
    tarball=${target_name#"packages."} # strip possible 'packages.' prefix
    mkdir -p "$TMPDIR/archived"
    tar -h -c -f "$TMPDIR/archived/$tarball.tar" -C "$TMPDIR" "$target_name"
  done
  echo "[+] Release content:"
  tree --noreport -I archived -l "$TMPDIR"
  echo "[+] Release archive:"
  tree --noreport "$TMPDIR/archived"
  if [[ ! -d "$TMPDIR/archived" ]]; then
    print_err "nothing to archive"
    exit 1
  fi
}

################################################################################

main() {
  # Colorize output if stdout is to a terminal (and not to pipe or file)
  if [[ -t 1 ]]; then
    RED='\033[1;31m'
    NONE='\033[0m'
  fi
  argparse "$@"
  if [[ ! -r $RELEASE_POLICY_FILE ]]; then
    print_err "cannot read release policy: $RELEASE_POLICY_FILE"
    exit 1
  fi
  case "${REQUIRE_RELEASE_ATTESTATION,,}" in
  true | 1 | yes | y | on)
    REQUIRE_RELEASE_ATTESTATION="true"
    ;;
  false | 0 | no | n | off)
    REQUIRE_RELEASE_ATTESTATION="false"
    ;;
  *)
    print_err "invalid REQUIRE_RELEASE_ATTESTATION value: '$REQUIRE_RELEASE_ATTESTATION' (expected true or false)"
    exit 1
    ;;
  esac
  if [[ $DEBUG == "true" ]]; then set -x; fi
  trap on_exit EXIT
  exit_unless_command_exists rclone
  exit_unless_command_exists tar
  exit_unless_command_exists realpath
  exit_unless_command_exists tree
  exit_unless_command_exists jq
  exit_unless_command_exists yq
  exit_unless_command_exists policy-checker
  release_signing_keys=$(yq -o=json '.signing_keys' "$RELEASE_POLICY_FILE")

  # Prepare the release archive from artifacts
  if [[ -n $OCI_TAG ]]; then
    if [[ -z ${OCI_PASSWORD:-} ]]; then
      print_err "OCI_PASSWORD is required when tagging release artifacts"
      exit 1
    fi
    exit_unless_command_exists oras
    exit_unless_command_exists ghaf-fetch
    OCI_REGISTRY_CONFIG="$TMPDIR/oras-auth/config.json"
    mkdir -p "${OCI_REGISTRY_CONFIG%/*}"
    printf '%s\n' "$OCI_PASSWORD" | oras login \
      -u "${OCI_USERNAME:-jenkins}" \
      --password-stdin \
      --registry-config "$OCI_REGISTRY_CONFIG" \
      "$OCI_REGISTRY"
    pull_artifacts_from_oci "$OCI_TAG"
  else
    ARTIFACTS="$(realpath "$ARTIFACTS")"
  fi
  prepare_artifacts "$ARTIFACTS"

  # Upoload the archive to Hetzner
  echo "[+] Uploading release tar archives to Hetzner"
  RCLONE_S3_ACCESS_KEY_ID="$ACCESS_KEY" \
    RCLONE_S3_SECRET_ACCESS_KEY="$SECRET_KEY" \
    rclone copy "$TMPDIR/archived" \
    -v --ignore-existing --s3-no-check-bucket \
    ":s3:$BUCKET/$GHAF_VERSION" \
    --s3-provider Hetzner --s3-region "$STORAGE_REGION" \
    --s3-endpoint "$STORAGE_URL"

  if [[ -n $OCI_TAG ]]; then
    tag_oci_release_artifacts
  fi
}

main "$@"

################################################################################
