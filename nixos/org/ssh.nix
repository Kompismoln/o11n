# nixos/org/ssh.nix
{ lib, org, ... }:
let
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
              peer.network.${vpn}.address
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
