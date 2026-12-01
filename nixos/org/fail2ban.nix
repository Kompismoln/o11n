{
  lib,
  org,
  pkgs,
  ...
}:
{
  services.fail2ban = {
    enable = true;
    maxretry = 1;
    bantime = "1d";
    # Policy: an address banned before, in any jail, is banned longer.
    bantime-increment = {
      enable = true;
      overalljails = true;
    };
    # Fact: iptables refuses a chain name over 28 characters, as f2b-<jail> is for a jail named after an app, and
    # fail2ban counts the ban anyway; nftables's actions ban in sets of their own table, whose names have room.
    banaction = "nftables-multiport";
    banaction-allports = "nftables-allports";
    packageFirewall = pkgs.nftables;
    # Fact: journald keeps the lines of a service that runs as an app, whose uid is over 999, in a journal of the uid's,
    # which the systemd backend reads only if it was there as the jail started, unless it opens the local journals
    # rather than the files it finds.
    jails.DEFAULT.settings.backend = lib.mkForce "systemd[journalflags=1, rotated=on]";
    # Policy: an address banned 5 times in a day, by any jails, is banned from every port for a week, longer each time.
    # Fact: recidive's filter reads fail2ban.service's journal, where NixOS's fail2ban logs.
    jails.recidive.settings = {
      filter = "recidive";
      banaction = "%(banaction_allports)s";
      bantime = "1w";
      findtime = "1d";
      maxretry = 5;
    };
    ignoreIP = [
      "${org.prefix}::/48"
      "${org.prefix4}.0.0/16"
    ];
  };
}
