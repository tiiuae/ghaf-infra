# SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  config,
  pkgs,
  self,
  ...
}:

let
  domain = "fleetdm.vedenemo.dev";
  fleetPort = 1337;
  inherit (self.packages.${pkgs.stdenv.hostPlatform.system}) fleet fleetctl;
  # Restrict FleetDM egress away from cloud metadata, link-local, IPv6
  # loopback, and internal networks (Hetzner private eth1, RFC1918). IPv4
  # loopback (Redis), Unix sockets (MySQL), and public internet (vulndb)
  # remain allowed.
  fleetIpAddressDeny = [
    "169.254.0.0/16"
    "10.0.0.0/8"
    "172.16.0.0/12"
    "192.168.0.0/16"
    "::1/128"
    "fe80::/10"
    "fc00::/7"
  ];
in
{
  environment.systemPackages = [
    fleet
    fleetctl
  ];

  users.groups.fleet = { };

  users.users.fleet = {
    isSystemUser = true;
    group = "fleet";
    home = "/var/lib/fleet";
    createHome = true;
  };

  sops.secrets."fleet-private-key" = {
    owner = "fleet";
    group = "fleet";
    mode = "0400";
  };

  sops.templates."fleet-env" = {
    owner = "fleet";
    group = "fleet";
    mode = "0400";
    restartUnits = [ "fleetdm.service" ];

    content = ''
      FLEET_SERVER_PRIVATE_KEY=${config.sops.placeholder."fleet-private-key"}
    '';
  };

  services.mysql = {
    enable = true;
    package = pkgs.mysql84;

    # Fleet connects over the Unix socket; disable TCP and X-Protocol listeners
    # so MySQL is not exposed on eth1.
    settings.mysqld = {
      skip-networking = true;
      mysqlx = 0;
    };

    ensureDatabases = [
      "fleet"
    ];

    ensureUsers = [
      {
        name = "fleet";
        ensurePermissions = {
          "fleet.*" = "ALL PRIVILEGES";
        };
      }
    ];
  };

  services.redis.servers.fleet = {
    enable = true;
    bind = "127.0.0.1";
    port = 6379;
  };

  # Fleet configuration
  environment.etc."fleet/fleet.yml".text = ''
    mysql:
      protocol: unix
      address: /run/mysqld/mysqld.sock
      database: fleet
      username: fleet

    redis:
      address: 127.0.0.1:${toString config.services.redis.servers.fleet.port}
      database: 0

    server:
      address: 127.0.0.1:${toString fleetPort}
      tls: false
      trusted_proxies: "header:X-Real-IP"

    osquery:
      status_log_plugin: filesystem
      result_log_plugin: filesystem

    filesystem:
      status_log_file: /var/log/fleet/osqueryd.status.log
      result_log_file: /var/log/fleet/osqueryd.results.log

    vulnerabilities:
      current_instance_checks: true
      databases_path: /var/lib/fleet/vulndb
  '';

  # Prepare Fleet database
  systemd.services.fleetdm-prepare-db = {
    description = "Prepare FleetDM database";

    after = [
      "mysql.service"
    ];

    requires = [
      "mysql.service"
    ];

    serviceConfig = {
      Type = "oneshot";
      User = "fleet";
      Group = "fleet";
      StateDirectory = "fleet";
      IPAddressDeny = fleetIpAddressDeny;
    };

    script = ''
      ${fleet}/bin/fleet prepare db --no-prompt --config /etc/fleet/fleet.yml
    '';
  };

  # Fleet server
  systemd.services.fleetdm = {
    description = "FleetDM server";

    wantedBy = [ "multi-user.target" ];

    after = [
      "network-online.target"
      "firewall.service"
      "mysql.service"
      "redis-fleet.service"
      "fleetdm-prepare-db.service"
    ];

    wants = [
      "network-online.target"
    ];

    requires = [
      "firewall.service"
      "mysql.service"
      "redis-fleet.service"
      "fleetdm-prepare-db.service"
    ];

    serviceConfig = {
      User = "fleet";
      Group = "fleet";

      EnvironmentFile = [ config.sops.templates."fleet-env".path ];

      ExecStart = "${fleet}/bin/fleet serve --config /etc/fleet/fleet.yml";

      Restart = "on-failure";
      RestartSec = "5s";

      StateDirectory = "fleet";
      LogsDirectory = "fleet";
      RuntimeDirectory = "fleet";

      # hardening
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectHome = true;
      PrivateDevices = true;
      ProtectClock = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectKernelLogs = true;
      ProtectControlGroups = true;
      RestrictSUIDSGID = true;
      LockPersonality = true;

      IPAddressDeny = fleetIpAddressDeny;
    };

    restartTriggers = [
      config.environment.etc."fleet/fleet.yml".source
    ];
  };

  # Restrict FleetDM's loopback TCP egress to IPv4 Redis only so it cannot reach
  # other local listeners (such as Alloy:9999, node_exporter:9100, or IPv6
  # loopback). Keep teardown out of extraStopCommands (which NixOS runs before
  # firewall-start during firewall-reload) so OUTPUT rules remain continuously
  # active across reloads and fleet-lo-out is replaced atomically; clean up on
  # explicit firewall.service stop via postStop.
  networking.firewall.extraCommands = ''
    printf '%s\n' \
      '*filter' \
      ':fleet-lo-out - [0:0]' \
      '-A fleet-lo-out -d 127.0.0.1 -p tcp --dport ${toString config.services.redis.servers.fleet.port} -j RETURN' \
      '-A fleet-lo-out -p tcp -j REJECT --reject-with tcp-reset' \
      'COMMIT' \
      | iptables-restore --noflush
    iptables -w -C OUTPUT -o lo -m owner --uid-owner fleet -p tcp --syn -j fleet-lo-out 2>/dev/null || \
      iptables -w -A OUTPUT -o lo -m owner --uid-owner fleet -p tcp --syn -j fleet-lo-out
    ip6tables -w -C OUTPUT -o lo -m owner --uid-owner fleet -p tcp --syn -j REJECT --reject-with tcp-reset 2>/dev/null || \
      ip6tables -w -A OUTPUT -o lo -m owner --uid-owner fleet -p tcp --syn -j REJECT --reject-with tcp-reset
  '';

  systemd.services.firewall.postStop = ''
    iptables -w -D OUTPUT -o lo -m owner --uid-owner fleet -p tcp --syn -j fleet-lo-out 2>/dev/null || true
    iptables -w -F fleet-lo-out 2>/dev/null || true
    iptables -w -X fleet-lo-out 2>/dev/null || true
    ip6tables -w -D OUTPUT -o lo -m owner --uid-owner fleet -p tcp --syn -j REJECT --reject-with tcp-reset 2>/dev/null || true
  '';

  services.nginx.commonHttpConfig = ''
    limit_req_zone $binary_remote_addr zone=fleet_login:10m rate=5r/m;
  '';

  services.nginx.virtualHosts.${domain} = {
    http2 = false;
    forceSSL = true;
    enableACME = true;

    locations."= /metrics".return = "404";

    locations."~* ^/api/[^/]+/fleet/(login|forgot_password)/?$" = {
      proxyPass = "http://127.0.0.1:${toString fleetPort}";
      extraConfig = ''
        limit_req zone=fleet_login burst=5 nodelay;
        limit_req_status 429;
      '';
    };

    locations."/" = {
      proxyPass = "http://127.0.0.1:${toString fleetPort}";
      proxyWebsockets = true;

      extraConfig = ''
        proxy_read_timeout 300s;
        proxy_send_timeout 300s;
        client_max_body_size 100m;
      '';
    };
  };
}
