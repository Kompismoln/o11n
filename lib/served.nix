{ lib, org }:
{
  loopback =
    address:
    lib.elem address [
      "127.0.0.1"
      "::1"
      "localhost"
    ];

  # Policy: what a host serves on its vpns is reached over the first of the other host's vpns that it's on, at its
  # address there, as nixos/org/vpn-proxy.nix serves it.
  reach =
    {
      vpns,
      host,
      port,
    }:
    let
      vpn = lib.findFirst (vpn: org.vpn.${vpn}.members ? ${host}) null vpns;
      member = org.vpn.${vpn}.members.${host};
    in
    {
      inherit vpn;
      url =
        if member.address != null then
          "http://[${member.address}]:${toString port}"
        else
          "http://${member.address4}:${toString port}";
    };
}
