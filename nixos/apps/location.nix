{
  app,
  config,
  lib,
  org,
  pkgs,
  ...
}:
let
  # Dependency: org/apps/location.nix derives the client, which the keycloak app keeps.
  inherit (app) client;
  keycloak = org.app.${client.keycloak};
  inherit (config.services.postgresql) package;
  home = app.principal.home;
  gateState = "${home}/gate";
  address = app.principal.bindAddress;
  gatePort = 8081;
  gate = "http://[${address}]:${toString gatePort}";
  gateUnit = "${app.name}-gate";
  stateUnit = "${app.name}-state";
  unit = "${app.name}-location";
  socket = "/run/${unit}.sock";

  gateConfig = pkgs.writeText "${app.name}-gate.json" (
    builtins.toJSON {
      listen = "[${address}]:${toString gatePort}";
      inherit (app) url;
      issuer = "${keycloak.url}/realms/${client.realm}";
      client = client.representation.clientId;
      secret-file = "/run/credentials/${gateUnit}.service/oidc-secret";
      state = gateState;
      prefix = "/gate";
      owntracks = "/owntracks";
      overland = "/overland";
    }
  );

  locationConfig = pkgs.writeText "${app.name}-location.json" (
    builtins.toJSON {
      database = "host=/run/postgresql port=${toString config.services.postgresql.settings.port} user=${app.name} dbname=${app.database}";
    }
  );
in
{
  assertions = [
    {
      assertion = keycloak.kind == "keycloak";
      message = "${app.handle} logs in with ${client.keycloak}, which isn't a keycloak: name one as keycloak under [app.${app.name}].";
    }
  ];

  sops.secrets.${client.secret.name} = {
    inherit (client.secret) sopsFile;
  };

  o11n.postgresql.databases.${app.database}.user = app.name;

  # Dependency: crates/location/src/store.rs makes its tables on postgis, which only a superuser makes, as
  # postgresql-setup does each time it starts.
  systemd.services.postgresql-setup.serviceConfig.ExecStartPost =
    let
      sql = pkgs.writeText "${app.name}-extensions.sql" ''
        create extension if not exists postgis;
        alter extension postgis update;
      '';
    in
    [
      "${package}/bin/psql -p ${toString config.services.postgresql.settings.port} -d ${app.database} -v ON_ERROR_STOP=1 -f ${sql}"
    ];

  # Duplication: as nixos/apps/chat.nix makes its gate's state.
  systemd.services.${stateUnit} = {
    description = "make ${app.name}'s state directories";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      install -d -m 0700 -o ${app.name} -g ${app.name} ${gateState}
    '';
  };

  systemd.services.${gateUnit} = {
    description = "${app.name}'s login with the realm ${client.realm}";
    wantedBy = [ "multi-user.target" ];
    after = [
      "network-online.target"
      "${stateUnit}.service"
    ];
    wants = [ "network-online.target" ];
    requires = [ "${stateUnit}.service" ];
    restartTriggers = [ (builtins.hashFile "sha256" client.secret.sopsFile) ];
    serviceConfig = {
      ExecStart = "${lib.getExe (pkgs.callPackage ../../packages/gate.nix { })} ${gateConfig}";
      User = app.name;
      Group = app.name;
      LoadCredential = "oidc-secret:${config.sops.secrets.${client.secret.name}.path}";
      # Fact: the gate reads the realm's discovery as it starts, and fails without it, as while the keycloak starts.
      Restart = "always";
      RestartSec = 10;
    };
  };

  # Policy: the backend takes the user and the device nginx passes, so only nginx connects to its socket.
  systemd.sockets.${unit} = {
    description = "${app.name}'s locations, for nginx";
    wantedBy = [ "sockets.target" ];
    listenStreams = [ socket ];
    socketConfig = {
      SocketUser = app.name;
      SocketGroup = config.services.nginx.group;
      SocketMode = "0660";
    };
  };

  systemd.services.${unit} = {
    description = "${app.name}'s locations";
    wantedBy = [ "multi-user.target" ];
    requires = [
      "${unit}.socket"
      "postgresql.target"
    ];
    after = [
      "${unit}.socket"
      "postgresql.target"
    ];
    serviceConfig = {
      ExecStart = "${lib.getExe (pkgs.callPackage ../../packages/location.nix { })} ${locationConfig}";
      User = app.name;
      Group = app.name;
      Restart = "always";
      RestartSec = 10;
    };
  };

  # Duplication: as nixos/apps/chat.nix sends a request through its gate.
  services.nginx.virtualHosts.${app.endpoint} = {
    forceSSL = app.ssl;
    enableACME = app.ssl;
    locations = {
      "= /".return = "303 /gate/devices";
      "/" = {
        proxyPass = "http://unix:${socket}:";
        recommendedProxySettings = true;
        # Fact: Overland posts up to 1000 locations at a time, of a kilobyte or less each.
        extraConfig = ''
          auth_request /gate/check;
          auth_request_set $gate_user $upstream_http_x_user;
          auth_request_set $gate_device $upstream_http_x_device;
          error_page 401 = @gate_login;
          proxy_set_header X-User $gate_user;
          proxy_set_header X-Device $gate_device;
          proxy_set_header Authorization "";
          client_max_body_size 16m;
        '';
      };
      "= /gate/check" = {
        proxyPass = gate;
        extraConfig = ''
          internal;
          proxy_pass_request_body off;
          proxy_set_header Content-Length "";
          proxy_set_header X-Original-URI $request_uri;
        '';
      };
      "/gate/" = {
        proxyPass = gate;
        recommendedProxySettings = true;
      };
      # Policy: a page the browser goes to is sent to log in, and any other request is refused, as a fetch can't follow
      # a login.
      "@gate_login" = {
        proxyPass = gate;
        extraConfig = ''
          if ($http_sec_fetch_mode != "navigate") {
            return 401;
          }
          rewrite ^ /gate/login? break;
          proxy_set_header X-Original-URI $request_uri;
        '';
      };
    };
  };
}
