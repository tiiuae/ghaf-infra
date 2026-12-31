# SPDX-FileCopyrightText: 2022-2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  self,
  lib,
  pkgs,
  config,
  inputs,
  ...
}:
{
  imports = [
    ./disk-config.nix
    inputs.disko.nixosModules.disko
  ]
  ++ (with self.nixosModules; [
    hetzner-cloud
    common
    openssh
    nginx
    auth-server
    scheduled-deployment
    team-release-admins
    age-identity
  ]);

  sops = {
    defaultSopsFile = ./secrets.yaml;
    secrets = {
      dex_env.owner = "dex";
    };
  };

  system.stateVersion = lib.mkForce "24.11";
  networking.hostName = "ghaf-auth";

  services.monitoring = {
    metrics.enable = true;
    logs.enable = true;
  };

  services.scheduled-deployment = {
    enable = true;
    # Check Dex's health and discovery through nginx, including TLS.
    postDeployChecks = ''
      ${lib.getExe pkgs.curl} -fsS --max-time 10 --retry 10 --retry-delay 6 --retry-max-time 60 --retry-all-errors https://${config.services.auth-server.domain}/healthz | ${lib.getExe pkgs.gnugrep} -Fx 'Health check passed'
      ${lib.getExe pkgs.curl} -fsS --max-time 10 --retry 10 --retry-delay 6 --retry-max-time 60 --retry-all-errors https://${config.services.auth-server.domain}/.well-known/openid-configuration | ${lib.getExe pkgs.jq} -e --arg issuer ${lib.escapeShellArg config.services.dex.settings.issuer} '.issuer == $issuer and (.jwks_uri | type == "string")' > /dev/null
    '';
  };

  services.auth-server = {
    enable = true;
    domain = "auth.vedenemo.dev";
    environmentFile = config.sops.secrets.dex_env.path;

    github.settings.orgs = [
      {
        name = "tiiuae";
        teams = [
          "devenv-fi"
          "phone"
          "ci-dev-admins"
          "robots"
          "sfo"
        ];
      }
    ];

    settings =
      let
        staticClients = [
          {
            id = "zot-registry";
            name = "registry.vedenemo.dev";
            redirectURIs = [ "https://registry.vedenemo.dev/zot/auth/callback/oidc" ];
            secretEnv = "ZOT_CLIENT_SECRET";
          }
          {
            id = "hetzci-dbg";
            name = "ci-dbg.vedenemo.dev";
            redirectURIs = [ "https://ci-dbg.vedenemo.dev/oauth2/callback" ];
            secretEnv = "CI_DBG_CLIENT_SECRET";
          }
          {
            id = "hetzci-dev";
            name = "ci-dev.vedenemo.dev";
            redirectURIs = [ "https://ci-dev.vedenemo.dev/oauth2/callback" ];
            secretEnv = "CI_DEV_CLIENT_SECRET";
          }
          {
            id = "hetzci-prod";
            name = "ci-prod.vedenemo.dev";
            redirectURIs = [ "https://ci-prod.vedenemo.dev/oauth2/callback" ];
            secretEnv = "CI_PROD_CLIENT_SECRET";
          }
          {
            id = "hetzci-release";
            name = "ci-release.vedenemo.dev";
            redirectURIs = [ "https://ci-release.vedenemo.dev/oauth2/callback" ];
            secretEnv = "CI_RELEASE_CLIENT_SECRET";
          }
          {
            id = "azureci-prod";
            name = "ci-prod.uaenorth.cloudapp.azure.com";
            redirectURIs = [
              "https://ci-prod.uaenorth.cloudapp.azure.com/oauth2/callback"
            ];
            secretEnv = "UAE_CI_PROD_CLIENT_SECRET";
          }
          {
            id = "azureci-dev";
            name = "ci-dev.uaenorth.cloudapp.azure.com";
            redirectURIs = [ "https://ci-dev.uaenorth.cloudapp.azure.com/oauth2/callback" ];
            secretEnv = "UAE_CI_DEV_CLIENT_SECRET";
          }
          {
            id = "uae-zot-registry";
            name = "registry.uaenorth.cloudapp.azure.com";
            redirectURIs = [ "https://registry.uaenorth.cloudapp.azure.com/zot/auth/callback/oidc" ];
            secretEnv = "UAE_ZOT_CLIENT_SECRET";
          }
          {
            id = "ghaf-jenkins-controller-northeurope";
            name = "ghaf-jenkins-controller-release.northeurope.cloudapp.azure.com";
            redirectURIs = [
              "https://ghaf-jenkins-controller-release.northeurope.cloudapp.azure.com/oauth2/callback"
            ];
            secretEnv = "AZURE_CI_RELEASE_CLIENT_SECRET";
          }
          {
            id = "robotci";
            name = "ci-robots.uaenorth.cloudapp.azure.com";
            redirectURIs = [ "https://ci-robots.uaenorth.cloudapp.azure.com/oauth2/callback" ];
            secretEnv = "UAE_ROBOTS_CLIENT_SECRET";
          }
          {
            id = "sfoci";
            name = "ci-sfo.uaenorth.cloudapp.azure.com";
            redirectURIs = [ "https://ci-sfo.uaenorth.cloudapp.azure.com/oauth2/callback" ];
            secretEnv = "UAE_SFO_CLIENT_SECRET";
          }
        ];
      in
      {
        frontend.issuer = "Vedenemo Auth";
        oauth2.grantTypes = [
          "authorization_code"
          "refresh_token"
        ];
        inherit staticClients;
      };
  };

  services.nginx.virtualHosts.${config.services.auth-server.domain} = {
    enableACME = true;
    forceSSL = true;
    default = true;

    # Dex also registers device routes independently of the token grant list.
    locations."= /device".return = "404";
    locations."^~ /device/".return = "404";
  };
}
