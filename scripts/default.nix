# SPDX-FileCopyrightText: 2022-2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{ self, inputs, ... }:
{
  flake.lib.mkVerificationTools = import ./verification-tools.nix;

  perSystem =
    { pkgs, ... }:
    let
      slsaDir = (inputs.ghaf-infra-pki.lib.slsaPathsFor pkgs.stdenv.hostPlatform.system).dir;
      uefiCertificates = pkgs.linkFarm "uefi-signing-certificates" {
        "tampere/uefi-ghaf-db.pem" =
          (inputs.ghaf-infra-pki.lib.yubiUefiPathsFor pkgs.stdenv.hostPlatform.system).DB;
        "uae/uefi-ghaf-db.pem" =
          (inputs.ghaf-infra-pki.lib.yubiUefiMasdarPathsFor pkgs.stdenv.hostPlatform.system).DB;
      };
      verificationTools = self.lib.mkVerificationTools {
        inherit pkgs;
        certificateDirectories.YubiHSM = [
          "${uefiCertificates}/tampere"
          "${uefiCertificates}/uae"
        ];
        certificateDirectories.NetHSM = [
          "${slsaDir}/nethsm-tampere-mca"
          "${slsaDir}/nethsm-uae-mca"
        ];
      };
    in
    {
      legacyPackages = { inherit verificationTools; };
      packages = verificationTools;
    };
}
