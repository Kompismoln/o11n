{
  name,
  config,
  lib,
  context,
  ...
}:
let
  ipv6 = import ../lib/ipv6.nix { inherit lib; };

  hosts = lib.filter (host: lib.elem config.name host.vpns) (lib.attrValues context.org.host);

  mesh = config.topology == "mesh";

  onHost =
    peer:
    [ config.members.${peer.name} ]
    ++ lib.attrValues (
      lib.filterAttrs (name: member: member.host == peer.name && name != peer.name) config.members
    );
in
{
  options = {
    enable = lib.mkEnableOption "a wireguard vpn" // {
      default = true;
    };
    id = lib.mkOption {
      description = "unique integer identifier for the vpn";
      type = lib.types.int;
    };
    ids = lib.mkOption {
      description = "entity id in various formats";
      type = context.types.ids.module;
      default = {
        int = config.id;
      };
      defaultText = lib.literalExpression "{ int = id; }";
    };
    name = lib.mkOption {
      description = "name of the vpn";
      type = lib.types.str;
      default = name;
    };
    trusted = lib.mkOption {
      description = "disable firewalls on this vpn";
      type = lib.types.bool;
    };
    address4 = lib.mkOption {
      description = "ipv4 vpn address";
      type = context.types.subnetCidr4;
      default = "${config.prefix4}.0/${toString config.prefixLength4}";
      defaultText = lib.literalExpression ''"''${prefix4}.0/''${toString prefixLength4}"'';
    };
    prefix4 = lib.mkOption {
      description = "ipv4 prefix for peers in vpn";
      type = context.types.subnetPrefix4;
      default = "${context.org.prefix4}.${toString config.id}";
      defaultText = lib.literalExpression ''"''${org.prefix4}.''${toString id}"'';
    };
    prefixLength4 = lib.mkOption {
      description = "ipv4 prefix length for peers in vpn";
      type = lib.types.int;
      default = context.org.prefixLength4;
    };
    address = lib.mkOption {
      description = "ipv6 vpn address";
      type = context.types.subnetCidr6;
      default = "${ipv6.canonical "${config.prefix}::"}/${toString config.prefixLength}";
      defaultText = lib.literalMD "`<prefix>::/<prefixLength>`, as RFC 5952 writes it";
    };
    addressWithBrackets = lib.mkOption {
      description = "ipv6 vpn address enclosed in square brackets";
      type = context.types.subnetCidrBracketed6;
      readOnly = true;
      default = "[${ipv6.canonical "${config.prefix}::"}]/${toString config.prefixLength}";
      defaultText = lib.literalMD "`[<prefix>::]/<prefixLength>`, as RFC 5952 writes it";
    };
    prefix = lib.mkOption {
      description = "ipv6 prefix for peers in vpn";
      type = context.types.subnetPrefix6;
      default = "${context.org.prefix}:${config.ids.hex4}";
      defaultText = lib.literalExpression ''"''${org.prefix}:''${ids.hex4}"'';
    };
    prefixLength = lib.mkOption {
      description = "ipv6 prefix length for peers in vpn";
      type = lib.types.int;
      default = context.org.prefixLength;
    };
    interface = lib.mkOption {
      description = "interface for the vpn";
      type = lib.types.str;
      default = name;
    };
    namespace = lib.mkOption {
      description = "top domain in the vpns";
      type = lib.types.str;
    };
    port = lib.mkOption {
      description = "the port the vpn listens on: on a hub the gateway's, on a mesh the first of its range, whose host with id n listens on the port plus n, so that hosts behind one NAT listen on ports of their own";
      type = lib.types.port;
      default = if mesh then 52000 + 100 * config.id else 51820 + config.id;
      defaultText = lib.literalExpression ''if topology == "mesh" then 52000 + 100 * id else 51820 + id'';
    };
    keepalive = lib.mkOption {
      description = "seconds between the keepalives a host on the vpn sends each peer it keeps alive";
      default = 25;
      type = lib.types.int;
    };
    topology = lib.mkOption {
      description = "how the vpn's hosts peer: `hub`, each with the gateway alone, which forwards between them, or `mesh`, each with each, at the endpoint of either, so that two without one don't reach each other";
      type = lib.types.enum [
        "hub"
        "mesh"
      ];
      default = "hub";
    };
    gateway = lib.mkOption {
      description = "designated gateway host, which a hub has and a mesh doesn't";
      type = lib.types.nullOr context.types.host.ref;
      default = null;
    };
    proxy = lib.mkEnableOption "ipv6 proxy through gateway";
    dns = lib.mkOption {
      description = "list of name servers";
      type = lib.types.listOf context.types.host.ref;
    };
    resetOnRebuild = lib.mkOption {
      description = "destroy and recreate network device post rebuild";
      type = lib.types.bool;
      default = true;
    };
    key = lib.mkOption {
      description = "the key each host on the vpn has for it, its wireguard key";
      type = lib.types.str;
      readOnly = true;
      default = "${config.name}-key";
      defaultText = lib.literalExpression ''"''${name}-key"'';
    };
    members = lib.mkOption {
      description = "what has an address in the vpn, by its name there: each host on it, each service that serves on it, on each of those hosts it's on, and what the service's settings on such a host add";
      readOnly = true;
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            id = lib.mkOption {
              description = "the member's entity";
              type = lib.types.str;
            };
            host = lib.mkOption {
              description = "the host the member is on, whose wireguard key carries its traffic";
              type = lib.types.str;
            };
            address = lib.mkOption {
              description = "the member's ipv6 address";
              type = lib.types.str;
            };
            address4 = lib.mkOption {
              description = "the member's ipv4 address, which only a host has";
              type = lib.types.nullOr lib.types.str;
            };
            fqdn = lib.mkOption {
              description = "the member's name";
              type = lib.types.str;
            };
            aliases = lib.mkOption {
              description = "the member's further names";
              type = lib.types.listOf lib.types.str;
              default = [ ];
            };
            key = lib.mkOption {
              description = "the member's own wireguard key, which only a host has";
              type = lib.types.nullOr lib.types.str;
            };
            port = lib.mkOption {
              description = "the port the member listens on, which only a hub's gateway and each host on a mesh has";
              type = lib.types.nullOr lib.types.port;
            };
          };
        }
      );
      default =
        let
          services = lib.filter (service: service.vpn == config.name && service.principal != null) (
            lib.attrValues context.org.service
          );
          members =
            map (host: {
              inherit (host) name;
              value = {
                id = host.handle;
                host = host.name;
                address = ipv6.canonical "${config.prefix}::${host.ids.hex4}";
                address4 = "${config.prefix4}.${host.ids.str}";
                fqdn = "${host.name}.${config.namespace}";
                inherit (config) key;
                port =
                  if mesh then
                    config.port + host.ids.int
                  else if host.name == config.gateway then
                    config.port
                  else
                    null;
              };
            }) hosts
            ++ lib.concatMap (
              service:
              map
                (host: {
                  name = "${service.name}-${host.name}";
                  value = {
                    id = service.handle;
                    host = host.name;
                    address = ipv6.canonical "${config.prefix}:ffff:${host.ids.hex4}:${toString service.principal.uid}:${service.ids.hex4}";
                    address4 = null;
                    fqdn = "${service.name}-${host.name}.${config.namespace}";
                    key = null;
                    port = null;
                  };
                })
                (lib.filter (host: lib.any (principal: principal.handle == service.handle) host.principals) hosts)
            ) services
            # Dependency: org/services/<name>.nix gives a service's settings on a host the members they add, as
            # org/services/vllm.nix does its servers.
            ++ lib.concatMap (
              service:
              lib.concatMap (
                host:
                map (member: {
                  inherit (member) name;
                  value = {
                    id = "${service.handle}-${member.name}";
                    host = host.name;
                    address = ipv6.canonical "${config.prefix}:${member.suffix}";
                    address4 = null;
                    fqdn = "${member.name}.${config.namespace}";
                    aliases = map (alias: "${alias}.${config.namespace}") member.aliases;
                    key = null;
                    port = null;
                  };
                }) (service.hosts.${host.name}.members or [ ])
              ) hosts
            ) services;
          names = lib.concatMap (member: [ member.value.fqdn ] ++ member.value.aliases or [ ]) members;
          twice = lib.filter (name: lib.count (other: other == name) names > 1) (lib.unique names);
          holders =
            name:
            map (member: "${member.value.id} on ${member.value.host}") (
              lib.filter (
                member: member.value.fqdn == name || lib.elem name (member.value.aliases or [ ])
              ) members
            );
        in
        lib.throwIf (twice != [ ])
          "vpn.${config.name} has ${lib.head twice} for ${lib.concatStringsSep " and " (holders (lib.head twice))}: rename one of them, or serve an entry of service.vllm.library on one server alone."
          (lib.listToAttrs members);
      defaultText = lib.literalMD "each host whose `vpns` has the vpn, at `<prefix>::<host id>` and `<prefix4>.<host id>` as `<host>.<namespace>`, listening on `port` if it's a hub's gateway and on `port` plus its id on a mesh, each service whose `vpn` it is, on each of those hosts it's on, at `<prefix>:ffff:<host id>:<uid>:<id>` as `<service>-<host>.<namespace>`, and each member its settings on such a host add, at `<prefix>:<suffix>` as `<name>.<namespace>` and its aliases in the namespace";
    };
    peers = lib.mkOption {
      description = "each host on the vpn, by the hosts it has a tunnel with: on a hub, the gateway with each other and each other with the gateway; on a mesh, each with each other, but for a pair of which neither has an endpoint";
      readOnly = true;
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      default =
        let
          tunnel =
            host: peer:
            host.name != peer.name
            && (
              if mesh then
                host.endpoint != null || peer.endpoint != null
              else
                host.name == config.gateway || peer.name == config.gateway
            );
        in
        lib.listToAttrs (
          map (
            host: lib.nameValuePair host.name (map (peer: peer.name) (lib.filter (tunnel host) hosts))
          ) hosts
        );
      defaultText = lib.literalMD "each host whose `vpns` has the vpn, by the others it has a tunnel with, as `topology` has it";
    };
    reaches = lib.mkOption {
      description = "each host on the vpn, by the hosts it reaches on it: on a hub each other, through the gateway; on a mesh its peers";
      readOnly = true;
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      default =
        if mesh then
          config.peers
        else
          lib.mapAttrs (name: _: lib.filter (other: other != name) (lib.attrNames config.peers)) config.peers;
      defaultText = lib.literalMD "`peers` on a mesh, and on a hub each host by each other";
    };
    tunnels = lib.mkOption {
      description = "each host on the vpn, by what its interface on it has: the port it listens on, if it does, and a tunnel with each of its `peers`, by the peer's public key, the addresses the tunnel carries, the endpoint the host dials it at, if it does, and the seconds between the keepalives the host sends it, if it does";
      readOnly = true;
      type = lib.types.attrsOf lib.types.raw;
      default = lib.listToAttrs (
        map (
          host:
          lib.nameValuePair host.name {
            listenPort =
              if (if mesh then host.endpoint != null else host.name == config.gateway) then
                config.members.${host.name}.port
              else
                null;
            peers = map (
              name:
              let
                peer = context.org.host.${name};
                dials = peer.endpoint != null && (mesh || peer.name == config.gateway);
              in
              {
                host = peer.name;
                publicKey = peer.publicKeys.${config.key};
                allowedIPs =
                  if peer.name == config.gateway then
                    [
                      config.address
                      config.address4
                    ]
                    ++ lib.optionals config.proxy [ "::/0" ]
                  else
                    lib.concatMap (
                      member:
                      [ "${member.address}/128" ] ++ lib.optional (member.address4 != null) "${member.address4}/32"
                    ) (onHost peer);
                endpoint = if dials then "${peer.endpoint}:${toString config.members.${peer.name}.port}" else null;
                # Policy: on a mesh, a host without an endpoint keeps its NAT's mapping open for the replies of each
                # peer; on a hub, both ends keep alive: a client, as a gateway whose interface was recreated knows no
                # client's endpoint until it hears from it, and the gateway, so that a client whose dialed address
                # went stale follows it to where it sends from.
                keepalive = if !mesh || host.endpoint == null then config.keepalive else null;
              }
            ) config.peers.${host.name};
          }
        ) hosts
      );
      defaultText = lib.literalMD "each host whose `vpns` has the vpn, by its listening port, if it's a hub's gateway or on a mesh with an endpoint, and its `peers`, each with its public key, its addresses, or the vpn's for a hub's gateway, the endpoint of one that has it on a mesh or is a hub's gateway, and `keepalive` but on a mesh from a host with an endpoint";
    };
    allowedTCPPorts = lib.mkOption {
      description = "force all peers to allow these tcp ports in the vpn";
      default = [ ];
      type = with lib.types; listOf int;
    };
    allowedUDPPorts = lib.mkOption {
      description = "force all peers to allow these udp ports in the vpn";
      default = [ ];
      type = with lib.types; listOf int;
    };
  };
}
