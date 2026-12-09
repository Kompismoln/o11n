{
  config,
  context,
  lib,
  entity,
  ...
}:
let
  ipv6 = import ../lib/ipv6.nix { inherit lib; };
in
{
  options = {
    uid = lib.mkOption {
      description = "posix user id";
      default =
        if entity.id == null then
          throw "${entity.class}.${entity.name} has a principal, whose uid is its class's block plus its id: set its id under [${entity.class}.${entity.name}]."
        else
          context.classes.${entity.class}.block + entity.id;
      defaultText = lib.literalMD "the block `org/classes.nix` gives the entity's class, plus the entity's `id`";
      type = lib.types.int;
    };
    gid = lib.mkOption {
      description = "posix group id";
      default = config.uid;
      defaultText = lib.literalExpression "uid";
      type = lib.types.int;
    };
    groups = lib.mkOption {
      description = "principal's extra groups";
      type = with lib.types; listOf str;
      default = [ ];
    };
    members = lib.mkOption {
      description = "members of the principal's groups";
      type = with lib.types; listOf str;
      default = [ ];
    };
    home = lib.mkOption {
      description = "endow entity with /home (for users) or /var/lib (for non-users)";
      type = lib.types.str;
      default =
        if config.hasHome then
          (
            {
              user = "/home/${entity.name}";
            }
            .${entity.class} or "/var/lib/${entity.name}"
          )
        else
          "/var/empty";
      defaultText = lib.literalMD "`/home/<name>` for a user and `/var/lib/<name>` for the rest, if it `hasHome`, or else `/var/empty`";
    };
    homeMode = lib.mkOption {
      description = "permissions of the principal's home";
      type = lib.types.str;
      default = "0750";
    };
    hasPasswd = lib.mkEnableOption "endow entity with a password" // {
      type = lib.types.bool;
      default = entity.class == "user";
      defaultText = lib.literalMD "true for a user";
    };
    hasPublicKey = lib.mkEnableOption "endow entity with a cryptographic identity" // {
      type = lib.types.bool;
      default = builtins.elem entity.class [
        "user"
        "service"
        "store"
        "app"
      ];
      defaultText = lib.literalMD "true for a user, service, store or app";
    };
    hasHome = lib.mkEnableOption "endow entity with a home" // {
      type = lib.types.bool;
      default = builtins.elem entity.class [
        "user"
        "store"
        "app"
      ];
      defaultText = lib.literalMD "true for a user, store or app";
    };
    hasBash = lib.mkEnableOption "force bash shell for non-normal users" // {
      type = lib.types.bool;
      default = entity.class == "user";
      defaultText = lib.literalMD "true for a user";
    };
    hasSFTP = lib.mkEnableOption "restrict the entity's ssh logins to sftp" // {
      type = lib.types.bool;
      default = builtins.elem entity.class [
        "app"
        "store"
      ];
      defaultText = lib.literalMD "true for an app or store";
    };
    mail = lib.mkOption {
      description = "the principal's mail";
      type = lib.types.submoduleWith {
        modules = [ ./mail.nix ];
        specialArgs = {
          inherit context entity;
        };
      };
      default = { };
    };
    state = lib.mkOption {
      description = "the settings of the principal's state, its home, which only a principal with a home has";
      type = lib.types.nullOr (
        lib.types.submoduleWith {
          modules = [ ./state.nix ];
          specialArgs = {
            inherit context entity;
          };
        }
      );
      default = if config.home == "/var/empty" then null else { };
      defaultText = lib.literalMD "`{ }` for a principal with a `home`, or else `null`";
      apply =
        state:
        lib.throwIf (config.home == "/var/empty" && state != null)
          "${entity.handle} has settings for a state, which it has no home for: set principal.hasHome, or drop principal.state."
          state;
    };
    bindAddress = lib.mkOption {
      description = "unique ipv6 loopback address for entity to bind to";
      default = ipv6.canonical "${context.org.loPrefix}::${toString config.uid}:${entity.ids.hex4}";
      defaultText = lib.literalMD "`<org.loPrefix>::<uid>:<ids.hex4>`, as RFC 5952 writes it";
      type = context.types.host6;
    };
  };
}
