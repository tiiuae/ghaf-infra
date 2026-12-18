<!--
SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
SPDX-License-Identifier: CC-BY-SA-4.0
-->

# Build type: Jenkins UEFI signing v1

Build type URI:
`https://github.com/tiiuae/ghaf-infra/blob/main/slsa/v1.0/L1/uefi-buildtype.md`.

This build type describes the UEFI signing step performed by the Ghaf Jenkins
pipeline after a Nix build. It uses the SLSA Provenance v1 predicate
(`https://slsa.dev/provenance/v1`) in an in-toto Statement v1.

The Nix build provenance remains in `attestations/provenance.json`. The UEFI
statement is written to `attestations/uefi-provenance.json` and signed using the
existing provenance signing key, with a detached signature at
`attestations/uefi-provenance.json.sig`. The target manifest records its path
and signature metadata under `attestations.uefi_provenance`.

An image target that requests UEFI signing requires signing keys and build
provenance. Jenkins records the request in the target manifest and in the signed
Nix statement. It verifies the chain after signing and fails the build before
publication and hardware testing if verification fails. Jenkins also signs the
main image separately.

## Inputs

`buildDefinition.externalParameters.input` is the signer input path relative to
the unsigned Nix output directory. It identifies the disk/installer image, or
the sysupdate manifest for a sysupdate target. For NVIDIA Orin disk images
and initial x86 Secure A/B images (`target.secure_ab_initial`), the input is `.`
because the signer consumes the entire unsigned build output directory.

The platform records these `internalParameters`:

- `signer`: the command selected by the pipeline: `uefisign`, `uefisign-orin`,
  `uefi-sign-x86-ab`, or `uefi-sign-sysupdate`. Older attestations may record `uefisign-simple`,
  the previous Orin signer.
- `signing_key`: the PKCS#11 URI actually selected for UEFI signing.

`resolvedDependencies` contains:

1. The unsigned output descriptor from the Nix build provenance, selected by its
   resolved store-path URI. Its digest is copied unchanged so the two statements
   link by digest. For ordinary Nix directory outputs this is the SHA-256 of the
   NAR serialization, **not** a hash of an individual image file.
2. The Nix build provenance file, identified by its bundle-relative URI and
   SHA-256 of its exact bytes.
3. The resolved signer executable, identified by its absolute Nix store path and
   SHA-256 of its file contents. The store path and script contents identify the
   implementation and its packaged references.
4. The UEFI certificate file supplied to the signer, identified by its path and
   SHA-256 of its file contents.

The original statement supplies the source and Nix build metadata. The UEFI
statement describes the subsequent transformation without copying those fields.

## Outputs and execution

Each `subject` is a file returned by the signer, identified by its path relative
to the signer's output directory in `name` and the SHA-256 of its exact bytes in
`digest.sha256`. The pipeline recursively inventories that directory immediately
after the signer succeeds. Nested paths and companion files are included
without filtering by extension. The complete signer output is retained under
`output/`, preserving the subject names, including any `signed_` prefix.
Subject names are relative to that directory, not to `manifest.json`.

Only signer outputs are subjects. Temporary OTA verification files, the OTA
manifest signature created separately by Jenkins, and detached CI image
signatures are produced after this inventory and are not included.

The pipeline invokes the selected signer with the configured certificate,
selected UEFI key URI, unsigned input and temporary output directory. It hashes
every returned file before adding OTA and main-image signatures. The pipeline
then writes the statement and signs it with the provenance key.

`runDetails.builder.id` is the Jenkins controller URL. Its `version.ghaf-infra`
is the controller's NixOS configuration revision, identifying the infrastructure
implementation. `metadata.invocationId` is the Jenkins build URL. `startedOn`
and `finishedOn` are UTC timestamps covering UEFI signer execution, before
output hashing, subsequent OTA signing and provenance generation.

The statement and its signature are published as an OCI referrer with artifact
type `application/vnd.ghaf.uefi-provenance.v1+json`. The statement layer uses
`application/vnd.in-toto+json`. The distinct artifact type preserves existing
consumers that discover Nix build provenance by artifact type. Local artifacts
and release archives retain both statements under `attestations/`.

The verifier checks both detached signatures against local trust and the
provenance keys allowed for each signed builder ID. It matches the builder and
invocation across statements and checks the dependency on the exact Nix statement
bytes and the matching Nix output URI and digest. The local policy authorizes
the signer, input and UEFI key. The signer dependency must identify the
authorized signer's Nix store executable and record a SHA-256 digest. The
certificate dependency must match the SHA-256 of the locally configured UEFI
certificate. Every consumed signer output must match its exact subject name and
SHA-256.
