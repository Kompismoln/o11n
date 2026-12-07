{
  lib,
  pkgs,
  ...
}:
let
  org = {
    host.pelle.vpns = [
      "wg0"
      "wg1"
    ];
    service.searxng.hosts = {
      gpu = {
        host = "::";
        port = 12020;
      };
      elsewhere = {
        host = "::";
        port = 12020;
      };
      pelle = {
        host = "127.0.0.1";
        port = 12020;
      };
    };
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
        gpu.servers.big = server "big";
        pelle.servers = {
          small = server "small";
          resting = server "small" // {
            run = false;
          };
        };
        elsewhere.servers.big = server "big-unnamed";
      };
    vpn = {
      wg0.members = {
        pelle = {
          address = "fd00:0:0:1::13";
          address4 = "10.0.1.13";
        };
      };
      wg1.namespace = "data.example.com";
      wg1.reaches.pelle = [ "gpu" ];
      wg1.members = {
        pelle = {
          address = "fd00:0:0:2::13";
          address4 = "10.0.2.13";
        };
        gpu = {
          address = null;
          address4 = "10.0.2.14";
        };
      };
      wg2.members.elsewhere = { };
    };
  };

  # Duplication: as tests/nixos/chat.nix stands in for sops-nix, this stands in for home-manager and nixvim.
  eval =
    {
      models,
      search ? null,
    }:
    (lib.evalModules {
      modules = [
        ../../home/org/codecompanion.nix
        {
          options = {
            assertions = lib.mkOption {
              type = lib.types.listOf lib.types.raw;
              default = [ ];
            };
            home.packages = lib.mkOption {
              type = lib.types.listOf lib.types.package;
              default = [ ];
            };
            programs.nixvim.plugins.codecompanion = lib.mkOption {
              type = lib.types.attrsOf lib.types.raw;
              default = { };
            };
          };
          config._module.args = {
            inherit org pkgs;
            home = {
              name = "alice@pelle";
              hostname = "pelle";
              username = "alice";
              inherit models search;
            };
          };
        }
      ];
    }).config;

  failed =
    cfg:
    map (assertion: assertion.message) (lib.filter (assertion: !assertion.assertion) cfg.assertions);

  big = {
    host = "gpu";
    server = "big";
  };

  cfg = eval {
    models = [
      big
      {
        host = "pelle";
        server = "small";
      }
    ];
  };
  inherit (cfg.programs.nixvim.plugins.codecompanion) settings;
  lua = name: settings.adapters.http.${name}.__raw;
in
{
  # Policy: the editor chats with each model by its name on the service's vpn, its own host's included, by the name vLLM
  # answers to, and with the first unless told otherwise.
  test_codecompanion_chats_with_the_servers = {
    expr = {
      inherit (cfg.programs.nixvim.plugins.codecompanion) enable;
      adapters = lib.attrNames settings.adapters.http;
      interactions = lib.mapAttrs (_: interaction: interaction.adapter) settings.interactions;
      big = map (needle: lib.hasInfix needle (lua "gpu-big")) [
        ''["url"] = "http://big-0123456.data.example.com"''
        ''["default"] = "example/Big-27B"''
      ];
      small = map (needle: lib.hasInfix needle (lua "pelle-small")) [
        ''["url"] = "http://small-1123456.data.example.com"''
        ''["default"] = "example/Small-8B"''
      ];
      failed = failed cfg;
    };
    expected = {
      enable = true;
      adapters = [
        "gpu-big"
        "opts"
        "pelle-small"
      ];
      interactions = {
        background = "gpu-big";
        chat = "gpu-big";
        cmd = "gpu-big";
        inline = "gpu-big";
      };
      big = [
        true
        true
      ];
      small = [
        true
        true
      ];
      failed = [ ];
    };
  };

  # Policy: without a model that runs, the editor has no CodeCompanion.
  test_codecompanion_is_left_out_without_models = {
    expr =
      map
        (
          models:
          let
            cfg = eval { inherit models; };
          in
          {
            inherit (cfg.programs.nixvim.plugins) codecompanion;
            failed = failed cfg;
          }
        )
        [
          [ ]
          [
            {
              host = "pelle";
              server = "resting";
            }
          ]
        ];
    expected = [
      {
        codecompanion = { };
        failed = [ ];
      }
      {
        codecompanion = { };
        failed = [ ];
      }
    ];
  };

  test_codecompanion_reaches_each_server = {
    expr = failed (eval {
      models = [
        {
          host = "elsewhere";
          server = "big";
        }
      ];
    });
    expected = [
      "home alice@pelle chats with elsewhere's big, but pelle doesn't reach elsewhere on wg1: give one of them an endpoint there."
    ];
  };

  # Policy: the editor searches with the SearXNG it names, on the first vpn its host shares with the home's.
  test_codecompanion_searches_with_searxng =
    let
      searching = eval {
        models = [ big ];
        search = "gpu";
      };
      inherit (searching.programs.nixvim.plugins.codecompanion) settings;
    in
    {
      expr = {
        adapter = settings.interactions.chat.tools.web_search.opts.adapter;
        url = lib.hasInfix ''env = { url = "http://10.0.2.14:12020" }'' settings.adapters.http.searxng.__raw;
        failed = failed searching;
        withoutSearch = cfg.programs.nixvim.plugins.codecompanion.settings.adapters.http ? searxng;
      };
      expected = {
        adapter = "searxng";
        url = true;
        failed = [ ];
        withoutSearch = false;
      };
    };

  test_codecompanion_searches_with_what_it_can_reach = {
    expr =
      map
        (
          search:
          failed (eval {
            models = [ big ];
            inherit search;
          })
        )
        [
          "none"
          "elsewhere"
          "pelle"
        ];
    expected = [
      [
        "home alice@pelle searches with none, which runs no searxng: give none a role with the searxng service, and its settings under [service.searxng.hosts.none]."
      ]
      [
        "home alice@pelle searches with elsewhere, but pelle shares no vpn with elsewhere: add one of elsewhere's vpns to [host.pelle] vpns."
      ]
      [
        "home alice@pelle searches with pelle, whose searxng serves loopback alone: set host = \"::\" under [service.searxng.hosts.pelle]."
      ]
    ];
  };

  test_codecompanion_searches_only_with_a_model = {
    expr = failed (eval {
      models = [ ];
      search = "gpu";
    });
    expected = [
      "home alice@pelle searches with gpu, but chats with no model: name the vLLM servers its editor chats with as models under [host.pelle.home.alice]."
    ];
  };
}
