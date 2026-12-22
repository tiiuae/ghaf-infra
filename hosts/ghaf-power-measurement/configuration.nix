# SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  machines,
  self,
  lib,
  pkgs,
  ...
}:
let
  inherit (self.packages.${pkgs.stdenv.hostPlatform.system}) measure-power;
in
{
  imports = with self.nixosModules; [
    raspberry-pi-cm4
    openssh
    common
    team-devenv
    team-testers
  ];

  system.stateVersion = "26.11";
  networking.hostName = "ghaf-power-measurement";

  services.fail2ban.enable = lib.mkForce false;

  environment.systemPackages = [ measure-power ];

  users.groups.power-meter = { };
  users.users.power-meter = {
    isSystemUser = true;
    group = "power-meter";
    extraGroups = [ "i2c" ];
    home = "/var/lib/power-meter";
    createHome = true;
    homeMode = "0700";
    useDefaultShell = true;
    linger = true;
    openssh.authorizedKeys.keys = map (agent: "restrict,pty ${machines.${agent}.publicKey}") [
      "testagent-dbg"
      "testagent-dev"
      "testagent-prod"
      "testagent-release"
    ];
  };

  # Measurements are started on demand. Retain the CSV files for 30 days.
  systemd.tmpfiles.rules = [
    "d /var/lib/measure-power 0755 power-meter power-meter 30d"
    "x /var/lib/measure-power/calibration"
  ];

  hardware.i2c.enable = true;
}
