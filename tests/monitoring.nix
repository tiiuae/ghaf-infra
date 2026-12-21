# SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0

# Checks node metrics, journal logs, Grafana hardening, and ghaf-log Loki auth
# against the real ghaf-monitoring and ghaf-log settings. Uses test TLS and
# credentials; dashboards and alerts are not covered.
{ self }:
let
  pkgs = self.inputs.nixpkgs.legacyPackages.x86_64-linux;
  real = self.nixosConfigurations.ghaf-monitoring.config;
  ghafLog = self.nixosConfigurations.ghaf-log.config;
  prometheus = real.services.prometheus;
  loki = real.services.loki;
  grafana = real.services.grafana;
  ingest = real.services.nginx.virtualHosts."loki-ingest";
  listener = builtins.head ingest.listen;
  tls =
    pkgs.runCommand "monitoring-test-tls"
      {
        nativeBuildInputs = [
          pkgs.openssl
          pkgs.apacheHttpd
        ];
      }
      ''
        mkdir $out
        openssl req -x509 -newkey rsa:2048 -nodes -keyout $out/key.pem -out $out/cert.pem -days 36500 \
          -subj /CN=monitoring.vedenemo.dev \
          -addext subjectAltName=DNS:monitoring.vedenemo.dev,DNS:loki.ghaflogs.vedenemo.dev
        htpasswd -nbm logger testpass > $out/htpasswd
        htpasswd -nbm ghaf pushpass > $out/htpasswd-push
        printf 'loki-query:%s\n' "$(printf '%s' querypass | openssl passwd -6 -stdin)" > $out/htpasswd-query
      '';
  monitoringLocations = builtins.mapAttrs (
    _: loc:
    let
      base = builtins.removeAttrs loc [ "basicAuthFile" ];
    in
    if loc.basicAuthFile == real.sops.secrets.metrics_basic_auth.path then
      base // { basicAuthFile = "${tls}/htpasswd"; }
    else
      base
  ) real.services.nginx.virtualHosts."monitoring.vedenemo.dev".locations;
  ghafLogLokiLocations = builtins.mapAttrs (
    _: loc:
    let
      base = builtins.removeAttrs loc [ "basicAuthFile" ];
    in
    if loc.basicAuthFile == ghafLog.sops.secrets.loki_basic_auth.path then
      base // { basicAuthFile = "${tls}/htpasswd-push"; }
    else if loc.basicAuthFile == ghafLog.sops.secrets.loki_query_basic_auth.path then
      base // { basicAuthFile = "${tls}/htpasswd-query"; }
    else
      base
  ) ghafLog.services.nginx.virtualHosts."loki.ghaflogs.vedenemo.dev".locations;
in
pkgs.testers.runNixOSTest {
  name = "monitoring";

  nodes.monitor = {
    virtualisation.memorySize = 2048;
    environment.systemPackages = [
      pkgs.python3
      pkgs.sqlite
    ];
    services.prometheus = {
      enable = true;
      inherit (prometheus)
        port
        listenAddress
        webExternalUrl
        extraFlags
        globalConfig
        ;
    };
    services.loki = {
      enable = true;
      inherit (loki) dataDir configuration;
    };
    services.grafana = {
      enable = true;
      inherit (grafana) dataDir;
      settings = pkgs.lib.recursiveUpdate (builtins.removeAttrs grafana.settings [ "paths" ]) {
        security.secret_key = "test-secret-key-not-for-production";
        "auth.github" = {
          client_id = "test-client-id";
          client_secret = "test-client-secret";
        };
      };
      provision.datasources.settings.datasources = grafana.provision.datasources.settings.datasources;
    };
    systemd.services.grafana.serviceConfig.IPAddressDeny =
      real.systemd.services.grafana.serviceConfig.IPAddressDeny;
    systemd.tmpfiles.rules = [
      "d ${loki.dataDir} 0750 loki loki - -"
      "d ${grafana.dataDir} 0750 grafana grafana - -"
    ];
    networking.interfaces.lo.ipv4.addresses = pkgs.lib.singleton {
      address = listener.addr;
      prefixLength = 32;
    };

    # The agent pushes metrics and logs to this HTTPS endpoint with basic auth, as to ghaf-monitoring.
    services.nginx = {
      enable = true;
      recommendedProxySettings = true;
      inherit (ghafLog.services.nginx) commonHttpConfig;
      virtualHosts."loki-ingest" = { inherit (ingest) listen locations; };
      virtualHosts."monitoring.vedenemo.dev" = {
        onlySSL = true;
        sslCertificate = "${tls}/cert.pem";
        sslCertificateKey = "${tls}/key.pem";
        locations = monitoringLocations;
      };
      virtualHosts."loki.ghaflogs.vedenemo.dev" = {
        onlySSL = true;
        sslCertificate = "${tls}/cert.pem";
        sslCertificateKey = "${tls}/key.pem";
        locations = ghafLogLokiLocations;
      };
    };
    networking.firewall = {
      allowedTCPPorts = [ 443 ];
      inherit (real.networking.firewall) extraCommands extraStopCommands;
    };
  };
  nodes.agent =
    { nodes, ... }:
    {
      # Exercise the separate device-log instance alongside the Alloy sender.
      imports = [
        self.nixosModules.monitoring
        ../hosts/ghaf-log/loki.nix
      ];
      virtualisation.memorySize = 1536;
      networking.hostName = "agent-under-test";
      networking.extraHosts = "${nodes.monitor.networking.primaryIPAddress} monitoring.vedenemo.dev";
      security.pki.certificateFiles = [ "${tls}/cert.pem" ];
      services.monitoring = {
        metrics = {
          enable = true;
          push = true;
        };
        logs = {
          enable = true;
          lokiAddress = "https://monitoring.vedenemo.dev";
          auth.password_file = "/run/metrics_password";
        };
      };
      systemd.tmpfiles.rules = [ "f+ /run/metrics_password 0400 alloy alloy - testpass" ];
    };

  testScript = ''
    import json
    import re
    import time

    def query(command):
        # Prometheus and Loki are active before their HTTP APIs answer
        status, out = monitor.execute(command)
        return status == 0 and json.loads(out)["data"]["result"]

    start_all()
    monitor.wait_for_unit("firewall.service")
    monitor.wait_for_unit("prometheus.service")
    monitor.wait_for_unit("loki.service")
    monitor.wait_for_unit("grafana.service")
    monitor.wait_for_unit("nginx.service")
    agent.wait_for_unit("alloy.service")

    with subtest("metrics"):
        retry(
            lambda _: query(
                """curl -fsSG http://${prometheus.listenAddress}:${toString prometheus.port}${prometheus.webExternalUrl}api/v1/query """
                """--data-urlencode 'query=node_uname_info{job="push",instance="agent-under-test",nodename="agent-under-test"}'"""
            ),
            timeout_seconds=180,
        )

    with subtest("journal logs"):
        agent.succeed("systemd-cat -t monitoring-test echo MONITORING-JOURNAL-MARKER")
        retry(
            lambda _: query(
                """curl -fsSG --max-time 10 http://127.0.0.1:${toString loki.configuration.server.http_listen_port}/loki/api/v1/query_range """
                """--data-urlencode 'query={job="systemd-journal",host="agent-under-test"} |= "MONITORING-JOURNAL-MARKER"'"""
            ),
            timeout_seconds=180,
        )

    with subtest("grafana hardening"):
        curl_https = "curl -sS --cacert ${tls}/cert.pem --resolve monitoring.vedenemo.dev:443:127.0.0.1"
        retry(
            lambda _: monitor.execute(
                f"{curl_https} -f https://monitoring.vedenemo.dev/api/health"
            )[0] == 0,
            timeout_seconds=60,
        )
        health = json.loads(
            monitor.succeed(f"{curl_https} -f https://monitoring.vedenemo.dev/api/health")
        )
        assert health["database"] == "ok", f"unexpected health: {health}"

        admin_count = monitor.succeed(
            """sqlite3 ${grafana.dataDir}/data/grafana.db "SELECT count(*) FROM user WHERE login = 'admin';" """
        ).strip()
        assert admin_count == "0", f"expected no default admin user, got {admin_count}"

        basic_code = monitor.succeed(
            f"{curl_https} -o /dev/null -w '%{{http_code}}' -u admin:admin https://monitoring.vedenemo.dev/api/org"
        ).strip()
        assert basic_code == "401", f"expected 401 for Basic Auth, got {basic_code}"

        login_code = monitor.succeed(
            f"{curl_https} -o /dev/null -w '%{{http_code}}' -X POST "
            """-H 'Content-Type: application/json' -d '{"user":"admin","password":"admin"}' """
            "https://monitoring.vedenemo.dev/login"
        ).strip()
        assert login_code in ("400", "401", "404"), f"expected login rejection, got {login_code}"

        for metrics_path in ["/metrics", "/metrics/plugins/loki"]:
            metrics_code = monitor.succeed(
                f"{curl_https} -o /dev/null -w '%{{http_code}}' https://monitoring.vedenemo.dev{metrics_path}"
            ).strip()
            assert metrics_code in ("302", "401", "404"), (
                f"expected Grafana {metrics_path} disabled, got {metrics_code}"
            )
        assert not ${if ghafLog.services.grafana.settings.metrics.enabled then "True" else "False"}, (
            "expected ghaf-log Grafana metrics to be disabled"
        )

        # monitoring.vedenemo.dev /loki and /prometheus allow POST push/write only.
        def mon_code(extra_args, path):
            return monitor.succeed(
                f"{curl_https} -o /dev/null -w '%{{http_code}}' {extra_args} https://monitoring.vedenemo.dev{path}"
            ).strip()

        assert mon_code("-X POST", "/loki/api/v1/push") == "401"
        assert mon_code("-X POST", "/prometheus/api/v1/write") == "401"
        assert mon_code("-u logger:testpass", "/loki/api/v1/push") == "403"
        assert mon_code("-u logger:testpass", "/prometheus/api/v1/write") == "403"
        for blocked_path in [
            "/loki",
            "/loki/ready",
            "/loki/api/v1/labels",
            "/loki/api/v1/query_range?query=%7Bjob%3D%22systemd-journal%22%7D",
            "/prometheus",
            "/prometheus/",
            "/prometheus/-/ready",
            "/prometheus/api/v1/query?query=up",
        ]:
            assert mon_code("-u logger:testpass", blocked_path) == "404", (
                f"expected 404 for {blocked_path}"
            )

        # Loopback firewall stays active throughout reload (no gap while firewall.service reloads).
        monitor.succeed("systemd-run --unit=dummy-v4 python3 -m http.server 8888 --bind 127.0.0.1")
        monitor.succeed("systemd-run --unit=dummy-v6 python3 -m http.server 8889 --bind ::1")
        retry(lambda _: monitor.execute("curl -fsS http://127.0.0.1:8888")[0] == 0, timeout_seconds=30)
        retry(lambda _: monitor.execute("curl -g -fsS http://[::1]:8889")[0] == 0, timeout_seconds=30)
        monitor.succeed(
            r"""python3 - <<'EOF'
    import os, subprocess, sys

    flag = "/run/grafana-reload-probe"
    open(flag, "w").close()
    probe = subprocess.Popen(
        [
            sys.executable,
            "-c",
            "import os, socket\n"
            "a = l = 0\n"
            "print('ready', flush=True)\n"
            "while os.path.exists('/run/grafana-reload-probe'):\n"
            "    a += 1\n"
            "    for f, dst in [(socket.AF_INET, ('127.0.0.1', 8888)), (socket.AF_INET6, ('::1', 8889))]:\n"
            "        with socket.socket(f, socket.SOCK_STREAM) as s:\n"
            "            s.settimeout(1)\n"
            "            try:\n"
            "                s.connect(dst)\n"
            "                l += 1\n"
            "            except OSError:\n"
            "                pass\n"
            "print(a, l)\n",
        ],
        user="grafana",
        stdout=subprocess.PIPE,
        text=True,
    )
    assert probe.stdout.readline().strip() == "ready"
    subprocess.run(["systemctl", "reload", "firewall.service"], check=True)
    os.unlink(flag)
    attempts, leaks = map(int, probe.communicate(timeout=10)[0].split())
    assert attempts > 0 and leaks == 0, f"loopback leaked during reload: {attempts=} {leaks=}"
    EOF"""
        )
        assert monitor.succeed("iptables -S OUTPUT | grep -c grafana-lo-out").strip() == "1"
        monitor.succeed(
            "su -s /bin/sh grafana -c 'curl -fsS http://${prometheus.listenAddress}:${toString prometheus.port}${prometheus.webExternalUrl}-/ready'"
        )
        retry(
            lambda _: monitor.execute(
                "su -s /bin/sh grafana -c 'curl -fsS http://127.0.0.1:${toString loki.configuration.server.http_listen_port}/ready'"
            )[0]
            == 0,
            timeout_seconds=60,
        )

        # IPAddressDeny cgroup filter on grafana.service blocks metadata, RFC1918, and IPv6 loopback egress.
        monitor.succeed(
            """python3 - <<'EOF'
    import errno, os, socket

    with socket.socket(socket.AF_INET6, socket.SOCK_DGRAM) as s:
        s.sendto(b"probe", ("::1", 80))

    with open("/sys/fs/cgroup/system.slice/grafana.service/cgroup.procs", "w") as f:
        print(os.getpid(), file=f)

    for family, host in [
        (socket.AF_INET, "169.254.169.254"),
        (socket.AF_INET, "10.0.0.1"),
        (socket.AF_INET, "192.168.1.1"),
        (socket.AF_INET6, "::1"),
    ]:
        with socket.socket(family, socket.SOCK_DGRAM) as s:
            try:
                s.sendto(b"probe", (host, 80))
            except OSError as e:
                assert e.errno == errno.EPERM, f"expected EPERM for {host}, got {e!r}"
            else:
                raise AssertionError(f"unexpectedly sent packet to {host} from grafana cgroup")
    EOF"""
        )

    with subtest("private Loki ingestion"):
        agent.wait_for_unit("loki.service")
        assert agent.succeed("stat -c '%a %U %G' /data/loki").strip() == "750 loki loki"
        for host in [monitor, agent]:
            sockets = host.succeed("ss -Hlntp | grep loki")
            assert {line.split()[3] for line in sockets.splitlines()} == {"127.0.0.1:3100", "127.0.0.1:9095"}, sockets

        # The monitor's private address is allowlisted. Loopback is not.
        url = "http://${listener.addr}:${toString listener.port}/loki/api/v1"
        curl = "curl -sS -o /dev/null -w '%{http_code}'"
        stream = {"stream": {"job": "private-test"}, "values": [[str(time.time_ns()), "private marker"]]}
        payload = json.dumps({"streams": [stream]})
        post = f"-H 'Content-Type: application/json' --data '{payload}'"
        assert monitor.succeed(f"{curl} --interface ${listener.addr} {post} {url}/push") == "204"
        assert monitor.succeed(f"{curl} --interface 127.0.0.1 {post} {url}/push") == "403"
        assert monitor.succeed(f"{curl} {url}/push") == "403"
        assert monitor.succeed(f"{curl} {url}/query_range") == "404"

    with subtest("ghaf-log loki hardening"):
        curl_loki = "curl -sS --cacert ${tls}/cert.pem --resolve loki.ghaflogs.vedenemo.dev:443:127.0.0.1"
        base = "https://loki.ghaflogs.vedenemo.dev"

        def code(extra_args, path):
            return monitor.succeed(
                f"{curl_loki} -o /dev/null -w '%{{http_code}}' {extra_args} {base}{path}"
            ).strip()

        assert code("-X POST", "/loki/api/v1/push") == "401"
        assert code("", "/loki/api/v1/query_range?query=PRIVATE-QUERY") == "401"

        # Push credential: POST /loki/api/v1/push only.
        payload = json.dumps(
            {"streams": [{"stream": {"job": "ghaf-log-test"}, "values": [[str(time.time_ns()), "GHAF-LOG-LOKI-MARKER"]]}]}
        )
        assert (
            code(
                f"-u ghaf:pushpass -X POST -H 'Content-Type: application/json' --data '{payload}'",
                "/loki/api/v1/push",
            )
            == "204"
        )
        assert code("-u ghaf:pushpass", "/loki/api/v1/push") == "403"
        assert code(
            "-u ghaf:pushpass -e https://example.test/PRIVATE-REFERER",
            "/loki/api/v1/query_range?query=DENIED-QUERY",
        ) == "401"
        assert code("-u ghaf:pushpass", "/loki/api/v1/label/job/values") == "401"

        # Query credential: GET read endpoints only.
        assert code("-u loki-query:querypass -X POST", "/loki/api/v1/push") == "401"
        assert code("-u loki-query:querypass -X POST", "/loki/api/v1/query_range") == "403"
        assert code("-u loki-query:querypass", "/loki/api/v1/label/job/values") == "200"
        retry(
            lambda _: query(
                f"{curl_loki} -fsSG -u loki-query:querypass {base}/loki/api/v1/query_range "
                """--data-urlencode 'query={job="ghaf-log-test"} |= "GHAF-LOG-LOKI-MARKER"'"""
            ),
            timeout_seconds=60,
        )

        # Keep audit metadata without copying search terms or Referer URLs.
        access = monitor.succeed("cat /var/log/nginx/access.log")
        for method, status in (("GET", 200), ("GET", 401), ("POST", 403)):
            assert re.search(rf'{method} /loki/api/v1/query_range HTTP/[0-9.]+" {status} ', access)
        journal = monitor.succeed("journalctl --sync && journalctl -u nginx.service --no-pager -o cat")
        # Errors outside the read endpoints must still reach the journal.
        assert any(
            "loki.ghaflogs.vedenemo.dev" in line and "/loki/api/v1/push " in line
            for line in journal.splitlines()
        )
        for marker in ("GHAF-LOG-LOKI-MARKER", "PRIVATE-REFERER", "PRIVATE-QUERY", "DENIED-QUERY"):
            assert marker not in access and marker not in journal

        # Internal/admin Loki paths return 404 even with valid credentials.
        for blocked_path in ["/", "/config", "/metrics", "/ready", "/loki/api/v1/delete"]:
            assert code("-u loki-query:querypass", blocked_path) == "404"
        assert code("-u ghaf:pushpass", "/config") == "404"
  '';
}
