# SPDX-FileCopyrightText: 2022-2025 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{
  pkgs,
  self,
  lib,
  config,
  machines,
  inputs,
  ...
}:
let
  domain = "monitoring.vedenemo.dev";
  volumeMount = config.disko.devices.disk.data.content.mountpoint;
  prometheusAddress = "${config.services.prometheus.listenAddress}:${toString config.services.prometheus.port}";
  lokiAddress = "127.0.0.1:${toString config.services.loki.configuration.server.http_listen_port}";

  # these hosts will be monitored through ssh tunnel
  # populates known hosts as well as grafana scrape targets
  hetznerRobotHosts = {
    inherit (machines)
      hetzarm
      hetz86-1
      hetz86-builder
      hetz86-rel-2
      ;
  };

  # UAE CI hosts outside Nebula, also monitored through the ssh tunnel
  uaeSshHosts = {
    inherit (machines)
      uae-azureci-az86-1
      uae-azureci-hetzarm-1
      uae-azureci-registry
      ;
  };

  # these hosts will be monitored through internal hetzner network
  hetznerCloudHosts = {
    inherit (machines)
      ghaf-log
      ghaf-auth
      ghaf-monitoring
      ghaf-lighthouse
      ghaf-registry
      ghaf-fleetdm
      hetzci-dbg
      hetzci-dev
      hetzci-prod
      hetzci-release
      hetz86-dbg-1
      hetzarm-dbg-1
      hetzarm-rel-1
      ;
  };

  # machines contains inventory hosts with deployment metadata, without VM variants.
  expectedJournalHosts = lib.concatMap (
    name:
    let
      host = self.nixosConfigurations.${name}.config;
      logs = host.services.monitoring.logs;
    in
    # Like the scrape targets, leave the AiC-managed development gateway out.
    lib.optional (name != "nethsm-gateway-dev" && logs.enable && logs.journal) host.networking.hostName
  ) (builtins.attrNames machines);
in
{
  imports = [
    ./disk-config.nix
    inputs.disko.nixosModules.disko
  ]
  ++ (with self.nixosModules; [
    hetzner-cloud
    common
    openssh
    nebula
    nginx
    scheduled-deployment
    team-devenv
  ]);

  sops = {
    defaultSopsFile = ./secrets.yaml;
    secrets = {
      sshified_private_key.owner = "sshified";
      metrics_basic_auth.owner = "nginx";
      zot_metrics_password.owner = "prometheus";

      # github oauth app credentials
      github_client_id.owner = "grafana";
      github_client_secret.owner = "grafana";
      grafana_secret_key.owner = "grafana";

      slack_webhook_url = {
        owner = "grafana";
        restartUnits = [ "grafana.service" ];
      };
    };
  };

  system.stateVersion = lib.mkForce "25.05";
  networking.hostName = "ghaf-monitoring";

  nebula.enable = true;

  users.users."sshified".isNormalUser = true;

  # runs a tiny webserver on port 8888 that tunnels requests through ssh connection
  systemd.services."sshified" = {
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    description = "Run the sshified http-to-ssh proxy";
    serviceConfig = {
      User = "sshified";
      ExecStart = ''
        ${lib.getExe pkgs.sshified} \
        --proxy.listen-addr 127.0.0.1:8888 \
        --ssh.user sshified \
        --ssh.key-file ${config.sops.secrets.sshified_private_key.path} \
        --ssh.known-hosts-file /etc/ssh/ssh_known_hosts \
        --ssh.port 22 \
        -v
      '';
    };
    restartTriggers = [ config.environment.etc."ssh/ssh_known_hosts".source ];
  };

  # add public keys of hosts we monitor through ssh
  services.openssh.knownHosts = lib.mapAttrs (_: host: {
    hostNames = [ host.ip ];
    inherit (host) publicKey;
  }) (hetznerRobotHosts // uaeSshHosts);

  # monitors also itself
  services.monitoring = {
    metrics.enable = true;
    logs = {
      enable = true;
      lokiAddress = "http://${config.services.loki.configuration.server.http_listen_address}:${toString config.services.loki.configuration.server.http_listen_port}";
    };
  };

  services.scheduled-deployment = {
    enable = true;
    # A failure can silence alerts. Keep the window in office hours in both
    # Finland (10:00-12:30 in winter, 11:00-13:30 in summer) and the UAE.
    window = "Tue *-*-* 08..10:00,30:00 UTC";
    postDeployChecks = ''
      ${lib.getExe pkgs.curl} -fsS --max-time 10 --retry 10 --retry-delay 6 --retry-max-time 60 --retry-all-errors http://127.0.0.1:${toString config.services.prometheus.port}/prometheus/-/ready
      ${lib.getExe pkgs.curl} -fsS --max-time 10 --retry 10 --retry-delay 6 --retry-max-time 60 --retry-all-errors http://127.0.0.1:${toString config.services.loki.configuration.server.http_listen_port}/ready
      ${lib.getExe pkgs.curl} -fsS --max-time 10 --retry 10 --retry-delay 6 --retry-max-time 60 --retry-all-errors https://${domain}/api/health | ${lib.getExe pkgs.jq} -e '.database == "ok"' > /dev/null
      systemctl is-active --quiet sshified.service
    '';
  };

  # Restrict Grafana egress away from cloud metadata, link-local, IPv6 loopback,
  # and internal networks (Hetzner private eth1, Nebula, RFC1918). IPv4 loopback
  # and public endpoints (GitHub OAuth, Slack, DNS) remain allowed.
  systemd.services.grafana.serviceConfig.IPAddressDeny = [
    "169.254.0.0/16"
    "10.0.0.0/8"
    "172.16.0.0/12"
    "192.168.0.0/16"
    "::1/128"
    "fe80::/10"
    "fc00::/7"
  ];

  # Restrict Grafana's loopback TCP egress to IPv4 Prometheus and Loki only so
  # it cannot reach other local listeners (such as sshified:8888, Alloy:9999,
  # or IPv6 loopback listeners). Rules stay active across firewall reloads and
  # grafana-lo-out is replaced atomically via iptables-restore --noflush.
  networking.firewall.extraCommands = ''
    printf '%s\n' \
      '*filter' \
      ':grafana-lo-out - [0:0]' \
      '-A grafana-lo-out -d ${config.services.prometheus.listenAddress} -p tcp --dport ${toString config.services.prometheus.port} -j RETURN' \
      '-A grafana-lo-out -d 127.0.0.1 -p tcp --dport ${toString config.services.loki.configuration.server.http_listen_port} -j RETURN' \
      '-A grafana-lo-out -p tcp -j REJECT --reject-with tcp-reset' \
      'COMMIT' \
      | iptables-restore --noflush
    iptables -w -C OUTPUT -o lo -m owner --uid-owner grafana -p tcp --syn -j grafana-lo-out 2>/dev/null || \
      iptables -w -A OUTPUT -o lo -m owner --uid-owner grafana -p tcp --syn -j grafana-lo-out
    ip6tables -w -C OUTPUT -o lo -m owner --uid-owner grafana -p tcp --syn -j REJECT --reject-with tcp-reset 2>/dev/null || \
      ip6tables -w -A OUTPUT -o lo -m owner --uid-owner grafana -p tcp --syn -j REJECT --reject-with tcp-reset
  '';

  services.grafana = {
    enable = true;

    dataDir = volumeMount + "/grafana";

    settings = {
      # Reduce SQLite lock contention during concurrent alert evaluations.
      database = {
        wal = true;
        query_retries = 3;
      };

      server = {
        http_port = 3000;
        http_addr = "127.0.0.1";
        inherit domain;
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
        data_source_proxy_whitelist = [
          prometheusAddress
          lokiAddress
        ];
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

        allowed_organizations = [ "tiiuae" ];
        team_ids = "7362549"; # devenv-fi
        role_attribute_path = "contains(groups[*], '@tiiuae/devenv-fi') && 'GrafanaAdmin'";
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
        name = "prometheus";
        type = "prometheus";
        uid = "prometheus";
        url = "http://${prometheusAddress}/prometheus";
        isDefault = true;
      }
      {
        name = "loki";
        type = "loki";
        uid = "loki";
        url = "http://${lokiAddress}";
      }
    ];

    provision.dashboards.settings.providers =
      let
        # helper function for dashboards, src can take a local file or the output of fetchDashboard.
        # also takes an attrset of strings to replace, useful to declare the datasource IDs
        dashboard =
          {
            name,
            src,
            replacements ? { },
            allowUiUpdates ? false,
          }:
          {
            inherit name allowUiUpdates;
            options.path = pkgs.writeText "${name}.json" (
              builtins.replaceStrings (builtins.attrNames replacements) (builtins.attrValues replacements) (
                builtins.readFile src
              )
            );
          };

        # downloads dashboard json from https://grafana.com/grafana/dashboards/
        fetchDashboard =
          {
            id,
            version,
            sha256,
          }:
          builtins.fetchurl {
            inherit sha256;
            name = "dashboard-${toString id}_rev${toString version}.json";
            url = "https://grafana.com/api/dashboards/${toString id}/revisions/${toString version}/download";
          };
      in
      [
        (dashboard {
          name = "node-exporter-full";
          src = fetchDashboard {
            sha256 = "sha256-fReu5M4+jrjiTN8kaM/2KPG5WYSe+H1z21T/Iv2JSuA=";
            id = 15172;
            version = 6;
          };
          replacements = {
            "\${DS_PROMETHEUS}" = "prometheus";
            "Node Exporter for Prometheus Dashboard based on 11074" = "Node Exporter";
          };
        })
        (dashboard {
          name = "ssh-connections";
          src = ./provision/dashboards/ssh-connections.json;
          replacements = {
            "\${DS_LOKI}" = "loki";
          };
        })
        (dashboard {
          name = "deployment-drift";
          src = ./provision/dashboards/deployment-drift.json;
          allowUiUpdates = true;
          replacements = {
            "\${DS_PROMETHEUS}" = "prometheus";
          };
        })
        (dashboard {
          name = "Relay status";
          src = ./provision/dashboards/relay-status.json;
          replacements = {
            "\${DS_PROMETHEUS}" = "prometheus";
          };
        })
        (dashboard {
          name = "Nebula";
          src = ./provision/dashboards/nebula.json;
          replacements = {
            "\${DS_PROMETHEUS}" = "prometheus";
          };
        })
        (dashboard {
          name = "Zot";
          src = ./provision/dashboards/zot.json;
          replacements = {
            "\${DS_PROMETHEUS}" = "prometheus";
          };
        })
      ];

    provision.alerting = {
      contactPoints.settings.contactPoints = [
        {
          name = "slack";
          receivers = [
            {
              uid = "1";
              type = "slack";
              settings = {
                text = ''{{ template "summary_only" . }}'';
                title = "Alert status";
                url = "$__file{${config.sops.secrets.slack_webhook_url.path}}";
              };
            }
          ];
        }
      ];
      policies.settings.policies = [
        {
          receiver = "slack";
          group_interval = "1m";
          group_by = [
            "grafana_folder"
            "alertname"
          ];
        }
      ];
      templates.settings.templates = [
        {
          name = "summary_only";
          template = ''
            {{ define "summary_only" -}}
            {{- range .Alerts.Firing }}
            🚨 {{ template "summary_only.alert" . }}
            {{ end }}
            {{- range .Alerts.Resolved }}
            ✅ {{ template "summary_only.alert" . }}
            {{ end }}
            {{ end }}

            {{ define "summary_only.alert" -}}
            {{- if or (eq .Labels.alertname "DatasourceError") (eq .Labels.alertname "DatasourceNoData") -}}
              Grafana on ${config.networking.hostName}: {{ .Labels.alertname }} in rule "{{ .Labels.rulename }}"
              {{- with .Labels.datasource_uid }} (datasource: {{ . }}){{ end }}
              {{- if eq .Status "firing" }}
                {{- with .Annotations.Error }}
            {{ . }}
                {{- end }}
              {{- end }}
            {{- else -}}
              {{ .Annotations.summary }}
            {{- end }}
            {{- end }}
          '';
        }
      ];
      rules.settings.groups = [
        {
          name = "Journal delivery";
          folder = "Alerts";
          interval = "60s";
          rules = [
            (import ./provision/alert-rules/journal-missing.nix {
              inherit lib;
              hosts = expectedJournalHosts;
            })
          ];
        }
        {
          name = "Health checks";
          folder = "Alerts";
          interval = "60s";
          rules = [
            (builtins.fromJSON (builtins.readFile ./provision/alert-rules/up.json))
            (builtins.fromJSON (builtins.readFile ./provision/alert-rules/nethsm_up.json))
          ];
        }
        {
          name = "Disk space";
          folder = "Alerts";
          interval = "60s";
          rules = [
            (builtins.fromJSON (builtins.readFile ./provision/alert-rules/low-disk-space-ext4.json))
            (builtins.fromJSON (builtins.readFile ./provision/alert-rules/low-disk-space-boot.json))
            (builtins.fromJSON (builtins.readFile ./provision/alert-rules/low-disk-space-xfs.json))
          ];
        }
        {
          name = "RAM";
          folder = "Alerts";
          interval = "60s";
          rules = [
            (builtins.fromJSON (builtins.readFile ./provision/alert-rules/earlyoom.json))
          ];
        }
        {
          name = "Nebula";
          folder = "Alerts";
          interval = "60s";
          rules = [
            (builtins.fromJSON (builtins.readFile ./provision/alert-rules/nebula_up.json))
            (builtins.fromJSON (builtins.readFile ./provision/alert-rules/nebula_cert_ttl.json))
            (builtins.fromJSON (builtins.readFile ./provision/alert-rules/nebula_hostmap.json))
          ];
        }
        {
          name = "Scheduled deployment";
          folder = "Alerts";
          interval = "60s";
          rules = [
            (builtins.fromJSON (builtins.readFile ./provision/alert-rules/scheduled-deployment-failed.json))
            (builtins.fromJSON (builtins.readFile ./provision/alert-rules/scheduled-deployment-stalled.json))
          ];
        }
      ];
    };
  };

  services.loki = {
    enable = true;

    dataDir = volumeMount + "/loki";

    configuration = {
      auth_enabled = false;
      server = {
        http_listen_port = 3100;
        http_listen_address = "127.0.0.1";
        grpc_listen_address = "127.0.0.1";
      };

      common = {
        # Advertise loopback for internal gRPC callbacks, including the query frontend.
        instance_addr = "127.0.0.1";
        path_prefix = config.services.loki.dataDir;
        storage.filesystem = {
          chunks_directory = "${config.services.loki.dataDir}/chunks";
          rules_directory = "${config.services.loki.dataDir}/rules";
        };
        replication_factor = 1;
        ring.kvstore.store = "inmemory";
      };

      schema_config.configs = [
        {
          from = "2020-11-08";
          store = "tsdb";
          object_store = "filesystem";
          schema = "v13";
          index.prefix = "index_";
          index.period = "24h";
        }
      ];

      query_range.cache_results = true;
    };
  };

  # Workaround for prometheus to store data outside of /var/lib
  # https://discourse.nixos.org/t/custom-prometheus-data-directory/50741/5
  systemd.tmpfiles.rules = [
    "d ${volumeMount}/prometheus 0751 prometheus prometheus - -"
    "L+ /var/lib/${config.services.prometheus.stateDir}/data - - - - ${volumeMount}/prometheus"
  ];

  services.prometheus = {
    enable = true;

    port = 9090;
    listenAddress = "127.0.0.1";
    webExternalUrl = "/prometheus/";
    checkConfig = true;
    retentionTime = "90d";
    globalConfig.scrape_interval = "15s";
    # hosts with services.monitoring.metrics.push send their metrics here
    extraFlags = [ "--web.enable-remote-write-receiver" ];

    scrapeConfigs = [
      {
        # this job scrapes within the hetzner internal network
        job_name = "hetzner-cloud";
        static_configs = lib.mapAttrsToList (name: value: {
          targets = [
            "${value.internal_ip}:9100" # node exporter
          ];
          labels = {
            machine_name = name;
          };
        }) hetznerCloudHosts;
      }
      {
        job_name = "zot";
        metrics_path = "/metrics";
        scheme = "https";
        tls_config.server_name = "registry.vedenemo.dev";
        basic_auth = {
          username = "prometheus";
          password_file = config.sops.secrets.zot_metrics_password.path;
        };
        static_configs = [
          {
            targets = [ "${machines.ghaf-registry.internal_ip}:443" ];
            labels = {
              machine_name = "ghaf-registry";
            };
          }
        ];
      }
      {
        # scrape nebula metrics if host has nebula ip address defined
        # use internal hetzner network only for hetzner cloud hosts, otherwise scrape via nebula
        # The dev NetHSM gateway is used by AiC and excluded from Prometheus scraping.
        job_name = "nebula";
        static_configs = lib.mapAttrsToList (name: value: {
          targets = [
            "${
              # internal_ip is only reachable from monitoring for Hetzner cloud hosts
              if builtins.hasAttr name hetznerCloudHosts && value ? internal_ip then
                value.internal_ip
              else
                value.nebula_ip
            }:9101"
          ];
          labels = {
            machine_name = name;
          };
        }) (lib.filterAttrs (name: host: host ? nebula_ip && name != "nethsm-gateway-dev") machines);
      }
      {
        # this job proxies the requests through an ssh tunnel
        job_name = "hetzner-robot";
        proxy_url = "http://127.0.0.1:8888";
        static_configs = lib.mapAttrsToList (name: value: {
          targets = [ "${value.ip}:9100" ];
          labels = {
            machine_name = name;
          };
        }) hetznerRobotHosts;
      }
      {
        # this job monitors through the nebula tunnel
        job_name = "office";
        static_configs =
          lib.mapAttrsToList
            (name: value: {
              targets = [
                "${value.nebula_ip}:9100" # node exporter
              ];
              labels = {
                machine_name = name;
              };
            })
            {
              inherit (machines)
                testagent-dbg
                testagent-dev
                testagent-prod
                testagent2-prod
                testagent3-prod
                testagent-release
                nethsm-gateway
                ;
            };
      }
      {
        job_name = "relay-board";
        scrape_interval = "10s";
        static_configs =
          map
            (name: {
              targets = [ "${name}.sumu.vedenemo.dev:8000" ];
              labels = {
                machine_name = name;
              };
            })
            [
              "testagent-dev"
              "testagent2-prod"
              "testagent3-prod"
              "testagent-release"
            ];
      }
      {
        job_name = "nethsm";
        # let's not hammer the nethsm api so frequently
        scrape_interval = "60s";
        # nethsm-exporter is running on the gateway, on port 8000
        static_configs =
          map
            (name: {
              targets = [ "${name}.sumu.vedenemo.dev:8000" ];
              labels = {
                machine_name = name;
              };
            })
            [
              "nethsm-gateway"
              "uae-nethsm-gateway"
            ];
      }
      {
        # this job monitors the UAE hosts through nebula tunnel
        job_name = "uae";
        static_configs =
          lib.mapAttrsToList
            (name: value: {
              targets = [
                "${value.nebula_ip}:9100" # node exporter
              ];
              labels = {
                machine_name = name;
              };
            })
            {
              inherit (machines)
                uae-azureci-prod
                uae-nethsm-gateway
                ;
            };
      }
      {
        job_name = "uae-ssh";
        proxy_url = "http://127.0.0.1:8888";
        static_configs = lib.mapAttrsToList (name: value: {
          targets = [ "${value.ip}:9100" ];
          labels = {
            machine_name = name;
          };
        }) uaeSshHosts;
      }
    ];
  };

  # Wait for the private address and for Loki to release its old wildcard socket.
  systemd.services.nginx = {
    wants = [ "network-online.target" ];
    after = [
      "network-online.target"
      "loki.service"
    ];
  };

  services.nginx.virtualHosts = {
    # Preserve the existing Alloy endpoint without exposing Loki's query API.
    "loki-ingest" = {
      listen = lib.singleton {
        addr = machines.ghaf-monitoring.internal_ip;
        port = config.services.loki.configuration.server.http_listen_port;
      };
      locations."= /loki/api/v1/push" = {
        proxyPass = "http://${lokiAddress}/loki/api/v1/push";
        extraConfig = ''
          ${lib.concatMapAttrsStringSep "\n" (_: host: "allow ${host.internal_ip};") hetznerCloudHosts}
          deny all;
          limit_except POST { deny all; }
        '';
      };
      locations."/".return = "404";
    };
    "${domain}" = {
      http2 = false;
      default = true;
      enableACME = true;
      forceSSL = true;

      locations = {
        "/" = {
          proxyPass = "http://127.0.0.1:${toString config.services.grafana.settings.server.http_port}";
        };
        # Push-only Loki and Prometheus ingestion; block query/admin endpoints
        # so the shared logger credential cannot read logs or metrics.
        "= /loki/api/v1/push" = {
          proxyPass = "http://127.0.0.1:${toString config.services.loki.configuration.server.http_listen_port}/loki/api/v1/push";
          basicAuthFile = config.sops.secrets.metrics_basic_auth.path;
          extraConfig = ''
            limit_except POST {
              deny all;
            }
          '';
        };
        "/loki" = {
          return = "404";
        };
        "= /prometheus/api/v1/write" = {
          proxyPass = "http://127.0.0.1:${toString config.services.prometheus.port}/prometheus/api/v1/write";
          basicAuthFile = config.sops.secrets.metrics_basic_auth.path;
          extraConfig = ''
            limit_except POST {
              deny all;
            }
          '';
        };
        "/prometheus" = {
          return = "404";
        };
      };
    };
  };
}
