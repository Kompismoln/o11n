{ lib, ... }:
{
  options = {
    host = lib.mkOption {
      description = "the host of the server, under service.vllm.hosts";
      type = lib.types.str;
    };
    server = lib.mkOption {
      description = "the server's name, under service.vllm.hosts.<host>.servers";
      type = lib.types.str;
    };
  };
}
