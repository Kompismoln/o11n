{
  config,
  host,
  lib,
  ...
}:
let
  # Policy: pinned, so a nixpkgs update doesn't change the driver the vLLM containers run on; a new version only
  # takes effect after a reboot.
  drivers = {
    "595" = {
      version = "595.99.02";
      sha256_64bit = "sha256-6HR3lYv3YwcFSTJL1a1slI66btIQ5EAFs+/4SUD24ew=";
      openSha256 = "sha256-T36x/jx8yQ8l3LFp1rZIrTfcSwbGy8YSAvXOUSptpb4=";
      settingsSha256 = "sha256-GYCcnxfKPrTCrsmd25sMyzfC5cqJQJx0c31haooyTYM=";
      persistencedSha256 = "sha256-VyKtF/HdHPQrHHK6opSO69M72LmnGZtauuchj9uuje8=";
    };
    "615" = {
      version = "615.78.08";
      sha256_64bit = "sha256-Pj9t3cLudnoIGFMAr3vjyyhuznZpjS3eNSRZl4LQf/4=";
      openSha256 = "sha256-HBINiOjL0ZJLIAJeNIBYHBnwgUXtNwPPtnFpAI1YwF4=";
      settingsSha256 = "sha256-inDRpG02sdDgHmlqgu/DsgK8OFdOt1fZIYyXdhlGC/c=";
      persistencedSha256 = "sha256-RzeR6Ldct6MUxjnXRyThdh5Y3jjMehTVg85MtwuWNX4=";
    };
  };
in
{
  imports = [ ./unfree.nix ];

  boot = {
    kernelModules = [ "nvidia" ];
    blacklistedKernelModules = [ "nouveau" ];
    extraModprobeConfig = ''
      blacklist nouveau
      options nouveau modeset=0
    '';
  };

  hardware = {
    nvidia.open = true;
    nvidia.modesetting.enable = true;
    nvidia.package = config.boot.kernelPackages.nvidiaPackages.mkDriver drivers.${host.nvidiaDriver};
    graphics.enable = true;
    # Fact: the driver forgets a power limit when it tears a card down, as it does when no client has it open;
    # nvidia-persistenced keeps it open.
    nvidia.nvidiaPersistenced = host.nvidiaPowerLimit != null;
  };

  # Policy: a limit removed from the host stays on its cards until it reboots.
  systemd.services.nvidia-power-limit = lib.mkIf (host.nvidiaPowerLimit != null) {
    description = "Limit the power of the NVIDIA cards";
    wantedBy = [ "multi-user.target" ];
    requires = [ "nvidia-persistenced.service" ];
    after = [ "nvidia-persistenced.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${lib.getExe' config.hardware.nvidia.package.bin "nvidia-smi"} --power-limit=${toString host.nvidiaPowerLimit}";
    };
  };

  services.xserver.videoDrivers = [ "nvidia" ];

  o11n.unfree = [
    "nvidia-kernel-modules"
    "nvidia-x11"
    "nvidia-settings"
  ];
}
