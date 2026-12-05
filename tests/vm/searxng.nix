{ pkgs }:
pkgs.testers.runNixOSTest {
  name = "o11n-searxng";

  imports = [ ./timeout.nix ];
  globalTimeout = 600;

  # Fact: the test driver gives node n of a VLAN 192.168.1.<n> and 2001:db8:1::<n> on eth1, client before pelle.
  nodes = {
    client = { };
    pelle = {
      imports = [ ../../nixos/services/searxng.nix ];
      _module.args = {
        host = {
          name = "pelle";
          vpns = [ "wg0" ];
          network.wg0 = {
            address = "2001:db8:1::2";
            address4 = "192.168.1.2";
          };
        };
        org = {
          vpn.wg0.interface = "eth1";
          service.searxng.hosts.pelle = {
            host = "::";
            port = 12020;
            removeEngines = [ "yandex api" ];
          };
        };
      };
    };
  };

  testScript = ''
    import json

    start_all()
    pelle.wait_for_unit("searx.service")
    pelle.wait_for_open_port(12020, "127.0.0.1")

    with subtest("the host makes a secret key that the settings take"):
        pelle.succeed("test \"$(stat -c %a /run/searxng-secret/env)\" = 600")
        pelle.fail("grep -q -e ultrasecretkey -e SEARXNG_SECRET /run/searx/settings.yml")

    with subtest("a peer searches on the host's vpn addresses, for JSON, as the editor asks, with a body"):
        for address in ("192.168.1.2", "[2001:db8:1::2]"):
            client.wait_until_succeeds(f"curl -fsS --max-time 5 'http://{address}:12020/search?q=nixos&format=json'", timeout=60)
        answer = json.loads(client.succeed(
            "curl -fsS -X GET -d '{\"query\":\"nixos\"}' 'http://192.168.1.2:12020/search?format=json&q=nixos'"
        ))
        assert answer["query"] == "nixos", answer
        assert "results" in answer, answer

    with subtest("the engines the org leaves out aren't there"):
        engines = [engine["name"] for engine in json.loads(client.succeed("curl -fsS http://192.168.1.2:12020/config"))["engines"]]
        assert "yandex api" not in engines, engines
        assert "duckduckgo" in engines, engines
  '';
}
