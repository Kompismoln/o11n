{
  name,
  lib,
  config,
  context,
  ...
}:
let
  driveStorages = app: if app.kind or null == "drive" then app.storages or { } else { };
in
{
  config = {
    # Policy: an entity has the secrets something reads: nixos/org/principals.nix a principal's passwd and ssh-key, as
    # it has them, and o11n's modules and o11n itself what org/service.nix names.
    keys =
      context.classes.${config.class}.keys
      // lib.optionalAttrs (config.principal != null) (
        lib.optionalAttrs config.principal.hasPasswd { passwd = "password"; }
        // lib.optionalAttrs config.principal.hasPublicKey { ssh-key = "ssh"; }
        // config.principal.mail.keys
        // lib.optionalAttrs (config.principal.state != null) config.principal.state.keys
      )
      # Accommodating for Nextcloud's SFTP, which logs in with an RSA key alone.
      // lib.optionalAttrs (
        lib.any (allotment: lib.elem config.handle (allotment.sftp or [ ])) (
          lib.attrValues (context.spec.allotment or { })
        )
        || lib.elem config.handle (
          lib.concatMap (
            app:
            lib.concatMap (lib.mapAttrsToList (_: storage: storage.sftp.key or null)) (
              lib.attrValues (driveStorages app)
            )
          ) (lib.attrValues (context.spec.app or { }))
        )
      ) { sftp-key = "ssh-rsa"; };
    # Policy: a host's ssh-key is its own, which `o11n host pull-ssh-key` writes the public key of, and the org has no
    # secret of.
    publicKeys = lib.mapAttrs (
      key: _:
      lib.mkDefault (
        context.path
        + "/public-keys/${config.handle}-${key}.${
          {
            tls-cert = "pem";
            passwd = "sha512";
            archive-passwd = "htpasswd";
          }
          .${key} or "pub"
        }"
      )
    ) (config.keys // lib.optionalAttrs (config.class == "host") { ssh-key = "ssh"; });
  };

  options = {
    id = lib.mkOption {
      description = "numeric internal id used to seed other id's, of the entity's class alone";
      default = null;
      type = with lib.types; nullOr int;
      # Policy: an id is one entity's of its class, as its uid and addresses derive from it; the spec's ids are read,
      # as the others' config would read this one's.
      apply =
        id:
        let
          same = lib.filter (
            other: other != config.name && (context.spec.${config.class}.${other}.id or null) == id
          ) (lib.attrNames (context.spec.${config.class} or { }));
        in
        lib.throwIf (id != null && same != [ ])
          "${config.class}.${config.name} has the id ${toString id}, as ${
            lib.concatMapStringsSep " and " (other: "${config.class}.${other}") same
          } does: give it another, the lowest free one being what `o11n next-id ${config.class}` says."
          id;
    };
    name = lib.mkOption {
      description = "name";
      default = name;
      type = lib.types.str;
    };
    class = lib.mkOption {
      description = "entity class";
      type = context.types.class;
    };
    handle = lib.mkOption {
      description = "the entity's handle, as o11n, the org's files and its other entities name it";
      type = lib.types.str;
      readOnly = true;
      default = "${config.class}-${config.name}";
      defaultText = lib.literalExpression ''"''${class}-''${name}"'';
    };
    description = lib.mkOption {
      description = "full name or short purpose description";
      default = "[${config.class}] ${config.name}";
      defaultText = lib.literalExpression ''"[''${class}] ''${name}"'';
      type = lib.types.str;
    };
    grants = lib.mkOption {
      description = "entity groups whose members get to decrypt the entity's secrets";
      default = [ ];
      type = with lib.types; listOf str;
    };
    actors = lib.mkOption {
      description = "the users and root identities that may act as the entity: its identity is encrypted to them and to the root identities";
      default = [ ];
      type = lib.types.listOf (
        lib.types.enum (
          map (name: "user-${name}") (lib.attrNames (context.spec.user or { })) ++ context.org.root-identities
        )
      );
    };
    ids = lib.mkOption {
      description = "entity id in various formats";
      type = lib.types.nullOr context.types.ids.module;
      default = if config.id == null then null else { int = config.id; };
      defaultText = lib.literalMD "`{ int = id; }`, or `null` without an `id`";
    };
    principal = lib.mkOption {
      description = "optional attached principal";
      type = lib.types.nullOr (
        lib.types.submoduleWith {
          modules = [ ./principal.nix ];
          specialArgs = {
            inherit context;
            entity = config;
          };
        }
      );
      default = if config.id == null || config.class == "host" then null else { };
      defaultText = lib.literalMD "`{ }` for an entity with an `id` but a host, or else `null`";
    };
    keys = lib.mkOption {
      description = "the entity's keys, each with its type: its class's, those its configuration adds, and those the org declares for it";
      defaultText = lib.literalMD "the `keys` `org/classes.nix` gives the entity's class, an age-key, and a user an ssh-key; a principal's `passwd` with `hasPasswd` and its `ssh-key` with `hasPublicKey`; a host's vpn `key` for each of its `vpns`, and its `luks-key` if one of its `disk-layouts` is `encrypted`; the keys its principal's `mail` and `state` give it; a service's `tls-cert` with a `namespace`, a host's `syncthing-<id>` for each allotment it has or keeps a replica of, an `sftp-key` for an app or host an allotment's `sftp` has and for an entity a drive's `sftp.key` names, a store's `smb-password` with an `smb`, the huggingface store's `hf-token`, and the keys o11n's modules read of the services they name";
      # Dependency: crates/o11n/src/keys.rs reads each of these types.
      type = lib.types.attrsOf (
        lib.types.enum [
          "age"
          "ssh"
          "ssh-rsa"
          "wireguard"
          "nix-sign"
          "tls-cert"
          "syncthing"
          "password"
          "htpasswd"
          "luks"
          "passphrase"
          "file"
        ]
      );
    };
    publicKeys = lib.mkOption {
      description = "paths to the entity's public keys, one for each of its keys";
      type = lib.types.attrsOf lib.types.path;
      defaultText = lib.literalMD "`<org>/public-keys/<class>-<name>-<key>.<ext>` for each of its `keys`, `<ext>` being `pem` for a tls-cert, `sha512` for a passwd, `htpasswd` for an archive-passwd and `pub` for the rest";
    };
    secrets = lib.mkOption {
      description = "where the entity's secrets are, and the key that decrypts them";
      type = lib.types.submoduleWith {
        modules = [ ./secrets.nix ];
        specialArgs = {
          inherit context;
          entity = config;
        };
      };
    };
    settings = lib.mkOption {
      description = "entity-specific options, passed through as-is to the entity's configuration";
      type = lib.types.attrsOf lib.types.anything;
      default = { };
    };
  };
}
