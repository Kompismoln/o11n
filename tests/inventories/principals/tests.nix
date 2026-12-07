{ outputs }:
{
  test_org_base = {
    expr = outputs.org.endpoint;
    expected = "example.com";
  };
  test_disko_base = {
    expr = outputs.diskoConfigurations;
    expected = { };
  };
  test_home_base = {
    expr = outputs.homeConfigurations;
    expected = { };
  };
  test_nixos_input_module = {
    expr = outputs.nixosConfigurations.test-host.config.environment.etc."test-input".text;
    expected = "hello";
  };
  test_nixos_nvidia_power_limit = {
    expr =
      let
        inherit (outputs.nixosConfigurations.test-host) config;
      in
      {
        inherit (config.hardware.nvidia) nvidiaPersistenced;
        inherit (config.systemd.services.nvidia-power-limit.serviceConfig) ExecStart;
      };
    expected = {
      nvidiaPersistenced = true;
      ExecStart = "${outputs.nixosConfigurations.test-host.config.hardware.nvidia.package.bin}/bin/nvidia-smi --power-limit=180";
    };
  };
  test_nixos_huggingface_name = {
    expr = outputs.nixosConfigurations.test-host.config.users.users.huggingface.name;
    expected = "huggingface";
  };
  test_nixos_sftps = {
    expr = builtins.elemAt (builtins.match "(.*\n)?(Match User test-app\n.*)" outputs.nixosConfigurations.test-host.config.services.openssh.extraConfig) 1;
    expected = ''
      Match User test-app
        ForceCommand internal-sftp
        AllowTcpForwarding no
        X11Forwarding no
        AllowAgentForwarding no
        PermitTunnel no

      Match User huggingface
        ForceCommand internal-sftp
        AllowTcpForwarding no
        X11Forwarding no
        AllowAgentForwarding no
        PermitTunnel no
    '';
  };
}
