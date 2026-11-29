{ pkgs }:
let
  # Fact: the test driver gives node n of a VLAN 2001:db8:<vlan>::<n> on eth1, a before b.
  address = n: "2001:db8:1::${toString n}";

  org = {
    service.reach.name = "reach";
    vpn.wgt.interface = "eth1";
    host = {
      a.services = [ { name = "reach"; } ];
      b.services = [ { name = "reach"; } ];
      c.services = [ ];
    };
  };

  node = name: routes: {
    imports = [ ../../nixos/services/reach.nix ];
    _module.args = {
      inherit org;
      host = {
        inherit name routes;
        vpns = [ "wgt" ];
      };
    };
    users.users.reach = {
      isSystemUser = true;
      group = "reach";
      home = "/var/lib/reach";
      createHome = true;
    };
    users.groups.reach = { };
    services.openssh.enable = true;
  };
in
pkgs.testers.runNixOSTest {
  name = "o11n-reach";

  imports = [ ./timeout.nix ];
  globalTimeout = 300;

  nodes = {
    a = node "a" {
      a = [ ];
      b = [
        {
          type = "wgt";
          address = address 2;
        }
      ];
      # Fact: no node answers at c's address, as a host that's down doesn't.
      c = [
        {
          type = "wgt";
          address = "2001:db8:1::99";
        }
      ];
    };
    b = node "b" { };
  };

  testScript = ''
    start_all()
    a.wait_for_unit("sshd.service")
    b.wait_for_unit("iperf3.service")
    a.succeed(
        "ssh-keygen -q -t ed25519 -N ''' -f /root/key",
        "install -d -m 700 -o reach -g reach /var/lib/reach/.ssh",
        "install -m 600 -o reach -g reach /root/key.pub /var/lib/reach/.ssh/authorized_keys",
    )
    ssh = "ssh -i /root/key -o BatchMode=yes -o StrictHostKeyChecking=no reach@localhost"

    with subtest("the probe pings each host its routes name, and says where none answers"):
        said = a.succeed(f"{ssh} latency").splitlines()
        lines = {tuple(line.split("\t")[:3]): line.split("\t") for line in said}
        assert ("b", "wgt", "ok") in lines, said
        assert float(lines[("b", "wgt", "ok")][3]) > 0, said
        assert ("c", "wgt", "fail") in lines, said
        assert lines[("c", "wgt", "fail")][3] == "no answer from 2001:db8:1::99", said
        assert ("internet", "ipv4", "fail") in lines, said
        assert ("internet", "ipv6", "fail") in lines, said

    with subtest("with speed it measures both ways with the iperf3 that b serves on its vpn"):
        said = a.succeed(f"{ssh} speed").splitlines()
        b_line = next(line.split("\t") for line in said if line.startswith("b\t"))
        assert len(b_line) == 6 and int(b_line[4]) > 0 and int(b_line[5]) > 0, said

    with subtest("the service runs the probe alone"):
        a.fail(f"{ssh} cat /etc/shadow")
        a.fail(f"{ssh}")
        a.fail("su -s /bin/sh -c 'cat /etc/shadow' reach")
  '';
}
