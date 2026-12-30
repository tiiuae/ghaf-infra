# SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{ self, inputs, ... }:
{
  flake.nixosModules = {
    common = ./common;
    nix-settings = ./nix-settings;
    auth-server = ./auth-server;
    raspberry-pi-cm4 = ./environment/raspberry-pi-cm4.nix;
    azure = ./environment/azure.nix;
    hetzner-cloud = ./environment/hetzner-cloud.nix;
    hetzner-robot = ./environment/hetzner-robot.nix;
    zot-registry = ./zot-registry.nix;
    zramSwap = ./zramswap.nix;
    nginx = ./nginx.nix;
    monitoring = ./monitoring.nix;
    jenkins = import ./jenkins { inherit self inputs; };
    testagent = import ./testagent { inherit self inputs; };
    openssh = ./openssh.nix;
    remote-builder = ./remote-builder;
    nebula = ./nebula;
    baseline-reset = ./baseline-reset;
    scheduled-deployment = ./scheduled-deployment;
    age-identity = ./age-identity.nix;
  };
}
