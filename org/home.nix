{
  name,
  lib,
  host,
  config,
  context,
  ...
}:
{
  options = {
    name = lib.mkOption {
      description = "name of the home configuration";
      type = lib.types.str;
      default = "${config.username}@${host.name}";
    };
    username = lib.mkOption {
      description = "user the home belongs to";
      type = lib.types.str;
      default = name;
    };
    configurationFile = lib.mkOption {
      description = "path to specific configuration";
      type = lib.types.path;
      default = context.path + "/homes/${config.name}.nix";
    };
    roles = lib.mkOption {
      description = "roles the home has";
      type = with lib.types; listOf str;
    };
    models = lib.mkOption {
      description = "the org's vLLM servers the home's editor chats with, in its order, the first its default, each by its host and its name there";
      type = lib.types.listOf context.types.model.module;
      default = [ ];
    };
    search = lib.mkOption {
      description = "the host whose SearXNG the home's editor searches the web with, or null for DuckDuckGo, from the home's host";
      type = lib.types.nullOr context.types.host.ref;
      default = null;
    };
    hostname = lib.mkOption {
      description = "host the home is on";
      type = lib.types.str;
      default = host.name;
    };
    stateVersion = lib.mkOption {
      description = "nixos state version";
      type = with lib.types; nullOr str;
      default = host.stateVersion;
    };
  };
}
