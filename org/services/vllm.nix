{
  config,
  context,
  lib,
  ...
}:
let
  ipv6 = import ../../lib/ipv6.nix { inherit lib; };

  service = context.org.service.vllm;
  library = context.org.service.vllm.library;

  entryId =
    entry:
    let
      inherit (library.${entry}) id;
    in
    if id == null then
      throw "service.vllm.library.${entry} has no id, which the addresses of a server of it derive from: set id under [service.vllm.library.${entry}], one no other entry has."
    else
      lib.fixedWidthString 4 "0" (lib.toLower (lib.toHexString id));

  # Policy: a server's addresses are its entry's, under a hextet principals don't have there: `ffff` on loopback, whose
  # principals have 0, and `fffe` on the vpn, whose principals have `ffff`.
  suffix =
    marker: entry: "${marker}:${entryId entry}:${toString service.principal.uid}:${service.ids.hex4}";

  server =
    { config, name, ... }:
    {
      options = {
        enable =
          lib.mkEnableOption "the server: the host builds it, downloads its model and reports it, and a chat or a home may offer it"
          // {
            default = true;
          };
        run = lib.mkOption {
          description = "whether the server runs, rather than being built, downloaded and reported alone";
          type = lib.types.bool;
          default = true;
        };
        serves = lib.mkOption {
          description = "the entry of service.vllm.library the server serves";
          type = lib.types.enum (lib.attrNames (context.spec.service.vllm.library or { }));
          default = name;
          defaultText = lib.literalMD "the server's name";
        };
        extraArgs = lib.mkOption {
          description = "vllm serve's further arguments on the host, after its entry's";
          type = lib.types.listOf lib.types.str;
          default = [ ];
        };
        environment = lib.mkOption {
          description = "the server's further environment on the host, over its entry's";
          type = lib.types.attrsOf lib.types.str;
          default = { };
        };
        allowedGPUs = lib.mkOption {
          description = "the GPUs the server may use";
          type = lib.types.listOf lib.types.int;
          default = [ 0 ];
        };
        address = lib.mkOption {
          description = "the loopback address the server binds to";
          type = lib.types.str;
          readOnly = true;
          default = ipv6.canonical "${context.org.loPrefix}:${suffix "ffff" config.serves}";
          defaultText = lib.literalMD "`<loPrefix>:ffff:<entry id>:<uid>:<id>`, of its entry's `id` and the service's, as RFC 5952 writes it";
        };
      };
    };
in
{
  options = {
    cudaCapabilities = lib.mkOption {
      description = "the CUDA capabilities of the host's cards, which vLLM's kernels are built for alone, or null for each of nixpkgs'";
      type = lib.types.nullOr (lib.types.listOf lib.types.str);
      default = null;
      example = [ "12.0" ];
    };
    gpus = lib.mkOption {
      description = "the host's NVIDIA cards, by their index, as nvidia-smi has them";
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            name = lib.mkOption {
              description = "the card's name";
              type = lib.types.str;
              example = "NVIDIA GeForce RTX 5090";
            };
            memoryMiB = lib.mkOption {
              description = "the card's total memory, in MiB";
              type = lib.types.ints.positive;
              example = 32607;
            };
            computeCapability = lib.mkOption {
              description = "the card's CUDA compute capability";
              type = lib.types.strMatching "[0-9]+\\.[0-9]+";
              example = "12.0";
            };
          };
        }
      );
      default = [ ];
    };
    report.enable = lib.mkEnableOption "an HTTP endpoint on the service's vpn reporting what each server runs";
    servers = lib.mkOption {
      description = "the vllm servers on the host, by name, each an entry of service.vllm.library attached to the host";
      type = lib.types.attrsOf (lib.types.submodule server);
      default = { };
    };
    members = lib.mkOption {
      description = "what the host's servers have on the service's vpn: each enabled one, at `fffe:<entry id>:<uid>:<id>` in it, as its entry's `label` and its entry's name";
      internal = true;
      readOnly = true;
      type = lib.types.listOf lib.types.raw;
      default = lib.mapAttrsToList (_: server: {
        name = library.${server.serves}.label;
        suffix = suffix "fffe" server.serves;
        aliases = [ server.serves ];
      }) (lib.filterAttrs (_: server: server.enable) config.servers);
    };
  };
}
