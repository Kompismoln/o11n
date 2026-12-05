{ lib, ... }:
{
  options = {
    host = lib.mkOption {
      description = "the loopback address SearXNG binds to, or any other to serve the host's vpns, on each of the host's addresses there";
      type = lib.types.str;
      default = "127.0.0.1";
    };
    port = lib.mkOption {
      description = "the port SearXNG binds to";
      type = lib.types.port;
    };
    removeEngines = lib.mkOption {
      description = "the names of SearXNG's engines it leaves out, which no one can turn on in its preferences";
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "yandex"
        "yandex api"
      ];
    };
  };
}
