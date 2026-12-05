{ lib, org }:
{
  subject,
  host,
  vpns,
  search,
}:
let
  inherit (import ./served.nix { inherit lib org; }) loopback reach;

  settings = org.service.searxng.hosts.${search} or null;
  reached = reach {
    inherit vpns;
    host = search;
    inherit (settings) port;
  };
in
{
  inherit (reached) url;

  assertions = lib.optionals (search != null) [
    {
      assertion = settings != null;
      message = "${subject} ${search}, which runs no searxng: give ${search} a role with the searxng service, and its settings under [service.searxng.hosts.${search}].";
    }
    {
      assertion = settings == null || reached.vpn != null;
      message = "${subject} ${search}, but ${host} shares no vpn with ${search}: add one of ${search}'s vpns to [host.${host}] vpns.";
    }
    {
      assertion = settings == null || !loopback settings.host;
      message = "${subject} ${search}, whose searxng serves loopback alone: set host = \"::\" under [service.searxng.hosts.${search}].";
    }
  ];
}
