# SPDX-FileCopyrightText: 2022-2025 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  buildGoModule,
  lib,
  makeWrapper,
  jq,
  openssl,
  verify-signature,
  uefiCertificate,
  ...
}:
buildGoModule {
  pname = "policy-checker";
  version = "0.1";

  src = lib.cleanSource ./src;
  vendorHash = "sha256-0P/vmGoSYBSj4lLyw56vn8jEOP9innq53QXpLrXUKf0=";
  nativeBuildInputs = [ makeWrapper ];
  nativeCheckInputs = [
    jq
    openssl
  ];
  preCheck = ''
    export RELEASE_POLICY_FILE=${../../slsa/release-policy.yaml}
    export PROVENANCE_POLICY_FILE=${../../slsa/provenance-trust-policy.yaml}
    export VERIFY_SIGNATURE_SCRIPT=${../../scripts/verify-signature.sh}
  '';
  postInstall = ''
    wrapProgram $out/bin/policy-checker --prefix PATH : "${verify-signature}/bin" \
      ${lib.optionalString (
        uefiCertificate != null
      ) "--set-default JENKINS_UEFI_CERTIFICATE_FILE ${lib.escapeShellArg (toString uefiCertificate)}"}
  '';
}
