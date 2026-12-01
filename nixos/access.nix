# nixos/access.nix
{ apps }:
{
  config,
  lib,
  org,
  pkgs,
  ...
}:

let
  closed = lib.filter (app: app.access != "public") apps;
  keyed = lib.filter (app: app.access == "key") apps;

  var = app: lib.replaceStrings [ "-" ] [ "_" ] app.name;
  dir = "/run/o11n-access";
  secret = app: "${app.name}/access-key";

  # Policy: the link and the cookie carry the key as base64url, which neither changes, and the key works through its
  # last day: a key past it, or none, lets no one in, as nginx's map would match an empty cookie to an empty key.
  # Fact: a map matches a string ignoring case, and a regex as it is.
  write = pkgs.writeShellScript "o11n-access" ''
    set -euo pipefail
    PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.diffutils
        pkgs.systemd
      ]
    }
    umask 027
    install -d -m 0750 -g ${config.services.nginx.group} ${dir}
    today=$(date +%F)
    changed=
    ${lib.concatMapStrings (app: ''
      key=
      ${lib.optionalString (app.access-until != null) "if [[ ! $today > ${app.access-until} ]]; then"}
      key=$(tr '+/' '-_' < ${config.sops.secrets.${secret app}.path} | tr -d '=\n')
      ${lib.optionalString (app.access-until != null) "fi"}
      if [ -n "$key" ]; then printf '"~^%s$" 1;\n' "$key"; fi > ${dir}/${app.name}.new
      if cmp -s ${dir}/${app.name}.new ${dir}/${app.name}; then
        rm ${dir}/${app.name}.new
      else
        chgrp ${config.services.nginx.group} ${dir}/${app.name}.new
        mv ${dir}/${app.name}.new ${dir}/${app.name}
        changed=1
      fi
    '') keyed}
    if [ -n "$changed" ]; then
      systemctl --no-block try-reload-or-restart nginx.service
    fi
  '';

  # Fact: a container of these kinds shares the host's network but has an /etc/hosts of its own, and its app calls its
  # own endpoint, as Collabora a drive's, which would come back from the host's public address and be refused.
  # Dependency: nixos/apps/<kind>.nix names its container after the app.
  contained = lib.filter (
    app:
    lib.elem app.kind [
      "drive"
      "mobilizon"
      "photos"
    ]
  ) apps;
  loopback = lib.genAttrs [ "127.0.0.1" "::1" ] (_: map (app: app.endpoint) closed);
in
{
  config = lib.mkMerge [
    {
      assertions = map (app: {
        assertion = app.access-until == null || app.access == "key";
        message = ''app.${app.name}.access-until: only an access-key expires, and the app's access is "${app.access}": set access = "key", or take access-until out.'';
      }) apps;
    }

    (lib.mkIf (closed != [ ]) {
      # Policy: the org's addresses are those fail2ban spares, and loopback, which an app on the host calls its own
      # endpoint from, as nixos/org/networking.nix has the endpoint there.
      services.nginx.commonHttpConfig = lib.mkAfter (
        ''
          geo $o11n_org {
            default 0;
            127.0.0.0/8 1;
            ::1 1;
            ${org.prefix}::/48 1;
            ${org.prefix4}.0.0/16 1;
          }
        ''
        + lib.concatMapStrings (app: ''
          map $cookie_o11n_access $o11n_cookie_${var app} {
            default 0;
            include ${dir}/${app.name};
          }
          map $arg_key $o11n_arg_${var app} {
            default 0;
            include ${dir}/${app.name};
          }
          map $o11n_org$o11n_cookie_${var app}$o11n_arg_${var app} $o11n_in_${var app} {
            default 0;
            ~1 1;
          }
        '') keyed
      );

      # Policy: refused before any location, as one that returns would answer first; the endpoint's redirect from
      # http and ACME's challenges are in a server of their own, and its altpoints only redirect, so stay open.
      services.nginx.virtualHosts = lib.listToAttrs (
        map (
          app:
          lib.nameValuePair app.endpoint {
            extraConfig = ''
              if (${if app.access == "key" then "$o11n_in_${var app}" else "$o11n_org"} = 0) {
                return 403;
              }
            '';
            locations = lib.optionalAttrs (app.access == "key") {
              "= /o11n-access".extraConfig = ''
                if ($o11n_arg_${var app} = 0) {
                  return 403;
                }
                add_header Set-Cookie "o11n_access=$arg_key; Path=/; Max-Age=31536000; HttpOnly; SameSite=Lax${lib.optionalString app.ssl "; Secure"}";
                return 303 /;
              '';
            };
          }
        ) closed
      );

      containers = lib.genAttrs (map (app: app.name) contained) (_: {
        config.networking.hosts = loopback;
      });
    })

    (lib.mkIf (keyed != [ ]) {
      sops.secrets = lib.listToAttrs (
        map (app: lib.nameValuePair (secret app) { inherit (app.secrets) sopsFile; }) keyed
      );

      systemd.services = {
        o11n-access = {
          description = "write the access-keys nginx lets in";
          before = [ "nginx.service" ];
          wantedBy = [ "multi-user.target" ];
          # Fact: NixOS no longer restarts what a secret's restartUnits names as the secret changes.
          restartTriggers = map (app: builtins.hashFile "sha256" app.secrets.sopsFile) keyed;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = write;
          };
        };
        o11n-access-expire = {
          description = "take the access-keys past their last day from nginx";
          serviceConfig = {
            Type = "oneshot";
            ExecStart = write;
          };
        };
        nginx = {
          wants = [ "o11n-access.service" ];
          after = [ "o11n-access.service" ];
        };
      };

      systemd.timers.o11n-access-expire = lib.mkIf (lib.any (app: app.access-until != null) keyed) {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "*-*-* 00:00:00";
          Persistent = true;
        };
      };
    })
  ];
}
