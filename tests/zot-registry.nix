# SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{ self }:
let
  pkgs = self.inputs.nixpkgs.legacyPackages.x86_64-linux;
  zot = self.nixosConfigurations.ghaf-registry.config.systemd.services.zot;
  command = pkgs.lib.splitString " " zot.serviceConfig.ExecStart;
in
pkgs.testers.runNixOSTest {
  name = "zot-registry";
  nodes.registry.systemd.services.zot = {
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      DynamicUser = true;
      StateDirectory = "zot";
      WorkingDirectory = "/var/lib/zot";
    };
    # Keep the real repository policies and logger, using local accounts on loopback.
    script = ''
      for user in jenkins prometheus; do
        ${pkgs.apacheHttpd}/bin/htpasswd -nbB "$user" test-only
      done > users
      ${pkgs.jq}/bin/jq '
        del(.http.tls, .http.externalUrl) |
        .http.address = "127.0.0.1" | .http.port = 5000 |
        .http.auth = {htpasswd: {path: "/var/lib/zot/users"}}
      ' ${builtins.elemAt command 1} > config.json
      exec ${builtins.head command} config.json
    '';
  };

  testScript = ''
    import json
    registry.wait_for_open_port(5000, addr="127.0.0.1", timeout=45)

    def status(path, args=""):
        return registry.succeed(f"curl -sS -o /dev/null -w '%{{http_code}}' {args} http://127.0.0.1:5000{path}")

    assert status("/v2/") == "200"
    assert status("/v2/unlisted/test/tags/list", "-u jenkins:test-only") == "403"
    registry.succeed(
        "cd /tmp && echo test > fixture && "
        "${pkgs.oras}/bin/oras push --plain-http -u jenkins -p test-only 127.0.0.1:5000/ghaf/test:ghaf-test fixture"
    )
    registry.succeed("systemctl restart zot")
    registry.wait_for_open_port(5000, addr="127.0.0.1", timeout=45)
    assert status("/v2/ghaf/test/manifests/ghaf-test") == "200"
    assert status("/metrics", "-u prometheus:test-only") == "200"
    for user, repo in [("prometheus", "ghaf"), ("prometheus", "unlisted"), ("jenkins", "unlisted")]:
        assert status(f"/v2/{repo}/test/blobs/uploads/", f"-X POST -u {user}:test-only") == "403"

    path = "/v2/ghaf/test/tags/list"
    assert status(path + "?token=canary-query", "-u jenkins:test-only -H 'Cookie: session=canary-cookie'") == "200"
    registry.wait_until_succeeds(f"journalctl -u zot -o cat | grep -F '{path}'", timeout=10)
    logs = registry.succeed("journalctl -u zot -o cat")
    assert "canary-" not in logs and "test-only" not in logs
    entry = json.loads(next(line for line in logs.splitlines() if path in line))
    assert entry["path"] == path and entry["username"] == "jenkins" and entry["statusCode"] == 200
  '';
}
