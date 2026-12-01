# nixos/smtp-guard.nix
{
  config,
  lib,
  pkgs,
  ...
}:
{
  options.o11n.smtpGuards = lib.mkOption {
    description = "uids, by a name each, that open no connection to port 25 or 465 but on loopback, each with the units that don't start without the rule";
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          uid = lib.mkOption {
            description = "the uid, as its processes run on the host or in a container that shares the host's network";
            type = lib.types.int;
          };
          requiredBy = lib.mkOption {
            description = "the units that don't start without the rule";
            type = lib.types.listOf lib.types.str;
          };
        };
      }
    );
    default = { };
  };

  # Policy: an app mails through its login on submission (587), so a site broken into can't mail around the server and
  # its limits; on loopback, where the mail server relays nowhere, it may still deliver to the org's own mailboxes, as
  # Nextcloud does by default. A refusal is logged, 6 a minute at most, as an app that tries is likely broken into.
  # Dependency: nixos/services/logs.sh counts the kernel's lines that start with "o11n-guard <unit>: ".
  config.systemd.services = lib.mapAttrs' (
    name: guard:
    let
      table = "o11n-${name}-smtp";
    in
    lib.nameValuePair "${name}-smtp-guard" {
      description = "keep uid ${toString guard.uid} from mailing around the mail server";
      wantedBy = [ "multi-user.target" ];
      before = guard.requiredBy;
      inherit (guard) requiredBy;
      path = [ pkgs.nftables ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        nft -f - <<'EOF'
        destroy table inet ${table}
        table inet ${table} {
          chain output {
            type filter hook output priority filter; policy accept;
            meta skuid ${toString guard.uid} ip daddr != 127.0.0.0/8 tcp dport { 25, 465 } jump refuse
            meta skuid ${toString guard.uid} ip6 daddr != ::1 tcp dport { 25, 465 } jump refuse
          }
          chain refuse {
            limit rate 6/minute log prefix "o11n-guard ${name}-smtp-guard: " level warn
            reject with tcp reset
          }
        }
        EOF
      '';
      postStop = "nft destroy table inet ${table}";
    }
  ) config.o11n.smtpGuards;
}
