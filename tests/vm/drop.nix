{ pkgs }:
let
  # Fact: the test driver gives node n of a VLAN 192.168.1.<n> and 2001:db8:1::<n> on eth1, client before server.
  lists = "/run/drop-lists";
  v4 = pkgs.writeText "drop_v4.json" ''
    {"cidr":"192.168.1.1/32","sblid":"SBL1","rir":"test"}
    {"cidr":"not a prefix","sblid":"SBL2","rir":"test"}
    {"type":"metadata","timestamp":0,"size":2,"records":2}
  '';
  v6 = pkgs.writeText "drop_v6.json" ''
    {"cidr":"2001:db8:1::1/128","sblid":"SBL3","rir":"test"}
    {"type":"metadata","timestamp":0,"size":1,"records":1}
  '';
in
pkgs.testers.runNixOSTest {
  name = "o11n-drop";

  imports = [ ./timeout.nix ];
  globalTimeout = 300;

  nodes = {
    client = { };
    server = {
      imports = [ ../../nixos/org/drop.nix ];
      o11n.drop.lists = {
        v4 = "file://${lists}/v4.json";
        v6 = "file://${lists}/v6.json";
      };
      systemd.services.web = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 -m http.server --bind :: 8000 --directory /etc";
      };
      networking.firewall.allowedTCPPorts = [ 8000 ];
    };
  };

  testScript = ''
    def reaches():
        return [
            client.execute(f"curl -fsS --max-time 3 -o /dev/null {url}")[0] == 0
            for url in ("http://192.168.1.2:8000/hostname", "http://[2001:db8:1::2]:8000/hostname")
        ]

    start_all()
    server.wait_for_unit("web.service")
    server.wait_for_open_port(8000)

    with subtest("a server that can't fetch the lists drops no one"):
        server.succeed("systemctl start o11n-drop.service")
        server.succeed("${pkgs.nftables}/bin/nft list table inet o11n-drop")
        assert reaches() == [True, True], reaches()

    with subtest("a server drops what comes from the ranges listed, by each family, and leaves a line that isn't one out"):
        server.succeed("install -d ${lists} && cp ${v4} ${lists}/v4.json && cp ${v6} ${lists}/v6.json")
        server.succeed("systemctl start o11n-drop.service")
        assert reaches() == [False, False], reaches()
        server.fail("grep -q 'not a prefix' /var/lib/o11n-drop/v4")

    with subtest("a list that can't be fetched leaves the one from before"):
        server.succeed("rm -r ${lists}")
        server.succeed("systemctl start o11n-drop.service")
        assert reaches() == [False, False], reaches()

    with subtest("the lists are fetched daily"):
        server.succeed("systemctl list-timers o11n-drop.timer | grep -q o11n-drop.service")
  '';
}
