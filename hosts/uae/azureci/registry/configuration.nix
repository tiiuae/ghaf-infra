# SPDX-FileCopyrightText: 2022-2025 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  self,
  pkgs,
  inputs,
  lib,
  ...
}:
{
  imports = [
    ./disk-config.nix
    ../../azureci/azure-common.nix
    inputs.disko.nixosModules.disko
  ]
  ++ (with self.nixosModules; [
    common
    zot-registry
    openssh
    scheduled-deployment
    team-devenv
  ]);

  sops = {
    defaultSopsFile = ./secrets.yaml;
    secrets.loki_password.owner = "alloy";
  };

  # this server has been initialized with 26.05 with nixos-anywhere
  system.stateVersion = lib.mkForce "26.05";

  networking.hostName = "uae-azureci-registry";

  # Use local filesystem storage until the AWS S3 me-central-1 outage is resolved.
  services.zot-registry = {
    clientId = "uae-zot-registry";
    domain = "registry.uaenorth.cloudapp.azure.com";
    metrics.enable = true;
    publicRepositories = [ "ghaf/**" ];
    retention = {
      repositories = [
        "ghaf/**"
        "robots/**"
        "sfo/**"
      ];
      keepTagPatterns = [
        ".*-latest"
        "ghaf-.*"
        "robots-.*"
        "sfo-.*"
      ];
    };
    # Preserve the existing UAE fallback until the remaining namespace
    # owners and their publishing accounts have been confirmed.
    extraConfig.http.accessControl.repositories."**".defaultPolicy = [
      "read"
      "create"
      "update"
      "delete"
    ];
    repositoryWriters = {
      "ghaf/**" = [ "jenkins" ];
      "robots/**" = [ "robots-jenkins" ];
      "sfo/**" = [ "sfo-jenkins" ];
    };
  };

  services.monitoring = {
    metrics = {
      enable = true;
      ssh = true;
    };
    logs = {
      enable = true;
      # internal_ip is on the Azure network, so the default would be the
      # Hetzner private Loki address.
      lokiAddress = "https://monitoring.vedenemo.dev";
    };
  };

  services.scheduled-deployment = {
    enable = true;
    # Retry for most of the 300 s check budget, as on ghaf-registry: after a
    # restart, zot may process its storage before it listens.
    postDeployChecks = ''
      ${lib.getExe pkgs.curl} -fsS --retry 40 --retry-delay 6 --retry-all-errors -o /dev/null https://registry.uaenorth.cloudapp.azure.com/v2/
    '';
  };

  environment.systemPackages = with pkgs; [
    screen
    tmux
    cryptsetup
    sg3_utils
    dnsutils
    inetutils
    pciutils
    dmidecode
    jq
  ];
}
