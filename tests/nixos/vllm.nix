{
  pkgs,
  lib,
  evalNixosModule,
}:
let

  nvidia = pkgs.runCommand "nvidia-x11" {
    outputs = [
      "out"
      "bin"
    ];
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
  # attaches; `onHost` holds the host's own extraArgs and environment.
  server =
    attrs:
    {
      nixpkgs = "stub";
      revision = null;
      servedModelNames = [ ];
      harmony = false;
      host = "127.0.0.1";
      extraArgs = [ ];
      environment = { };
      allowedGPUs = [ 0 ];
      onHost = { };
    }
    // attrs;

  attached = [
    "host"
    "port"
    "allowedGPUs"
    "onHost"
  ];

  evalHost =
    settings:
    evalNixosModule [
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
      }
      {
        _module.args = {
          host = {
            name = "testhost";
            vpns = [ "wg0" ];
            network.wg0 = {
              address = "fd00::9";
              address4 = "10.0.0.9";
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
            vpn.wg0.interface = "wg0";
            store.huggingface.secrets.sopsFile = "/org/enc/store-huggingface.yaml";
            service.vllm = {
              library = lib.mapAttrs (_: server: removeAttrs server attached) settings.servers;
              hosts.testhost = settings // {
                servers = lib.mapAttrs (
                  name: server:
                  {
                    serves = name;
                    extraArgs = [ ];
                    environment = { };
                  }
                  // lib.getAttrs (lib.remove "onHost" attached) server
                  // server.onHost
                ) settings.servers;
              };
            };
          };
        };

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
      inherit report servers;
    };

  eval = evalWith {
    enable = false;
    host = "127.0.0.1";
    port = 12008;
  };

  cfg = eval {
    chat = server {
      port = 8000;
      model = "Qwen/Qwen3-8B";
      revision = commit;
      chatTemplate = template;
      allowedGPUs = [ 1 ];
    };
    local = server {
      nixpkgs = "pin";
      port = 8001;
      model = "${localModel}";
      chatTemplate = template;
    };
  };

  harmonyCfg = eval {
    talk = server {
      port = 8006;
      model = "openai/gpt-oss-20b";
      revision = commit;
      chatTemplate = template;
      harmony = true;
    };
  };

  # Fact: servers reading what can change under them.
  unpinnedCfg = eval {
    branch = server {
      port = 8002;
      model = "Qwen/Qwen3-8B";
      revision = "main";
      chatTemplate = template;
    };
    default = server {
      port = 8003;
      model = "Qwen/Qwen3-8B";
      chatTemplate = template;
    };
    host = server {
      port = 8004;
      model = "/srv/models/local";
      chatTemplate = "/srv/templates/local.jinja";
    };
    overriding = server {
      port = 8005;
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

  servedCfg =
    evalWith
      {
        enable = true;
        host = "::";
        port = 12008;
      }
      {
        chat = server {
          host = "::";
          port = 8000;
          model = "Qwen/Qwen3-8B";
          revision = commit;
          chatTemplate = template;
        };
      };

  cardsCfg = evalHost {
    cudaCapabilities = [ "12.0" ];
    report = {
      enable = false;
      host = "127.0.0.1";
      port = 12008;
    };
    servers.chat = server {
      nixpkgs = "cards";
      port = 8000;
      model = "Qwen/Qwen3-8B";
      revision = commit;
      chatTemplate = template;
    };
  };

  tunedCfg = eval {
    chat = server {
      port = 8000;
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
      port = 8000;
      model = "Qwen/Qwen3-8B";
      revision = commit;
      chatTemplate = template;
    };
  };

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
    expected = "${pinned.vllm}/bin/vllm serve ${localModel} '--host=127.0.0.1' '--port=8001' '--chat-template=${template}'";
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

  # Policy: a server and report for the vpns listen on loopback, which the vpn proxies pass on to, and the container
  # reaches nothing else.
  test_vllm_on_vpns = {
    expr = {
      inherit (servedCfg.o11n) vpnProxies;
      sockets = lib.mapAttrs (_: socket: socket.listenStreams) {
        inherit (servedCfg.systemd.sockets) vllm-chat-vpn vllm-report-vpn;
      };
      ports = servedCfg.networking.firewall.interfaces.wg0.allowedTCPPorts;
      server = lib.hasInfix "'--host=127.0.0.1'" servedCfg.containers.vllm-chat.config.systemd.services.vllm.serviceConfig.ExecStart;
      container = {
        inherit (servedCfg.systemd.services."container@vllm-chat".serviceConfig)
          IPAddressAllow
          IPAddressDeny
          ;
      };
    };
    expected = {
      vpnProxies = {
        vllm-chat = {
          port = 8000;
          to = "127.0.0.1:8000";
        };
        vllm-report = {
          port = 12008;
          to = "127.0.0.1:12008";
        };
      };
      sockets = {
        vllm-chat-vpn = [
          "[fd00::9]:8000"
          "10.0.0.9:8000"
        ];
        vllm-report-vpn = [
          "[fd00::9]:12008"
          "10.0.0.9:12008"
        ];
      };
      ports = [
        8000
        12008
      ];
      server = true;
      container = {
        IPAddressAllow = "localhost";
        IPAddressDeny = "any";
      };
    };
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
      ExecStart = "${vllm}/bin/vllm serve /srv/models/huggingface/models--Qwen--Qwen3-8B/snapshots/${commit} '--host=127.0.0.1' '--port=8000' '--revision=${commit}' '--chat-template=${template}'";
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
