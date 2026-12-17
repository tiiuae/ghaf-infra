# SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  config,
  inputs,
  lib,
  self,
  ...
}:
let
  evaluatorIps = [
    "77.42.114.11" # gustave
  ];
  # Created by hand, not managed
  evaluatorKey = "/var/lib/jenkins/.ssh/pubsub-evaluator";
in
{
  imports = [
    ./disk-config.nix
    ../common.nix
    self.nixosModules.hetzner-cloud
    self.nixosModules.user-julien
    inputs.pubsub-eval.nixosModules.pubsubSubmitter
  ];

  virtualisation.hetzner.withEfiSupport = true;
  system.stateVersion = lib.mkForce "25.11";
  networking.hostName = "hetzci-research";

  services.ghaf-jenkins = {
    envType = "dev";
    url = "http://localhost:8081";
    registry.enable = lib.mkForce false;
    jobs.ghaf-manual = { };
    # Localhost only, reached over SSH
    extraCasc.jenkins.authorizationStrategy = "unsecured";
  };

  services.pubsub.submitter.enable = true;
  services.postgresql = {
    enable = true;
    ensureDatabases = [ "pubsub-submitter" ];
    ensureUsers = [
      {
        name = "pubsub-submitter";
        ensureDBOwnership = true;
      }
    ];
  };
  # Submitter has no auth
  networking.firewall.extraCommands = lib.concatMapStrings (ip: ''
    iptables -I nixos-fw -p tcp -s ${ip} --dport ${toString config.services.pubsub.submitter.port} -j nixos-fw-accept
  '') evaluatorIps;
  services.jenkins = {
    packages = [ config.services.pubsub.submitter.package ];
    environment = {
      PUBSUB_ENDPOINT = "http://localhost:${toString config.services.pubsub.submitter.port}";
      PUBSUB_EVAL_STORE = "ssh-ng://nix-ssh@77.42.114.11?ssh-key=${evaluatorKey}";
    };
  };
  programs.ssh.knownHosts.gustave = {
    hostNames = [ "77.42.114.11" ];
    publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDJrHUzjPX0v2FX5gJALCjEJaUJ4sbfkv8CBWc6zm0Oe";
  };

  # No remote builders
  nix.settings.max-jobs = lib.mkForce "auto";
}
