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
  service = org.service.vllm;
  settings =
    service.hosts.${host.name} or {
      cudaCapabilities = null;
      gpus = [ ];
      report.enable = false;
      servers = { };
    };

  inherit (service) vpn;
  served = vpn != null && lib.elem vpn host.vpns;
  vhosted =
    served
    && (
      settings.report.enable
      || lib.any (server: server.enable && server.run) (lib.attrValues settings.servers)
    );

  # Policy: the weights of a model have one server in the org, as an importer of the reports keys them.
  enabled = lib.concatLists (
    lib.mapAttrsToList (
      hostName: hostSettings:
      lib.mapAttrsToList (name: attached: {
        host = hostName;
        inherit name;
        inherit (service.library.${attached.serves}) model revision;
      }) (lib.filterAttrs (_: server: server.enable) hostSettings.servers)
    ) service.hosts
  );
  sameWeights =
    serverCfg:
    map (other: "service.vllm.hosts.${other.host}.servers.${other.name}") (
      lib.filter (
        other:
        !(other.host == host.name && other.name == serverCfg.name)
        && other.model == serverCfg.model
        && other.revision == serverCfg.revision
      ) enabled
    );

  # Policy: each server and the report have addresses of their own, so they share a port on loopback and one on the vpn.
  port = 8000;
  vpnPort = 80;

  cfg = {
    user = "vllm";
    inherit (settings) report;
    servers = lib.mapAttrs (
      name: attached:
      let
        entry = org.service.vllm.library.${attached.serves};
        server =
          entry
          // removeAttrs attached [ "enable" ]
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
    ) (lib.filterAttrs (_: server: server.enable) settings.servers);
  };
  running = lib.filterAttrs (_: server: server.run) cfg.servers;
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

  digests = import ../../lib/engine-digest.nix { inherit lib; };

  # Dependency: what chatddx's import leaves out of an engine, as the host's or its network's
  # (chatddx-administration/chatddx, src/chatddx/importers/o11n.py, `_HOST_ENV` and `_NETWORK_ENV`).
  hostEnvironment = [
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

  # Policy: a server has an engine, the digest chatddx's import gives what it serves, when the org knows all that
  # pins: its model's files at a commit, and the one card it runs on, with the host's driver.
  engineDigest =
    serverCfg:
    { runtime, env }:
    let
      index = lib.head serverCfg.allowedGPUs;
      driver = config.hardware.nvidia.package.version or null;
    in
    if
      isLocal serverCfg.model
      || !isCommit serverCfg.revision
      || serverCfg.files == null
      || lib.length serverCfg.allowedGPUs != 1
      || index >= lib.length settings.gpus
      || driver == null
    then
      null
    else
      digests.engine {
        hardware = {
          gpu = (lib.elemAt settings.gpus index).name;
          inherit driver;
          inherit (lib.elemAt settings.gpus index) computeCapability memoryMiB;
        };
        runtime = {
          closure = "${runtime}";
          version = lib.getVersion serverCfg.package;
        };
        model = digests.model {
          inherit (serverCfg) revision files;
          repo = serverCfg.model;
        };
        chatTemplate = builtins.hashFile "sha256" serverCfg.chatTemplate;
        argv = serverCfg.extraArgs;
        inherit env;
      };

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

    url = if vpn == null then null else "http://${serverCfg.label}.${org.vpn.${vpn}.namespace}";

    engine = engineDigest serverCfg {
      inherit runtime;
      env = removeAttrs environment hostEnvironment;
    };

    # Policy: a server with an engine answers to it first, and, when its entry names nothing else, to its model ID,
    # which a chat or a home offers it as (lib/vllm-models.nix).
    servedModelNames =
      if engine == null then
        serverCfg.servedModelNames
      else
        lib.unique (
          [ engine ]
          ++ (if serverCfg.servedModelNames == [ ] then [ serverCfg.model ] else serverCfg.servedModelNames)
        );

    argv = [
      (lib.getExe' serverCfg.package "vllm")
      "serve"
      (modelPath serverCfg)
      "--host=${serverCfg.address}"
      "--port=${toString port}"
    ]
    ++ lib.optional (serverCfg.revision != null) "--revision=${serverCfg.revision}"
    ++ [ "--chat-template=${serverCfg.chatTemplate}" ]
    ++ lib.optionals (servedModelNames != [ ]) ([ "--served-model-name" ] ++ servedModelNames)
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

  report = {
    hostname = config.networking.hostName;
    hub_cache = huggingface.repo;
    servers = lib.mapAttrs (server: serverCfg: {
      unit = "container@${servers.${server}.container}.service";
      service = "vllm.service";
      inherit (serverCfg) run address label;
      inherit port;
      inherit (servers.${server}) url;
      package = {
        name = lib.getName serverCfg.package;
        version = lib.getVersion serverCfg.package;
        path = "${serverCfg.package}";
      };
      runtime = "${servers.${server}.runtime}";
      inherit (servers.${server}) argv environment;
      inherit (serverCfg)
        serves
        model
        revision
        ;
      chat_template = "${serverCfg.chatTemplate}";
      served_model_names = servers.${server}.servedModelNames;
      extra_args = serverCfg.extraArgs;
      gpus = serverCfg.allowedGPUs;
    }) cfg.servers;
  };
  reportConfig = pkgs.writeText "vllm-report.json" (builtins.toJSON report);

  vllmReport =
    let
      script = pkgs.writers.writePython3Bin "vllm-report" {
        flakeIgnore = [
          "E203"
          "E501"
        ];
      } (builtins.readFile ./vllm-report.py);
    in
    lib.extendDerivation true { inherit report; } (
      pkgs.writeShellScriptBin "vllm-report" ''
        exec ${lib.getExe script} \
          --config ${reportConfig} \
          --nvidia-smi ${lib.getExe' config.hardware.nvidia.package.bin "nvidia-smi"} \
          --systemctl ${lib.getExe' config.systemd.package "systemctl"} \
          "$@"
      ''
    );
  # Policy: nginx hands what reaches a server's address on the vpn to its address on loopback, from that address, which
  # its container lets in; nginx would otherwise connect from an address of the host's.
  vhost =
    principal: aliases: to:
    let
      member = host.network.${vpn}.principals.${principal};
    in
    lib.optionalAttrs served {
      ${member.fqdn} = {
        serverAliases = map (alias: "${alias}.${org.vpn.${vpn}.namespace}") aliases;
        listen = [
          {
            addr = "[${member.address}]";
            port = vpnPort;
          }
        ];
        locations."/" = {
          proxyPass = "http://[${to}]:${toString port}";
          extraConfig = ''
            proxy_bind ${to};
            proxy_buffering off;
            proxy_read_timeout 600s;
            client_max_body_size 0;
            allow ${org.vpn.${vpn}.address};
            deny all;
          '';
        };
      };
    };
  vhosts = lib.mkMerge (
    lib.mapAttrsToList (
      _: serverCfg: vhost "${service.handle}-${serverCfg.label}" [ serverCfg.serves ] serverCfg.address
    ) running
    ++ lib.optional cfg.report.enable (vhost service.handle [ ] service.principal.bindAddress)
  );
in
{
  imports = [
    ../huggingface.nix
    ../preserve-paths.nix
  ]
  ++ lib.optional vhosted ../nginx.nix;

  config = {
    services.nginx.virtualHosts = vhosts;

    assertions = [
      {
        assertion = (cfg.servers != { } || cfg.report.enable) -> vpn != null;
        message = "service.vllm.hosts.${host.name} has servers or a report, which serve on the service's vpn: set vpn under [service.vllm].";
      }
      {
        assertion = (cfg.servers != { } || cfg.report.enable) && vpn != null -> served;
        message = "service.vllm serves on ${toString vpn}, which ${host.name} isn't on: add it to [host.${host.name}] vpns.";
      }
    ]
    ++ lib.concatLists (
      lib.mapAttrsToList (
        _: serverCfg:
        let
          entry = "service.vllm.library.${serverCfg.serves}";
        in
        [
          {
            assertion = builtins.match "[a-z0-9]([a-z0-9-]*[a-z0-9])?" serverCfg.serves != null;
            message = "${entry} is named on the vpn, as its name and ${serverCfg.label}, which takes lowercase letters, digits and inner hyphens alone: rename it.";
          }
          {
            assertion = lib.stringLength serverCfg.label <= 63;
            message = "${entry} is named on the vpn as ${serverCfg.label}, longer than the 63 characters of a DNS label: give it a shorter name.";
          }
          {
            assertion = sameWeights serverCfg == [ ];
            message = "service.vllm.hosts.${host.name}.servers.${serverCfg.name} serves ${serverCfg.model} at ${toString serverCfg.revision}, as ${lib.concatStringsSep " and " (sameWeights serverCfg)} does, which an importer of the reports refuses: set enable = false on all but one.";
          }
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
          {
            assertion =
              settings.gpus != [ ] -> lib.all (index: index < lib.length settings.gpus) serverCfg.allowedGPUs;
            message = "service.vllm.hosts.${host.name}.servers.${serverCfg.name} runs on GPUs ${toString serverCfg.allowedGPUs}, which service.vllm.hosts.${host.name}.gpus doesn't all declare: declare each, or allow only those it does.";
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
            IPAddressAllow = [
              "localhost"
              "${running.${server}.address}/128"
            ];
            IPAddressDeny = "any";
          };
          # Policy: a server whose model isn't all in the cache yet is skipped, and its download starts it once it is.
          unitConfig = lib.optionalAttrs (servers.${server}.download != null) {
            ConditionPathExists = servers.${server}.download.mark;
          };
        }
      ) running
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
            onSuccess = lib.optional serverCfg.run "container@${servers.${server}.container}.service";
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
              "--listen=${service.principal.bindAddress}"
              "--port=${toString port}"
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
    ) running;
  };
}
