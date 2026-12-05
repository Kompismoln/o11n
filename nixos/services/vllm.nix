{
  config,
  host,
  inputs,
  lib,
  org,
  pkgs,
  ...
}:

let
  settings =
    org.service.vllm.hosts.${host.name} or {
      cudaCapabilities = null;
      report = {
        enable = false;
        host = "127.0.0.1";
        port = 12008;
      };
      servers = { };
    };

  cfg = {
    user = "vllm";
    inherit (settings) report;
    servers = lib.mapAttrs (
      name: attached:
      let
        entry = org.service.vllm.library.${attached.serves};
        server =
          entry
          // attached
          // {
            extraArgs = entry.extraArgs ++ attached.extraArgs;
            environment = entry.environment // attached.environment;
          };
        nixpkgs = if server.nixpkgs == null then pkgs.path else inputs.${server.nixpkgs};
        importWith =
          config:
          import nixpkgs {
            inherit (pkgs.stdenv.hostPlatform) system;
            inherit (hostConfig.nixpkgs) overlays;
            config = hostConfig.nixpkgs.config // config;
          };
        serverPkgs = importWith { };

        # Policy: vLLM's kernels, and FlashInfer's ahead-of-time ones, for the host's cards alone, from the CUDA
        # libraries of a nixpkgs with their capabilities alone, but its nccl, as cache.nixos-cuda.org has it for
        # nixpkgs' own; the nixpkgs config's cudaCapabilities would rebuild torch.
        forCards =
          capabilities:
          let
            cardPkgs = importWith { cudaCapabilities = capabilities; };
          in
          serverPkgs.vllm.override (
            args:
            let
              # Fact: nixpkgs' vllm takes python313Packages, and NixOS/nixpkgs#572573's python3Packages.
              python = if args ? python3Packages then "python3Packages" else "python313Packages";
            in
            {
              ${python} = args.${python}.overrideScope (
                _: pyPrev:
                {
                  vllm = pyPrev.vllm.override {
                    cudaPackages = cardPkgs.cudaPackages // {
                      inherit (serverPkgs.cudaPackages) nccl;
                    };
                    gpuTargets = capabilities;
                  };
                }
                // lib.optionalAttrs (pyPrev ? flashinfer-jit-cache) {
                  flashinfer-jit-cache = pyPrev.flashinfer-jit-cache.override { cudaCapabilities = capabilities; };
                }
              );
            }
          );
      in
      server
      // {
        inherit name nixpkgs;
        argSources = {
          "service.vllm.library.${attached.serves}" = entry.extraArgs;
          "service.vllm.hosts.${host.name}.servers.${name}" = attached.extraArgs;
        };
        pkgs = serverPkgs;
        package =
          if settings.cudaCapabilities == null then serverPkgs.vllm else forCards settings.cudaCapabilities;
      }
    ) settings.servers;
  };
  hostConfig = config;

  # Dependency: nixos/huggingface.nix keeps the cache there.
  huggingface = {
    inherit (config.users.users.huggingface) home;
    repo = "/srv/models/huggingface";
  };

  # Policy: a mark a download leaves once all of a model's commit is in the cache, beside the cache rather than in it,
  # where hf would take it for a repository.
  downloaded = "/srv/models/downloaded";

  cacheName = model: "models--${builtins.replaceStrings [ "/" ] [ "--" ] model}";

  # Accommodating for openai-harmony, which a Harmony server's chat goes through: unless TIKTOKEN_ENCODINGS_BASE names a
  # directory of them, it downloads tiktoken's encodings, which a container that reaches loopback alone can't. The
  # hashes are tiktoken's own (tiktoken_ext/openai_public.py), which harmony checks the files against. Only a Harmony
  # server has them, so they don't move another's runtime.
  tiktokenEncodings =
    serverPkgs:
    serverPkgs.linkFarm "tiktoken-encodings" (
      lib.mapAttrsToList
        (name: sha256: {
          name = "${name}.tiktoken";
          path = serverPkgs.fetchurl {
            url = "https://openaipublic.blob.core.windows.net/encodings/${name}.tiktoken";
            inherit sha256;
          };
        })
        {
          cl100k_base = "223921b76ee99bde995b7ff738513eef100fb51d18c93597a113bcffe865b2a7";
          o200k_base = "446a9538cb6c348e3516120d7c08b09f57c36495e2acfffe59a5bf8b0cfb1a2d";
        }
    );

  # Accommodating for nixpkgs' ninja, which FlashInfer compiles a kernel it has no ahead-of-time build of with at
  # runtime: it runs its commands with the `sh` of PATH rather than /bin/sh.
  servicePath = serverPkgs: [
    serverPkgs.bash
    serverPkgs.which
    serverPkgs.gcc
    serverPkgs.cudaPackages.cudatoolkit
  ];

  hostUser = config.users.users.${cfg.user};
  hasHome = hostUser.home != "/var/empty";

  serverHome =
    server: config.o11n.preserve.onStorage "${hostUser.home}/${servers.${server}.container}";

  isLocal = lib.hasPrefix "/";
  inStore = lib.hasPrefix "${builtins.storeDir}/";
  isCommit = revision: revision != null && builtins.match "[0-9a-f]{40}" revision != null;

  # Accommodating for huggingface_hub, which refuses a snapshot that lacks any file of its commit, even one vLLM
  # never reads: offline, vLLM resolves a model ID with it, so it's given the ID's snapshot in the cache instead.
  modelPath =
    serverCfg:
    if isLocal serverCfg.model then
      serverCfg.model
    else
      "${huggingface.repo}/${cacheName serverCfg.model}/snapshots/${toString serverCfg.revision}";

  # Accommodating for vLLM 0.34.0, whose kernel warmup imports quack, for MiniMax-M3's kernels, on CUDA whatever the
  # model, where nixpkgs' vLLM leaves quack-kernels out: the server's Python gets it, and what of its own it needs that
  # vLLM lacks, from torch's package set, which vLLM's is, rather than with a rebuild of vLLM.
  missingPython =
    serverCfg:
    let
      modules = serverCfg.package.requiredPythonModules or [ ];
      torch = lib.findFirst (module: (module.pname or "") == "torch") null modules;
      python = torch.pythonModule.pkgs;
    in
    if
      lib.versionAtLeast (lib.getVersion serverCfg.package) "0.34"
      && torch != null
      && python ? quack-kernels
      && !lib.any (module: (module.pname or "") == "quack-kernels") modules
    then
      {
        inherit (torch.pythonModule) sitePackages;
        modules = lib.filter (module: !lib.elem module modules) (
          python.requiredPythonModules [ python.quack-kernels ]
        );
      }
    else
      null;

  # Fact: the options a server's extraArgs set, as vLLM reads them: `--a_b=c` sets `--a-b`.
  extraOptions = map (
    arg: lib.head (lib.splitString "=" (builtins.replaceStrings [ "_" ] [ "-" ] arg))
  );

  hostGroups = lib.unique (
    [ hostUser.group ]
    ++ hostUser.extraGroups
    ++ lib.attrNames (lib.filterAttrs (_: group: lib.elem cfg.user group.members) config.users.groups)
  );

  servers = lib.mapAttrs (_: serverCfg: rec {
    container = "vllm-${serverCfg.name}";

    download =
      if isLocal serverCfg.model then
        null
      else
        {
          unit = "vllm-download-${serverCfg.name}";
          mark = "${downloaded}/${cacheName serverCfg.model}/${toString serverCfg.revision}";
        };

    encodings = lib.optional serverCfg.harmony (tiktokenEncodings serverCfg.pkgs);

    python = missingPython serverCfg;

    argv = [
      (lib.getExe' serverCfg.package "vllm")
      "serve"
      (modelPath serverCfg)
      "--host=${bound serverCfg.host}"
      "--port=${toString serverCfg.port}"
    ]
    ++ lib.optional (serverCfg.revision != null) "--revision=${serverCfg.revision}"
    ++ [ "--chat-template=${serverCfg.chatTemplate}" ]
    ++ lib.optionals (serverCfg.servedModelNames != [ ]) (
      [ "--served-model-name" ] ++ serverCfg.servedModelNames
    )
    ++ serverCfg.extraArgs;

    environment = {
      HF_HOME = huggingface.home;
      HF_HUB_CACHE = huggingface.repo;
      HF_HUB_OFFLINE = "1";
      # Dependency: the container reaches loopback alone (systemd.services."container@vllm-<server>"), so vLLM, torch and
      # NCCL find each other there, rather than at an address of the host's.
      VLLM_HOST_IP = "127.0.0.1";
      NCCL_SOCKET_IFNAME = "lo";
      GLOO_SOCKET_IFNAME = "lo";
      CUDA_VISIBLE_DEVICES = lib.concatMapStringsSep "," toString serverCfg.allowedGPUs;
      CUDA_HOME = "${serverCfg.pkgs.cudaPackages.cudatoolkit}";
      VLLM_USE_FLASHINFER_SAMPLER = "0";
      # Accommodating for FlashInfer's JIT, which links with -L$cuda_home/lib64 and lib64/stubs, where nixpkgs'
      # cudatoolkit has lib and lib/stubs alone; $cuda_home is a variable of the ninja file it writes, the CUDA_HOME it
      # reads, which vLLM's wrapper may set over this one.
      FLASHINFER_EXTRA_LDFLAGS = "-L$cuda_home/lib -L$cuda_home/lib/stubs";
    }
    // lib.optionalAttrs (encodings != [ ]) { TIKTOKEN_ENCODINGS_BASE = "${lib.head encodings}"; }
    // lib.optionalAttrs (python != null) {
      PYTHONPATH = lib.makeSearchPath python.sitePackages python.modules;
    }
    // serverCfg.environment;

    # Policy: everything the server runs from the store: its path changes when any of it does,
    # and `nix-store -qR` on it gives the whole runtime closure. Built from the container's
    # package set under one name, so servers running the same packages share it, and the
    # host's nixpkgs or a server's name don't move it.
    runtime = serverCfg.pkgs.writeTextFile {
      name = "vllm-runtime";
      text = lib.concatMapStrings (p: "${p}\n") (
        [ serverCfg.package ] ++ encodings ++ (python.modules or [ ]) ++ servicePath serverCfg.pkgs
      );
    };

    devices = [
      "/dev/nvidiactl"
      "/dev/nvidia-uvm"
      "/dev/nvidia-uvm-tools"
      "/dev/nvidia-modeset"
    ]
    ++ map (i: "/dev/nvidia${toString i}") serverCfg.allowedGPUs;

    readOnlyPaths = [
      "/run/opengl-driver"
      huggingface.repo
    ];
  }) cfg.servers;

  reportConfig = pkgs.writeText "vllm-report.json" (
    builtins.toJSON {
      hostname = config.networking.hostName;
      hub_cache = huggingface.repo;
      servers = lib.mapAttrs (server: serverCfg: {
        unit = "container@${servers.${server}.container}.service";
        service = "vllm.service";
        package = {
          name = lib.getName serverCfg.package;
          version = lib.getVersion serverCfg.package;
          path = "${serverCfg.package}";
        };
        runtime = "${servers.${server}.runtime}";
        inherit (servers.${server}) argv environment;
        host = bound serverCfg.host;
        inherit (serverCfg)
          serves
          port
          model
          revision
          ;
        chat_template = "${serverCfg.chatTemplate}";
        served_model_names = serverCfg.servedModelNames;
        extra_args = serverCfg.extraArgs;
        gpus = serverCfg.allowedGPUs;
      }) cfg.servers;
    }
  );

  vllmReport =
    let
      script = pkgs.writers.writePython3Bin "vllm-report" {
        flakeIgnore = [
          "E203"
          "E501"
        ];
      } (builtins.readFile ./vllm-report.py);
    in
    pkgs.writeShellScriptBin "vllm-report" ''
      exec ${lib.getExe script} \
        --config ${reportConfig} \
        --nvidia-smi ${lib.getExe' config.hardware.nvidia.package.bin "nvidia-smi"} \
        --systemctl ${lib.getExe' config.systemd.package "systemctl"} \
        "$@"
    '';
  loopback =
    address:
    lib.elem address [
      "127.0.0.1"
      "::1"
      "localhost"
    ];

  bound = address: if loopback address then address else "127.0.0.1";
  proxy =
    name: address: port:
    lib.optionalAttrs (!loopback address) {
      ${name} = {
        inherit port;
        to = "127.0.0.1:${toString port}";
      };
    };
in
{
  imports = [
    ../huggingface.nix
    ../preserve-paths.nix
    ../org/vpn-proxy.nix
  ];

  config = {
    o11n.vpnProxies = lib.mkMerge (
      lib.mapAttrsToList (
        server: serverCfg: proxy servers.${server}.container serverCfg.host serverCfg.port
      ) cfg.servers
      ++ lib.optional cfg.report.enable (proxy "vllm-report" cfg.report.host cfg.report.port)
    );

    assertions = lib.concatLists (
      lib.mapAttrsToList (
        _: serverCfg:
        let
          entry = "service.vllm.library.${serverCfg.serves}";
        in
        [
          {
            assertion = isLocal serverCfg.model -> inStore serverCfg.model;
            message = "${entry}.model must be a Hugging Face model ID or a path in the Nix store, not a path on the host.";
          }
          {
            assertion = !isLocal serverCfg.model -> isCommit serverCfg.revision;
            message = "${entry}.revision must be a commit hash: a branch or tag moves when the Hugging Face cache is updated.";
          }
          {
            assertion = inStore "${serverCfg.chatTemplate}";
            message = "${entry}.chatTemplate must be in the Nix store, not a file on the host.";
          }
        ]
        ++ lib.concatLists (
          lib.mapAttrsToList (source: args: [
            {
              assertion = !lib.elem "--chat-template" (extraOptions args);
              message = "${source}.extraArgs must not set --chat-template: set ${entry}.chatTemplate, which the report covers.";
            }
            {
              assertion = !lib.elem "--trust-request-chat-template" (extraOptions args);
              message = "${source}.extraArgs must not set --trust-request-chat-template: it lets a request replace the chat template.";
            }
          ]) serverCfg.argSources
        )
      ) cfg.servers
    );

    systemd.tmpfiles.rules =
      lib.optionals hasHome (
        lib.mapAttrsToList (
          server: _: "d '${serverHome server}' 0750 ${cfg.user} ${hostUser.group} - -"
        ) cfg.servers
      )
      ++ lib.optional (lib.any (server: server.download != null) (
        lib.attrValues servers
      )) "d '${downloaded}' 0750 huggingface huggingface - -";

    environment.systemPackages = [ vllmReport ];

    systemd.services =
      lib.mapAttrs' (
        server: _:
        lib.nameValuePair "container@${servers.${server}.container}" {
          # Policy: the container talks over loopback alone, so what vLLM listens on besides its server, as its engine's
          # store on a port of its choosing and every address, no one else reaches.
          serviceConfig = {
            TimeoutStopSec = 10;
            KillMode = "mixed";
            IPAddressAllow = "localhost";
            IPAddressDeny = "any";
          };
          # Policy: a server whose model isn't all in the cache yet is skipped, and its download starts it once it is.
          unitConfig = lib.optionalAttrs (servers.${server}.download != null) {
            ConditionPathExists = servers.${server}.download.mark;
          };
        }
      ) cfg.servers
      // lib.concatMapAttrs (
        server: serverCfg:
        let
          inherit (servers.${server}) download;
        in
        lib.optionalAttrs (download != null) {
          ${download.unit} = {
            description = "Download of vLLM-${server}'s model";
            wants = [ "network-online.target" ];
            after = [ "network-online.target" ];
            wantedBy = [ "multi-user.target" ];
            onSuccess = [ "container@${servers.${server}.container}.service" ];
            startLimitIntervalSec = 0;
            unitConfig.ConditionPathExists = "!${download.mark}";

            environment = {
              HF_HOME = huggingface.home;
              HF_HUB_CACHE = huggingface.repo;
              HF_HUB_DISABLE_PROGRESS_BARS = "1";
              HF_TOKEN_PATH = config.sops.secrets."huggingface/hf-token".path;
            };

            # Policy: started rather than run to its end by a switch or a boot, which tens of GB would hold up.
            serviceConfig = {
              Type = "exec";
              User = "huggingface";
              Group = "huggingface";
              Restart = "on-failure";
              RestartSec = "5min";
            };

            script = ''
              ${lib.getExe' pkgs.python3Packages.huggingface-hub "hf"} download ${lib.escapeShellArg serverCfg.model} \
                --revision ${lib.escapeShellArg serverCfg.revision}
              mkdir -p ${lib.escapeShellArg (dirOf download.mark)}
              touch ${lib.escapeShellArg download.mark}
            '';
          };
        }
      ) cfg.servers
      // lib.optionalAttrs cfg.report.enable {
        vllm-report = {
          description = "Report of the vLLM servers";
          after = [ "network.target" ];
          wantedBy = [ "multi-user.target" ];

          serviceConfig = {
            User = cfg.user;
            Group = cfg.user;
            CacheDirectory = "vllm-report";
            ExecStart = lib.escapeShellArgs [
              (lib.getExe vllmReport)
              "--cache=/var/cache/vllm-report"
              "--listen=${bound cfg.report.host}"
              "--port=${toString cfg.report.port}"
            ];
          };
        };
      };

    containers = lib.mapAttrs' (
      server: serverCfg:
      lib.nameValuePair servers.${server}.container {
        autoStart = true;
        ephemeral = true;
        nixpkgs = serverCfg.pkgs.path;

        allowedDevices = map (node: {
          inherit node;
          modifier = "rw";
        }) servers.${server}.devices;

        bindMounts =
          lib.genAttrs servers.${server}.devices (_: {
            isReadOnly = false;
          })
          // lib.genAttrs servers.${server}.readOnlyPaths (_: {
            isReadOnly = true;
          })
          # Policy: a home of the server's own, for the caches vLLM, Triton, FlashInfer and CUDA keep there.
          // lib.optionalAttrs hasHome {
            ${hostUser.home} = {
              hostPath = serverHome server;
              isReadOnly = false;
            };
          };

        config = {
          system.stateVersion = config.system.stateVersion;
          nixpkgs.pkgs = serverCfg.pkgs;

          # Policy: for diagnostics, the host driver's nvidia-smi, as only that matches the loaded
          # kernel module, and nix-shell with the container's nixpkgs.
          environment.systemPackages = [ config.hardware.nvidia.package.bin ];
          nix.nixPath = [ "nixpkgs=${toString serverCfg.nixpkgs}" ];

          users = {
            users.${cfg.user} = {
              isSystemUser = true;
              inherit (hostUser) uid group home;
              extraGroups = lib.remove hostUser.group hostGroups;
            };
            groups = lib.genAttrs hostGroups (group: {
              inherit (config.users.groups.${group}) gid;
            });
          };

          systemd.services.vllm = {
            description = "vLLM-${server} Inference Server";
            after = [ "network.target" ];
            wantedBy = [ "multi-user.target" ];

            path = servicePath serverCfg.pkgs;

            inherit (servers.${server}) environment;

            serviceConfig = {
              User = cfg.user;
              Group = hostUser.group;
              BindReadOnlyPaths = [ "/bin" ];
              ExecStart = lib.escapeShellArgs servers.${server}.argv;
            };
          };
        };
      }
    ) cfg.servers;
  };
}
