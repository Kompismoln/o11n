# nixos/org/drop.nix
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.o11n.drop;
  dir = "/var/lib/o11n-drop";

  # Policy: a list that can't be fetched, or holds nothing, leaves the one from before, so the host keeps dropping what it
  # dropped; a line that isn't a prefix of its family is left out.
  # Fact: Spamhaus's lists are a JSON object a line, each range's with its `cidr`, then one of metadata.
  load = pkgs.writeShellApplication {
    name = "o11n-drop";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.gnugrep
      pkgs.jq
      pkgs.nftables
    ];
    text = ''
      fetch() {
        local family=$1 url=$2 prefix=$3 list
        if list=$(curl -fsS --max-time 60 "$url" | jq -r 'select(.cidr) | .cidr' | grep -Ex "$prefix") \
          && [ -n "$list" ]; then
          printf '%s\n' "$list" > "${dir}/$family.new"
          mv "${dir}/$family.new" "${dir}/$family"
        else
          echo "couldn't fetch $url, so ${dir}/$family is as it was" >&2
        fi
      }
      fetch v4 ${lib.escapeShellArg cfg.lists.v4} '[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}'
      fetch v6 ${lib.escapeShellArg cfg.lists.v6} '[0-9a-fA-F:]+/[0-9]{1,3}'

      nftset() {
        echo "  set $1 { type $2; flags interval; auto-merge;"
        if [ -s "${dir}/$1" ]; then
          echo "    elements = { $(paste -sd, "${dir}/$1") }"
        fi
        echo "  }"
      }
      {
        echo "destroy table inet o11n-drop"
        echo "table inet o11n-drop {"
        nftset v4 ipv4_addr
        nftset v6 ipv6_addr
        echo "  chain input {"
        echo "    type filter hook input priority filter - 10; policy accept;"
        echo "    ip saddr @v4 drop"
        echo "    ip6 saddr @v6 drop"
        echo "  }"
        echo "}"
      } | nft -f -
    '';
  };
in
{
  options.o11n.drop.lists = lib.mkOption {
    description = "the lists of ranges a server drops whatever comes from, by family, as Spamhaus's DROP lists are";
    type = lib.types.submodule {
      options = {
        v4 = lib.mkOption {
          type = lib.types.str;
          default = "https://www.spamhaus.org/drop/drop_v4.json";
        };
        v6 = lib.mkOption {
          type = lib.types.str;
          default = "https://www.spamhaus.org/drop/drop_v6.json";
        };
      };
    };
    default = { };
  };

  # Policy: a server drops what comes from the ranges Spamhaus lists as run by spammers or taken over, fetched as it
  # starts and daily, in an nftables table of its own, before fail2ban's.
  config = {
    systemd.services.o11n-drop = {
      description = "drop what comes from Spamhaus's DROP lists";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe load;
        StateDirectory = "o11n-drop";
      };
    };
    systemd.timers.o11n-drop = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "daily";
        RandomizedDelaySec = "1h";
        Persistent = true;
      };
    };
  };
}
