_: prev: {
  python313Packages = prev.python313Packages.overrideScope (
    pyFinal: pyPrev:
    let
      ours = pyFinal.callPackage ../packages/xgrammar.nix { };
    in
    {
      xgrammar =
        if prev.lib.versionOlder pyPrev.xgrammar.version ours.version then ours else pyPrev.xgrammar;
    }
  );
}
