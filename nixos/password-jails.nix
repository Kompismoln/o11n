{ config, lib, ... }:
let
  inherit (config.services.fail2ban) jails;
in
{
  options.o11n.passwordJails = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    description = "fail2ban jails of passwords tried, each of which gets `<jail>-slow` beside it.";
  };

  # Policy: a password tried from addresses that each stay under its jail's maxretry in its findtime is tried all the
  # same: past 10 failures in a week, `<jail>-slow` bans an address by the jail's filter too.
  # Dependency: a jail of an attrset filter has it in filter.d under the jail's name, as nixpkgs' fail2ban module writes.
  config.services.fail2ban.jails = lib.listToAttrs (
    map (
      name:
      lib.nameValuePair "${name}-slow" {
        settings = jails.${name}.settings // {
          filter = jails.${name}.settings.filter or name;
          maxretry = 10;
          findtime = "1w";
        };
      }
    ) (lib.unique config.o11n.passwordJails)
  );
}
