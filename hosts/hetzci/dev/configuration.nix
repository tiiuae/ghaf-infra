# SPDX-FileCopyrightText: 2022-2025 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  config,
  lib,
  self,
  ...
}:
let
  tuning = import ../../lib/nix-tuning.nix { inherit lib; };

  # Current host sizing: 16 vCPU, 61 GiB RAM, ~1027 GiB /nix disk.
  controllerDisk = tuning.mkDiskThresholds 1027;
in
{
  imports = [
    self.nixosModules.scheduled-deployment
    ./disk-config.nix
    ../common.nix
    ../remote-builders.nix
    ../cloud.nix
    ../signing.nix
    self.nixosModules.team-devenv
    self.nixosModules.team-testers
  ];

  # Leave room on the 256 MiB /boot to copy a new kernel before GRUB prunes old ones.
  boot.loader.grub.configurationLimit = lib.mkForce 2;

  system.stateVersion = lib.mkForce "24.11";
  networking.hostName = "hetzci-dev";
  sops = {
    defaultSopsFile = ./secrets.yaml;
    secrets = {
      cachix-auth-token.owner = "jenkins";
      jenkins_github_commit_status_token.owner = "jenkins";
      jenkins_github_webhook_secret.owner = "jenkins";
      oauth2_proxy_client_secret.owner = "oauth2-proxy";
      oauth2_proxy_cookie_secret.owner = "oauth2-proxy";
      oci_registry_password.owner = "jenkins";
    };
  };

  services.ghaf-jenkins = {
    signing.enable = true;
    envType = "dev";
    url = "https://ci-dev.vedenemo.dev";
    auth = {
      enable = true;
      clientID = "hetzci-dev";
      clientSecretFile = config.sops.secrets.oauth2_proxy_client_secret.path;
      cookieSecretFile = config.sops.secrets.oauth2_proxy_cookie_secret.path;
      domain = "ci-dev.vedenemo.dev";
    };
    integrations = {
      github = {
        enable = true;
        tokenFile = config.sops.secrets.jenkins_github_commit_status_token.path;
        webhookSecretFile = config.sops.secrets.jenkins_github_webhook_secret.path;
      };
      cachix = {
        enable = true;
        tokenFile = config.sops.secrets.cachix-auth-token.path;
      };
    };
    registry.passwordFile = config.sops.secrets.oci_registry_password.path;
    agents = {
      testagent-dev.enable = true;
      testagent2-prod.enable = true;
      testagent3-prod.enable = true;
      testagent-prod.enable = true;
      testagent-release.enable = true;
      uae-testagent-prod.enable = true;
      uae-testagent2-prod.enable = true;
    };
    jobs = {
      ghaf-hw-test-manual = { };
      ghaf-hw-test = { };
      ghaf-main = { };
      ghaf-manual = { };
      ghaf-nightly-perftest = { };
      ghaf-nightly-poweroff = { };
      ghaf-nightly = { };
      ghaf-pre-merge-manual = { };
      ghaf-pre-merge = { };
    };
  };

  services.scheduled-deployment = {
    enable = true;
    # After the window of the test agents: a reboot of this controller while
    # an agent is drained would bring its nodes back online.
    window = "Tue *-*-* 10..12:00,30:00 UTC";
  };

  nix.settings.max-jobs = lib.mkForce 0;
  nix.settings.min-free = lib.mkOverride 40 controllerDisk.minFreeBytes;
  nix.settings.max-free = lib.mkOverride 40 controllerDisk.maxFreeBytes;
}
