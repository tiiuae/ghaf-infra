# SPDX-FileCopyrightText: 2022-2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  pkgs,
  config,
  inputs,
  lib,
  ...
}:
{
  config = lib.mkIf config.services.ghaf-jenkins.signing.enable {
    sops.secrets = {
      tls-pks-file = {
        owner = "jenkins";
        group = "wheel";
        mode = "0440";
      };
      yubihsm-pin = {
        owner = "jenkins";
        group = "wheel";
        mode = "0440";
      };
    };

    services.ghaf-jenkins.signing = {
      pinFile = config.sops.secrets.yubihsm-pin.path;
      proxy = {
        enable = true;
        endpoints = import ./signing-endpoints.nix { inherit config inputs pkgs; };
        tlsPskFile = config.sops.secrets.tls-pks-file.path;
      };
      keys = {
        ota = [
          "pkcs11:token=NetHSM;object=GhafInfraSignOta-${config.services.ghaf-jenkins.envType}"
        ];
        provenance = [
          "pkcs11:token=NetHSM;object=GhafInfraSignProv-${config.services.ghaf-jenkins.envType}"
        ];
        release = [
          "pkcs11:token=NetHSM;object=GhafInfraSignReleasePolicy"
        ];
        image = [
          "pkcs11:token=NetHSM;object=GhafInfraSignECP256-${config.services.ghaf-jenkins.envType}"
        ];
        uefi = [
          # "pkcs11:token=NetHSM;object=uefi-ghaf-db"
          "pkcs11:token=YubiHSM;object=uefi-ghaf-db"
        ];
      };
    };
  };
}
