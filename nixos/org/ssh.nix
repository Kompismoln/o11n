# nixos/org/ssh.nix
{ lib, org, ... }:
let
  # Fact: ssh looks an address up in known_hosts in its canonical form (RFC 5952), which a vpn's are not in.
  canonical6 =
    address:
    let
      halves = lib.splitString "::" address;
      groupsOf = part: if part == "" then [ ] else lib.splitString ":" part;
      left = groupsOf (lib.head halves);
      right = if lib.length halves == 2 then groupsOf (lib.last halves) else [ ];
      groups = map (group: lib.toLower (lib.toHexString (lib.fromHexString group))) (
        left ++ lib.replicate (8 - lib.length left - lib.length right) "0" ++ right
      );
      zeros =
        lib.findFirst ({ start, length }: lib.all (group: group == "0") (lib.sublist start length groups))
          null
          (
            lib.concatMap (length: map (start: { inherit start length; }) (lib.range 0 (8 - length))) (
              lib.reverseList (lib.range 2 8)
            )
          );
      join = lib.concatStringsSep ":";
    in
    if zeros == null then
      join groups
    else
      join (lib.take zeros.start groups) + "::" + join (lib.drop (zeros.start + zeros.length) groups);

  # Policy: a host is known by the ssh-key the org has the public key of, at each name o11n dials it at, as o11n knows
  # it, and at its addresses on its vpns; one whose key the org has yet to pull is not known at all.
  known = lib.filter (peer: builtins.pathExists peer.publicKeys.ssh-key) (lib.attrValues org.host);
in
{
  programs.ssh.knownHosts = lib.listToAttrs (
    map (
      peer:
      lib.nameValuePair peer.name {
        hostNames = lib.unique (
          peer.fqdns
          ++ map (namespace: "${peer.name}.${namespace}") org.namespaces
          ++ lib.concatMap (
            vpn:
            lib.filter (address: address != null) [
              (lib.mapNullable canonical6 peer.network.${vpn}.address)
              peer.network.${vpn}.address4
            ]
          ) peer.vpns
        );
        publicKeyFile = peer.publicKeys.ssh-key;
      }
    ) known
  );

  services = {
    fail2ban.jails = {
      sshd.settings = {
        filter = "sshd[mode=normal]";
      };
    };

    openssh = {
      enable = true;
      # Policy: the org's own addresses, whose peers wireguard has let in, are spared sshd's penalties, as for
      # connections o11n opens without logging in.
      settings = {
        PerSourcePenaltyExemptList = "${org.prefix}::/48,${org.prefix4}.0.0/16";
        PasswordAuthentication = false;
        KbdInteractiveAuthentication = false;
      };

      hostKeys = [
        {
          path = "/keys/ssh_host_ed25519_key";
          type = "ed25519";
        }
      ];
    };
  };
}
