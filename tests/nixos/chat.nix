{
  lib,
  evalNixosModule,
}:
let
  app = {
    name = "ai";
    handle = "app-ai";
    kind = "chat";
    endpoint = "ai.example.com";
    url = "https://ai.example.com";
    ssl = true;
    run-on-hosts = [ "web" ];
    admins = [ "alice" ];
    webSearch = false;
    search = null;
    models = [
      {
        host = "gpu";
        server = "big";
      }
      {
        host = "laptop";
        server = "small";
      }
    ];
    principal = {
      bindAddress = "fd12:3456:7890:1::1";
      home = "/var/lib/ai";
    };
    secrets.sopsFile = ../inventories/mail/enc/app-cloud.yaml;
    client = {
      keycloak = "auth";
      realm = "example";
      app = "app-ai";
      secret = {
        name = "ai/oidc-secret";
        sopsFile = ../inventories/mail/enc/app-cloud.yaml;
      };
      representation.clientId = "ai";
    };
  };

  org = {
    app = {
      ai = app;
      auth = {
        kind = "keycloak";
        url = "https://auth.example.com";
      };
    };
    service.searxng.hosts.gpu = {
      host = "::";
      port = 12020;
    };
    host.web.vpns = [
      "wg0"
      "wg1"
    ];
    service.vllm.vpn = "wg1";
    service.vllm.library = {
      big = {
        label = "big-0123456";
        model = "example/Big-27B";
        servedModelNames = [
          "sha256:0000"
          "example/Big-27B"
        ];
      };
      big-unnamed = {
        label = "big-unnamed-0123456";
        model = "example/Big-27B";
        servedModelNames = [ ];
      };
      small = {
        label = "small-1123456";
        model = "example/Small-8B";
        servedModelNames = [ ];
      };
      local = {
        label = "local-2123456";
        model = "example/Local";
        servedModelNames = [ ];
      };
    };
    service.vllm.hosts =
      let
        server = serves: {
          inherit serves;
          enable = true;
          run = true;
        };
      in
      {
        gpu.servers = {
          big = server "big";
          off = server "small" // {
            enable = false;
          };
        };
        laptop.servers = {
          small = server "small";
          local = server "local" // {
            run = false;
          };
        };
        elsewhere.servers.big = server "big-unnamed";
      };
    vpn = {
      wg0.members = {
        web = { };
        gpu = {
          address = "fd00:0:0:1::14";
          address4 = "10.0.1.14";
        };
      };
      wg1.namespace = "data.example.com";
      wg1.reaches.web = [
        "gpu"
        "laptop"
      ];
      wg1.members = {
        web = { };
        gpu = {
          address = "fd00:0:0:2::14";
          address4 = "10.0.2.14";
        };
        laptop = {
          address = null;
          address4 = "10.0.2.15";
        };
      };
      wg2.members.elsewhere = { };
    };
  };

  eval =
    app:
    evalNixosModule [
      ../../nixos/apps/chat.nix
      {
        # Duplication: as tests/nixos/keycloak.nix stands in for sops-nix.
        options.sops = {
          secrets = lib.mkOption {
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
          templates = lib.mkOption {
            type = lib.types.attrsOf (
              lib.types.submodule (
                { name, ... }:
                {
                  freeformType = lib.types.attrsOf lib.types.anything;
                  options.path = lib.mkOption { default = "/run/secrets/rendered/${name}"; };
                }
              )
            );
            default = { };
          };
          placeholder = lib.mkOption {
            type = lib.types.attrsOf lib.types.str;
            default = { };
          };
        };
        config = {
          _module.args = {
            inherit app;
            org = lib.recursiveUpdate org { app.ai = app; };
            host = {
              name = "web";
              vpns = [
                "wg0"
                "wg1"
              ];
            };
          };
          sops.placeholder."ai/secret-key" = "<secret-key>";
          users.users.ai = {
            isSystemUser = true;
            group = "ai";
            home = "/var/lib/ai";
          };
          users.groups.ai = { };
          system.stateVersion = lib.trivial.release;
        };
      }
    ];

  failed =
    cfg:
    map (assertion: assertion.message) (
      lib.filter (
        assertion:
        !assertion.assertion
        && lib.any (prefix: lib.hasPrefix prefix assertion.message) [
          "app.ai"
          "app-ai"
          "web"
        ]
      ) cfg.assertions
    );

  cfg = eval app;
  environment = cfg.services.open-webui.environment;
  vhost = cfg.services.nginx.virtualHosts."ai.example.com";
  gate = cfg.systemd.services.ai-gate;
in
{
  # Policy: each model is reached by its name on the service's vpn, by the name vLLM answers to.
  test_chat_offers_the_servers = {
    expr = {
      inherit (environment)
        OPENAI_API_BASE_URLS
        OPENAI_API_KEYS
        DEFAULT_MODELS
        ENABLE_OLLAMA_API
        ;
      configs = builtins.fromJSON environment.OPENAI_API_CONFIGS;
      failed = failed cfg;
    };
    expected = {
      OPENAI_API_BASE_URLS = "http://big-0123456.data.example.com/v1;http://small-1123456.data.example.com/v1";
      OPENAI_API_KEYS = ";";
      DEFAULT_MODELS = "example/Big-27B";
      ENABLE_OLLAMA_API = "False";
      configs = {
        "0" = {
          enable = true;
          model_ids = [ "example/Big-27B" ];
        };
        "1" = {
          enable = true;
          model_ids = [ "example/Small-8B" ];
        };
      };
      failed = [ ];
    };
  };

  # Policy: Open WebUI takes its user from the gate alone, as nginx passes it, and its settings from its environment.
  test_chat_trusts_the_gate = {
    expr = {
      inherit (environment)
        WEBUI_AUTH_TRUSTED_EMAIL_HEADER
        WEBUI_AUTH_TRUSTED_NAME_HEADER
        WEBUI_AUTH_TRUSTED_ROLE_HEADER
        WEBUI_AUTH_SIGNOUT_REDIRECT_URL
        ENABLE_SIGNUP
        ENABLE_PERSISTENT_CONFIG
        WEBUI_SESSION_COOKIE_SECURE
        ;
      inherit (cfg.services.open-webui) host port environmentFile;
      root = vhost.locations."/".extraConfig;
      check = vhost.locations."= /gate/check".extraConfig;
      roles = cfg.services.nginx.appendHttpConfig;
    };
    expected = {
      WEBUI_AUTH_TRUSTED_EMAIL_HEADER = "X-User";
      WEBUI_AUTH_TRUSTED_NAME_HEADER = "X-Name";
      WEBUI_AUTH_TRUSTED_ROLE_HEADER = "X-Role";
      WEBUI_AUTH_SIGNOUT_REDIRECT_URL = "https://ai.example.com/gate/logout";
      ENABLE_SIGNUP = "False";
      ENABLE_PERSISTENT_CONFIG = "False";
      WEBUI_SESSION_COOKIE_SECURE = "true";
      host = "fd12:3456:7890:1::1";
      port = 8080;
      environmentFile = "/run/secrets/rendered/ai-open-webui.env";
      root = ''
        auth_request /gate/check;
        auth_request_set $gate_user $upstream_http_x_user;
        auth_request_set $gate_name $upstream_http_x_name;
        error_page 401 = @gate_login;
        proxy_set_header X-User $gate_user;
        proxy_set_header X-Name $gate_name;
        proxy_set_header X-Role $ai_role;
        proxy_set_header Authorization "";
        proxy_buffering off;
        proxy_read_timeout 600s;
        client_max_body_size 100M;
      '';
      check = ''
        internal;
        proxy_pass_request_body off;
        proxy_set_header Content-Length "";
        proxy_set_header X-Original-URI $request_uri;
      '';
      roles = ''
        map $gate_user $ai_role {
          default user;
          "alice" admin;
        }
      '';
    };
  };

  # Policy: on the host, only nginx and the app connect to Open WebUI's port, and Open WebUI doesn't start without the
  # rule.
  test_chat_lets_only_nginx_reach_open_webui =
    let
      guard = cfg.systemd.services.ai-open-webui-guard;
    in
    {
      expr = {
        inherit (guard) before requiredBy;
        rule = lib.any (
          line:
          lib.trim line
          == "ip6 daddr fd12:3456:7890:1::1 tcp dport 8080 meta skuid != { nginx, ai } jump refuse"
        ) (lib.splitString "\n" guard.script);
      };
      expected = {
        before = [ "open-webui.service" ];
        requiredBy = [ "open-webui.service" ];
        rule = true;
      };
    };

  test_chat_gate_logs_in_with_the_realm = {
    expr = {
      config = builtins.fromJSON (
        builtins.readFile (lib.last (lib.splitString " " gate.serviceConfig.ExecStart))
      );
      inherit (gate.serviceConfig) User LoadCredential;
      key = cfg.sops.templates."ai-open-webui.env".content;
    };
    expected = {
      config = {
        listen = "[fd12:3456:7890:1::1]:8081";
        url = "https://ai.example.com";
        issuer = "https://auth.example.com/realms/example";
        client = "ai";
        secret-file = "/run/credentials/ai-gate.service/oidc-secret";
        state = "/var/lib/ai/gate";
        prefix = "/gate";
      };
      User = "ai";
      LoadCredential = "oidc-secret:/run/secrets/ai/oidc-secret";
      key = ''
        WEBUI_SECRET_KEY=<secret-key>
      '';
    };
  };

  # Policy: Open WebUI and the gate start once their state directories are made, as on the switch that first starts them.
  test_chat_makes_its_state_first = {
    expr = {
      webui = { inherit (cfg.systemd.services.open-webui) after requires; };
      gate = { inherit (gate) requires; };
      inherit (cfg.systemd.services.ai-state) script;
    };
    expected = {
      webui = {
        after = [
          "network.target"
          "ai-state.service"
        ];
        requires = [ "ai-state.service" ];
      };
      gate.requires = [ "ai-state.service" ];
      script = ''
        install -d -m 0700 -o ai -g ai /var/lib/ai/open-webui /var/lib/ai/gate
        printf '%s\n' open-webui/hf_home/ open-webui/transformers_home/ open-webui/data/cache/ >/var/lib/ai/.resticignore
      '';
    };
  };

  # Policy: a chat offers the servers that run, and leaves out those that don't, or aren't built.
  test_chat_offers_what_runs =
    let
      cfg = eval (
        app
        // {
          models = [
            {
              host = "gpu";
              server = "none";
            }
            {
              host = "laptop";
              server = "local";
            }
            {
              host = "gpu";
              server = "off";
            }
            {
              host = "gpu";
              server = "big";
            }
          ];
        }
      );
    in
    {
      expr = {
        failed = failed cfg;
        inherit (cfg.services.open-webui.environment) OPENAI_API_BASE_URLS;
      };
      expected = {
        failed = [
          "app.ai offers gpu's none, which is no server of service.vllm.hosts.gpu: name one of its servers."
        ];
        OPENAI_API_BASE_URLS = "http://big-0123456.data.example.com/v1";
      };
    };

  test_chat_reaches_each_server = {
    expr = failed (
      eval (
        app
        // {
          models = [
            {
              host = "elsewhere";
              server = "big";
            }
          ];
        }
      )
    );
    expected = [
      "app.ai offers elsewhere's big, but web doesn't reach elsewhere on wg1: give one of them an endpoint there."
    ];
  };

  test_chat_offers_a_model = {
    expr = failed (eval (app // { models = [ ]; }));
    expected = [
      "app.ai offers no model that runs: name the vLLM servers it offers as models under [app.ai], with enable and run set on one of them."
    ];
  };

  # Policy: a chat searches the web only where the org lets it, with DuckDuckGo or the SearXNG it names, and a user turns
  # it on for each chat.
  test_chat_searches_the_web_where_let =
    let
      search = cfg: {
        inherit (cfg.services.open-webui.environment)
          ENABLE_WEB_SEARCH
          WEB_SEARCH_ENGINE
          AIOHTTP_CLIENT_ALLOW_REDIRECTS
          ;
        SEARXNG_QUERY_URL = cfg.services.open-webui.environment.SEARXNG_QUERY_URL or null;
      };
      searching = eval (
        app
        // {
          webSearch = true;
          search = "gpu";
        }
      );
    in
    {
      expr = {
        off = search cfg;
        on = search (eval (app // { webSearch = true; }));
        searxng = search searching;
        failed = failed searching;
      };
      expected = {
        off = {
          ENABLE_WEB_SEARCH = "false";
          WEB_SEARCH_ENGINE = "duckduckgo";
          AIOHTTP_CLIENT_ALLOW_REDIRECTS = "false";
          SEARXNG_QUERY_URL = null;
        };
        on = {
          ENABLE_WEB_SEARCH = "true";
          WEB_SEARCH_ENGINE = "duckduckgo";
          AIOHTTP_CLIENT_ALLOW_REDIRECTS = "true";
          SEARXNG_QUERY_URL = null;
        };
        searxng = {
          ENABLE_WEB_SEARCH = "true";
          WEB_SEARCH_ENGINE = "searxng";
          AIOHTTP_CLIENT_ALLOW_REDIRECTS = "true";
          SEARXNG_QUERY_URL = "http://[fd00:0:0:1::14]:12020/search";
        };
        failed = [ ];
      };
    };

  test_chat_searches_with_searxng_only_where_it_searches = {
    expr = failed (eval (app // { search = "gpu"; }));
    expected = [
      "app.ai searches with gpu, but no chat searches the web: set webSearch = true under [app.ai]."
    ];
  };
}
