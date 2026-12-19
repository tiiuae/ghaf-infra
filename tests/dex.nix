# SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{ self }:
let
  pkgs = self.inputs.nixpkgs.legacyPackages.x86_64-linux;
  real = self.nixosConfigurations.ghaf-auth.config.services;
in
pkgs.testers.runNixOSTest {
  name = "dex";
  nodes.auth.services = {
    dex = {
      enable = true;
      settings = {
        inherit (real.dex.settings) web oauth2;
        issuer = "http://localhost";
        storage.type = "memory";
        connectors = pkgs.lib.singleton {
          type = "mockCallback";
          id = "mock";
          name = "Mock";
        };
        staticClients = pkgs.lib.singleton {
          id = "test";
          name = "Test";
          secret = "test-only";
          redirectURIs = [ "http://localhost/cb" ];
        };
      };
    };
    nginx = {
      enable = true;
      virtualHosts.localhost.locations = real.nginx.virtualHosts."auth.vedenemo.dev".locations;
    };
  };

  testScript = ''
    import json
    auth.wait_until_succeeds("curl -fsS http://localhost/healthz", timeout=30)
    discovery = json.loads(auth.succeed("curl -fsS http://localhost/.well-known/openid-configuration"))
    assert set(discovery["grant_types_supported"]) == {"authorization_code", "refresh_token"}

    curl = "curl -sS -o /dev/null -w '%{http_code}'"
    for path in ["/device", "/device/code", "/device/auth/verify_code", "/device/callback"]:
        assert auth.succeed(f"{curl} -d client_id=test http://localhost{path}") == "404", path
    query = "client_id=test&redirect_uri=http://localhost/cb&response_type=code&scope=openid&state=test"
    assert auth.succeed(f"{curl} 'http://localhost/auth?{query}'") == "302"
  '';
}
