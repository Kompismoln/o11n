{
  context,
  lib,
  ...
}:
let
  server =
    { name, ... }:
    {
      options = {
        serves = lib.mkOption {
          description = "the entry of service.vllm.library the server serves";
          type = lib.types.enum (lib.attrNames (context.spec.service.vllm.library or { }));
          default = name;
          defaultText = lib.literalMD "the server's name";
        };
        host = lib.mkOption {
          description = "the loopback address the server binds to, or any other to serve the host's vpns, on each of the host's addresses there";
          type = lib.types.str;
          default = "127.0.0.1";
        };
        port = lib.mkOption {
          description = "the port the server binds to";
          type = lib.types.port;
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
    report = {
      enable = lib.mkEnableOption "an HTTP endpoint reporting what each server runs";
      host = lib.mkOption {
        description = "the loopback address the report binds to, or any other to serve the host's vpns, on each of the host's addresses there";
        type = lib.types.str;
        default = "127.0.0.1";
      };
      port = lib.mkOption {
        description = "the port the report binds to";
        type = lib.types.port;
        default = 12008;
      };
    };
    servers = lib.mkOption {
      description = "the vllm servers on the host, by name, each an entry of service.vllm.library attached to the host";
      type = lib.types.attrsOf (lib.types.submodule server);
      default = { };
    };
  };
}
