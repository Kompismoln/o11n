{ lib }:
let
  # Dependency: chatddx's canonical form of a component (chatddx-administration/chatddx, src/chatddx/factors/base.py,
  # `Component.digest`): its fields as compact JSON with sorted keys, those at their default left out, and its schema's
  # `v`, which builtins.toJSON writes as is.
  digest = doc: "sha256:${builtins.hashString "sha256" (builtins.toJSON doc)}";
in
{
  # Dependency: chatddx's LocalModel (src/chatddx/factors/engine.py), its files sorted by path, as attrNames gives them.
  model =
    {
      repo,
      revision,
      files,
    }:
    digest {
      files = map (path: {
        inherit path;
        sha256 = files.${path};
      }) (lib.attrNames files);
      kind = "model.local";
      inherit repo revision;
      v = 1;
    };

  # Dependency: chatddx's LocalEngine (src/chatddx/factors/engine.py), whose `api` and runtime's `server` are always
  # their defaults here.
  engine =
    {
      hardware,
      runtime,
      model,
      chatTemplate,
      argv,
      env,
    }:
    digest (
      {
        kind = "engine.local";
        inherit model;
        hardware = {
          inherit (hardware) gpu driver;
          compute_capability = map lib.toInt (lib.splitString "." hardware.computeCapability);
          vram_mib = hardware.memoryMiB;
        };
        runtime = { inherit (runtime) closure version; };
        chat_template = chatTemplate;
        v = 1;
      }
      // lib.optionalAttrs (argv != [ ]) { inherit argv; }
      // lib.optionalAttrs (env != { }) { inherit env; }
    );
}
