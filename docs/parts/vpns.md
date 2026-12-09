# Vpns

A vpn is a WireGuard network of the hosts whose `vpns` have it, `vpn.<name>` in `org.toml` (`org/vpn.nix`), each host on
it at `<prefix>::<host id>` and `<prefix4>.<host id>`, and its `topology` says how they peer
<<<<<<< signed
(`nixos/org/wireguard.nix`).
=======
(`nixos/org/wireguard.nix`). o11n writes each IPv6 address it derives, on a vpn or on loopback, as RFC 5952 does, as
`ip`, the logs and ssh's `known_hosts` have it (`lib/ipv6.nix`): `fd12:3456:7890::1`, not `fd12:3456:7890:0000::0001`.
>>>>>>> @stamp

## Hub

A hub, the default, has a `gateway`, the one host each other peers with, at the vpn's `port`, by default `51820 + id`,
and which forwards between them, so that everything one sends another goes through the gateway. It's what access to the
hosts is meant to go over: a gateway that has `proxy` also carries the IPv6 of the others, and its `dns` resolve their
names.

Each client dials the gateway at its `endpoint`, and the gateway knows a client's address only from what it last heard
from it, and none once its interface is recreated. So both keep each tunnel alive, every `keepalive` seconds: a client,
so that the gateway has its address back and the NAT it's behind keeps its mapping; the gateway, so that a client whose
dialed address went stale follows it to where it sends from (`nixos/org/wireguard.nix`).

```toml
[vpn.wg0]
id = 0
trusted = true
gateway = "gw"
namespace = "access"
dns = ["gw"]
```

With `proxy`, the gateway carries a host's IPv6 where its own networks have no route for it: the host's default route
through the gateway is in a table of its own, 28433, which a rule at priority 32800, after `main`, has it look up for
all but what its vpns send, each of which marks its packets 28433 (`nixos/org/wireguard.nix`). A tunnel's packets to its
peer's endpoint thus go over the host's own networks or nowhere, never through the gateway of another vpn, as they would
when its router stops advertising a default route.

## Mesh

A mesh has no gateway: each host peers with each other, directly, so that what one sends another goes over no third.
It's for what moves a lot of data between hosts.

```toml
[vpn.wg1]
id = 1
trusted = false
topology = "mesh"
namespace = "data"
dns = []
```

- a host with an `endpoint` listens there, and is dialed at it, on a port of its own: the vpn's `port`, by default
  `52000 + 100 * id`, plus its id, so that hosts behind one NAT, which share its IPv4 address, can each have theirs
  forwarded
- a host without one dials the others, and keeps each connection open, so that the NAT it's behind lets their replies in
- two hosts without an endpoint don't peer, and don't reach each other
- nothing forwards, and a mesh with a `gateway` or `proxy` fails evaluation.

On a vpn without `dns`, as a mesh, each host has in `/etc/hosts` the names on it of itself and of those it reaches,
their services' included (`nixos/org/wireguard.nix`).

A service's settings on a host may put more on the vpn it serves on, at an address of its own and with further names, as
vLLM's servers (`docs/parts/inference-server.md`, "On the vpn"), which `/etc/hosts` and the name servers have as they
have a host's. A name is one member's on a vpn: one that two would have fails evaluation (`org/vpn.nix`).

On a vpn with `dns`, its name servers answer for its `namespace` alone: each host's link on it has the namespace as
resolved's routing domain, `~<namespace>`, so resolved asks them nothing else, and asks no other server for it. A host
whose kresd runs, as a vpn's name server or the mail server's resolver, has kresd ask each other vpn it's on for that
vpn's namespace, of its name servers, without DNSSEC validation, as the namespace isn't delegated from the public DNS
(`policy.STUB`). Lix looks names up as `files dns`, whatever `/etc/nsswitch.conf` says, so it asks the servers of
`/etc/resolv.conf` and not resolved: on a mail server that is kresd, which without these would send the other vpns'
names to the public DNS and find none.

A host that would listen on one port for two of its vpns fails evaluation.

The vpn's `peers` has, for each host on it, the hosts it has a tunnel with, and its `reaches` those it reaches: on a hub
each other, on a mesh its `peers`. What has to go between two hosts fails evaluation where they don't reach each other
on the vpn it would go over:

- an allotment's replica and its host, on the allotment's `vpn`, or the first vpn they share (`org/allotment.nix`,
  `docs/parts/allotments.md`)
- a host that archives a principal and the archive's host, on `service.archive.vpn` (`nixos/org/state-archive.nix`,
  `docs/parts/state.md`).

An endpoint is dialed at what it resolves to, so a host on IPv6 alone is reached only from those that have IPv6.

A host's interface on a vpn is its `tunnels`: the port it listens on, as a hub's gateway or a host with an endpoint on a
mesh, and of each of its `peers` the public key, the addresses the tunnel carries, the endpoint it dials and the
keepalive it sends, which NixOS configures with networkd (`org/vpn.nix`, `nixos/org/wireguard.nix`).

## Clients

A host o11n doesn't configure, as one with `nixos = false` on Windows, is on a vpn as any other, with a key of its own
the org holds, and its peers, the gateway of a hub, have a tunnel with it. `o11n wireguard <host> <vpn>` prints its
interface on the vpn as wg-quick and WireGuard's apps import it, its private key from the host's sops file and each
peer's public key from its file (`crates/o11n/src/wireguard.rs`):

```sh
o11n wireguard laptop wg0 > wg0.conf
```

Its `DNS` is the vpn's name servers, which such a client asks for every name, not its namespace alone, as wg-quick has
no routing domain; on a vpn without `dns` it has none, and no `/etc/hosts` of the names on it.

## Routes

Two hosts may share more than one vpn, and what isn't tied to one goes over the most direct that works. A host's
`routes` has, for each host it reaches, that host's networks in that order (`org/host.nix`): on the vpn the other is the
gateway of, on the vpn it's the gateway of itself, on a mesh, then on a hub through a third host, each in the order of
its `vpns`.

- A host substitutes from each host with the nix-serve service at each of its `routes` to it, the first at priority 50,
  the next at 51 and so on, so that nix goes on to the next where one doesn't connect (`nixos/org/nix.nix`).
- A host's nix-daemon hands its builds to each of its `builders`, at the first of its `routes` to it, as nix-push, a
<<<<<<< signed
  trusted user there whose forced command is the store's serve protocol, with the key every host decrypts, and knows the
  builder's host key at each of those routes; the builder fetches what it can from its own substituters
  (`nixos/org/nix.nix`).
=======
  trusted user there whose forced command is the store's serve protocol, with the key every host decrypts; the builder
  fetches what it can from its own substituters (`nixos/org/nix.nix`). A builder whose host key the org hasn't pulled
  fails evaluation.
- A host knows each host by the ssh-key the org has the public key of, at the names `o11n` dials it at, its `fqdns` and
  its name in each of the org's `namespaces`, and at its addresses on its vpns, in `/etc/ssh/ssh_known_hosts`; one the
  org has no key of yet, it doesn't know at all (`nixos/org/ssh.nix`).
>>>>>>> @stamp
- `o11n` dials a host at its `fqdns`, its names on the vpns it's the gateway of, on a mesh, then on another's hub, then
  at its name in each of the org's `namespaces`, and takes the first that answers (`crates/o11n/src/route.rs`);
  `O11N_ROUTES` pins a host to an address instead.
- `o11n apply <host>...` and `o11n build <host>...` build each host on the first that answers of its `buildHosts`: the
  host itself, if it's one of the org's `build-hosts`, those it reaches without a host between, then those through a
  third host's hub, each in the org's order, and none it doesn't reach, which it couldn't fetch the build from
  (`crates/o11n/src/deploy.rs`). `--build-host`, or `BUILD_HOST`, names one instead, or `localhost`. `o11n build` builds
  the hosts that share a build host together, in one evaluation there (`build-system`, `nixos/services/nix-build.nix`),
  and so does `o11n apply --unit`, which builds every host before it switches any; without `--unit`, `o11n apply` builds
  and switches one host after the other, and stops at the first that fails.
