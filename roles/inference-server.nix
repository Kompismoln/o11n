{
  flake.nixosModules.inference-server =
    {
      pkgs,
      ...
    }:
    {
      imports = [
        ../nixos/org/sops.nix
        ../nixos/huggingface.nix
        ../nixos/nvidia.nix
        ../nixos/unfree.nix
      ];

      nix = {
        settings = {
          # Policy: at 45, before the org's nix-serve hosts (50 and on), which hold what the host builds from too, so
          # that it doesn't come over a vpn.
          substituters = [
            "https://cache.nixos-cuda.org?priority=45"
          ];
          trusted-public-keys = [
            "cache.nixos-cuda.org:74DUi4Ye579gUqzH4ziL9IyiJBlDpMRn9MBN8oNan9M="
          ];
        };
      };

      nixpkgs.overlays = [
        (import ../overlays/xgrammar.nix)
      ];

      nixpkgs.config = {
        allowUnfreePredicate = pkgs._cuda.lib.allowUnfreeCudaPredicate;
        cudaSupport = true;
      };

      o11n = {

        unfree = [
          "nvidia-cutlass-dsl"
          "nvidia-cutlass-dsl-libs-base"
          "cuda-bindings"
        ];
      };
    };
}
