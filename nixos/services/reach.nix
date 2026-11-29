{
  host,
  lib,
  org,
  pkgs,
  ...
}:
let
  inherit (org.service.reach) name;

  iperfPort = 5201;

  serves = peer: lib.any (service: service.name == "reach") peer.services;

  # Policy: the hosts the host reaches, on each network its routes name, as the org declares them, not as an operator
  # asks.
  targets = "o11n/reach-targets";
  lines = lib.concatLines (
    lib.concatLists (
      lib.mapAttrsToList (
        peer: networks:
        map (
          network:
          "${peer} ${network.type} ${network.address} ${if serves org.host.${peer} then "1" else "0"}"
        ) (lib.filter (network: network.address != null) networks)
      ) (lib.filterAttrs (peer: _: peer != host.name) host.routes)
    )
  );

  probe = pkgs.writeShellApplication {
    name = "o11n-reach";
    # Policy: a target that fails says so on its line, and the rest go on.
    bashOptions = [
      "nounset"
      "pipefail"
    ];
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.gawk
      pkgs.gnused
      pkgs.iperf3
      pkgs.jq
    ];
    runtimeEnv = {
      TARGETS = "/etc/${targets}";
      # Fact: NixOS's net.ipv4.ping_group_range lets every group ping, on IPv4 and IPv6, without a capability.
      PING = lib.getExe' pkgs.iputils "ping";
      INTERNET = "https://cache.nixos.org/nix-cache-info";
      # Fact: a NAR of llvm's lib, 147 MB, that cache.nixos.org keeps; the probe downloads 100 MB of it.
      DOWNLOAD = "https://cache.nixos.org/nar/0203g6aw13d7y63b0870az2mp99xlmws8ji3hr4gj7mw40yd055p.nar.zst";
      IPERF_PORT = toString iperfPort;
    };
    text = builtins.readFile ./reach.sh;
  };
in
{
  environment.etc.${targets}.text = lines;

  # Policy: the reach service's ssh-key runs the probe alone, with nothing forwarded; it's no one's way to a shell.
  users.users.${name}.shell = pkgs.bash;

  services.openssh.extraConfig = ''
    Match User ${name}
      ForceCommand ${lib.getExe probe} "\$SSH_ORIGINAL_COMMAND"
      AllowTcpForwarding no
      AllowAgentForwarding no
      AllowStreamLocalForwarding no
      X11Forwarding no
      PermitTunnel no
      PermitTTY no
  '';

  # Policy: iperf3 serves the host's vpns alone, for the probes of the hosts that reach it there.
  services.iperf3 = {
    enable = true;
    port = iperfPort;
  };
  networking.firewall.interfaces = lib.genAttrs (map (vpn: org.vpn.${vpn}.interface) host.vpns) (_: {
    allowedTCPPorts = [ iperfPort ];
  });
}
