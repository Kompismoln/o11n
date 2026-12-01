{ pkgs }:
let
  # Fact: the test driver gives node n of a VLAN 192.168.1.<n> and 2001:db8:1::<n> on eth1.
  uid = 1500;
  listen = port: ''
    server.succeed("systemd-run --unit=listen-${toString port} ${pkgs.python3}/bin/python3 -c "
                   "'import socket, time; s = socket.create_server((\"\", ${toString port}), family=socket.AF_INET6, dualstack_ipv6=True); time.sleep(600)'")
    server.wait_for_open_port(${toString port})
  '';
in
pkgs.testers.runNixOSTest {
  name = "o11n-smtp-guard";

  imports = [ ./timeout.nix ];
  globalTimeout = 300;

  nodes.server = {
    imports = [ ../../nixos/smtp-guard.nix ];
    users.users.app = {
      inherit uid;
      isSystemUser = true;
      group = "app";
    };
    users.groups.app = { };
    o11n.smtpGuards.app = {
      inherit uid;
      requiredBy = [ "app.service" ];
    };
    systemd.services.app = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        User = "app";
        ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
      };
    };
  };

  testScript = ''
    def reaches(user, address, port):
        status, said = server.execute(
            f"runuser -u {user} -- ${pkgs.python3}/bin/python3 -c "
            f"'import socket; socket.create_connection((\"{address}\", {port}), timeout=3); print(\"connected\")' 2>&1"
        )
        print(user, address, port, said)
        assert status == 0 or "ConnectionRefusedError" in said, said
        return status == 0

    server.wait_for_unit("app.service")
    server.wait_until_succeeds("ip addr show dev eth1 | grep -F 192.168.1.1/ && ip addr show dev eth1 | grep -F 2001:db8:1::1/")
    ${listen 25}
    ${listen 465}
    ${listen 587}

    with subtest("the uid reaches no port 25 or 465 but on loopback, nor root is kept from any"):
        assert not reaches("app", "192.168.1.1", 25)
        assert not reaches("app", "2001:db8:1::1", 25)
        assert not reaches("app", "192.168.1.1", 465)
        assert reaches("app", "192.168.1.1", 587)
        assert reaches("app", "127.0.0.1", 25)
        assert reaches("app", "::1", 25)
        for address, port in (("192.168.1.1", 25), ("2001:db8:1::1", 25), ("192.168.1.1", 465)):
            assert reaches("root", address, port), (address, port)

    with subtest("a refusal is in the kernel's log, named for the guard"):
        server.wait_until_succeeds("journalctl -k -o cat | grep 'o11n-guard app-smtp-guard: ' | grep -q 'DPT=465'", timeout=30)

    with subtest("the unit that requires the rule stops with it, and brings it back as it starts"):
        server.systemctl("stop app-smtp-guard.service")
        server.fail("systemctl is-active app.service")
        server.systemctl("start app.service")
        server.succeed("systemctl is-active app-smtp-guard.service")
        assert not reaches("app", "192.168.1.1", 25)
  '';
}
