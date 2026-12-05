{
  description = "o11n nixos fleet manager";

  inputs = {
    nixpkgs.url = "github:Kompismoln/nixpkgs?rev=31ecbaca1bdefa45dffc409f0250bd8039ea0010";

    flake-parts.url = "github:hercules-ci/flake-parts";

    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";

    sops-nix.url = "github:Mic92/sops-nix";
    sops-nix.inputs.nixpkgs.follows = "nixpkgs";

    nixvim.url = "github:nix-community/nixvim";

    nixos-mailserver.url = "gitlab:ahbk/nixos-mailserver/relay";
    nixos-mailserver.inputs.nixpkgs.follows = "nixpkgs";

    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";

    preservation.url = "github:nix-community/preservation";

    # Accommodating for the forges' archives, which sessions can't fetch: over git, and shallow, as its history is
    # mostly its daily package hashes.
    openwrt-imagebuilder = {
      url = "git+https://github.com/astro/nix-openwrt-imagebuilder?shallow=1";
      flake = false;
    };
  };

  outputs =
    inputs:
    inputs.flake-parts.lib.mkFlake
      {
        inherit inputs;
      }
      (
        { lib, ... }:
        let
          importDir = dir: (lib.mapAttrsToList (name: _: /${dir}/${name}) (builtins.readDir dir));

          o11nLib = import ./lib {
            inherit lib;
            o11nInputs = inputs;
          };
        in
        {
          systems = [ "x86_64-linux" ];

          imports = [ inputs.home-manager.flakeModules.home-manager ] ++ (importDir ./roles);

          _module.args.o11nLib = o11nLib;

          flake = {
            inherit (inputs) nixpkgs;
            inherit (o11nLib) fromFlake fromPath fromInventory;
            # Policy: not a host role, an org builds its stick from it, passing `org` as a specialArg.
            nixosModules.rescue-usb = ./nixos/org/rescue-usb.nix;
          };

          perSystem =
            { config, pkgs, ... }:
            let
              categories = import ./tests {
                inherit pkgs o11nLib;
                inherit (config.packages)
                  gate
                  location
                  o11n
                  o11n-dev
                  ;
              };
              stage =
                name: checks:
                pkgs.linkFarm "stage-${name}" (
                  lib.mapAttrsToList (check: path: {
                    name = check;
                    inherit path;
                  }) checks
                );
            in
            {
              checks = lib.concatMapAttrs (_: checks: checks) categories;

              legacyPackages.index = import ./dev/index.nix {
                inherit lib;
                src = inputs.self;
                inherit (lib.importTOML ./dev/parts.toml) parts;
              };

              legacyPackages.stages = lib.mapAttrs stage config.legacyPackages.jobs;

              legacyPackages.jobs = categories // {
                vm = config.legacyPackages.vmTests;
              };

              packages = {
                gate = pkgs.callPackage ./packages/gate.nix { };
                gost = pkgs.callPackage ./packages/gost.nix { };
                location = pkgs.callPackage ./packages/location.nix { };
                o11n = pkgs.callPackage ./packages/o11n.nix { };
                o11n-dev = pkgs.callPackage ./packages/o11n-dev.nix { };
                origin = pkgs.callPackage ./packages/origin.nix { };
                # Accommodating for orgs whose devShell still takes o11n-tools, which o11n now is.
                o11n-tools = config.packages.o11n;
              };

              legacyPackages.vmTests.deploy = import ./tests/vm/deploy.nix {
                inherit pkgs;
                o11nInputs = inputs;
                outputs = o11nLib.fromInventory { path = ./tests/inventories/sample; };
              };

              legacyPackages.vmTests.phone-home = import ./tests/vm/phone-home.nix {
                inherit pkgs;
                o11nInputs = inputs;
                outputs = o11nLib.fromInventory { path = ./tests/inventories/sample; };
              };

              legacyPackages.vmTests.remote-eval = import ./tests/vm/remote-eval.nix {
                inherit pkgs;
                o11nInputs = inputs;
                outputs = o11nLib.fromInventory { path = ./tests/inventories/sample; };
              };

              legacyPackages.vmTests.remote-build = import ./tests/vm/remote-build.nix {
                inherit pkgs;
                o11nInputs = inputs;
                outputs = o11nLib.fromInventory { path = ./tests/inventories/sample; };
              };

              legacyPackages.vmTests.archive = import ./tests/vm/archive.nix {
                inherit pkgs;
                o11nInputs = inputs;
                outputs = o11nLib.fromInventory { path = ./tests/inventories/sample; };
              };

              legacyPackages.vmTests.mail = import ./tests/vm/mail.nix {
                inherit pkgs;
                o11nInputs = inputs;
                outputs = o11nLib.fromInventory { path = ./tests/inventories/mail; };
              };

              legacyPackages.vmTests.mailboxes = import ./tests/vm/mailboxes.nix {
                inherit pkgs;
                o11nInputs = inputs;
                outputs = o11nLib.fromInventory { path = ./tests/inventories/mail; };
              };

              legacyPackages.vmTests.drive = import ./tests/vm/drive.nix {
                inherit pkgs;
                o11nInputs = inputs;
                outputs = o11nLib.fromInventory { path = ./tests/inventories/mail; };
              };

              legacyPackages.vmTests.keycloak = import ./tests/vm/keycloak.nix {
                inherit pkgs;
                o11nInputs = inputs;
                outputs = o11nLib.fromInventory { path = ./tests/inventories/mail; };
              };

              legacyPackages.vmTests.photos = import ./tests/vm/photos.nix {
                inherit pkgs;
                o11nInputs = inputs;
                outputs = o11nLib.fromInventory { path = ./tests/inventories/mail; };
              };

              legacyPackages.vmTests.mobilizon = import ./tests/vm/mobilizon.nix {
                inherit pkgs;
                o11nInputs = inputs;
                outputs = o11nLib.fromInventory { path = ./tests/inventories/mail; };
              };

              legacyPackages.vmTests.access = import ./tests/vm/access.nix {
                inherit pkgs;
                o11nInputs = inputs;
                outputs = o11nLib.fromInventory { path = ./tests/inventories/mail; };
              };

              legacyPackages.vmTests.containers = import ./tests/vm/containers.nix { inherit pkgs; };
              legacyPackages.vmTests.location = import ./tests/vm/location.nix { inherit pkgs; };

              legacyPackages.vmTests.snapshot = import ./tests/vm/snapshot.nix { inherit pkgs; };

              legacyPackages.vmTests.logs = import ./tests/vm/logs.nix { inherit pkgs; };

              legacyPackages.vmTests.reach = import ./tests/vm/reach.nix { inherit pkgs; };

              legacyPackages.vmTests.drop = import ./tests/vm/drop.nix { inherit pkgs; };

              legacyPackages.vmTests.searxng = import ./tests/vm/searxng.nix { inherit pkgs; };

              legacyPackages.vmTests.smtp-guard = import ./tests/vm/smtp-guard.nix { inherit pkgs; };

              legacyPackages.vmTests.allotments = import ./tests/vm/allotments.nix { inherit pkgs; };

              legacyPackages.vmTests.torrent-server = import ./tests/vm/torrent-server.nix { inherit pkgs; };

              legacyPackages.vmTests.media-server = import ./tests/vm/media-server.nix { inherit pkgs; };

              legacyPackages.vmTests.allotment-sync = import ./tests/vm/allotment-sync.nix { inherit pkgs; };

              legacyPackages.vmTests.nextcloud-changes = import ./tests/vm/nextcloud-changes.nix {
                inherit pkgs;
                o11nInputs = inputs;
                outputs = o11nLib.fromInventory { path = ./tests/inventories/allotments; };
                part = "follows";
              };

              legacyPackages.vmTests.nextcloud-changes-recovery = import ./tests/vm/nextcloud-changes.nix {
                inherit pkgs;
                o11nInputs = inputs;
                outputs = o11nLib.fromInventory { path = ./tests/inventories/allotments; };
                part = "recovers";
              };

              # Policy: the dev shell runs each package's source as it is, with what o11n and the scripts of dev/ run,
              # bats, socat and libarchive for their tests, and cargo, rustc and clippy for the crates.
              devShells.default = pkgs.mkShell {
                packages = lib.unique (
                  config.packages.o11n.runtimeInputs
                  ++ [
                    config.packages.gost
                    config.packages.o11n
                    config.packages.o11n-dev
                    pkgs.bats
                    pkgs.cargo
                    pkgs.clippy
                    pkgs.coreutils
                    pkgs.deadnix
                    pkgs.diffutils
                    pkgs.findutils
                    pkgs.gawk
                    pkgs.git
                    pkgs.gnugrep
                    pkgs.gnused
                    pkgs.jq
                    pkgs.libarchive
                    pkgs.nix-eval-jobs
                    pkgs.nixfmt
                    pkgs.prettier
                    pkgs.rustc
                    pkgs.rustfmt
                    pkgs.shellcheck
                    pkgs.socat
                    pkgs.statix
                    pkgs.util-linux
                  ]
                );
                shellHook = ''
                  export O11N_ROOT=$PWD MACHINE_CLASS=''${MACHINE_CLASS:-devshell}
                  if [[ -f .env ]]; then
                    set -a && source .env && set +a
                  fi
                '';
              };
            };
        }
      );
}
