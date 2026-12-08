{
  config,
  host,
  inputs,
  o11nInputs,
  lib,
  pkgs,
  org,
  ...
}:

let

  serves = peer: lib.any (service: service.name == "nix-serve") peer.services;
  pushes = peer: lib.any (service: service.name == "nix-push") peer.services;

  builders = map (name: org.host.${name}) host.builders;

  # Policy: a substituter is listed at each name the host reaches it at, the most direct first, so that a vpn that is
  # down leaves the others; all after cache.nixos.org (40), so that public paths don't come over a vpn.
  substituters = lib.concatMap (
    peer:
    lib.imap0 (
      index: network: "http://${network.fqdn}:5000?priority=${toString (50 + index)}"
    ) host.routes.${peer.name}
  ) (lib.filter serves (lib.attrValues org.host));
in
{
  # Policy: the one place o11n's tree enters a system, so that a system built with it off tells whether a change to
  # o11n changes what the system is built from.
  options.o11n.source.enable = lib.mkOption {
    description = "whether the host keeps the o11n it's built from at /etc/nix/inputs/o11n";
    type = lib.types.bool;
    default = true;
  };

  config = {
    assertions =
      map (buildHost: {
        assertion = serves org.host.${buildHost};
        message = "Build host ${buildHost} needs the nix-serve service, or no host can fetch what it builds.";
      }) org.build-hosts
      ++ lib.concatMap (builder: [
        {
          assertion = pushes builder;
          message = "host.${host.name}.builders: ${builder.name} has no nix-push service, which ${host.name} builds there as: give it the role that has it.";
        }
        {
          assertion = host.routes.${builder.name} != [ ];
          message = "host.${host.name}.builders: ${host.name} reaches ${builder.name} on no vpn: give them one.";
        }
        {
          assertion = builtins.pathExists builder.publicKeys.ssh-key;
          message = "host.${host.name}.builders: the org has no host key of ${builder.name}, which ${host.name} knows it by: o11n host pull-ssh-key host-${builder.name}";
        }
      ]) builders;

    # Policy: nix-push, a trusted user whose forced command is the store's serve protocol, which a builder that's
    # handed a build speaks; every host can already decrypt its key.
    sops.secrets."nix-push/ssh-key" = lib.mkIf (builders != [ ]) {
      inherit (org.service.nix-push.secrets) sopsFile;
    };

    # Policy: a build that outgrows RAM is killed rather than swap, which thrashes the host on a big build.
    systemd.services.nix-daemon.serviceConfig.MemorySwapMax = 0;

    nix = {
      distributedBuilds = builders != [ ];
      buildMachines = map (builder: {
        hostName = (lib.head host.routes.${builder.name}).fqdn;
        protocol = "ssh";
        sshUser = "nix-push";
        sshKey = config.sops.secrets."nix-push/ssh-key".path;
        systems = [ builder.system ];
        maxJobs = 4;
        speedFactor = 2;
        supportedFeatures = [
          "nixos-test"
          "benchmark"
          "big-parallel"
          "kvm"
        ];
      }) builders;

      package = lib.mkDefault pkgs.lix;
      registry = {
        # Policy: without the checkout's rev and lastModified, which a build host can't know when it
        # evaluates a copy (build-system): a host's system depends on the org's tree alone.
        self.flake = removeAttrs inputs.self [
          "rev"
          "lastModified"
        ];
        o11n.to = {
          type = "path";
          path = "/etc/nix/inputs/o11n";
        };
        nixpkgs.flake = o11nInputs.nixpkgs;
      };
      channel.enable = false;
      settings = {
        download-attempts = 3;
        auto-optimise-store = false;
        bash-prompt-prefix = "(nix:$name)\\040";
        experimental-features = [
          "nix-command"
          "flakes"
        ];
        max-jobs = "auto";
        nix-path = lib.mkForce "nixpkgs=/etc/nix/inputs/nixpkgs";
        substituters = [
          "https://cache.nixos.org"
          "https://cache.lix.systems"
        ]
        ++ substituters;
        connect-timeout = 5;
        builders-use-substitutes = lib.mkIf (builders != [ ]) true;
        fallback = true;
        trusted-users = [ "@wheel" ];
        trusted-public-keys = [
          "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
          "cache.lix.systems:aBnZUw8zA7H35Cz2RyKFVs3H4PlGTLawyY5KRbvJR8o="
        ]
        ++ lib.optional (org.service ? nix-serve) (
          builtins.readFile org.service.nix-serve.publicKeys.nix-sign
        );
        use-xdg-base-directories = true;
      };
    };

    environment.etc = {
      "nix/inputs/self".source = "${inputs.self}";
      "nix/inputs/nixpkgs".source = "${o11nInputs.nixpkgs}";
      "nix/inputs/o11n" = lib.mkIf config.o11n.source.enable { source = "${o11nInputs.self}"; };
    };
  };
}
