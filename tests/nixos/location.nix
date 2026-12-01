{
  lib,
  evalNixosModule,
}:
let
  app = {
    name = "maps";
    handle = "app-maps";
    kind = "location";
    endpoint = "maps.example.com";
    url = "https://maps.example.com";
    ssl = true;
    database = "maps";
    run-on-hosts = [ "web" ];
    principal = {
      bindAddress = "fd12:3456:7890:1::2";
      home = "/var/lib/maps";
    };
    secrets.sopsFile = ../inventories/mail/enc/app-cloud.yaml;
    client = {
      keycloak = "auth";
      realm = "example";
      app = "app-maps";
      secret = {
        name = "maps/oidc-secret";
        sopsFile = ../inventories/mail/enc/app-cloud.yaml;
      };
      representation.clientId = "maps";
    };
  };

  org = {
    postgres = "17";
    app = {
      maps = app;
      auth = {
        kind = "keycloak";
        url = "https://auth.example.com";
      };
    };
  };

  eval =
    org:
    evalNixosModule [
      ../../nixos/apps/location.nix
      ../../nixos/postgresql.nix
      {
        # Duplication: as tests/nixos/keycloak.nix stands in for sops-nix.
        options.sops.secrets = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule (
              { name, ... }:
              {
                freeformType = lib.types.attrsOf lib.types.anything;
                options.path = lib.mkOption { default = "/run/secrets/${name}"; };
              }
            )
          );
          default = { };
        };
        config = {
          _module.args = {
            inherit app org;
            host = {
              name = "web";
              principals = [
                {
                  name = "maps";
                  handle = "app-maps";
                }
              ];
            };
          };
          users.users.maps = {
            isSystemUser = true;
            group = "maps";
            home = "/var/lib/maps";
          };
          users.groups.maps = { };
          system.stateVersion = lib.trivial.release;
        };
      }
    ];

  failed =
    cfg:
    map (assertion: assertion.message) (
      lib.filter (
        assertion: !assertion.assertion && lib.hasPrefix "app-maps" assertion.message
      ) cfg.assertions
    );

  cfg = eval org;
  vhost = cfg.services.nginx.virtualHosts."maps.example.com";
  gate = cfg.systemd.services.maps-gate;
  service = cfg.systemd.services.maps-location;
  configOf =
    unit:
    builtins.fromJSON (builtins.readFile (lib.last (lib.splitString " " unit.serviceConfig.ExecStart)));
in
{
  # Policy: the backend takes the user and the device nginx passes, so only nginx connects to its socket.
  test_location_answers_nginx_alone = {
    expr = {
      socket = {
        inherit (cfg.systemd.sockets.maps-location) listenStreams socketConfig wantedBy;
      };
      service = {
        inherit (service) requires after;
        inherit (service.serviceConfig) User;
      };
      config = configOf service;
      proxyPass = vhost.locations."/".proxyPass;
    };
    expected = {
      socket = {
        listenStreams = [ "/run/maps-location.sock" ];
        socketConfig = {
          SocketUser = "maps";
          SocketGroup = "nginx";
          SocketMode = "0660";
        };
        wantedBy = [ "sockets.target" ];
      };
      service = {
        requires = [
          "maps-location.socket"
          "postgresql.target"
        ];
        after = [
          "maps-location.socket"
          "postgresql.target"
        ];
        User = "maps";
      };
      config.database = "host=/run/postgresql port=5432 user=maps dbname=maps";
      proxyPass = "http://unix:/run/maps-location.sock:";
    };
  };

  # Policy: the backend has the user and the device from the gate alone, and no password, which nginx drops.
  test_location_trusts_the_gate = {
    expr = {
      root = vhost.locations."/".extraConfig;
      start = vhost.locations."= /".return;
    };
    expected = {
      root = ''
        auth_request /gate/check;
        auth_request_set $gate_user $upstream_http_x_user;
        auth_request_set $gate_device $upstream_http_x_device;
        error_page 401 = @gate_login;
        proxy_set_header X-User $gate_user;
        proxy_set_header X-Device $gate_device;
        proxy_set_header Authorization "";
        client_max_body_size 16m;
      '';
      start = "303 /gate/devices";
    };
  };

  test_location_gate_sets_up_owntracks_and_overland = {
    expr = {
      config = configOf gate;
      inherit (gate.serviceConfig) User LoadCredential;
    };
    expected = {
      config = {
        listen = "[fd12:3456:7890:1::2]:8081";
        url = "https://maps.example.com";
        issuer = "https://auth.example.com/realms/example";
        client = "maps";
        secret-file = "/run/credentials/maps-gate.service/oidc-secret";
        state = "/var/lib/maps/gate";
        prefix = "/gate";
        owntracks = "/owntracks";
        overland = "/overland";
      };
      User = "maps";
      LoadCredential = "oidc-secret:/run/secrets/maps/oidc-secret";
    };
  };

  # Policy: the locations are in the app's database, with postgis, which postgresql-setup makes as it starts.
  test_location_keeps_its_locations_in_postgis = {
    expr = {
      inherit (cfg.services.postgresql) ensureDatabases;
      extensions = lib.any (
        command:
        lib.hasInfix "-d maps " command
        && lib.hasInfix "create extension if not exists postgis;" (
          builtins.readFile (lib.last (lib.splitString " " command))
        )
      ) cfg.systemd.services.postgresql-setup.serviceConfig.ExecStartPost;
      dumped = cfg.o11n.dumps ? maps-pgsql;
    };
    expected = {
      ensureDatabases = [ "maps" ];
      extensions = true;
      dumped = true;
    };
  };

  test_location_logs_in_with_a_keycloak = {
    expr = failed (eval (lib.recursiveUpdate org { app.auth.kind = "drive"; }));
    expected = [
      "app-maps logs in with auth, which isn't a keycloak: name one as keycloak under [app.maps]."
    ];
  };
}
