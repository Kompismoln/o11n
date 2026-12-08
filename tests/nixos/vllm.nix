{
  pkgs,
  lib,
  evalNixosModuleWith,
}:
let

  nvidia = pkgs.runCommand "nvidia-x11" {
    outputs = [
      "out"
      "bin"
    ];
    version = "595.99.02";
  } "mkdir $out $bin";

  commit = "0123456789abcdef0123456789abcdef01234567";
  localModel = pkgs.runCommand "local-model" { } "mkdir $out";
  template = builtins.toFile "local.jinja" "";

  # Fact: a nixpkgs pin with an empty vLLM, in place of the host's.
  stub = builtins.toFile "nixpkgs-stub.nix" ''
    args:
    (import ${toString pkgs.path} args).extend (final: _: {
      vllm = final.writeShellScriptBin "vllm" "";
    })
  '';

  # Fact: a nixpkgs pin with a vLLM of its own, which the host doesn't have.
  pin = builtins.toFile "nixpkgs-pin.nix" ''
    args:
    (import ${toString pkgs.path} args).extend (final: _: {
      vllm = final.writeShellScriptBin "vllm" "# from the pin";
    })
  '';

  # Fact: a nixpkgs pin whose vLLM names what it's built for, the capabilities of its CUDA libraries and its nccl,
  # and whose nccl names its own package set's.
  cards = builtins.toFile "nixpkgs-cards.nix" ''
    args:
    (import ${toString pkgs.path} args).extend (final: prev: {
      cudaPackages = prev.cudaPackages // {
        nccl = final.writeText "nccl-for-''${final.lib.concatStringsSep "+" prev.cudaPackages.flags.cudaCapabilities}" "";
      };
      vllm = final.callPackage ({ python313Packages }: python313Packages.vllm) { };
      python313Packages = prev.python313Packages.overrideScope (_: _: {
        vllm = final.callPackage (
          { cudaPackages, gpuTargets ? [ ], writeTextFile, lib }:
          writeTextFile {
            name = lib.concatStringsSep "-" [
              "vllm-for"
              (lib.concatStringsSep "+" gpuTargets)
              "with"
              (lib.concatStringsSep "+" cudaPackages.flags.cudaCapabilities)
              "and"
              cudaPackages.nccl.name
            ];
            destination = "/bin/vllm";
            executable = true;
            text = "";
          }
        ) { };
      });
    })
  '';

  # Fact: a nixpkgs pin whose vLLM 0.34.0 requires torch but not quack-kernels, which torch's package set has, with
  # torch-c-dlpack-ext, which vLLM lacks too.
  quack = builtins.toFile "nixpkgs-quack.nix" ''
    args:
    (import ${toString pkgs.path} args).extend (final: _: let
      module = name: pname: final.writeTextDir "lib/python/site-packages/''${name}" "" // { inherit pname; };
      torch = module "torch" "torch" // { inherit pythonModule; };
      quack = module "quack" "quack-kernels";
      dlpack = module "dlpack" "torch-c-dlpack-ext";
      pythonModule = {
        sitePackages = "lib/python/site-packages";
        pkgs = {
          quack-kernels = quack;
          requiredPythonModules = _: [ quack torch dlpack ];
        };
      };
    in {
      vllm = final.writeShellScriptBin "vllm" "" // {
        version = "0.34.0";
        requiredPythonModules = [ torch ];
      };
      quackModules = [ quack dlpack ];
    })
  '';

  # Fact: a server's settings, its entry's and its own on the host, as a library entry of its name that the host
  # attaches; `onHost` holds the host's own extraArgs and environment, and `id` is its entry's.
  server =
    attrs:
    {
      nixpkgs = "stub";
      revision = null;
      files = null;
      servedModelNames = [ ];
      harmony = false;
      extraArgs = [ ];
      environment = { };
      enable = true;
      run = true;
      allowedGPUs = [ 0 ];
      onHost = { };
    }
    // attrs;

  attached = [
    "enable"
    "run"
    "allowedGPUs"
    "onHost"
  ];

  # Fact: as org/services/vllm-library.nix and org/services/vllm.nix derive them, for the vllm service's uid 3002 and
  # id 2, and as org/vpn.nix places a server on wg0, fd00::/64.
  label =
    name: server:
    "${name}-${
      lib.substring 0 7 (
        if lib.hasPrefix "/" server.model then
          builtins.unsafeDiscardStringContext (baseNameOf server.model)
        else
          toString server.revision
      )
    }";
  hex = id: lib.fixedWidthString 4 "0" (lib.toLower (lib.toHexString id));
  loopback = server: "fd00:0:0:ffff:ffff:${hex server.id}:3002:0002";
  onVpn = server: "fd00::fffe:${hex server.id}:3002:0002";

  evalHost =
    settings:
    let
      library = lib.mapAttrs (
        name: server:
        removeAttrs server attached
        // {
          label = label name server;
        }
      ) settings.servers;
    in
    evalNixosModuleWith
      {
        host = {
          name = "testhost";
          vpns = [ "wg0" ];
          network.wg0 = {
            address = "fd00::9";
            address4 = "10.0.0.9";
            fqdn = "testhost.data.example.com";
            principals = {
              service-vllm = {
                address = "fd00::ffff:9:3002:0002";
                fqdn = "vllm-testhost.data.example.com";
              };
            }
            // lib.mapAttrs' (
              name: server:
              lib.nameValuePair "service-vllm-${library.${name}.label}" {
                address = onVpn server;
                fqdn = "${library.${name}.label}.data.example.com";
              }
            ) settings.servers;
          };
        };
        inputs = {
          inherit
            cards
            pin
            quack
            stub
            ;
        };
        org = {
          contact = "admin@example.com";
          vpn.wg0 = {
            interface = "wg0";
            namespace = "data.example.com";
            address = "fd00::/64";
          };
          store.huggingface.secrets.sopsFile = "/org/enc/store-huggingface.yaml";
          service.vllm = {
            handle = "service-vllm";
            vpn = settings.vpn or "wg0";
            principal.bindAddress = "fd00:0:0:ffff::3002:0002";
            inherit library;
            hosts = {
              testhost =
                removeAttrs settings [
                  "vpn"
                  "others"
                ]
                // {
                  servers = lib.mapAttrs (
                    name: server:
                    {
                      serves = name;
                      extraArgs = [ ];
                      environment = { };
                      address = loopback server;
                    }
                    // lib.getAttrs (lib.remove "onHost" attached) server
                    // server.onHost
                  ) settings.servers;
                };
            }
            // settings.others or { };
          };
        };
      }
      [
        ../../nixos/services/vllm.nix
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
          # Duplication: as nixos/preserve.nix declares it, for nixos/nginx.nix.
          options.o11n.preserve.directories = lib.mkOption {
            type = lib.types.listOf lib.types.anything;
            default = [ ];
          };
        }
        {
          users = {
            users = {
              vllm = {
                isSystemUser = true;
                group = "vllm";
                uid = 3002;
                home = "/var/lib/vllm";
              };
              huggingface = {
                isSystemUser = true;
                group = "huggingface";
                uid = 3001;
                home = "/var/lib/huggingface";
              };
            };
            groups = {
              vllm.gid = 3002;
              huggingface = {
                gid = 3001;
                members = [ "vllm" ];
              };
            };
          };

          hardware.nvidia.package = nvidia;
          nixpkgs.config.allowUnfree = true;

          system.stateVersion = lib.trivial.release;
        }
      ];

  evalWith =
    report: servers:
    evalHost {
      cudaCapabilities = null;
      gpus = [ ];
      inherit report servers;
    };

  eval = evalWith { enable = false; };

  cfg = eval {
    chat = server {
      id = 1;
      model = "Qwen/Qwen3-8B";
      revision = commit;
      chatTemplate = template;
      allowedGPUs = [ 1 ];
    };
    local = server {
      nixpkgs = "pin";
      id = 2;
      model = "${localModel}";
      chatTemplate = template;
    };
  };

  harmonyCfg = eval {
    talk = server {
      id = 7;
      model = "openai/gpt-oss-20b";
      revision = commit;
      chatTemplate = template;
      harmony = true;
    };
  };

  # Fact: servers reading what can change under them.
  unpinnedCfg = eval {
    branch = server {
      id = 3;
      model = "Qwen/Qwen3-8B";
      revision = "main";
      chatTemplate = template;
    };
    default = server {
      id = 4;
      model = "Qwen/Qwen3-8B";
      chatTemplate = template;
    };
    host = server {
      id = 5;
      model = "/srv/models/local";
      chatTemplate = "/srv/templates/local.jinja";
    };
    overriding = server {
      id = 6;
      model = "Qwen/Qwen3-8B";
      revision = commit;
      chatTemplate = template;
      extraArgs = [
        "--chat-template=/srv/templates/local.jinja"
        "--trust_request_chat_template"
      ];
      onHost.extraArgs = [ "--chat-template=/srv/templates/host.jinja" ];
    };
  };

  servedCfg = evalWith { enable = true; } {
    chat = server {
      id = 1;
      model = "Qwen/Qwen3-8B";
      revision = commit;
      chatTemplate = template;
    };
  };

  cardsCfg = evalHost {
    cudaCapabilities = [ "12.0" ];
    gpus = [ ];
    report = {
      enable = false;
    };
    servers.chat = server {
      nixpkgs = "cards";
      id = 1;
      model = "Qwen/Qwen3-8B";
      revision = commit;
      chatTemplate = template;
    };
  };

  tunedCfg = eval {
    chat = server {
      id = 1;
      model = "Qwen/Qwen3-8B";
      revision = commit;
      chatTemplate = template;
      extraArgs = [ "--max-num-seqs=4" ];
      environment = {
        A = "entry";
        B = "entry";
      };
      onHost = {
        extraArgs = [ "--max-num-seqs=2" ];
        environment.B = "host";
      };
    };
  };

  quackCfg = eval {
    chat = server {
      nixpkgs = "quack";
      id = 1;
      model = "Qwen/Qwen3-8B";
      revision = commit;
      chatTemplate = template;
    };
  };

  latentCfg = evalWith { enable = true; } {
    chat = server {
      id = 1;
      model = "Qwen/Qwen3-8B";
      revision = commit;
      chatTemplate = template;
    };
    resting = server {
      id = 2;
      model = "Qwen/Qwen3-14B";
      revision = commit;
      chatTemplate = template;
      run = false;
    };
    off = server {
      id = 3;
      model = "Qwen/Qwen3-32B";
      revision = commit;
      chatTemplate = template;
      enable = false;
    };
  };
  latentReport =
    (lib.findFirst (p: lib.getName p == "vllm-report") null latentCfg.environment.systemPackages)
    .report;

  long = lib.concatStrings (lib.replicate 60 "a");

  # Fact: a server whose entry's name isn't a DNS label, one whose model's weights another host's server serves, as
  # one that isn't enabled doesn't, and one whose name is too long.
  badCfg = evalHost {
    cudaCapabilities = null;
    gpus = [ ];
    report.enable = false;
    servers = {
      Chat = server {
        id = 1;
        model = "Qwen/Qwen3-8B";
        revision = "1123456789abcdef0123456789abcdef01234567";
        chatTemplate = template;
      };
      twin = server {
        id = 2;
        model = "Qwen/Qwen3-8B";
        revision = commit;
        chatTemplate = template;
      };
      ${long} = server {
        id = 3;
        model = "Qwen/Qwen3-14B";
        revision = commit;
        chatTemplate = template;
      };
    };
    others = {
      other.servers.chat = {
        serves = "twin";
        enable = true;
      };
      third.servers.chat = {
        serves = "twin";
        enable = false;
      };
    };
  };

  offVpnCfg = evalHost {
    vpn = "wg1";
    cudaCapabilities = null;
    gpus = [ ];
    report.enable = true;
    servers = { };
  };

  digests = import ../../lib/engine-digest.nix { inherit lib; };

  card = {
    name = "NVIDIA GeForce RTX 5090";
    memoryMiB = 32607;
    computeCapability = "12.0";
  };

  # Fact: servers on a host that declares its card, of an entry with its model's files and one without, and one that
  # runs on a card it doesn't declare.
  engineCfg = evalHost {
    cudaCapabilities = null;
    gpus = [ card ];
    report.enable = true;
    servers = {
      chat = server {
        id = 1;
        model = "Qwen/Qwen3-8B";
        revision = commit;
        chatTemplate = template;
        files."config.json" = "0000000000000000000000000000000000000000000000000000000000000000";
        servedModelNames = [ "chat" ];
        extraArgs = [ "--max-num-seqs=4" ];
        environment.A = "entry";
      };
      unnamed = server {
        id = 2;
        model = "Qwen/Qwen3-14B";
        revision = commit;
        chatTemplate = template;
        files."config.json" = "1111111111111111111111111111111111111111111111111111111111111111";
      };
      unpinned = server {
        id = 3;
        model = "Qwen/Qwen3-32B";
        revision = commit;
        chatTemplate = template;
      };
      elsewhere = server {
        id = 4;
        model = "Qwen/Qwen3-4B";
        revision = commit;
        chatTemplate = template;
        allowedGPUs = [ 1 ];
      };
    };
  };
  engineReport =
    (lib.findFirst (p: lib.getName p == "vllm-report") null engineCfg.environment.systemPackages)
    .report;

  # Duplication: as chatddx's import reads a report into an engine (chatddx-administration/chatddx,
  # src/chatddx/importers/o11n.py, `imported`).
  imported =
    name: files:
    let
      reported = engineReport.servers.${name};
    in
    digests.engine {
      hardware = card // {
        gpu = card.name;
        driver = "595.99.02";
      };
      runtime = {
        closure = reported.runtime;
        inherit (reported.package) version;
      };
      model = digests.model {
        repo = reported.model;
        inherit (reported) revision;
        inherit files;
      };
      chatTemplate = builtins.hashFile "sha256" reported.chat_template;
      argv = reported.extra_args;
      env = removeAttrs reported.environment [
        "CUDA_HOME"
        "CUDA_VISIBLE_DEVICES"
        "HF_HOME"
        "HF_HUB_CACHE"
        "HF_HUB_OFFLINE"
        "TIKTOKEN_ENCODINGS_BASE"
        "GLOO_SOCKET_IFNAME"
        "NCCL_SOCKET_IFNAME"
        "VLLM_HOST_IP"
      ];
    };

  world = builtins.fromTOML (builtins.readFile ./vllm-engines/engines.toml);
  endpoints = (builtins.fromTOML (builtins.readFile ./vllm-engines/endpoints.toml)).endpoint;

  pinned = import pin { inherit (pkgs.stdenv.hostPlatform) system; };
  inherit (import stub { inherit (pkgs.stdenv.hostPlatform) system; }) vllm;
  chat = cfg.containers.vllm-chat;
  local = cfg.containers.vllm-local;
  talk = harmonyCfg.containers.vllm-talk;
in
{

  test_vllm_runs_in_containers = {
    expr = lib.filter (lib.hasInfix "vllm") (lib.attrNames cfg.systemd.services);
    expected = [
      "container@vllm-chat"
      "container@vllm-local"
      "vllm-download-chat"
    ];
  };

  test_vllm_from_container_nixpkgs = {
    expr = local.config.systemd.services.vllm.serviceConfig.ExecStart;
    expected = "${pinned.vllm}/bin/vllm serve ${localModel} '--host=${loopback { id = 2; }}' '--port=8000' '--chat-template=${template}'";
  };

  test_vllm_model_inputs_pinned = {
    expr = map (assertion: assertion.message) (
      lib.filter (
        assertion: !assertion.assertion && lib.hasPrefix "service.vllm." assertion.message
      ) unpinnedCfg.assertions
    );
    expected = [
      "service.vllm.library.branch.revision must be a commit hash: a branch or tag moves when the Hugging Face cache is updated."
      "service.vllm.library.default.revision must be a commit hash: a branch or tag moves when the Hugging Face cache is updated."
      "service.vllm.library.host.model must be a Hugging Face model ID or a path in the Nix store, not a path on the host."
      "service.vllm.library.host.chatTemplate must be in the Nix store, not a file on the host."
      "service.vllm.hosts.testhost.servers.overriding.extraArgs must not set --chat-template: set service.vllm.library.overriding.chatTemplate, which the report covers."
      "service.vllm.library.overriding.extraArgs must not set --chat-template: set service.vllm.library.overriding.chatTemplate, which the report covers."
      "service.vllm.library.overriding.extraArgs must not set --trust-request-chat-template: it lets a request replace the chat template."
    ];
  };

  # Policy: a host's own arguments for a server follow its entry's, and its own environment goes over its entry's.
  test_vllm_host_settings_after_entry = {
    expr = {
      argv = lib.hasSuffix "'--revision=${commit}' '--chat-template=${template}' '--max-num-seqs=4' '--max-num-seqs=2'" tunedCfg.containers.vllm-chat.config.systemd.services.vllm.serviceConfig.ExecStart;
      inherit (tunedCfg.containers.vllm-chat.config.systemd.services.vllm.environment) A B;
    };
    expected = {
      argv = true;
      A = "entry";
      B = "host";
    };
  };

  test_vllm_container_home = {
    expr = {
      mount = chat.bindMounts."/var/lib/vllm";
      rules = lib.filter (lib.hasPrefix "d '/var/lib/vllm/") cfg.systemd.tmpfiles.rules;
    };
    expected = {
      mount = {
        mountPoint = "/var/lib/vllm";
        hostPath = "/var/lib/vllm/vllm-chat";
        isReadOnly = false;
      };
      rules = [
        "d '/var/lib/vllm/vllm-chat' 0750 vllm vllm - -"
        "d '/var/lib/vllm/vllm-local' 0750 vllm vllm - -"
      ];
    };
  };

  test_vllm_container_diagnostics = {
    expr = {
      nvidia = lib.filter (p: lib.getName p == "nvidia-x11") chat.config.environment.systemPackages;
      nixPath = local.config.nix.nixPath;
    };
    expected = {
      nvidia = [ nvidia.bin ];
      nixPath = [ "nixpkgs=${pin}" ];
    };
  };

  test_vllm_container_devices = {
    expr = map (device: device.node) chat.allowedDevices;
    expected = [
      "/dev/nvidiactl"
      "/dev/nvidia-uvm"
      "/dev/nvidia-uvm-tools"
      "/dev/nvidia-modeset"
      "/dev/nvidia1"
    ];
  };

  test_vllm_container_bind_mounts = {
    expr = lib.mapAttrs (_: mount: mount.isReadOnly) local.bindMounts;
    expected = {
      "/dev/nvidiactl" = false;
      "/dev/nvidia-uvm" = false;
      "/dev/nvidia-uvm-tools" = false;
      "/dev/nvidia-modeset" = false;
      "/dev/nvidia0" = false;
      "/run/opengl-driver" = true;
      "/srv/models/huggingface" = true;
      "/var/lib/vllm" = false;
    };
  };

  test_vllm_container_user = {
    expr = {
      inherit (chat.config.users.users.vllm)
        uid
        group
        home
        extraGroups
        ;
      gids = lib.mapAttrs (_: group: group.gid) {
        inherit (chat.config.users.groups) vllm huggingface;
      };
    };
    expected = {
      uid = 3002;
      group = "vllm";
      home = "/var/lib/vllm";
      extraGroups = [ "huggingface" ];
      gids = {
        vllm = 3002;
        huggingface = 3001;
      };
    };
  };

  # Policy: a server and the report listen on loopback, each at an address of its own, which nginx hands what reaches
  # its own address on the vpn to, from that address, to the vpn alone, and the container reaches nothing else.
  test_vllm_on_vpn = {
    expr = {
      vhosts =
        lib.mapAttrs
          (_: vhost: {
            inherit (vhost) serverAliases;
            listen = map (listen: "${listen.addr}:${toString listen.port}") vhost.listen;
            inherit (vhost.locations."/") proxyPass extraConfig;
          })
          (
            removeAttrs servedCfg.services.nginx.virtualHosts [
              "_"
              "testhost.data.example.com"
            ]
          );
      server = lib.hasInfix "'--host=${loopback { id = 1; }}' '--port=8000'" servedCfg.containers.vllm-chat.config.systemd.services.vllm.serviceConfig.ExecStart;
      report = lib.hasSuffix "'--listen=fd00:0:0:ffff::3002:0002' '--port=8000'" servedCfg.systemd.services.vllm-report.serviceConfig.ExecStart;
      container = {
        inherit (servedCfg.systemd.services."container@vllm-chat".serviceConfig)
          IPAddressAllow
          IPAddressDeny
          ;
      };
    };
    expected =
      let
        location = to: {
          proxyPass = "http://[${to}]:8000";
          extraConfig = ''
            proxy_bind ${to};
            proxy_buffering off;
            proxy_read_timeout 600s;
            client_max_body_size 0;
            allow fd00::/64;
            deny all;
          '';
        };
      in
      {
        vhosts = {
          "chat-0123456.data.example.com" = {
            serverAliases = [ "chat.data.example.com" ];
            listen = [ "[fd00::fffe:0001:3002:0002]:80" ];
          }
          // location (loopback {
            id = 1;
          });
          "vllm-testhost.data.example.com" = {
            serverAliases = [ ];
            listen = [ "[fd00::ffff:9:3002:0002]:80" ];
          }
          // location "fd00:0:0:ffff::3002:0002";
        };
        server = true;
        report = true;
        container = {
          IPAddressAllow = [
            "localhost"
            "${loopback { id = 1; }}/128"
          ];
          IPAddressDeny = "any";
        };
      };
  };

  # Policy: a server that isn't enabled isn't on the host at all, and one that doesn't run is built, downloaded and
  # reported, but has no container and nothing on the vpn.
  test_vllm_enable_and_run = {
    expr = {
      services = lib.filter (lib.hasInfix "vllm") (lib.attrNames latentCfg.systemd.services);
      vhosts = lib.attrNames latentCfg.services.nginx.virtualHosts;
      containers = lib.attrNames latentCfg.containers;
      onSuccess = latentCfg.systemd.services.vllm-download-resting.onSuccess;
      reported = lib.mapAttrs (_: server: {
        inherit (server) run url label;
      }) latentReport.servers;
    };
    expected = {
      services = [
        "container@vllm-chat"
        "vllm-download-chat"
        "vllm-download-resting"
        "vllm-report"
      ];
      vhosts = [
        "_"
        "chat-0123456.data.example.com"
        "testhost.data.example.com"
        "vllm-testhost.data.example.com"
      ];
      containers = [ "vllm-chat" ];
      onSuccess = [ ];
      reported = {
        chat = {
          run = true;
          url = "http://chat-0123456.data.example.com";
          label = "chat-0123456";
        };
        resting = {
          run = false;
          url = "http://resting-0123456.data.example.com";
          label = "resting-0123456";
        };
      };
    };
  };

  # Policy: the digest of each engine chatddx imported, from what it pinned, is the one chatddx gave it.
  test_vllm_engine_digest = {
    expr = lib.mapAttrs (
      _: engine:
      let
        model = world.local_model.${engine.model};
      in
      digests.engine {
        hardware = {
          inherit (engine.hardware) gpu driver;
          computeCapability = lib.concatMapStringsSep "." toString engine.hardware.compute_capability;
          memoryMiB = engine.hardware.vram_mib;
        };
        inherit (engine) runtime;
        model = digests.model {
          inherit (model) repo revision;
          files = lib.listToAttrs (map (file: lib.nameValuePair file.path file.sha256) model.files);
        };
        chatTemplate = engine.chat_template;
        argv = engine.argv or [ ];
        env = engine.env or { };
      }
    ) world.local_engine;
    expected = lib.mapAttrs (_: endpoint: endpoint.engine) endpoints;
  };

  # Policy: a server whose engine the org pins answers to it first, as chatddx's import of its report has it, then to
  # its entry's names, or its model when the entry has none; one without its model's files answers as it did.
  test_vllm_engine_served_names = {
    expr = lib.mapAttrs (_: server: server.served_model_names) (
      removeAttrs engineReport.servers [ "elsewhere" ]
    );
    expected = {
      chat = [
        (imported "chat" {
          "config.json" = "0000000000000000000000000000000000000000000000000000000000000000";
        })
        "chat"
      ];
      unnamed = [
        (imported "unnamed" {
          "config.json" = "1111111111111111111111111111111111111111111111111111111111111111";
        })
        "Qwen/Qwen3-14B"
      ];
      unpinned = [ ];
    };
  };

  test_vllm_engine_argv = {
    expr = lib.take 3 (lib.drop 7 engineReport.servers.chat.argv);
    expected = [
      "--served-model-name"
      (imported "chat" {
        "config.json" = "0000000000000000000000000000000000000000000000000000000000000000";
      })
      "chat"
    ];
  };

  test_vllm_engine_undeclared_card = {
    expr = map (assertion: assertion.message) (
      lib.filter (
        assertion: !assertion.assertion && lib.hasPrefix "service.vllm" assertion.message
      ) engineCfg.assertions
    );
    expected = [
      "service.vllm.hosts.testhost.servers.elsewhere runs on GPUs 1, which service.vllm.hosts.testhost.gpus doesn't all declare: declare each, or allow only those it does."
    ];
  };

  test_vllm_assertions = {
    expr = map (assertion: assertion.message) (
      lib.filter (assertion: !assertion.assertion && lib.hasPrefix "service.vllm" assertion.message) (
        badCfg.assertions ++ offVpnCfg.assertions
      )
    );
    expected = [
      "service.vllm.library.Chat is named on the vpn, as its name and Chat-1123456, which takes lowercase letters, digits and inner hyphens alone: rename it."
      "service.vllm.library.${long} is named on the vpn as ${long}-0123456, longer than the 63 characters of a DNS label: give it a shorter name."
      "service.vllm.hosts.testhost.servers.twin serves Qwen/Qwen3-8B at ${commit}, as service.vllm.hosts.other.servers.chat does, which an importer of the reports refuses: set enable = false on all but one."
      "service.vllm serves on wg1, which testhost isn't on: add it to [host.testhost] vpns."
    ];
  };

  # Policy: a Harmony server reads tiktoken's encodings from the store, as it can't download them, and another has none.
  test_vllm_tiktoken_encodings = {
    expr = {
      harmony = lib.hasSuffix "-tiktoken-encodings" talk.config.systemd.services.vllm.environment.TIKTOKEN_ENCODINGS_BASE;
      other = chat.config.systemd.services.vllm.environment ? TIKTOKEN_ENCODINGS_BASE;
    };
    expected = {
      harmony = true;
      other = false;
    };
  };

  # Policy: vLLM's kernels for the host's cards alone, but nccl as for nixpkgs' own capabilities.
  test_vllm_for_cards = {
    expr = lib.substring 33 (-1) (
      lib.head (
        lib.splitString "/" (
          lib.removePrefix "${builtins.storeDir}/" cardsCfg.containers.vllm-chat.config.systemd.services.vllm.serviceConfig.ExecStart
        )
      )
    );
    expected =
      let
        capabilities =
          lib.concatStringsSep "+"
            (import pkgs.path { inherit (pkgs.stdenv.hostPlatform) system; })
            .cudaPackages.flags.cudaCapabilities;
      in
      "vllm-for-12.0-with-12.0-and-nccl-for-${capabilities}";
  };

  # Policy: FlashInfer's JIT links from the lib and lib/stubs of whatever CUDA_HOME it reads, as ninja expands them.
  test_vllm_flashinfer_ldflags = {
    expr = chat.config.systemd.services.vllm.environment.FLASHINFER_EXTRA_LDFLAGS;
    expected = "-L$cuda_home/lib -L$cuda_home/lib/stubs";
  };

  test_vllm_container_service = {
    expr = {
      inherit (chat.config.systemd.services.vllm.serviceConfig) User ExecStart;
    };
    expected = {
      User = "vllm";
      ExecStart = "${vllm}/bin/vllm serve /srv/models/huggingface/models--Qwen--Qwen3-8B/snapshots/${commit} '--host=${loopback { id = 1; }}' '--port=8000' '--revision=${commit}' '--chat-template=${template}'";
    };
  };

  # Policy: a Hub model's commit is downloaded by a unit of its own, which a switch doesn't wait for, and the server's
  # container waits for its mark; a model in the store has neither.
  test_vllm_download = {
    expr =
      let
        download = cfg.systemd.services.vllm-download-chat;
      in
      {
        inherit (download) wantedBy onSuccess;
        inherit (download.serviceConfig) Type User;
        inherit (download.environment) HF_TOKEN_PATH;
        inherit (download.unitConfig) ConditionPathExists;
        downloads = lib.all (part: lib.hasInfix part download.script) [
          "/bin/hf download Qwen/Qwen3-8B"
          "--revision ${commit}"
        ];
        chat = cfg.systemd.services."container@vllm-chat".unitConfig.ConditionPathExists;
        local = cfg.systemd.services."container@vllm-local".unitConfig ? ConditionPathExists;
        localDownload = cfg.systemd.services ? vllm-download-local;
        marks = lib.elem "d '/srv/models/downloaded' 0750 huggingface huggingface - -" cfg.systemd.tmpfiles.rules;
      };
    expected = {
      wantedBy = [ "multi-user.target" ];
      onSuccess = [ "container@vllm-chat.service" ];
      Type = "exec";
      User = "huggingface";
      HF_TOKEN_PATH = "/run/secrets/huggingface/hf-token";
      ConditionPathExists = "!/srv/models/downloaded/models--Qwen--Qwen3-8B/${commit}";
      downloads = true;
      chat = "/srv/models/downloaded/models--Qwen--Qwen3-8B/${commit}";
      local = false;
      localDownload = false;
      marks = true;
    };
  };

  # Policy: a vLLM 0.34.0 without quack-kernels gets it, and what of its own vLLM lacks, on the server's PYTHONPATH,
  # and a vLLM that isn't has none.
  test_vllm_quack = {
    expr = {
      quack = quackCfg.containers.vllm-chat.config.systemd.services.vllm.environment.PYTHONPATH;
      stub = chat.config.systemd.services.vllm.environment ? PYTHONPATH;
    };
    expected = {
      quack =
        lib.concatMapStringsSep ":" (module: "${module}/lib/python/site-packages")
          (import quack { inherit (pkgs.stdenv.hostPlatform) system; }).quackModules;
      stub = false;
    };
  };

  # Policy: the server's PATH has a shell, for the build commands FlashInfer's JIT runs through ninja.
  test_vllm_sh_on_path = {
    expr = lib.any (
      package: package == (import stub { inherit (pkgs.stdenv.hostPlatform) system; }).bash
    ) chat.config.systemd.services.vllm.path;
    expected = true;
  };

}
