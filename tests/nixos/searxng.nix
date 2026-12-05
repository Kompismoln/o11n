{
  lib,
  evalNixosModule,
}:
let
  eval =
    settings:
    evalNixosModule [
      ../../nixos/services/searxng.nix
      {
        _module.args = {
          host = {
            name = "pelle";
            vpns = [ "wg0" ];
            network.wg0 = {
              address = "fd00:0:0:1::13";
              address4 = "10.0.1.13";
            };
          };
          org = {
            vpn.wg0.interface = "wg0";
            service.searxng.hosts = lib.optionalAttrs (settings != null) { pelle = settings; };
          };
        };
        system.stateVersion = lib.trivial.release;
      }
    ];

  failed =
    cfg:
    map (assertion: assertion.message) (
      lib.filter (
        assertion: !assertion.assertion && lib.hasPrefix "pelle" assertion.message
      ) cfg.assertions
    );

  cfg = eval {
    host = "::";
    port = 12020;
    removeEngines = [ "yandex api" ];
  };
in
{
  # Policy: SearXNG answers on loopback, and on the host's vpns through a proxy, as JSON too, without the limiter or the
  # image proxy, and without the engines the org leaves out.
  test_searxng_serves_the_vpns = {
    expr = {
      inherit (cfg.services.searx.settings) server search;
      engines = cfg.services.searx.settings.use_default_settings.engines;
      inherit (cfg.services.searx) environmentFile;
      proxy = cfg.o11n.vpnProxies;
      listen = cfg.systemd.sockets.searxng-vpn.listenStreams;
      init = { inherit (cfg.systemd.services.searx-init) requires after; };
      failed = failed cfg;
    };
    expected = {
      server = {
        bind_address = "127.0.0.1";
        port = 12020;
        secret_key = "$SEARXNG_SECRET";
        limiter = false;
        image_proxy = false;
        public_instance = false;
      };
      search.formats = [
        "html"
        "json"
      ];
      engines.remove = [ "yandex api" ];
      environmentFile = "/run/searxng-secret/env";
      proxy.searxng = {
        port = 12020;
        to = "127.0.0.1:12020";
      };
      listen = [
        "[fd00:0:0:1::13]:12020"
        "10.0.1.13:12020"
      ];
      init = {
        requires = [ "searxng-secret.service" ];
        after = [ "searxng-secret.service" ];
      };
      failed = [ ];
    };
  };

  test_searxng_on_loopback_alone = {
    expr =
      let
        local = eval {
          host = "127.0.0.1";
          port = 12020;
          removeEngines = [ ];
        };
      in
      {
        inherit (local.services.searx.settings.server) bind_address;
        proxy = local.o11n.vpnProxies;
      };
    expected = {
      bind_address = "127.0.0.1";
      proxy = { };
    };
  };

  test_searxng_has_settings = {
    expr = failed (eval null);
    expected = [
      "pelle runs searxng, which has no settings there: add [service.searxng.hosts.pelle] with its port."
    ];
  };
}
