# SPDX-FileCopyrightText: 2022-2025 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  self,
  inputs,
  lib,
  ...
}:
let
  hostInventory = import ../hosts/machines.nix;
  isDeployableHost = host: host ? machine;

  inherit (inputs) deploy-rs;

  mkDeployment = config: ip: {
    hostname = ip;
    inherit config; # used for installation script
    profiles.system =
      let
        cfg = self.nixosConfigurations.${config};
      in
      {
        user = "root";
        path = deploy-rs.lib.${cfg.config.nixpkgs.hostPlatform.system}.activate.nixos cfg;
      };
  };

  mkNodesFor =
    system:
    lib.mapAttrs (name: host: mkDeployment name host.machine.ip) (
      lib.filterAttrs (_: host: isDeployableHost host && host.system == system) hostInventory
    );

  x86-nodes = mkNodesFor "x86_64-linux";
  aarch64-nodes = mkNodesFor "aarch64-linux";

  nodes = x86-nodes // aarch64-nodes;
  installNodes = lib.filterAttrs (name: _: hostInventory.${name}.machine.install or true) nodes;

  installationTargetSecrets = lib.attrsets.mapAttrs (
    _: node:
    let
      cnf = self.nixosConfigurations.${node.config}.config;
    in
    if (lib.attrsets.hasAttrByPath [ "sops" "defaultSopsFile" ] cnf) then
      cnf.sops.defaultSopsFile
    else
      null
  ) installNodes;

  installationTargetIdentities = lib.mapAttrs (
    name: node:
    let
      secretsPath = installationTargetSecrets.${name};
      cnf = self.nixosConfigurations.${node.config}.config;
      identity = dirOf secretsPath + "/identity.sops";
    in
    {
      identityPath = if secretsPath != null && builtins.pathExists identity then identity else null;

      keyFile = cnf.sops.age.keyFile or null;
    }
  ) installNodes;
in
{
  flake = {
    deploy = { inherit nodes; };

    checks = {
      x86_64-linux = deploy-rs.lib.x86_64-linux.deployChecks { nodes = x86-nodes; };
      aarch64-linux = deploy-rs.lib.aarch64-linux.deployChecks { nodes = aarch64-nodes; };
    };

    # Split between metadata (cheap) and secrets (forces nixosConfigurations eval)
    # so tasks.py can list aliases without materialising every host config.
    installationTargets = lib.attrsets.mapAttrs (name: node: {
      inherit (node) hostname config;
      publicKey = hostInventory.${name}.machine.publicKey or null;
    }) installNodes;

    inherit installationTargetSecrets installationTargetIdentities;
  };
}
