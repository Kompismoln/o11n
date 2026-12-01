{
  pkgs,
  o11nInputs,
  outputs,
}:
let
  inherit (outputs) org;
  inherit (org.app) calendar;
  shared = import ./mail-org.nix { inherit pkgs o11nInputs outputs; };
  inherit (shared) inventorySecrets principal;

  mobilizon =
    {
      config,
      host,
      lib,
      org,
      pkgs,
      ...
    }:
    import ../../nixos/apps/mobilizon.nix {
      app = calendar;
      inputs = import ../inventories/mail/inputs.nix { inherit pkgs; };
      inherit
        config
        host
        lib
        org
        pkgs
        ;
    };
in
pkgs.testers.runNixOSTest {
  name = "o11n-mobilizon";

  imports = [ ./timeout.nix ];
  globalTimeout = 600;

  node.specialArgs = { inherit org o11nInputs; };

  nodes.web =
    { config, ... }:
    {
      imports = [
        inventorySecrets
        ../../nixos/preserve.nix
        ../../nixos/org/mail.nix
        ../../nixos/org/fail2ban.nix
        mobilizon
        (principal org.user.alice)
        (principal org.app.blog)
        (principal calendar)
        (principal org.app.auth)
        (principal org.app.www)
      ];
      _module.args.host = org.host.web;
      services.nginx.enable = true;
      # Accommodating for nixos/postgresql.nix, which makes no extension, as an operator made Kompismoln/org's.
      systemd.services.mobilizon-extensions = {
        after = [ "postgresql-setup.service" ];
        requires = [ "postgresql-setup.service" ];
        before = [ "container@calendar.service" ];
        requiredBy = [ "container@calendar.service" ];
        serviceConfig = {
          Type = "oneshot";
          User = "postgres";
        };
        path = [ config.services.postgresql.package ];
        script = ''
          psql -d ${calendar.database} -c 'CREATE EXTENSION IF NOT EXISTS postgis' \
            -c 'CREATE EXTENSION IF NOT EXISTS pg_trgm' -c 'CREATE EXTENSION IF NOT EXISTS unaccent'
        '';
      };
      # Accommodating for the test's network, which has no wg0: the principals bind to their loopback addresses as
      # nixos/org/networking.nix routes them.
      networking.localCommands = "ip -6 route replace local ${org.loCidr} dev lo";
      boot.kernel.sysctl."net.ipv6.ip_nonlocal_bind" = 1;
      # Accommodating for the notifier, whose line with keys a test can't easily have it log: mobilizon.service writes
      # one as it starts, as mobilizon logs, then a plain one.
      containers.calendar.config.systemd.services.mobilizon.serviceConfig.ExecStartPost =
        "${pkgs.bash}/bin/sh -c 'echo keys: -----BEGIN RSA PRIVATE KEY-----\\\\nMIIEsecret\\\\n-----END RSA PRIVATE KEY----- probe-key; echo probe-plain'";
      containers.calendar.config.services.mobilizon.settings.":mobilizon".":instance".registrations_open =
        true;
      virtualisation.memorySize = 3072;
      virtualisation.cores = 2;
    };

  testScript = ''
    def request(path, *args):
        return web.succeed(
            f"curl -s -o /dev/null -w '%{{http_code}}' -H 'Host: ${calendar.endpoint}' {' '.join(args)} http://127.0.0.1{path}"
        )

    web.wait_for_unit("container@calendar.service", timeout=300)
    try:
        web.wait_until_succeeds("test \"$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: ${calendar.endpoint}' http://127.0.0.1/@nobody)\" = 404", timeout=300)
    finally:
        print(web.execute("journalctl -u container@calendar.service -o cat | tail -100")[1])

    with subtest("mobilizon's errors reach the host's journal, and what went as it should doesn't"):
        answered = request("/inbox", "-H 'Content-Type: application/json'",
                           "-d '{\"type\": \"Create\", \"actor\": \"https://elsewhere.test/@bob\", \"object\": \"https://elsewhere.test/notes/1\"}'")
        print(f"an unsigned Create of an object by its URL is answered {answered}")
        web.wait_until_succeeds(
            "journalctl -u container@calendar.service -o cat"
            " | grep -q 'mobilizon\\[[0-9]*\\]: .* \\[error\\] \\*\\* (FunctionClauseError)'", timeout=60)
        web.succeed("curl -sf -H 'Host: ${calendar.endpoint}' http://127.0.0.1/ > /dev/null")
        web.fail("journalctl -u container@calendar.service -o cat | grep 'mobilizon\\[[0-9]*\\]: .* \\[info\\]'")

    with subtest("no address at a disposable domain, or at one the app denies, signs up, and another does"):
        def sign_up(email):
            query = f'{{"query": "mutation {{ createUser(email: \\"{email}\\", password: \\"correct-horse-battery\\", moderation: \\"hello\\") {{ id }} }}"}}'
            said = web.succeed(f"curl -s -H 'Host: ${calendar.endpoint}' -H 'Content-Type: application/json' -d '{query}' http://127.0.0.1/api")
            print(email, said[:300])
            return said
        for email in ("bot@lazago.com", "bot@bots.example"):
            assert "disallowed e-mail provider" in sign_up(email), email
        assert '"createUser":{"id"' in sign_up("carol@example.com")

    with subtest("a line mobilizon logs is cut at 2 KiB"):
        long = "a" * 6000
        request("/inbox", "-H 'Content-Type: application/json'",
                f"-d '{{\"type\": \"Create\", \"actor\": \"https://elsewhere.test/@bob\", \"object\": \"https://elsewhere.test/notes/{long}\"}}'")
        web.wait_until_succeeds(
            "journalctl -u container@calendar.service -o cat | grep -q 'aaaa.* (truncated)$'", timeout=60)
        web.fail("journalctl -u container@calendar.service -o cat | awk 'length > 2200' | grep -q .")

    with subtest("a line with a private key in it reaches neither journal, and one after it does"):
        web.wait_until_succeeds("journalctl -u container@calendar.service -o cat | grep -q probe-plain", timeout=60)
        web.fail("journalctl -u container@calendar.service -o cat | grep -e probe-key -e MIIEsecret")
        web.succeed("nixos-container run calendar -- journalctl -u mobilizon.service -o cat | grep -q probe-plain")
        web.fail("nixos-container run calendar -- journalctl -u mobilizon.service -o cat | grep -e probe-key -e MIIEsecret")

    # Accommodating for the stand-in package, which logs no failed login: the container's console gets the line
    # Kompismoln/klimatkalendern's mobilizon writes.
    def console(line):
        web.succeed(f"nixos-container run calendar -- sh -c 'echo \"{line}\" > /dev/console'")

    with subtest("five failed logins from an address in an hour ban it, and a line that only ends as one doesn't"):
        web.wait_for_unit("fail2ban.service")
        web.succeed("fail2ban-client status mobilizon-calendar-login-slow")
        console("mobilizon[1]: 12:00:00.000 [error] GET /x [warning] Failed login from 198.51.100.9")
        for _ in range(5):
            console("mobilizon[1]: 12:00:00.000 request_id=F1 graphql_operation_name=Login [warning] Failed login from 192.0.2.7")
        web.wait_until_succeeds("fail2ban-client get mobilizon-calendar-login banned | grep -F 192.0.2.7", timeout=60)
        web.fail("fail2ban-client get mobilizon-calendar-login banned | grep -F 198.51.100.9")

    with subtest("mobilizon reaches no port 25 but on loopback, as root in its container does"):
        web.succeed("systemctl is-active calendar-smtp-guard.service")
        web.succeed("systemd-run --unit=listen-25 ${pkgs.python3}/bin/python3 -c "
                    "'import socket, time; s = socket.create_server((\"0.0.0.0\", 25)); time.sleep(600)'")
        web.wait_for_open_port(25)
        address = web.succeed("ip -4 -o addr show dev eth1 | awk '{print $4}' | cut -d/ -f1").strip()
        def connect(user, to):
            return f"nixos-container run calendar -- runuser -u {user} -- bash -c 'exec 3<>/dev/tcp/{to}/25'"
        web.fail(connect("mobilizon", address))
        web.succeed(connect("root", address))
        web.succeed(connect("mobilizon", "127.0.0.1"))
  '';
}
