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

  # Current host sizing: 16 vCPU, 61 GiB RAM, ~3740 GiB /nix disk.
  controllerDisk = tuning.mkDiskThresholds 3740;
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
  networking.hostName = "hetzci-prod";
  sops = {
    defaultSopsFile = ./secrets.yaml;
    secrets = {
      jenkins_github_commit_status_token.owner = "jenkins";
      jenkins_github_webhook_secret.owner = "jenkins";
      jenkins_jira_token.owner = "jenkins";
      oauth2_proxy_client_secret.owner = "oauth2-proxy";
      oauth2_proxy_cookie_secret.owner = "oauth2-proxy";
      oci_registry_password.owner = "jenkins";
    };
  };

  services.ghaf-jenkins = {
    signing.enable = true;
    envType = "prod";
    url = "https://ci-prod.vedenemo.dev";
    auth = {
      enable = true;
      clientID = "hetzci-prod";
      clientSecretFile = config.sops.secrets.oauth2_proxy_client_secret.path;
      cookieSecretFile = config.sops.secrets.oauth2_proxy_cookie_secret.path;
      domain = "ci-prod.vedenemo.dev";
    };
    integrations = {
      github = {
        enable = true;
        tokenFile = config.sops.secrets.jenkins_github_commit_status_token.path;
        webhookSecretFile = config.sops.secrets.jenkins_github_webhook_secret.path;
      };
      jira = {
        enable = true;
        tokenFile = config.sops.secrets.jenkins_jira_token.path;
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
      ghaf-nightly = { };
      ghaf-pre-merge-manual = { };
      ghaf-pre-merge = { };
    };
  };

  services.jenkins.environment.SECUREBOOT_TESTS_REQUIRED = "true";

  services.scheduled-deployment = {
    enable = true;
    # The builders and test agents start their runs at 05:00 or 05:30, which
    # leaves about an hour for a drain before this window. The nightly
    # pipelines have usually finished by then.
    window = "Tue *-*-* 07..10:00,30:00 UTC";
  };

  nix.settings.max-jobs = lib.mkForce 0;
  nix.settings.min-free = lib.mkOverride 40 controllerDisk.minFreeBytes;
  nix.settings.max-free = lib.mkOverride 40 controllerDisk.maxFreeBytes;
}
