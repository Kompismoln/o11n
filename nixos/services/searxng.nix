{
  host,
  lib,
  org,
  pkgs,
  ...
}:
let
  inherit (import ../../lib/served.nix { inherit lib org; }) loopback;

  settings = org.service.searxng.hosts.${host.name} or null;
  secretFile = "/run/searxng-secret/env";
in
{
  imports = [
    ../org/vpn-proxy.nix
  ];

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = settings != null;
          message = "${host.name} runs searxng, which has no settings there: add [service.searxng.hosts.${host.name}] with its port.";
        }
      ];
    }
    (lib.mkIf (settings != null) {
      services.searx = {
        enable = true;
        environmentFile = secretFile;
        settings = {
          use_default_settings.engines.remove = settings.removeEngines;
          server = {
            bind_address = if loopback settings.host then settings.host else "127.0.0.1";
            inherit (settings) port;
            secret_key = "$SEARXNG_SECRET";
            limiter = false;
            image_proxy = false;
            public_instance = false;
          };
          search.formats = [
            "html"
            "json"
          ];
        };
      };

      # Policy: the secret key signs nothing that outlasts the host's boot, with the limiter and the image proxy off,
      # so the host makes one as it starts SearXNG, and the org keeps none.
      systemd.services.searxng-secret = {
        description = "make SearXNG's secret key";
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          RuntimeDirectory = "searxng-secret";
          RuntimeDirectoryMode = "0700";
          UMask = "0077";
        };
        script = ''
          printf 'SEARXNG_SECRET=%s\n' "$(${lib.getExe pkgs.openssl} rand -hex 32)" >${secretFile}
        '';
      };

      systemd.services.searx-init = {
        requires = [ "searxng-secret.service" ];
        after = [ "searxng-secret.service" ];
      };

      o11n.vpnProxies = lib.optionalAttrs (!loopback settings.host) {
        searxng = {
          inherit (settings) port;
          to = "127.0.0.1:${toString settings.port}";
        };
      };
    })
  ];
}
