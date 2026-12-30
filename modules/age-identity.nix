# SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{ lib, config, ... }:
lib.mkMerge [
  {
    sops.age = {
      keyFile = lib.mkDefault "/var/lib/sops-nix/key.txt";
      sshKeyPaths = lib.mkForce [ ];
    };
  }
  (
    (lib.mkIf (
      if (lib.attrsets.hasAttr "baseline-reset" config.services) then
        config.services.baseline-reset.enable
      else
        false
    ))
      (
        let
          state = "/var/lib/baseline-reset";
        in
        {
          sops.age.keyFile = "${state}/age/key.txt";
          services.baseline-reset.persistentFiles = [
            "age/key.txt"
          ];
          systemd.tmpfiles.rules = [
            "d ${state}/age 0700 root root -"
            "z ${state}/age/key.txt 0400 root root -"
          ];
        }
      )
  )
]
