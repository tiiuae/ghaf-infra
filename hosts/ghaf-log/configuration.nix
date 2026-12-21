# SPDX-FileCopyrightText: 2022-2025 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  self,
  pkgs,
  lib,
  config,
  inputs,
  ...
}:
let
  lokiAddress = "${config.services.loki.configuration.server.http_listen_address}:${toString config.services.loki.configuration.server.http_listen_port}";
in
{
  imports = [
    ./disk-config.nix
    ./loki.nix
    inputs.disko.nixosModules.disko
  ]
  ++ (with self.nixosModules; [
    hetzner-cloud
    common
    openssh
    nginx
    scheduled-deployment
    team-devenv
    user-bmg
  ]);

  sops = {
    defaultSopsFile = ./secrets.yaml;
    secrets = {
      # basic auth credentials generated with htpasswd
      loki_basic_auth.owner = "nginx";
      loki_query_basic_auth.owner = "nginx";
      # github oauth app credentials
      github_client_id.owner = "grafana";
      github_client_secret.owner = "grafana";
      grafana_secret_key.owner = "grafana";
    };
  };

  system.stateVersion = lib.mkForce "24.05";
  networking.hostName = "ghaf-log";

  services.monitoring = {
    metrics.enable = true;
    logs.enable = true;
  };

  services.scheduled-deployment = {
    enable = true;
    # Retry while the services restarted by a switch start up. Grafana is
    # checked through nginx, because it redirects requests for other domains,
    # and by its response, because curl -f also accepts a redirect.
    postDeployChecks = ''
      ${lib.getExe pkgs.curl} -fsS --retry 10 --retry-delay 6 --retry-all-errors http://${config.services.loki.configuration.server.http_listen_address}:${toString config.services.loki.configuration.server.http_listen_port}/ready
      ${lib.getExe pkgs.curl} -fsS --retry 10 --retry-delay 6 --retry-all-errors https://${config.services.grafana.settings.server.domain}/api/health | ${lib.getExe pkgs.gnugrep} -F '"database": "ok"'
    '';
  };

  # Restrict Grafana egress away from cloud metadata, link-local, IPv6 loopback,
  # and internal networks (Hetzner private eth1, RFC1918). IPv4 loopback and
  # public endpoints (GitHub OAuth, DNS) remain allowed.
  systemd.services.grafana.serviceConfig.IPAddressDeny = [
    "169.254.0.0/16"
    "10.0.0.0/8"
    "172.16.0.0/12"
    "192.168.0.0/16"
    "::1/128"
    "fe80::/10"
    "fc00::/7"
  ];

  # Restrict Grafana's loopback TCP egress to IPv4 Loki only (blocking other
  # local IPv4 and IPv6 listeners). Rules stay active across firewall reloads
  # and grafana-lo-out is replaced atomically via iptables-restore --noflush.
  networking.firewall.extraCommands = ''
    printf '%s\n' \
      '*filter' \
      ':grafana-lo-out - [0:0]' \
      '-A grafana-lo-out -d ${config.services.loki.configuration.server.http_listen_address} -p tcp --dport ${toString config.services.loki.configuration.server.http_listen_port} -j RETURN' \
      '-A grafana-lo-out -p tcp -j REJECT --reject-with tcp-reset' \
      'COMMIT' \
      | iptables-restore --noflush
    iptables -w -C OUTPUT -o lo -m owner --uid-owner grafana -p tcp --syn -j grafana-lo-out 2>/dev/null || \
      iptables -w -A OUTPUT -o lo -m owner --uid-owner grafana -p tcp --syn -j grafana-lo-out
    ip6tables -w -C OUTPUT -o lo -m owner --uid-owner grafana -p tcp --syn -j REJECT --reject-with tcp-reset 2>/dev/null || \
      ip6tables -w -A OUTPUT -o lo -m owner --uid-owner grafana -p tcp --syn -j REJECT --reject-with tcp-reset
  '';

  # Grafana
  services.grafana = {
    enable = true;

    settings = {
      server = {
        http_port = 3000;
        http_addr = "127.0.0.1";
        domain = "ghaflogs.vedenemo.dev";
        enforce_domain = true;

        # the default root_url is unaware of our nginx reverse proxy,
        # and tries using http with port 3000 as the redirect url for auth.
        # https://github.com/grafana/grafana/issues/11817#issuecomment-387131608
        root_url = "https://%(domain)s/";
      };

      # disable telemetry
      analytics = {
        reporting_enabled = false;
        feedback_links_enabled = false;
      };

      # https://grafana.com/docs/grafana/latest/setup-grafana/configure-security/configure-security-hardening
      security = {
        disable_initial_admin_creation = true;
        data_source_proxy_whitelist = [ lokiAddress ];
        secret_key = "$__file{${config.sops.secrets.grafana_secret_key.path}}";
        cookie_secure = true;
        # we cannot use 'strict' here or github oauth cannot set the login cookie
        cookie_samesite = "lax";
        strict_transport_security = true;
      };

      # github OIDC
      "auth.github" = {
        enabled = true;
        allow_assign_grafana_admin = true;

        client_id = "$__file{${config.sops.secrets.github_client_id.path}}";
        client_secret = "$__file{${config.sops.secrets.github_client_secret.path}}";

        # only these orgs and teams are allowed login
        # team IDs can be found with github api:
        # $ curl -H "Authorization: $PAT" "https://api.github.com/orgs/tiiuae/teams?per_page=100" | jq '.[] | {name, id}'
        allowed_organizations = [ "tiiuae" ];
        team_ids = lib.strings.concatStringsSep "," [
          "7362549" # devenv-fi
          "4067903" # phone
        ];

        # map github teams to grafana roles
        role_attribute_path = lib.strings.concatStringsSep " || " [
          "contains(groups[*], '@tiiuae/devenv-fi') && 'GrafanaAdmin'"
          "contains(groups[*], '@tiiuae/phone') && 'Editor'"
        ];
      };

      # Use GitHub OAuth only; disable built-in password and Basic Auth login.
      auth = {
        disable_login = true;
        disable_login_form = true;
        login_cookie_name = "__Host-grafana_session";
      };
      "auth.basic".enabled = false;

      # Prevent runtime plugin installation or management via UI/API.
      plugins.plugin_admin_enabled = false;

      # Disable Grafana's unauthenticated /metrics endpoint (not scraped by Prometheus).
      metrics.enabled = false;
    };

    provision.datasources.settings.datasources = [
      {
        name = "loki";
        type = "loki";
        isDefault = true;
        url = "http://${lokiAddress}";
      }
    ];
  };

  services.nginx = {
    # Loki queries can contain lab credentials, including in Referer URLs.
    commonHttpConfig = ''
      log_format path_only '$remote_addr - $remote_user [$time_local] '
                           '"$request_method $uri $server_protocol" $status $body_bytes_sent '
                           '"-" "$http_user_agent"';
      access_log /var/log/nginx/access.log path_only;
    '';

    virtualHosts = {
      "${config.services.grafana.settings.server.domain}" = {
        http2 = false;
        enableACME = true;
        forceSSL = true;
        default = true;
        locations."/" = {
          proxyPass = "http://${config.services.grafana.settings.server.http_addr}:${toString config.services.grafana.settings.server.http_port}";
          proxyWebsockets = true;
        };
      };

      "loki.${config.services.grafana.settings.server.domain}" = {
        http2 = false;
        enableACME = true;
        forceSSL = true;
        locations = {
          # Block Loki admin/internal endpoints (/config, /metrics, /ready, /flush, etc.).
          "/" = {
            return = "404";
          };

          # Push-only log ingestion for Ghaf devices using the shared push credential.
          "= /loki/api/v1/push" = {
            proxyPass = "http://${lokiAddress}";
            basicAuthFile = config.sops.secrets.loki_basic_auth.path;
            extraConfig = ''
              limit_except POST {
                deny all;
              }
            '';
          };

          # Read-only Loki query endpoints for CI testagents (logcli) using a dedicated credential.
          "~ ^/loki/api/v1/(query|query_range|labels|label/[^/]+/values|series|index/stats|tail)$" = {
            proxyPass = "http://${lokiAddress}";
            proxyWebsockets = true;
            basicAuthFile = config.sops.secrets.loki_query_basic_auth.path;
            extraConfig = ''
              # Even critical errors can include the full query. Keep only the sanitized access log.
              error_log /dev/null;
              limit_except GET {
                deny all;
              }
            '';
          };
        };
      };
    };
  };
}
