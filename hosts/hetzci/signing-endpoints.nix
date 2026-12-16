# SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  config,
  inputs,
  pkgs,
}:
let
  tampereUefi = inputs.ghaf-infra-pki.lib.yubiUefiPathsFor pkgs.stdenv.hostPlatform.system;
  uaeUefi = inputs.ghaf-infra-pki.lib.yubiUefiMasdarPathsFor pkgs.stdenv.hostPlatform.system;
  slsaDir = (inputs.ghaf-infra-pki.lib.slsaPathsFor pkgs.stdenv.hostPlatform.system).dir;
in
[
  {
    name = "tampere";
    socket = "tls://nethsm-gateway.sumu.vedenemo.dev:2345";
    certificates = {
      uefi = {
        db = tampereUefi.DB;
        pk = tampereUefi.PK;
        kek = tampereUefi.KEK;
      };
      ota = "${slsaDir}/nethsm-tampere-mca/GhafInfraSignOta-${config.services.ghaf-jenkins.envType}.pem";
    };
  }
  {
    name = "uae";
    socket = "tls://uae-nethsm-gateway.sumu.vedenemo.dev:2345";
    certificates = {
      uefi = {
        db = uaeUefi.DB;
        pk = uaeUefi.PK;
        kek = uaeUefi.KEK;
      };
      ota = "${slsaDir}/nethsm-uae-mca/GhafInfraSignOta-${config.services.ghaf-jenkins.envType}.pem";
    };
  }
]
