{
  config,
  context,
  lib,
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
