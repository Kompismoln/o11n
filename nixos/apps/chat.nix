{
  app,
  config,
  host,
  lib,
  org,
  pkgs,
  ...
}:
let
  # Dependency: org/apps/chat.nix derives the client, which the keycloak app keeps.
  inherit (app) client;
  keycloak = org.app.${client.keycloak};
  home = app.principal.home;
  stateDir = "${home}/open-webui";
  gateState = "${home}/gate";
  address = app.principal.bindAddress;
  webuiPort = 8080;
  gatePort = 8081;
  webui = "http://[${address}]:${toString webuiPort}";
  gate = "http://[${address}]:${toString gatePort}";
  gateUnit = "${app.name}-gate";
  stateUnit = "${app.name}-state";
  role = "${lib.replaceStrings [ "-" ] [ "_" ] app.name}_role";
  guardUnit = "${app.name}-open-webui-guard";
  guardTable = "o11n-${app.name}-open-webui";
  secretKey = "${app.name}/secret-key";

  served = import ../../lib/vllm-models.nix { inherit lib org; } {
    subject = "app.${app.name} offers";
    host = host.name;
    inherit (app) models;
  };
  inherit (served) models;

  searxng = import ../../lib/searxng.nix { inherit lib org; } {
    subject = "app.${app.name} searches with";
    host = host.name;
    inherit (host) vpns;
    inherit (app) search;
  };

  gateConfig = pkgs.writeText "${app.name}-gate.json" (
    builtins.toJSON {
      listen = "[${address}]:${toString gatePort}";
      inherit (app) url;
      issuer = "${keycloak.url}/realms/${client.realm}";
      client = client.representation.clientId;
      secret-file = "/run/credentials/${gateUnit}.service/oidc-secret";
      state = gateState;
      prefix = "/gate";
    }
  );

  sopsHashes = map (file: builtins.hashFile "sha256" file) (
    lib.unique [
      client.secret.sopsFile
      app.secrets.sopsFile
    ]
  );
in
{
  imports = [
    ../unfree.nix
  ];

  assertions = [
    {
      assertion = keycloak.kind == "keycloak";
      message = "${app.handle} logs in with ${client.keycloak}, which isn't a keycloak: name one as keycloak under [app.${app.name}].";
    }
    {
      assertion =
        lib.count (other: other.kind == "chat" && lib.elem host.name other.run-on-hosts) (
          lib.attrValues org.app
        ) == 1;
      message = "${host.name} runs more than one chat app, as it runs one Open WebUI: run app.${app.name} on another host.";
    }
    {
      assertion = models != [ ];
      message = "app.${app.name} offers no model that runs: name the vLLM servers it offers as models under [app.${app.name}], with enable and run set on one of them.";
    }
  ]
  ++ lib.optional (app.search != null) {
    assertion = app.webSearch;
    message = "app.${app.name} searches with ${app.search}, but no chat searches the web: set webSearch = true under [app.${app.name}].";
  }
  ++ served.assertions
  ++ searxng.assertions;

  o11n.unfree = [ "open-webui" ];

  sops.secrets = {
    ${client.secret.name} = {
      inherit (client.secret) sopsFile;
    };
    ${secretKey} = {
      inherit (app.secrets) sopsFile;
    };
  };

  sops.templates."${app.name}-open-webui.env".content = ''
    WEBUI_SECRET_KEY=${config.sops.placeholder.${secretKey}}
  '';

  # Fact: tmpfiles makes what its rules name only as the host boots, not as a switch first starts what needs it.
  # Policy: an archive of the app's state leaves out the models Open WebUI downloads and its caches.
  systemd.services.${stateUnit} = {
    description = "make ${app.name}'s state directories";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      install -d -m 0700 -o ${app.name} -g ${app.name} ${stateDir} ${gateState}
      printf '%s\n' open-webui/hf_home/ open-webui/transformers_home/ open-webui/data/cache/ >${home}/.resticignore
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
    restartTriggers = sopsHashes;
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

  # Policy: what's declared is Open WebUI's settings, which it reads from its environment alone, its admin pages
  # changing nothing that lasts.
  services.open-webui = {
    enable = true;
    # Fact: Open WebUI 0.12.3 pins mcp 1.27.2, and fails to start with nixpkgs' mcp 2, which nixpkgs' relaxed
    # dependencies let it build with.
    package = pkgs.open-webui.override {
      python3Packages = pkgs.python3Packages.overrideScope (
        final: prev: {
          mcp = prev.mcp.overridePythonAttrs {
            version = "1.27.2";
            src = pkgs.fetchFromGitHub {
              owner = "modelcontextprotocol";
              repo = "python-sdk";
              tag = "v1.27.2";
              hash = "sha256-sEbBJrwUKX59vwV3iSGUgAucXK0rprPrQPK11e6TNho=";
            };
            dependencies =
              with final;
              [
                anyio
                httpx
                httpx-sse
                jsonschema
                pydantic
                pydantic-settings
                pyjwt
                python-multipart
                sse-starlette
                starlette
                typing-extensions
                typing-inspection
                uvicorn
              ]
              ++ pyjwt.optional-dependencies.crypto;
            doCheck = false;
          };
        }
      );
    };
    inherit stateDir;
    host = address;
    port = webuiPort;
    environmentFile = config.sops.templates."${app.name}-open-webui.env".path;
    environment = {
      SCARF_NO_ANALYTICS = "True";
      DO_NOT_TRACK = "True";
      ANONYMIZED_TELEMETRY = "False";
      ENABLE_VERSION_UPDATE_CHECK = "False";
      ENABLE_COMMUNITY_SHARING = "False";
      ENABLE_PERSISTENT_CONFIG = "False";
      WEBUI_URL = app.url;
      WEBUI_SESSION_COOKIE_SECURE = lib.boolToString app.ssl;
      # Dependency: nginx passes the gate's X-User, X-Name and the role it maps X-User to, over what the request had.
      # Policy: a user is their Keycloak username, which the realm lets no one change, rather than their address.
      WEBUI_AUTH_TRUSTED_EMAIL_HEADER = "X-User";
      WEBUI_AUTH_TRUSTED_NAME_HEADER = "X-Name";
      WEBUI_AUTH_TRUSTED_ROLE_HEADER = "X-Role";
      WEBUI_AUTH_SIGNOUT_REDIRECT_URL = "${app.url}/gate/logout";
      CORS_ALLOW_ORIGIN = app.url;
      ENABLE_SIGNUP = "False";
      DEFAULT_USER_ROLE = "user";
      # Policy: a role the org changes is the user's as they next sign in, which a token that lasts a day has them do
      # without asking them anything.
      JWT_EXPIRES_IN = "1d";
      ENABLE_OLLAMA_API = "False";
      OPENAI_API_BASE_URLS = lib.concatMapStringsSep ";" (model: "${model.url}/v1") models;
      OPENAI_API_KEYS = lib.concatMapStringsSep ";" (_: "") models;
      # Fact: with model_ids, Open WebUI lists a connection's models without asking its server, so a server that's down
      # leaves the others' listed.
      OPENAI_API_CONFIGS = builtins.toJSON (
        lib.listToAttrs (
          lib.imap0 (
            index: model:
            lib.nameValuePair (toString index) {
              enable = true;
              model_ids = [ model.id ];
            }
          ) models
        )
      );
      BYPASS_MODEL_ACCESS_CONTROL = "True";
      DEFAULT_MODELS = (lib.head models).id;
      ENABLE_WEB_SEARCH = lib.boolToString app.webSearch;
      WEB_SEARCH_ENGINE = if app.search == null then "duckduckgo" else "searxng";
      # Fact: Open WebUI checks the address of each connection it makes for a page, a redirect's included, but follows
      # no redirect unless told to, for everything it fetches.
      AIOHTTP_CLIENT_ALLOW_REDIRECTS = lib.boolToString app.webSearch;
    }
    // lib.optionalAttrs (app.search != null) {
      SEARXNG_QUERY_URL = "${searxng.url}/search";
    };
  };

  # Policy: Open WebUI takes the user and role nginx passes, so on the host, where every process reaches the app's
  # address, only nginx and the app connect to its port; Open WebUI doesn't start without the rule.
  # Fact: nginx in a container that shares the host's network has nginx's uid too.
  systemd.services.${guardUnit} = {
    description = "let only nginx and ${app.name} connect to ${app.name}'s Open WebUI";
    wantedBy = [ "multi-user.target" ];
    before = [ "open-webui.service" ];
    requiredBy = [ "open-webui.service" ];
    path = [ pkgs.nftables ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      nft -f - <<'EOF'
      destroy table inet ${guardTable}
      table inet ${guardTable} {
        chain output {
          type filter hook output priority filter; policy accept;
          ip6 daddr ${address} tcp dport ${toString webuiPort} meta skuid != { ${config.services.nginx.user}, ${app.name} } jump refuse
        }
        chain refuse {
          limit rate 6/minute log prefix "o11n-guard ${guardUnit}: " level warn flags skuid
          reject with tcp reset
        }
      }
      EOF
    '';
    postStop = "nft destroy table inet ${guardTable}";
  };

  systemd.services.open-webui = {
    after = [ "${stateUnit}.service" ];
    requires = [ "${stateUnit}.service" ];
    restartTriggers = sopsHashes;
    serviceConfig = {
      DynamicUser = lib.mkForce false;
      User = app.name;
      Group = app.name;
      StateDirectory = lib.mkForce [ ];
    };
  };

  services.nginx.appendHttpConfig = ''
    map $gate_user ''$${role} {
      default user;
  ''
  + lib.concatMapStrings (admin: "  ${builtins.toJSON admin} admin;\n") app.admins
  + ''
    }
  '';

  # Fact: Open WebUI streams its answers, and keeps a websocket, which a long answer keeps quiet for a while.
  services.nginx.virtualHosts.${app.endpoint} = {
    forceSSL = app.ssl;
    enableACME = app.ssl;
    locations = {
      "/" = {
        proxyPass = webui;
        proxyWebsockets = true;
        recommendedProxySettings = true;
        extraConfig = ''
          auth_request /gate/check;
          auth_request_set $gate_user $upstream_http_x_user;
          auth_request_set $gate_name $upstream_http_x_name;
          error_page 401 = @gate_login;
          proxy_set_header X-User $gate_user;
          proxy_set_header X-Name $gate_name;
          proxy_set_header X-Role ''$${role};
          proxy_set_header Authorization "";
          proxy_buffering off;
          proxy_read_timeout 600s;
          client_max_body_size 100M;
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
