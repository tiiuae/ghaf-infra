# SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0

# Starts a Jenkins controller with the real module, plugin set, jobs and agents
# of a controller host, and checks that it works. Secrets, URLs and
# authentication providers are replaced with dummies. For the release
# controller the test also starts a release builder that trusts an SSH user CA.
# The test does not cover SSH host key verification.
{ self, host }:
let
  pkgs = self.inputs.nixpkgs.legacyPackages.x86_64-linux;
  inherit (pkgs) lib;
  controller = self.nixosConfigurations.${host}.config;
  real = controller.services.ghaf-jenkins;
  release = real.envType == "release";
  builder = lib.findFirst (m: m.system == "x86_64-linux") null controller.nix.buildMachines;
  builderHost = lib.optionalString release (lib.removeSuffix "?trusted=true" builder.hostName);
  jobs = lib.attrNames real.jobs;
  # The controllers of prod enable scheduled deployment, which adds a Jenkins script that holds the queue
  scheduled = controller.services.scheduled-deployment.enable or false;
  # A group of the real controller that may administer Jenkins
  admin = lib.findFirst (g: lib.elem "Overall/Administer" real.auth.groups.${g}) null (
    lib.attrNames real.auth.groups
  );
  secret = "${pkgs.writeText "dummy-secret" "dummy"}";
  ssh = pkgs.runCommand "release-builder-ssh" { nativeBuildInputs = [ pkgs.openssh ]; } ''
    mkdir $out
    ssh-keygen -q -t ed25519 -N "" -f $out/ca
    ssh-keygen -q -t ed25519 -N "" -f $out/user
    ssh-keygen -q -s $out/ca -I test -n ${builder.sshUser} -V always:forever $out/user.pub
  '';
  brokenPipeline = pkgs.writeText "broken.groovy" "pipeline { agent any\n stages { stage('a') { bogus { } } } }\n";
  mockOauth2Proxy = pkgs.writeText "mock-oauth2-proxy.py" ''
    import http.server

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            cookie = self.headers.get("Cookie", "")
            if "mock_auth=admin" in cookie:
                self.send_response(202)
                self.send_header("X-Auth-Request-User", "bob")
                self.send_header("X-Auth-Request-Groups", "${admin}")
                self.send_header("X-Auth-Request-Email", "bob@example.com")
                self.send_header("X-Auth-Request-Preferred-Username", "Bob Admin")
                self.end_headers()
            elif "mock_auth=user" in cookie:
                self.send_response(202)
                self.send_header("X-Auth-Request-User", "alice")
                self.end_headers()
            else:
                self.send_response(401)
                self.send_header("Set-Cookie", "session=redaction-canary-response-cookie")
                self.end_headers()

        def log_message(self, *args):
            pass

    http.server.HTTPServer(("127.0.0.1", 4180), Handler).serve_forever()
  '';
  caddyfile = pkgs.runCommand "test-Caddyfile" { } ''
    sed \
      -e 's|admin off|admin off\n  auto_https off|' \
      -e 's|https://${real.auth.domain} {|http://controller {|' \
      ${controller.services.caddy.configFile} > $out
    grep -q 'auto_https off' $out
    grep -q 'http://controller {' $out
  '';
in
pkgs.testers.runNixOSTest {
  name = "jenkins-controller-${host}";

  nodes = {
    controller = {
      imports = [
        self.nixosModules.jenkins
      ]
      ++ lib.optionals scheduled [
        self.nixosModules.scheduled-deployment
        { services.scheduled-deployment.enable = true; }
      ];
      virtualisation.memorySize = 4096;
      virtualisation.cores = 2;
      # Keep the built-in executor above Jenkins' minimum free disk threshold.
      virtualisation.diskSize = lib.mkIf release 4096;
      # Exercise the publish job without contacting Cachix, the registry or object storage.
      services.jenkins.packages = lib.mkIf release (
        lib.mkBefore [
          (pkgs.writeShellScriptBin "cachix" ''
            test "$CACHIX_AUTH_TOKEN" = dummy-cachix || exit 1
            echo "mock cachix $1"
          '')
          (pkgs.writeShellScriptBin "archive-ghaf-release" ''
            set -e
            test "$ACCESS_KEY" = dummy-access
            test "$SECRET_KEY" = dummy-secret
            test "$OCI_PASSWORD" = dummy
            test -z "$CACHIX_AUTH_TOKEN"
            test "$*" = "-o release-test -t ghaf-test"
            echo "mock archive complete"
          '')
        ]
      );
      services.ghaf-jenkins = {
        enable = true;
        inherit (real)
          envType
          sourceVsa
          provenanceTrustPolicyFile
          releasePolicyFile
          agents
          jobs
          remoteStores
          ;
        url = "http://controller";
        registry = {
          enable = true;
          url = "registry.invalid";
          passwordFile = secret;
        };
        auth = {
          enable = true;
          domain = "controller";
          clientID = "test";
          oidcIssuerUrl = "http://127.0.0.1:1";
          clientSecretFile = secret;
          cookieSecretFile = secret;
          inherit (real.auth) groups;
        };
        integrations =
          if release then
            {
              cachix = {
                enable = true;
                tokenFile = "${pkgs.writeText "cachix-secret" "dummy-cachix\n"}";
              };
            }
          else
            {
              github = {
                enable = true;
                tokenFile = secret;
                webhookSecretFile = secret;
              };
              jira = {
                enable = true;
                tokenFile = secret;
              };
            };
        archive = lib.mkIf release {
          enable = true;
          s3Credentials = {
            accessKeyFile = "${pkgs.writeText "archive-access-key" "dummy-access\n"}";
            secretKeyFile = "${pkgs.writeText "archive-secret-key" "dummy-secret\n"}";
          };
        };
      };

      # No login: most subtests talk directly to Jenkins on localhost:8081,
      # while the Caddy subtest runs a mock oauth2-proxy on localhost:4180
      # behind the real host Caddyfile (adapted for plain HTTP).
      systemd.services.oauth2-proxy.wantedBy = lib.mkForce [ ];
      networking.firewall.allowedTCPPorts = [ 80 ];
      services.caddy.configFile = lib.mkForce caddyfile;

      nix.settings.experimental-features = [
        "nix-command"
        "flakes"
      ];
      programs.ssh.extraConfig = "StrictHostKeyChecking no";
      environment.systemPackages = [
        # curl as an admin; Jenkins wants a crumb with its session for POST
        (pkgs.writeShellScriptBin "jenkins" ''
          jar=$(mktemp)
          h="-H X-Forwarded-User:admin -H X-Forwarded-Groups:${admin}"
          crumb=$(${pkgs.curl}/bin/curl -sSf -b $jar -c $jar $h http://localhost:8081/crumbIssuer/api/json | ${pkgs.jq}/bin/jq -r .crumb)
          ${pkgs.curl}/bin/curl -sS --globoff -b $jar -c $jar $h -H "Jenkins-Crumb: $crumb" "$@"
        '')
      ];
    };
  }
  // lib.optionalAttrs release {
    ${builderHost} = {
      imports = [ self.nixosModules.remote-builder ];
      builder = {
        enable = true;
        inherit (builder) sshUser;
        sshTrustedCAFile = "${ssh}/ca.pub";
      };
      services.openssh.enable = true;
    };
  };

  testScript = ''
    import json

    start_all()
    controller.wait_for_unit("jenkins.service", timeout=300)
    controller.wait_until_succeeds("jenkins -f http://localhost:8081/api/json", timeout=300)

    with subtest("plugins"):
        groovy = "pm = jenkins.model.Jenkins.get().pluginManager; println groovy.json.JsonOutput.toJson([failed: pm.failedPlugins*.name, inactive: pm.plugins.findAll { !it.active }*.shortName, loaded: pm.plugins*.shortName])"
        plugins = json.loads(controller.succeed(f"jenkins http://localhost:8081/scriptText --data-urlencode 'script={groovy}'"))
        manifest = {p["name"] for p in json.load(open("${../modules/jenkins/plugins.json}"))}
        assert plugins["failed"] == [] and plugins["inactive"] == [], plugins
        assert manifest <= set(plugins["loaded"]), sorted(manifest - set(plugins["loaded"]))

    with subtest("authentication"):
        assert controller.succeed("curl -s -o /dev/null -w '%{http_code}' http://localhost:8081/api/json") == "403"
        controller.succeed("jenkins -f http://localhost:8081/api/json")

    def caddy_code(path, extra=""):
        return controller.succeed(
            f"curl -s --path-as-is -o /dev/null -w '%{{http_code}}' {extra} 'http://controller{path}'"
        ).strip()

    with subtest("caddy proxy hardening"):
        controller.wait_for_unit("caddy.service")
        controller.succeed("systemd-run --unit=mock-oauth2-proxy ${pkgs.python3}/bin/python3 ${mockOauth2Proxy}")
        controller.wait_for_open_port(4180)
        controller.wait_for_open_port(80)

        spoof = "-H 'X-Forwarded-User: spoofed' -H 'X-Forwarded-Groups: ${admin}' -H 'X-Forwarded-Mail: spoof@example.com' -H 'X-Forwarded-DisplayName: Spoofed'"

        # Unauthenticated agent & webhook endpoints enforce methods, strip spoofed headers, and never create Jenkins users.
        assert caddy_code("/jnlpJars/agent.jar", spoof) == "200"
        assert caddy_code("/jnlpJars/agent.jar", f"-I {spoof}") == "200"
        assert caddy_code("/jnlpJars/agent.jar", f"-X POST {spoof}") == "302"
        # Jenkins WebSocketAgents#doIndex returns 400 on a non-WebSocket GET, proving it reached Jenkins.
        assert caddy_code("/wsagents/", f"{spoof} -H 'Secret-Key: redaction-canary-agent'") == "400"
        assert caddy_code("/wsagents/", f"-X POST {spoof}") == "302"
        assert caddy_code("/github-webhook/", spoof) == "302"
        # Jenkins GHEventPayload rejects a POST without GitHub headers/payload with 400; disabled controllers return 302.
        assert caddy_code("/github-webhook/", f"-X POST {spoof}") == "${
          if real.integrations.github.enable then "400" else "302"
        }"

        # Disallowed subpaths, traversal probes, and protected routes must redirect to OAuth.
        for blocked in [
            "/api/json",
            "/jnlpJars/",
            "/jnlpJars/jenkins-cli.jar",
            "/jnlpJars/..%2fscriptText",
            "/wsagents/foo",
            "/wsagents/..%2fscriptText",
            "/github-webhook/;/api/json",
        ]:
            code = caddy_code(blocked, spoof)
            assert code == "302", f"expected 302 for {blocked}, got {code}"

        # When oauth2-proxy omits groups, a client-supplied admin group header must be stripped.
        who_user = json.loads(
            controller.succeed(
                "curl -fsS -H 'Cookie: mock_auth=user' -H 'X-Forwarded-Groups: ${admin}' http://controller/whoAmI/api/json"
            )
        )
        assert who_user["name"] == "alice", who_user
        assert "${admin}" not in who_user["authorities"], who_user
        code = caddy_code("/script", "-H 'Cookie: mock_auth=user' -H 'X-Forwarded-Groups: ${admin}'")
        assert code == "403", f"expected 403 on /script when oauth2-proxy omits groups, got {code}"

        # When oauth2-proxy supplies admin identity headers, Caddy propagates them and grants access.
        who_admin = json.loads(
            controller.succeed("curl -fsS -H 'Cookie: mock_auth=admin' http://controller/whoAmI/api/json")
        )
        assert who_admin["name"] == "bob", who_admin
        assert "${admin}" in who_admin["authorities"], who_admin
        code = caddy_code("/script", "-H 'Cookie: mock_auth=admin'")
        assert code == "200", f"expected 200 on /script for authenticated admin, got {code}"

        # ReverseProxySecurityRealm persists users when mail/displayName reach Jenkins (bob),
        # so the directory must exist without any spoofed entry from the unauthenticated probes.
        users = controller.succeed("ls /var/lib/jenkins/users/")
        assert "bob_" in users, f"expected authenticated admin user in Jenkins users dir: {users}"
        assert "spoofed" not in users, f"spoofed user created in Jenkins: {users}"

        assert caddy_code("/oauth2/callback?code=redaction-canary-code") == "401"
        assert caddy_code("/api/json?token=redaction-canary-redirect") == "302"
        controller.succeed("systemctl stop mock-oauth2-proxy")

    with subtest("caddy artifact responses"):
        controller.succeed("cd /var/lib/jenkins && mkdir -p artifacts && touch artifacts/{report.html,report.SVG,report.xml,image.bin}")
        for name in ["report.html", "report.SVG", "report.xml", "image.bin", ""]:
            headers = controller.succeed(f"curl -fsS -D - -o /dev/null http://controller/artifacts/{name}").lower()
            assert "content-security-policy: sandbox; default-src 'none'" in headers, headers
            assert "x-content-type-options: nosniff" in headers and "referrer-policy: no-referrer" in headers, headers
            assert ("content-disposition: attachment" in headers) == (name not in ["image.bin", ""]), headers

    with subtest("test agents"):
        # What a test agent does when it starts: fetch its connection secret
        nodes = json.loads(controller.succeed("jenkins -f 'http://localhost:8081/computer/api/json?tree=computer[displayName]'"))["computer"]
        agents = [n["displayName"] for n in nodes if n["displayName"] != "Built-In Node"]
        assert agents, nodes
        for agent in agents:
            controller.succeed(f"curl -f -H 'X-Forwarded-User: testagent' -H 'X-Forwarded-Groups: testagents' http://localhost:8081/computer/{agent}/jenkins-agent.jnlp | grep -q application-desc")

    with subtest("jobs and pipelines"):
        jobs = json.loads(controller.succeed("jenkins -f 'http://localhost:8081/api/json?tree=jobs[name]'"))["jobs"]
        assert sorted(j["name"] for j in jobs) == ${builtins.toJSON jobs}
        def lint(file):
            out = controller.succeed(f"jenkins http://localhost:8081/pipeline-model-converter/validateJenkinsfile --data-urlencode jenkinsfile@{file}")
            return json.loads(out)["data"]["result"]
        for job in ${builtins.toJSON jobs}:
            assert lint(f"${../modules/jenkins/pipelines}/{job}.groovy") == "success", job
        # The linter must reject a broken pipeline, or the checks above show nothing
        assert lint("${brokenPipeline}") == "failure"

    ${lib.optionalString release ''
      with subtest("publish credentials stay out of build records"):
          builds = "/var/lib/jenkins/jobs/ghaf-release-publish/builds"
          # The startup reload registers the parameters and aborts build 1.
          controller.wait_until_succeeds(f"grep -q '<result>ABORTED</result>' {builds}/1/build.xml", timeout=90)
          candidate = "artifacts/ghaf-release-candidate/20261124_123456789-commit_" + "a" * 40
          controller.succeed(f"cd /var/lib/jenkins && mkdir -p {candidate} && ln -s /etc/hosts {candidate}/otapin.test")
          controller.succeed(
              "jenkins -f http://localhost:8081/job/ghaf-release-publish/buildWithParameters "
              f"-d GHAF_VERSION=ghaf-test -d OCI_TAG=release-test -d ARTIFACTS_URL=http://controller/{candidate}"
          )
          controller.wait_until_succeeds(f"grep -q '<completed>true</completed>' {builds}/2/build.xml", timeout=90)
          publish_log = controller.succeed(f"cat {builds}/2/log")
          for expected in ["mock cachix push", "mock cachix pin", "mock archive complete", "Finished: SUCCESS"]:
              assert expected in publish_log, publish_log
          assert "dummy" not in publish_log
          assert "dummy" not in controller.succeed(f"cat {builds}/2/build.xml")

      with subtest("release builder"):
          # What install-release provisions on the controller
          controller.succeed("install -d -m 0750 -o root -g jenkins $(dirname ${builder.sshKey})")
          controller.succeed("install -m 0400 -o jenkins ${ssh}/user ${builder.sshKey}")
          controller.succeed("install -m 0444 -o jenkins ${ssh}/user-cert.pub ${builder.sshKey}-cert.pub")
          ${lib.replaceStrings [ "-" ] [ "_" ] builderHost}.wait_for_unit("sshd.service")
          # What the release pipeline does as the jenkins user, with the store from remote-stores.json
          store = json.loads(controller.succeed("cat /etc/jenkins/remote-stores.json"))["x86_64-linux"]
          jenkins_nix = "cd /tmp && runuser -u jenkins -- env HOME=/var/lib/jenkins PATH=/run/current-system/sw/bin nix"
          assert json.loads(controller.succeed(f"{jenkins_nix} store info --json --store '{store}'"))["trusted"]
          expr = "derivation { name = \"remote\"; system = \"x86_64-linux\"; builder = \"/bin/sh\"; args = [ \"-c\" \"echo ok > $out\" ]; }"
          out = json.loads(controller.succeed(f"{jenkins_nix} build --store '{store}' --eval-store auto --json --no-link --impure --expr '{expr}'"))[0]["outputs"]["out"]
          ${lib.replaceStrings [ "-" ] [ "_" ] builderHost}.succeed(f"test -e {out}")
          controller.succeed(f"{jenkins_nix} copy --from '{store}' --no-check-sigs {out}")
    ''}

    with subtest("caddy log redaction"):
        # Upstream 502 error logs must never record Jenkins agent Secret-Key or auth headers.
        controller.succeed("systemctl stop jenkins.service")
        secret_upper = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        secret_lower = "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"
        auth_secret = "Bearer super-secret-bearer-token"
        assert (
            caddy_code(
                "/wsagents/?token=redaction-canary-error-query",
                f"-H 'Secret-Key: {secret_upper}' -H 'Authorization: {auth_secret}'",
            )
            == "502"
        )
        assert caddy_code("/wsagents/", f"-H 'secret-key: {secret_lower}'") == "502"
        controller.wait_until_succeeds(
            "test $(journalctl -u caddy.service -o cat | grep -c 'http.log.error') -ge 2"
        )
        caddy_logs = controller.succeed("journalctl -u caddy.service -o cat")
        for leaked in (secret_upper, secret_lower, auth_secret, "redaction-canary-"):
            assert leaked not in caddy_logs, f"sensitive value leaked in caddy logs: {leaked}"

        paths = set()
        for line in caddy_logs.splitlines():
            if not line.startswith("{"):
                continue
            entry = json.loads(line)
            if not entry.get("logger", "").startswith(("http.log.access", "http.log.error")):
                continue
            req = entry["request"]
            assert req["remote_ip"] and req["method"] and entry["status"], entry
            assert "?" not in req["uri"] and "headers" not in req and "resp_headers" not in entry, entry
            if entry["logger"].startswith("http.log.access"):
                paths.add(req["uri"])
        assert {"/artifacts/report.html", "/wsagents/", "/github-webhook/", "/oauth2/callback", "/api/json"} <= paths, paths
  '';
}
