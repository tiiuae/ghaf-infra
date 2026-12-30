# SPDX-FileCopyrightText: 2022-2025 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  config,
  lib,
  machines,
  self,
  ...
}:
let
  tuning = import ../../lib/nix-tuning.nix { inherit lib; };
  trustedBuilderHost = host: "${host}?trusted=true";

  # Current host sizing: 16 vCPU, 30 GiB RAM, ~235 GiB writable root (including Nix).
  controllerDisk = tuning.mkDiskThresholds 235;
  builder = tuning.mkBuildLimits {
    cpus = 16;
    ramGiB = 30;
  };
in
{
  imports = [
    self.nixosModules.scheduled-deployment
    ./disk-config.nix
    ../common.nix
    ../cloud.nix
    ../signing.nix
    self.nixosModules.baseline-reset
    self.nixosModules.team-devenv
    self.nixosModules.team-testers
    self.nixosModules.age-identity
  ];

  system.stateVersion = lib.mkForce "27.05";
  networking.hostName = "hetzci-dbg";
  nix.caches = [
    "nixos-org"
    "ghaf-dbg"
  ];

  services.ghaf-jenkins = {
    signing.enable = true;
    envType = "dbg";
    url = "https://ci-dbg.vedenemo.dev";
    auth = {
      enable = true;
      clientID = "hetzci-dbg";
      clientSecretFile = config.sops.secrets.oauth2_proxy_client_secret.path;
      cookieSecretFile = config.sops.secrets.oauth2_proxy_cookie_secret.path;
      domain = "ci-dbg.vedenemo.dev";
    };
    registry.passwordFile = config.sops.secrets.oci_registry_password.path;
    agents = {
      testagent-dev.enable = true;
      testagent-dbg.enable = true;
      testagent2-prod.enable = true;
      testagent-prod.enable = true;
      testagent-release.enable = true;
      uae-testagent-prod.enable = true;
      uae-testagent2-prod.enable = true;
    };
    jobs = {
      ghaf-hw-test-manual = { };
      ghaf-hw-test = { };
      ghaf-manual = { };
      ghaf-release-candidate = { };
    };
  };

  sops = {
    defaultSopsFile = ./secrets.yaml;

    secrets = {
      vedenemo_builder_ssh_key = {
        owner = "jenkins";
        mode = "0400";
      };
      oauth2_proxy_client_secret.owner = "oauth2-proxy";
      oauth2_proxy_cookie_secret.owner = "oauth2-proxy";
      oci_registry_password.owner = "jenkins";
    };
  };

  services.baseline-reset = {
    enable = true;
    rootDevice = "/dev/disk/by-partlabel/disk-os-baseline";
  };

  # Configure /var/lib/caddy in /etc/fstab for persistent caddy state.
  fileSystems."/var/lib/caddy" = {
    device = "/dev/disk/by-id/scsi-0HC_Volume_104714167";
    fsType = "ext4";
    options = [
      "x-systemd.makefs"
      "x-systemd.growfs"
    ];
  };

  services.scheduled-deployment = {
    enable = true;
    # After the window of the test agents: a reset of this controller while
    # an agent is drained would bring its nodes back online.
    window = "Tue *-*-* 10..12:00,30:00 UTC";
  };

  nix = {
    distributedBuilds = true;
    settings = {
      # Keep Jenkins/controller workloads off local builds.
      max-jobs = lib.mkForce 0;
      min-free = lib.mkOverride 40 controllerDisk.minFreeBytes;
      max-free = lib.mkOverride 40 controllerDisk.maxFreeBytes;
    };
    buildMachines =
      let
        commonOptions = {
          protocol = "ssh-ng";
          speedFactor = 10;
          supportedFeatures = [
            "kvm"
            "nixos-test"
            "benchmark"
            "big-parallel"
          ];
        };
      in
      [
        (
          {
            hostName = trustedBuilderHost machines.hetzarm-dbg-1.ip;
            system = "aarch64-linux";
            maxJobs = builder.maxJobs;
          }
          // commonOptions
        )
        (
          {
            hostName = trustedBuilderHost machines.hetz86-dbg-1.ip;
            system = "x86_64-linux";
            maxJobs = builder.maxJobs;
          }
          // commonOptions
        )
      ];
  };

  programs.ssh = {
    knownHosts = {
      "${machines.hetz86-dbg-1.ip}".publicKey = machines.hetz86-dbg-1.publicKey;
      "${machines.hetzarm-dbg-1.ip}".publicKey = machines.hetzarm-dbg-1.publicKey;
    };

    # Custom options to /etc/ssh/ssh_config
    extraConfig = lib.mkAfter ''
      Host ${machines.hetz86-dbg-1.ip}
      Hostname ${machines.hetz86-dbg-1.ip}
      User remote-build
      IdentityFile ${config.sops.secrets.vedenemo_builder_ssh_key.path}

      Host ${machines.hetzarm-dbg-1.ip}
      Hostname ${machines.hetzarm-dbg-1.ip}
      User remote-build
      IdentityFile ${config.sops.secrets.vedenemo_builder_ssh_key.path}
    '';
  };
}
