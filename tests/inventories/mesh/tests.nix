{
  lib,
  o11nLib,
  outputs,
}:
let
  inherit (outputs.nixosConfigurations)
    alpha
    beta
    gamma
    delta
    ;

  key = host: vpn: builtins.readFile ./public-keys/host-${host}-${vpn}-key.pub;

  peers = host: vpn: host.config.systemd.network.netdevs."20-${vpn}".wireguardPeers;

  # Accommodating for the inventory, which has to evaluate: what would fail is evaluated from an altered copy of its spec.
  alter =
    change:
    o11nLib.evalContext {
      path = ./.;
      flake = {
        outPath = ./.;
        inputs = { };
      };
      spec = lib.recursiveUpdate outputs.context.spec change;
    };

  failing =
    change: name:
    let
      inherit ((o11nLib.mkNixosConfigurations (alter change)).${name}) config;
    in
    map (assertion: assertion.message) (
      lib.filter (
        assertion:
        !assertion.assertion
        && (
          lib.hasPrefix "vpn." assertion.message
          || lib.hasInfix "a mesh" assertion.message
          || lib.hasInfix "suffix" assertion.message
          || lib.hasInfix "listens on" assertion.message
          || lib.hasInfix "nvidiaPowerLimit" assertion.message
        )
      ) config.assertions
    );

  replicates =
    change: allotment:
    (builtins.tryEval (builtins.deepSeq (alter change).org.allotment.${allotment}.replicas true))
    .success;

  carol = hosts: {
    user.carol = {
      id = 0;
      principal.hasPasswd = false;
      principal.hasPublicKey = false;
    };
    host = lib.genAttrs hosts (_: {
      users = [ "carol" ];
    });
  };

  archive = lib.recursiveUpdate (carol [ "delta" ]) {
    user.carol.principal.state.archives = [ "gamma" ];
    host.gamma.roles = [ "archive" ];
    role.archive = {
      services = [ "archive" ];
      stores = [ "archives" ];
    };
    service.archive = {
      id = 11;
      vpn = "wg1";
      principal.hasPublicKey = false;
    };
    store.archives = {
      id = 0;
      principal.hasPublicKey = false;
      principal.hasSFTP = false;
    };
  };

  revision = digit: "${digit}123456789abcdef0123456789abcdef01234567";

  vllm = {
    role.llm.services = [ "vllm" ];
    host.alpha.roles = [ "llm" ];
    host.beta.roles = [ "llm" ];
    service.vllm = {
      id = 9;
      vpn = "wg1";
      principal.hasPublicKey = false;
      library = {
        big = {
          id = 1;
          model = "example/Big";
          revision = revision "0";
        };
        small = {
          id = 2;
          model = "example/Small";
          revision = revision "1";
        };
        off = {
          id = 3;
          model = "example/Off";
          revision = revision "2";
        };
      };
      hosts.alpha.servers = {
        big = { };
        off.enable = false;
      };
      hosts.beta.servers.small.run = false;
    };
  };
in
{
  # Policy: each enabled vLLM server is on the service's vpn as its entry's label and, for humans, its entry's name, at
  # an address of its entry's id, as it binds to an address of it on loopback; one that doesn't run is there too.
  test_vllm_members =
    let
      inherit (alter vllm) org;
    in
    {
      expr = {
        members = lib.mapAttrs (_: member: {
          inherit (member)
            id
            host
            address
            fqdn
            aliases
            ;
        }) (lib.filterAttrs (_: member: lib.hasPrefix "service-vllm" member.id) org.vpn.wg1.members);
        loopback = org.service.vllm.hosts.alpha.servers.big.address;
        hosts =
          lib.filterAttrs (address: _: lib.hasInfix ":fffe:" address)
            (o11nLib.mkNixosConfigurations (alter vllm)).delta.config.networking.hosts;
      };
      expected = {
        members = {
          big-0123456 = {
            id = "service-vllm-big-0123456";
            host = "alpha";
            address = "fd12:3456:7890:0001:fffe:0001:2009:0009";
            fqdn = "big-0123456.data";
            aliases = [ "big.data" ];
          };
          small-1123456 = {
            id = "service-vllm-small-1123456";
            host = "beta";
            address = "fd12:3456:7890:0001:fffe:0002:2009:0009";
            fqdn = "small-1123456.data";
            aliases = [ "small.data" ];
          };
          vllm-alpha = {
            id = "service-vllm";
            host = "alpha";
            address = "fd12:3456:7890:0001:ffff:0001:2009:0009";
            fqdn = "vllm-alpha.data";
            aliases = [ ];
          };
          vllm-beta = {
            id = "service-vllm";
            host = "beta";
            address = "fd12:3456:7890:0001:ffff:0002:2009:0009";
            fqdn = "vllm-beta.data";
            aliases = [ ];
          };
        };
        loopback = "fd12:3456:7890:ffff:ffff:0001:2009:0009";
        hosts = {
          "fd12:3456:7890:0001:fffe:0001:2009:0009" = [
            "big-0123456.data"
            "big.data"
          ];
          "fd12:3456:7890:0001:fffe:0002:2009:0009" = [
            "small-1123456.data"
            "small.data"
          ];
        };
      };
    };

  # Policy: a name on a vpn is one member's, so an entry is served once there, and an entry's id is its own.
  test_vllm_names_apart = {
    expr =
      map
        (
          change:
          (builtins.tryEval (
            builtins.deepSeq (alter (lib.recursiveUpdate vllm change)).org.vpn.wg1.members true
          )).success
        )
        [
          { }
          { service.vllm.hosts.beta.servers.again.serves = "big"; }
          { service.vllm.library.small.id = 1; }
          {
            host.delta.roles = [ ];
            service.vllm.library.delta = {
              id = 4;
              model = "example/Delta";
              revision = revision "3";
            };
            service.vllm.hosts.beta.servers.delta = { };
          }
        ];
    expected = [
      true
      false
      false
      false
    ];
  };

  # Policy: on the mesh each host peers with each, at its own addresses, dialing those with an endpoint, and keeping
  # the connection open where it has none itself; two without one don't peer.
  # Policy: a vpn with name servers routes its namespace to them alone, and one without routes nothing.
  test_routing_domains = {
    expr = map (vpn: gamma.config.systemd.network.networks."30-${vpn}".domains or null) [
      "wg0"
      "wg1"
    ];
    expected = [
      [ "~access" ]
      null
    ];
  };

  # Policy: a kresd, as alpha's for wg0, asks the name servers of another vpn it's on for that vpn's namespace.
  test_kresd_asks_other_vpns = {
    expr =
      let
        kresd =
          name:
          (o11nLib.mkNixosConfigurations (alter {
            vpn.wg1.dns = [ "beta" ];
          })).${name}.config.services.kresd;
      in
      {
        alpha = lib.filter (lib.hasInfix "policy.STUB") (lib.splitString "\n" (kresd "alpha").extraConfig);
        beta = lib.filter (lib.hasInfix "policy.STUB") (lib.splitString "\n" (kresd "beta").extraConfig);
        asIs = lib.hasInfix "policy.STUB" alpha.config.services.kresd.extraConfig;
      };
    expected = {
      alpha = [
        "policy.add(policy.suffix(policy.STUB({'fd12:3456:7890:0001::0002', '10.0.1.2'}), {todname('data.')}))"
      ];
      beta = [
        "policy.add(policy.suffix(policy.STUB({'fd12:3456:7890:0000::0001', '10.0.0.1'}), {todname('access.')}))"
      ];
      asIs = false;
    };
  };

  test_mesh_peers = {
    expr = {
      alpha = map (peer: peer.PublicKey) (peers alpha "wg1");
      gamma = peers gamma "wg1";
      delta = map (peer: peer.PublicKey) (peers delta "wg1");
    };
    expected = {
      alpha = [
        (key "beta" "wg1")
        (key "delta" "wg1")
        (key "gamma" "wg1")
      ];
      gamma = [
        {
          PublicKey = key "alpha" "wg1";
          AllowedIPs = [
            "fd12:3456:7890:0001::0001/128"
            "10.0.1.1/32"
          ];
          Endpoint = "alpha.example.com:52101";
          PersistentKeepalive = 25;
        }
        {
          PublicKey = key "beta" "wg1";
          AllowedIPs = [
            "fd12:3456:7890:0001::0002/128"
            "10.0.1.2/32"
          ];
          Endpoint = "beta.example.com:52102";
          PersistentKeepalive = 25;
        }
      ];
      delta = [
        (key "alpha" "wg1")
        (key "beta" "wg1")
      ];
    };
  };

  # Policy: a host dials another on the vpn with the fewest hosts between first: the one either is the gateway of, a
  # mesh, then a hub through a third, and on none where they don't reach each other.
  test_routes = {
    expr = lib.mapAttrs (
      _: host:
      lib.filterAttrs (_: fqdns: fqdns != [ ]) (lib.mapAttrs (_: map (network: network.fqdn)) host.routes)
    ) (removeAttrs outputs.org.host [ "windsor" ]);
    expected = {
      alpha = {
        beta = [
          "beta.access"
          "beta.data"
        ];
        delta = [ "delta.data" ];
        gamma = [
          "gamma.access"
          "gamma.data"
        ];
      };
      beta = {
        alpha = [
          "alpha.access"
          "alpha.data"
        ];
        delta = [ "delta.data" ];
        gamma = [
          "gamma.data"
          "gamma.access"
        ];
      };
      delta = {
        alpha = [ "alpha.data" ];
        beta = [ "beta.data" ];
      };
      gamma = {
        alpha = [
          "alpha.access"
          "alpha.data"
        ];
        beta = [
          "beta.data"
          "beta.access"
        ];
      };
    };
  };

  # Policy: a host is dialed from outside on the vpn it's the gateway of first, then a mesh, then another's hub.
  test_fqdns = {
    expr = lib.mapAttrs (_: host: host.fqdns) outputs.org.host;
    expected = {
      alpha = [
        "alpha.access"
        "alpha.data"
      ];
      beta = [
        "beta.data"
        "beta.access"
      ];
      delta = [ "delta.data" ];
      gamma = [
        "gamma.data"
        "gamma.access"
      ];
      windsor = [ ];
    };
  };

  # Policy: a host builds on itself if it's a build host, then on those it reaches without another between, then on
  # those through another's hub, and on none it doesn't reach.
  test_build_hosts = {
    expr =
      lib.mapAttrs (_: host: host.buildHosts)
        (alter {
          build-hosts = [
            "gamma"
            "beta"
            "alpha"
          ];
          host.gamma.vpns = [ "wg0" ];
        }).org.host;
    expected = {
      alpha = [
        "alpha"
        "gamma"
        "beta"
      ];
      beta = [
        "beta"
        "alpha"
        "gamma"
      ];
      delta = [
        "beta"
        "alpha"
      ];
      gamma = [
        "gamma"
        "alpha"
        "beta"
      ];
      windsor = [ ];
    };
  };

  test_reaches = {
    expr = lib.mapAttrs (_: vpn: vpn.reaches) outputs.org.vpn;
    expected = {
      wg0 = {
        alpha = [
          "beta"
          "gamma"
        ];
        beta = [
          "alpha"
          "gamma"
        ];
        gamma = [
          "alpha"
          "beta"
        ];
      };
      wg1 = {
        alpha = [
          "beta"
          "delta"
          "gamma"
        ];
        beta = [
          "alpha"
          "delta"
          "gamma"
        ];
        delta = [
          "alpha"
          "beta"
        ];
        gamma = [
          "alpha"
          "beta"
        ];
      };
    };
  };

  test_hub_peers = {
    expr = map (peer: peer.PublicKey) (peers gamma "wg0");
    expected = [ (key "alpha" "wg0") ];
  };

  # Policy: on the mesh a host listens where it can be dialed, on a port of its own, and forwards nothing.
  test_mesh_listens = {
    expr =
      map
        (host: {
          port = host.config.systemd.network.netdevs."20-wg1".wireguardConfig.ListenPort or null;
          firewall = host.config.networking.firewall.allowedUDPPorts;
          forwards = host.config.boot.kernel.sysctl."net.ipv4.ip_forward" or 0;
        })
        [
          alpha
          beta
          gamma
        ];
    expected = [
      {
        port = 52101;
        firewall = [
          51820
          52101
        ];
        forwards = 1;
      }
      {
        port = 52102;
        firewall = [ 52102 ];
        forwards = 0;
      }
      {
        port = null;
        firewall = [ ];
        forwards = 0;
      }
    ];
  };

  test_mesh_routes = {
    expr = map (route: route.Destination) gamma.config.systemd.network.networks."30-wg1".routes;
    expected = [
      "fd12:3456:7890:0001::/64"
      "10.0.1.0/24"
    ];
  };

  # Policy: a host that proxies through its hub's gateway does so for all but what its tunnels send, which the gateway
  # itself doesn't.
  test_proxy_spares_tunnels = {
    expr =
      let
        configurations = o11nLib.mkNixosConfigurations (alter {
          vpn.wg0.proxy = true;
        });
        of =
          name:
          let
            inherit (configurations.${name}.config.systemd) network;
          in
          {
            routes = lib.filter (route: route.Destination == "::/0") network.networks."30-wg0".routes;
            rules = network.networks."30-wg0".routingPolicyRules;
            marks = map (vpn: network.netdevs."20-${vpn}".wireguardConfig.FirewallMark or null) [
              "wg0"
              "wg1"
            ];
          };
      in
      {
        gamma = of "gamma";
        alpha = of "alpha";
      };
    expected = {
      gamma = {
        routes = [
          {
            Destination = "::/0";
            Gateway = "fd12:3456:7890:0000::0001";
            Table = 28433;
          }
        ];
        rules = [
          {
            Family = "ipv6";
            FirewallMark = 28433;
            InvertRule = true;
            Table = 28433;
            Priority = 32800;
          }
        ];
        marks = [
          28433
          28433
        ];
      };
      alpha = {
        routes = [ ];
        rules = [ ];
        marks = [
          null
          null
        ];
      };
    };
  };

  test_passes = {
    expr = map (name: failing { } name) [
      "alpha"
      "beta"
      "gamma"
      "delta"
    ];
    expected = [
      [ ]
      [ ]
      [ ]
      [ ]
    ];
  };

  # Policy: a replica syncs with the allotment's host over the first vpn they share, which it has to reach it on.
  test_allotment_reach = {
    expr = {
      dialed = replicates (lib.recursiveUpdate (carol [
        "alpha"
        "gamma"
      ]) { allotment."user-carol@gamma".replicas = [ "alpha" ]; }) "user-carol@gamma";
      unreachable = replicates (lib.recursiveUpdate (carol [
        "gamma"
        "delta"
      ]) { allotment."user-carol@gamma".replicas = [ "delta" ]; }) "user-carol@gamma";
    };
    expected = {
      dialed = true;
      unreachable = false;
    };
  };

  # Policy: an allotment's vpn, where it has one, is what it syncs over, which its host and replicas have to be on.
  test_allotment_vpn = {
    expr =
      let
        allotment =
          change:
          (alter (
            lib.recursiveUpdate (carol [
              "alpha"
              "gamma"
              "delta"
            ]) { allotment."user-carol@gamma" = change; }
          )).org.allotment."user-carol@gamma";
        interface = change: (allotment change).networks.alpha.interface;
        syncs = change: (builtins.tryEval (builtins.deepSeq (allotment change).replicas true)).success;
      in
      {
        first = interface { replicas = [ "alpha" ]; };
        mesh = interface {
          replicas = [ "alpha" ];
          vpn = "wg1";
        };
        notOn = syncs {
          replicas = [ "delta" ];
          vpn = "wg0";
        };
      };
    expected = {
      first = "wg0";
      mesh = "wg1";
      notOn = false;
    };
  };

  # Policy: on a vpn without name servers a host names in /etc/hosts itself and those it reaches, and on one with
  # them, none.
  test_mesh_hosts = {
    expr =
      let
        names = lib.concatLists (lib.attrValues gamma.config.networking.hosts);
      in
      {
        inherit (gamma.config.networking.hosts) "fd12:3456:7890:0001::0001";
        own = lib.elem "gamma.data" names;
        unreached = lib.elem "delta.data" names;
        hub = lib.any (lib.hasSuffix ".access") names;
      };
    expected = {
      "fd12:3456:7890:0001::0001" = [ "alpha.data" ];
      own = true;
      unreached = false;
      hub = false;
    };
  };

  test_archive_reach = {
    expr = {
      unreachable = failing archive "delta";
      dialed = failing (lib.recursiveUpdate archive {
        host.gamma.endpoint = "gamma.example.com";
      }) "delta";
    };
    expected = {
      unreachable = [
        "user-carol archives to gamma on wg1, a mesh on which neither delta nor gamma has an endpoint to be dialed at: give one of them an endpoint, or fix principal.state.archives."
      ];
      dialed = [ ];
    };
  };

  test_mesh_without_gateway = {
    expr = failing { vpn.wg1.gateway = "alpha"; } "beta";
    expected = [
      "vpn.wg1 is a mesh, which has no gateway to forward or proxy through: remove its gateway and proxy, or set topology = \"hub\"."
    ];
  };

  # Policy: a network with a suffix takes its ipv6 address from the router's prefix and the suffix, and asks the router
  # for none; one without asks as before.
  test_suffix = {
    expr = lib.mapAttrs (_: network: {
      inherit (network.networkConfig) DHCP;
      ra = network.ipv6AcceptRAConfig or { };
    }) (lib.filterAttrs (name: _: lib.hasPrefix "10-" name) gamma.config.systemd.network.networks);
    expected = {
      "10-eth0" = {
        DHCP = "ipv4";
        ra = {
          Token = "static:::fba";
          DHCPv6Client = "no";
        };
      };
      "10-wlan0" = {
        DHCP = "yes";
        ra = { };
      };
    };
  };

  test_suffix_unique = {
    expr = {
      host = failing { host.gamma.network.wifi.suffix = "::fba"; } "gamma";
      org = failing {
        host.delta.network.eth = {
          interface = "eth0";
          mode = "dhcp";
          suffix = "::fba";
        };
      } "delta";
      static = failing { host.gamma.network.eth.mode = "static"; } "gamma";
    };
    expected = {
      host = [
        "gamma's network eth has the suffix ::fba, as another network does, which could share its link and prefix: give each its own."
        "gamma's network wifi has the suffix ::fba, as another network does, which could share its link and prefix: give each its own."
      ];
      org = [
        "delta's network eth has the suffix ::fba, as another network does, which could share its link and prefix: give each its own."
      ];
      static = [
        "gamma's network eth has a suffix, which only a dhcp network takes: remove it, or set mode = \"dhcp\"."
      ];
    };
  };

  test_ports = {
    expr = lib.mapAttrs (_: member: member.port) outputs.org.vpn.wg1.members // {
      hub = lib.mapAttrs (_: member: member.port) outputs.org.vpn.wg0.members;
    };
    expected = {
      alpha = 52101;
      beta = 52102;
      gamma = 52103;
      delta = 52104;
      hub = {
        alpha = 51820;
        beta = null;
        gamma = null;
      };
    };
  };

  test_ports_apart = {
    expr = failing { vpn.wg0.port = 52101; } "alpha";
    expected = [
      "alpha listens on 52101 for more than one of its vpns: set the port of one of them apart."
    ];
  };

  # Policy: what a host behind the router listens on for its vpns is forwarded to it, on the network it reaches it on.
  test_router_forwards = {
    expr = {
      inherit (outputs.org.host.windsor.router) forwards;
      lan = lib.mapAttrs (_: network: network.address4) outputs.org.host.windsor.router.lan;
    };
    expected = {
      forwards = [
        {
          host = "alpha";
          vpn = "wg0";
          port = 51820;
        }
        {
          host = "alpha";
          vpn = "wg1";
          port = 52101;
        }
        {
          host = "beta";
          vpn = "wg1";
          port = 52102;
        }
      ];
      lan = {
        alpha = "192.168.1.11";
        beta = "192.168.1.12";
      };
    };
  };

  # Policy: OpenWrt forwards on IPv4 and lets in on IPv6 by the suffix, ahead of the dmz.
  test_router_firewall = {
    expr = lib.filter (
      line: lib.hasInfix "=redirect" line || lib.hasInfix "=rule" line || lib.hasInfix "dest_ip" line
    ) (lib.splitString "\n" outputs.org.host.windsor.openwrt.changes.firewall);
    expected = [
      "uci set 'firewall.o11n_alpha_wg0=redirect'"
      "uci set 'firewall.o11n_alpha_wg0.dest_ip=192.168.1.11'"
      "uci set 'firewall.o11n_alpha_wg0_6=rule'"
      "uci set 'firewall.o11n_alpha_wg0_6.dest_ip=::a/::ffff:ffff:ffff:ffff'"
      "uci set 'firewall.o11n_alpha_wg1=redirect'"
      "uci set 'firewall.o11n_alpha_wg1.dest_ip=192.168.1.11'"
      "uci set 'firewall.o11n_alpha_wg1_6=rule'"
      "uci set 'firewall.o11n_alpha_wg1_6.dest_ip=::a/::ffff:ffff:ffff:ffff'"
      "uci set 'firewall.o11n_beta_wg1=redirect'"
      "uci set 'firewall.o11n_beta_wg1.dest_ip=192.168.1.12'"
      "uci set 'firewall.o11n_beta_wg1_6=rule'"
      "uci set 'firewall.o11n_beta_wg1_6.dest_ip=::b/::ffff:ffff:ffff:ffff'"
      "uci set 'firewall.o11n_dmz=redirect'"
      "uci set 'firewall.o11n_dmz.dest_ip=192.168.1.12'"
    ];
  };

  test_router_changes = {
    expr = {
      paths = lib.attrNames outputs.org.host.windsor.openwrt.files;
      inherit (outputs.org.host.windsor.openwrt.changes)
        dhcp
        network
        system
        wireless
        ;
      nixos = outputs.nixosConfigurations ? windsor;
    };
    expected = {
      paths = [
        "/etc/crontabs/root"
        "/etc/dropbear/authorized_keys"
        "/etc/hotplug.d/iface/90-o11n-glesys"
        "/etc/o11n/glesys"
        "/etc/o11n/uci"
      ];
      dhcp = ''
        for section in $(uci -q show dhcp | sed -n 's/^dhcp\.\(o11n_[A-Za-z0-9_]*\)=.*/\1/p'); do
        ''\tuci delete "dhcp.$section"
        done
        uci set 'dhcp.o11n_alpha=host'
        uci set 'dhcp.o11n_alpha.ip=192.168.1.11'
        uci set 'dhcp.o11n_alpha.mac=02:00:00:00:00:01'
        uci set 'dhcp.o11n_alpha.name=alpha'
        uci set 'dhcp.o11n_beta=host'
        uci set 'dhcp.o11n_beta.ip=192.168.1.12'
        uci set 'dhcp.o11n_beta.name=beta'
      '';
      network = ''
        uci set 'network.lan=interface'
        uci -q delete network.lan.ipaddr || :
        uci add_list 'network.lan.ipaddr=192.168.1.1/24'
      '';
      system = ''
        uci set 'system.@system[0].zonename=UTC'
        uci set 'system.@system[0].hostname=windsor'
      '';
      wireless = ''
        uci set 'wireless.default_radio0=wifi-iface'
        uci set 'wireless.default_radio0.encryption=psk2'
        uci set 'wireless.default_radio0.key=@o11n-secret:wifi-key@'
        uci set 'wireless.default_radio0.ssid=windsor'
        uci set 'wireless.radio0=wifi-device'
        uci set 'wireless.radio0.disabled=0'
      '';
      nixos = false;
    };
  };

  # Policy: the router updates the A records of the hosts behind it that have an endpoint, with a key the image leaves
  # out, as it does any file with a secret, and the changes to a UCI file with one.
  test_router_image = {
    expr =
      let
        inherit (outputs.org.host.windsor) openwrt router;
        firstBoot = openwrt.imageFiles."/etc/uci-defaults/99-o11n";
      in
      {
        inherit (router.glesys) records;
        key = lib.hasInfix "key='@o11n-secret:glesys-key@'" openwrt.files."/etc/o11n/glesys";
        image = lib.attrNames openwrt.imageFiles;
        dhcp = lib.hasInfix "dhcp.o11n_alpha=host" firstBoot;
        wireless = lib.hasInfix "wireless." firstBoot;
      };
    expected = {
      records = [
        "alpha.example.com"
        "beta.example.com"
      ];
      key = true;
      image = [
        "/etc/crontabs/root"
        "/etc/dropbear/authorized_keys"
        "/etc/hotplug.d/iface/90-o11n-glesys"
        "/etc/uci-defaults/99-o11n"
      ];
      dhcp = true;
      wireless = false;
    };
  };

  # Policy: what o11n names its sections by, as a host's name, has whatever UCI doesn't take in its place.
  test_router_names = {
    expr =
      let
        inherit
          ((alter {
            host.epsilon-one = {
              id = 6;
              roles = [ ];
              vpns = [ ];
              users = [ ];
              system = "x86_64-linux";
              behind = "windsor";
              network.eth = {
                interface = "eth0";
                mode = "dhcp";
                suffix = "::e";
                address4 = "192.168.1.16";
              };
            };
          }).org.host.windsor.openwrt.changes
          )
          dhcp
          ;
      in
      lib.hasInfix "uci set 'dhcp.o11n_epsilon_one=host'" dhcp;
    expected = true;
  };

  # Policy: a host behind the router is on its dhcp network with the lowest metric there, 10 past its id, unless it
  # says otherwise.
  test_router_derives =
    let
      epsilon = network: {
        host.epsilon = {
          id = 6;
          roles = [ ];
          vpns = [ ];
          users = [ ];
          system = "x86_64-linux";
          behind = "windsor";
          inherit network;
        };
      };
      lanOf =
        change:
        let
          tried = builtins.tryEval (
            builtins.deepSeq (alter change).org.host.windsor.router.lan.epsilon (alter change)
            .org.host.windsor.router.lan.epsilon
          );
        in
        if tried.success then { inherit (tried.value) interface suffix address4; } else null;
      eth = {
        interface = "eth0";
        mode = "dhcp";
      };
      wifi = {
        interface = "wlan0";
        mode = "dhcp";
      };
    in
    {
      expr = {
        lowest = lanOf (epsilon {
          inherit eth;
          wifi = wifi // {
            metric = 2048;
          };
        });
        tied = lanOf (epsilon {
          inherit eth wifi;
        });
        chosen = lanOf (epsilon {
          inherit eth;
          wifi = wifi // {
            lan = true;
          };
        });
        given = lanOf (epsilon {
          eth = eth // {
            suffix = "::e";
            address4 = "192.168.1.99";
          };
        });
        outside = lanOf (
          lib.recursiveUpdate (epsilon { inherit eth; }) { host.windsor.router.prefixLength4 = 29; }
        );
      };
      expected = {
        lowest = {
          interface = "eth0";
          suffix = "::16";
          address4 = "192.168.1.16";
        };
        tied = null;
        chosen = {
          interface = "wlan0";
          suffix = "::16";
          address4 = "192.168.1.16";
        };
        given = {
          interface = "eth0";
          suffix = "::e";
          address4 = "192.168.1.99";
        };
        outside = null;
      };
    };

  # Policy: the router lets in to each host behind it that serves the web ports 80 and 443, on IPv4 to one alone, and
  # to a torrent-server its peer port, both on IPv4 and on IPv6 by the suffix.
  test_router_exposes =
    let
      served = {
        role.builder.services = [ "nix-remote" ];
        role.seeder.services = [ "torrent-server" ];
        service.nix-remote.id = 20;
        service.torrent-server = {
          id = 21;
          hosts.beta.peerPort = 51500;
        };
        host.alpha.roles = [ "builder" ];
        host.beta.roles = [
          "builder"
          "seeder"
        ];
      };
      rules =
        change:
        let
          tried = builtins.tryEval (
            let
              firewall = (alter change).org.host.windsor.openwrt.changes.firewall;
            in
            builtins.deepSeq firewall (
              lib.filter (
                line:
                (lib.hasInfix "_web" line || lib.hasInfix "_torrent" line)
                && (
                  lib.hasInfix "=redirect" line
                  || lib.hasInfix "=rule" line
                  || lib.hasInfix "dest_ip" line
                  || lib.hasInfix "dest_port" line
                )
              ) (lib.splitString "\n" firewall)
            )
          );
        in
        if tried.success then tried.value else null;
    in
    {
      expr = {
        both = rules served;
        web = rules (lib.recursiveUpdate served { host.windsor.router.web = "alpha"; });
        notBehind = rules (lib.recursiveUpdate served { host.windsor.router.web = "gamma"; });
      };
      expected = {
        both = null;
        web = [
          "uci set 'firewall.o11n_alpha_web_80=redirect'"
          "uci set 'firewall.o11n_alpha_web_80.dest_ip=192.168.1.11'"
          "uci set 'firewall.o11n_alpha_web_80.dest_port=80'"
          "uci set 'firewall.o11n_alpha_web_443=redirect'"
          "uci set 'firewall.o11n_alpha_web_443.dest_ip=192.168.1.11'"
          "uci set 'firewall.o11n_alpha_web_443.dest_port=443'"
          "uci set 'firewall.o11n_alpha_web_6=rule'"
          "uci set 'firewall.o11n_alpha_web_6.dest_ip=::a/::ffff:ffff:ffff:ffff'"
          "uci -q delete firewall.o11n_alpha_web_6.dest_port || :"
          "uci add_list 'firewall.o11n_alpha_web_6.dest_port=80'"
          "uci add_list 'firewall.o11n_alpha_web_6.dest_port=443'"
          "uci set 'firewall.o11n_beta_web_6=rule'"
          "uci set 'firewall.o11n_beta_web_6.dest_ip=::b/::ffff:ffff:ffff:ffff'"
          "uci -q delete firewall.o11n_beta_web_6.dest_port || :"
          "uci add_list 'firewall.o11n_beta_web_6.dest_port=80'"
          "uci add_list 'firewall.o11n_beta_web_6.dest_port=443'"
          "uci set 'firewall.o11n_beta_torrent_51500=redirect'"
          "uci set 'firewall.o11n_beta_torrent_51500.dest_ip=192.168.1.12'"
          "uci set 'firewall.o11n_beta_torrent_51500.dest_port=51500'"
          "uci set 'firewall.o11n_beta_torrent_6=rule'"
          "uci set 'firewall.o11n_beta_torrent_6.dest_ip=::b/::ffff:ffff:ffff:ffff'"
          "uci -q delete firewall.o11n_beta_torrent_6.dest_port || :"
          "uci add_list 'firewall.o11n_beta_torrent_6.dest_port=51500'"
        ];
        notBehind = null;
      };
    };

  # Policy: a host's graphics cards are its facter report's, the one a monitor is attached to first.
  test_gpus = {
    expr = (alter { host.alpha.facterFile = ./hybrid-facter.json; }).org.host.alpha.gpus;
    expected = [
      {
        bus = "0000:02:00.0";
        vendor = "nvidia";
        monitors = 1;
      }
      {
        bus = "0000:00:02.0";
        vendor = "intel";
        monitors = 0;
      }
      {
        bus = "0000:03:00.0";
        vendor = "1234";
        monitors = 0;
      }
    ];
  };

  # Policy: a power limit for NVIDIA cards fails a host that runs no NVIDIA driver.
  test_nvidia_power_limit_without_driver = {
    expr = failing { host.alpha.nvidiaPowerLimit = 180; } "alpha";
    expected = [
      "host.alpha.nvidiaPowerLimit: alpha runs no NVIDIA driver, as its facter report has no NVIDIA card and none of its roles is inference-server: unset nvidiaPowerLimit, or give it facts that have its card."
    ];
  };

  test_router_refuses = {
    expr =
      let
        throws =
          change: path:
          !(builtins.tryEval (builtins.deepSeq (lib.attrByPath path null (alter change).org) true)).success;
        changes = [
          "host"
          "windsor"
          "openwrt"
          "changes"
        ];
      in
      {
        notRouter = throws { host.gamma.behind = "alpha"; } [
          "host"
          "gamma"
          "behind"
        ];
        noOpenwrt = throws { host.alpha.router = { }; } [
          "host"
          "alpha"
          "router"
        ];
        noLan = throws { host.gamma.behind = "windsor"; } changes;
        outsideLan = throws { host.windsor.router.prefixLength4 = 30; } changes;
        dmzAhead = throws { host.windsor.router.dmz = "gamma"; } [
          "host"
          "windsor"
          "router"
          "dmz"
        ];
        ownName = throws { host.windsor.openwrt.uci.firewall.o11n_mine._type = "rule"; } changes;
        foreignSecret = throws {
          host.windsor.openwrt.uci.wireless.default_radio0.key.secret = "nothing";
        } changes;
        untyped = throws { host.windsor.openwrt.uci.network.wan.proto = "dhcp"; } changes;
        typedIndex = throws { host.windsor.openwrt.uci.system."@system[0]"._type = "system"; } changes;
        notSection = throws { host.windsor.openwrt.uci.network."wan.6"._type = "interface"; } changes;
        passes = throws { } changes;
      };
    expected = {
      notRouter = true;
      noOpenwrt = true;
      noLan = true;
      outsideLan = true;
      dmzAhead = true;
      ownName = true;
      foreignSecret = true;
      untyped = true;
      typedIndex = true;
      notSection = true;
      passes = false;
    };
  };

  test_hub_with_gateway = {
    expr = failing { vpn.wg0.gateway = null; } "beta";
    expected = [
      "vpn.wg0 is a hub, whose hosts peer through its gateway: set its gateway to a host on it."
    ];
  };

  # Policy: a host's reach probe tries each host on each network its routes name, most direct first, but none it
  # doesn't peer with, and knows which serve iperf3, which listens on its vpns alone.
  test_reach_probes_the_routes = {
    expr =
      let
        inherit
          ((o11nLib.mkNixosConfigurations (alter {
            service.reach = {
              id = 16;
              principal.hasPublicKey = false;
            };
            role.probed.services = [ "reach" ];
            host = lib.genAttrs [ "alpha" "beta" "gamma" ] (_: {
              roles = [ "probed" ];
            });
          })).gamma
          )
          config
          ;
      in
      {
        targets = config.environment.etc."o11n/reach-targets".text;
        iperf3 = lib.mapAttrs (_: interface: lib.elem 5201 interface.allowedTCPPorts) (
          lib.filterAttrs (_: interface: interface ? allowedTCPPorts) config.networking.firewall.interfaces
        );
      };
    expected = {
      targets = lib.concatLines [
        "alpha wg0 fd12:3456:7890:0000::0001 1"
        "alpha wg1 fd12:3456:7890:0001::0001 1"
        "beta wg1 fd12:3456:7890:0001::0002 1"
        "beta wg0 fd12:3456:7890:0000::0002 1"
      ];
      iperf3 = {
        wg0 = true;
        wg1 = true;
      };
    };
  };
}
