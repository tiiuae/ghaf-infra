# SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  lib,
  config,
  options,
  ...
}:
lib.mkMerge [
  {
    sops.age = {
      keyFile = lib.mkDefault "/var/lib/sops-nix/key.txt";
      sshKeyPaths = lib.mkForce [ ];
    };
  }
  (lib.optionalAttrs (options.services ? baseline-reset) (
    lib.mkIf config.services.baseline-reset.enable (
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
  ))
]
