{ pkgs }:
let
  inherit (pkgs) lib;

  app = {
    name = "maps";
    handle = "app-maps";
    kind = "location";
    endpoint = "maps.example.com";
    url = "http://maps.example.com";
    ssl = false;
    database = "maps";
    principal = {
      bindAddress = "::1";
      home = "/var/lib/maps";
    };
    client = {
      keycloak = "auth";
      realm = "example";
      secret = {
        name = "maps/oidc-secret";
        sopsFile = ../inventories/mail/enc/app-cloud.yaml;
      };
      representation.clientId = "maps";
    };
  };

  # Accommodating for a test without a realm: the gate's check stands in for it, as nginx asks it, answering a bearer
  # token or Basic authentication of a device's as the gate would, and a cookie of a session's, which has no device.
  stub = pkgs.writeText "gate-check.py" ''
    import base64
    import socket
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    DEVICES = {
        "Bearer phone-token": ("alice", "phone"),
        "Basic " + base64.b64encode(b"alice:watch-password").decode(): ("alice", "watch"),
        "Bearer bobs-token": ("bob", "bobs-phone"),
    }

    class Check(BaseHTTPRequestHandler):
        def do_GET(self):
            known = DEVICES.get(self.headers.get("Authorization", ""))
            if known is None and self.headers.get("Cookie") == "gate=alice-session":
                known = ("alice", None)
            if known is None:
                self.send_response(401)
                self.end_headers()
                return
            self.send_response(200)
            self.send_header("X-User", known[0])
            if known[1]:
                self.send_header("X-Device", known[1])
            self.end_headers()

    class Server(ThreadingHTTPServer):
        address_family = socket.AF_INET6

    Server(("::1", 8081), Check).serve_forever()
  '';
in
pkgs.testers.runNixOSTest {
  name = "o11n-location";

  imports = [ ./timeout.nix ];
  globalTimeout = 300;

  node.specialArgs = {
    inherit app;
    org = {
      postgres = "17";
      app = {
        maps = app;
        auth = {
          kind = "keycloak";
          url = "http://auth.example.com";
        };
      };
    };
    host = {
      name = "web";
      principals = [
        {
          name = "maps";
          handle = "app-maps";
        }
      ];
    };
  };

  nodes.web = {
    imports = [
      ../../nixos/apps/location.nix
      ../../nixos/postgresql.nix
    ];
    options.sops.secrets = lib.mkOption {
      type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything);
      default = { };
    };
    config = {
      sops.secrets."maps/oidc-secret".path = "/run/secrets/maps/oidc-secret";
      services.nginx.enable = true;
      networking.hosts."::1" = [ "maps.example.com" ];
      users.users.maps = {
        isSystemUser = true;
        group = "maps";
        home = "/var/lib/maps";
        createHome = true;
      };
      users.groups.maps = { };
      systemd.services.maps-gate.serviceConfig = {
        ExecStart = lib.mkForce "${pkgs.python3}/bin/python3 ${stub}";
        LoadCredential = lib.mkForce [ ];
      };
      environment.systemPackages = [ pkgs.jq ];
    };
  };

  testScript = ''
    import json

    url = "http://maps.example.com"

    def post(path, auth, body, expect):
        status = web.succeed(
            f"curl -s -o /tmp/answer -w '%{{http_code}}' -X POST -H 'Content-Type: application/json' {auth} "
            f"--data-binary @- {url}{path} <<'EOF'\n{json.dumps(body)}\nEOF"
        )
        answer = web.succeed("cat /tmp/answer")
        assert status == str(expect), f"{path}: {status} {answer}"
        return answer

    def fixes(auth, query=""):
        return json.loads(web.succeed(f"curl -sf {auth} '{url}/api/fixes?{query}'"))

    location = {"_type": "location", "tst": 1700000000, "lat": 59.33, "lon": 18.06, "acc": 10}
    batch = {"locations": [{
        "type": "Feature",
        "geometry": {"type": "Point", "coordinates": [18.07, 59.34]},
        "properties": {"timestamp": "2023-11-14T22:14:20Z", "horizontal_accuracy": 5},
    }]}
    watch = "-u alice:watch-password"
    phone = "-H 'Authorization: Bearer phone-token'"
    session = "-H 'Cookie: gate=alice-session'"

    web.wait_for_unit("postgresql.target")
    web.wait_for_unit("maps-location.service")
    web.wait_for_unit("maps-gate.service")
    web.wait_for_unit("nginx.service")
    web.wait_for_open_port(8081, "::1")

    with subtest("postgis is made in the app's database"):
        web.succeed("runuser -u postgres -- psql -d maps -Atc \"select 1 from pg_extension where extname = 'postgis'\" | grep -x 1")

    with subtest("a device's locations are stored, as their app is told"):
        assert json.loads(post("/owntracks", watch, location, 200)) == []
        assert json.loads(post("/overland", phone, batch, 200)) == {"result": "ok"}
        devices = {f["properties"]["device"] for f in fixes(session)["features"]}
        assert devices == {"watch", "phone"}, devices

    with subtest("only a device sends, and only the gate names the user and the device"):
        post("/owntracks", session, location, 403)
        post("/owntracks", "", location, 401)
        post("/owntracks", "-H 'Authorization: Bearer bobs-token' -H 'X-User: alice' -H 'X-Device: watch'", {**location, "lat": 1.0}, 200)
        assert [f["geometry"]["coordinates"][1] for f in fixes(watch, "device=watch")["features"]] == [59.33]
        assert len(fixes("-H 'Authorization: Bearer bobs-token' -H 'X-User: alice'")["features"]) == 1

    with subtest("only nginx and the app connect to the backend's socket"):
        web.fail("runuser -u nobody -- curl -sf --unix-socket /run/maps-location.sock -H 'X-User: alice' http://x/api/last")

    with subtest("the backend connects anew as postgresql restarts"):
        web.succeed("systemctl restart postgresql.service")
        web.wait_for_unit("postgresql.target")
        post("/owntracks", watch, {**location, "tst": 1700000060}, 200)
        assert len(fixes(session, "device=watch")["features"]) == 2
  '';
}
