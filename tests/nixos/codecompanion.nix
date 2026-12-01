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
    service.vllm.hosts = {
      gpu.servers.big = {
        model = "example/Big-27B";
        servedModelNames = [
          "sha256:0000"
          "example/Big-27B"
        ];
        host = "::";
        port = 12009;
      };
      pelle.servers.small = {
        model = "example/Small-8B";
        servedModelNames = [ ];
        host = "::";
        port = 12010;
      };
      elsewhere.servers.big = {
        model = "example/Big-27B";
        servedModelNames = [ ];
        host = "::";
        port = 12009;
      };
    };
    vpn = {
      wg0.members = {
        pelle = {
          address = "fd00:0:0:1::13";
          address4 = "10.0.1.13";
        };
      };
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
    models:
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
              inherit models;
            };
          };
        }
      ];
    }).config;

  failed =
    cfg:
    map (assertion: assertion.message) (lib.filter (assertion: !assertion.assertion) cfg.assertions);

  cfg = eval [
    {
      host = "gpu";
      server = "big";
    }
    {
      host = "pelle";
      server = "small";
    }
  ];
  inherit (cfg.programs.nixvim.plugins.codecompanion) settings;
  lua = name: settings.adapters.http.${name}.__raw;
in
{
  # Policy: the editor chats with each model on the first vpn its host shares with the home's, by the name vLLM answers
  # to, and with the first unless told otherwise.
  test_codecompanion_chats_with_the_servers = {
    expr = {
      inherit (cfg.programs.nixvim.plugins.codecompanion) enable;
      adapters = lib.attrNames settings.adapters.http;
      interactions = lib.mapAttrs (_: interaction: interaction.adapter) settings.interactions;
      big = map (needle: lib.hasInfix needle (lua "gpu-big")) [
        ''["url"] = "http://10.0.2.14:12009"''
        ''["default"] = "example/Big-27B"''
      ];
      small = map (needle: lib.hasInfix needle (lua "pelle-small")) [
        ''["url"] = "http://[fd00:0:0:1::13]:12010"''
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

  test_codecompanion_is_left_out_without_models = {
    expr = (eval [ ]).programs.nixvim.plugins.codecompanion;
    expected = { };
  };

  test_codecompanion_shares_a_vpn_with_each_server = {
    expr = failed (eval [
      {
        host = "elsewhere";
        server = "big";
      }
    ]);
    expected = [
      "home alice@pelle chats with elsewhere's big, but pelle shares no vpn with elsewhere: add one of elsewhere's vpns to [host.pelle] vpns."
    ];
  };
}
