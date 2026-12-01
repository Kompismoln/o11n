{
  pkgs,
  o11nInputs,
  outputs,
}:
let
  inherit (pkgs) lib;
  inherit (outputs) org;
  inherit (org.app) notes preview;
  shared = import ./mail-org.nix { inherit pkgs o11nInputs outputs; };

  # Accommodating for the test's network, which has no wg0: each host has its address there on its own link, as on the
  # vpn, and mx names the apps as nixos/org/networking.nix has a host of the org name them.
  onVpn = host: {
    networking.interfaces.eth1 = {
      ipv6.addresses = [
        {
          address = host.network.wg0.address;
          prefixLength = 64;
        }
      ];
      ipv4.addresses = [
        {
          address = host.network.wg0.address4;
          prefixLength = 16;
        }
      ];
    };
  };
  endpoints = [
    notes.endpoint
    preview.endpoint
  ];
  named = lib.filterAttrs (_: names: names != [ ]) (
    lib.mapAttrs (
      _: lib.intersectLists endpoints
    ) outputs.nixosConfigurations.mx.config.networking.hosts
  );
in
pkgs.testers.runNixOSTest {
  name = "o11n-access";

  imports = [ ./timeout.nix ];
  globalTimeout = 300;

  node.specialArgs = { inherit org o11nInputs; };

  nodes.web =
    { lib, ... }:
    {
      imports = [
        shared.inventorySecrets
        (import ../../nixos/access.nix {
          apps = [
            notes
            preview
          ];
        })
        (onVpn org.host.web)
      ];
      services.nginx = {
        enable = true;
        virtualHosts = lib.genAttrs endpoints (endpoint: {
          locations."/".return = "200 '${endpoint}'";
        });
      };
      networking.firewall.allowedTCPPorts = [ 80 ];
    };

  nodes.mx = {
    imports = [ (onVpn org.host.mx) ];
    networking.hosts = named;
  };

  nodes.outsider =
    { nodes, ... }:
    {
      networking.hosts.${nodes.web.networking.primaryIPAddress} = endpoints;
    };

  testScript = ''
    import shlex

    def answer(node, url, *flags):
        return node.succeed(
            "curl -s -o /dev/null -w '%{http_code}' " + " ".join(flags) + " " + shlex.quote(url)
        )

    def expect(node, want, url, *flags):
        got = answer(node, url, *flags)
        assert got == want, f"{node.name} {url} {flags}: {got}, not {want}"

    notes = "http://${notes.endpoint}"
    preview = "http://${preview.endpoint}"

    start_all()
    web.wait_for_unit("nginx.service")
    web.wait_for_open_port(80)
    outsider.wait_for_unit("multi-user.target")
    mx.wait_for_unit("multi-user.target")

    with subtest("the org reaches each app, over IPv6 and IPv4"):
        mx.wait_until_succeeds(f"curl -fsS -6 {notes}/ | grep -x ${notes.endpoint}", timeout=60)
        for family in ("-6", "-4"):
            expect(mx, "200", notes + "/", family)
            expect(mx, "200", preview + "/", family)

    with subtest("an app on the host reaches its own endpoint at loopback"):
        expect(web, "200", "http://127.0.0.1/", "-H 'Host: ${preview.endpoint}'")
        expect(web, "200", "http://[::1]/", "-H 'Host: ${notes.endpoint}'")

    key = web.succeed("tr '+/' '-_' < /run/secrets/preview/access-key | tr -d '=\\n'")
    assert len(key) > 40, key

    with subtest("anyone else is refused, by any path"):
        for url in (notes + "/", notes + "/o11n-access?key=" + key, preview + "/", preview + "/index.php"):
            expect(outsider, "403", url)
        expect(outsider, "403", preview + "/o11n-access?key=wrong")
        expect(outsider, "403", preview + "/o11n-access?key=" + key.swapcase())
        expect(outsider, "403", preview + "/", "-b o11n_access=")

    with subtest("the key's link lets its holder into its app alone"):
        expect(outsider, "303", preview + "/o11n-access?key=" + key, "-c /tmp/jar")
        outsider.succeed("grep -P '\\to11n_access\\t" + key + "$' /tmp/jar")
        expect(outsider, "200", preview + "/", "-b /tmp/jar")
        expect(outsider, "200", preview + "/events/1", "-b /tmp/jar")
        expect(outsider, "403", notes + "/", "-b o11n_access=" + key)

    with subtest("past its last day, the key lets no one in, and the org still"):
        web.succeed("systemctl list-timers o11n-access-expire.timer | grep -q o11n-access-expire")
        web.succeed("date -s 2100-01-01")
        web.succeed("systemctl start o11n-access-expire.service")
        outsider.wait_until_succeeds(
            "test $(curl -s -o /dev/null -w '%{http_code}' -b /tmp/jar " + preview + "/) = 403", timeout=30
        )
        expect(outsider, "403", preview + "/o11n-access?key=" + key)
        expect(mx, "200", preview + "/")
  '';
}
