{
  config,
  context,
  lib,
  name,
  ...
}:
let
  # Dependency: crates/o11n/src/models.rs writes a model's refs/main and chat_template.jinja here, named as a Hugging
  # Face cache names it.
  details = "library/models--${lib.replaceStrings [ "/" ] [ "--" ] config.model}";

  # Policy: a file the store holds on its own, as a path in the org's files is, rather than a place in the org's
  # tree, whose every change would change the server.
  own =
    path:
    builtins.path {
      inherit path;
      name = builtins.unsafeDiscardStringContext (baseNameOf path);
    };
in
{
  options = {
    id = lib.mkOption {
      description = "the entry's id, of the library's entries alone, which the addresses of a server of it derive from, or null";
      type = lib.types.nullOr lib.types.ints.u16;
      default = null;
      apply =
        id:
        let
          same = lib.filter (
            other: other != name && (context.spec.service.vllm.library.${other}.id or null) == id
          ) (lib.attrNames (context.spec.service.vllm.library or { }));
        in
        lib.throwIf (id != null && same != [ ])
          "service.vllm.library.${name} has the id ${toString id}, as service.vllm.library.${lib.head same} does: give it one no other entry has."
          id;
    };
    label = lib.mkOption {
      description = "the name a server of the entry has on the service's vpn, of the revision it serves";
      type = lib.types.str;
      readOnly = true;
      default = "${name}-${
        lib.substring 0 7 (
          if lib.hasPrefix "/" config.model then
            builtins.unsafeDiscardStringContext (baseNameOf config.model)
          else
            toString config.revision
        )
      }";
      defaultText = lib.literalMD "`<name>-<revision>`, of the first 7 characters of its `revision`, or of the hash of its `model` in the store";
    };
    nixpkgs = lib.mkOption {
      description = "the org's input whose nixpkgs the vllm that serves the model comes from, or null for the host's";
      type = lib.types.nullOr lib.types.str;
      default = null;
    };
    model = lib.mkOption {
      description = "the Hugging Face model ID served, or a path in the Nix store";
      type = lib.types.str;
    };
    revision = lib.mkOption {
      description = "the model's commit the hosts download and serve";
      type = lib.types.nullOr lib.types.str;
      default =
        let
          ref = "${context.path}/${details}/refs/main";
        in
        if builtins.pathExists ref then builtins.readFile ref else null;
      defaultText = lib.literalMD "the org's `library/models--<org>--<name>/refs/main`, if it exists";
    };
    files = lib.mkOption {
      description = "the sha256 of each file of the model at its revision, by its path there, or null";
      type = lib.types.nullOr (lib.types.attrsOf lib.types.str);
      default =
        let
          files = "${context.path}/${details}/files.json";
        in
        if builtins.pathExists files then builtins.fromJSON (builtins.readFile files) else null;
      defaultText = lib.literalMD "the org's `library/models--<org>--<name>/files.json`, if it exists";
    };
    chatTemplate = lib.mkOption {
      description = "the chat template every request goes through, by the path of a file in the org";
      type = context.types.orgFile;
      default = "${details}/chat_template.jinja";
      apply = own;
      defaultText = lib.literalMD "the org's `library/models--<org>--<name>/chat_template.jinja`";
    };
    harmony = lib.mkOption {
      description = "whether vLLM renders the model's chat with Harmony, which reads tiktoken's encodings, as it does gpt-oss's";
      type = lib.types.bool;
      default = lib.hasPrefix "openai/gpt-oss-" config.model;
      defaultText = lib.literalMD "whether `model` is one of `openai/gpt-oss-*`";
    };
    servedModelNames = lib.mkOption {
      description = "the names a server of it answers to";
      type = lib.types.listOf lib.types.str;
      default = [ ];
    };
    extraArgs = lib.mkOption {
      description = "vllm serve's further arguments for the model on its vllm, before a server's own";
      type = lib.types.listOf lib.types.str;
      default = [ ];
    };
    environment = lib.mkOption {
      description = "a server's further environment for the model on its vllm, which a server's own adds to";
      type = lib.types.attrsOf lib.types.str;
      default = { };
    };
  };
}
