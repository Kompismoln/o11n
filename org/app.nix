{
  config,
  context,
  lib,
  ...
}:
{
  imports = [
    ./entity.nix
  ];

  config = {
    class = "app";
    # Dependency: nixos/apps/<kind>.nix reads these keys.
    keys =
      lib.optionalAttrs (lib.elem config.kind [
        "chat"
        "django"
        "drive"
      ]) { secret-key = "passphrase"; }
      // lib.optionalAttrs (config.kind == "keycloak") { admin-client-secret = "passphrase"; }
      // lib.optionalAttrs (config.access == "key") { access-key = "passphrase"; }
      // lib.optionalAttrs (
        lib.elem config.kind [
          "chat"
          "location"
          "photos"
        ]
        || config.kind == "drive" && config.keycloak != null
      ) { oidc-secret = "passphrase"; }
      //
        lib.optionalAttrs
          (
            config.kind == "drive"
            && lib.any (
              storage: storage.allotment != null || storage.sftp != null && storage.sftp.key == null
            ) (lib.concatMap lib.attrValues (lib.attrValues config.storages))
          )
          {
            sftp-key = "ssh-rsa";
          };
  };

  options = {
    endpoint = lib.mkOption {
      description = "canonical name on internet";
      type = lib.types.str;
    };
    url = lib.mkOption {
      description = "public url including scheme";
      default = "${config.scheme}://${config.endpoint}";
      defaultText = lib.literalExpression ''"''${scheme}://''${endpoint}"'';
      type = lib.types.str;
    };
    location = lib.mkOption {
      description = "canonical path";
      default = "/";
      type = lib.types.str;
    };
    configurationFile = lib.mkOption {
      description = "the org's own configuration of the app, beside its kind's, or null";
      type = lib.types.nullOr context.types.orgFile;
      default =
        let
          relative = "apps/${config.name}.nix";
        in
        if builtins.pathExists (context.path + "/${relative}") then relative else null;
      defaultText = lib.literalMD "the org's `apps/<name>.nix`, if it exists";
    };
    kind = lib.mkOption {
      description = "the kind of the app, whose options it has and whose configuration in o11n's nixos/apps/ it gets, or null";
      type = lib.types.nullOr (lib.types.enum (lib.attrNames context.types.app.kinds));
      default = null;
    };
    altpoints = lib.mkOption {
      description = "alternative access points that should be redirected to endpoint";
      default = [ ];
      type = with lib.types; listOf str;
    };
    access = lib.mkOption {
      description = "whom the app's endpoint answers: everyone (`public`), the org's addresses alone (`org`), or those and whoever has the app's access-key (`key`)";
      type = lib.types.enum [
        "public"
        "org"
        "key"
      ];
      default = "public";
    };
    access-until = lib.mkOption {
      description = "the last day, as `YYYY-MM-DD` in the time of the app's hosts, that the app's access-key lets in, or null for as long as it's the app's";
      type = lib.types.nullOr (lib.types.strMatching "[0-9]{4}-[0-9]{2}-[0-9]{2}");
      default = null;
    };
    run-on-hosts = lib.mkOption {
      description = "hosts that this app should run on";
      type = with lib.types; listOf str;
    };
    database = lib.mkOption {
      description = "app's database";
      default = config.name;
      type = lib.types.str;
    };
    ssl = lib.mkOption {
      description = "let's encrypt and force https";
      default = true;
      type = lib.types.bool;
    };
    scheme = lib.mkOption {
      description = "http or https";
      default = if config.ssl then "https" else "http";
      type = lib.types.str;
    };
  };
}
