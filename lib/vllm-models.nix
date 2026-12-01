{ lib, org }:
{
  subject,
  host,
  vpns,
  models,
}:
let
  loopback =
    address:
    lib.elem address [
      "127.0.0.1"
      "::1"
      "localhost"
    ];

  # Policy: a server is reached over the first of the host's vpns that its host is on, at its address there, which
  # nixos/services/vllm.nix serves it at.
  resolved = map (
    model:
    let
      server = org.service.vllm.hosts.${model.host}.servers.${model.server} or null;
      vpn = lib.findFirst (vpn: org.vpn.${vpn}.members ? ${model.host}) null vpns;
      member = org.vpn.${vpn}.members.${model.host};
    in
    {
      inherit (model) host;
      name = model.server;
      inherit server vpn;
      url =
        if member.address != null then
          "http://[${member.address}]:${toString server.port}"
        else
          "http://${member.address4}:${toString server.port}";
      # Fact: vLLM answers to its served model names alone when it has any, and to its model otherwise.
      id =
        if server.servedModelNames == [ ] || lib.elem server.model server.servedModelNames then
          server.model
        else
          lib.head server.servedModelNames;
    }
  ) models;
in
{
  models = resolved;

  assertions = lib.concatMap (model: [
    {
      assertion = model.server != null;
      message = "${subject} ${model.host}'s ${model.name}, which is no server of service.vllm.hosts.${model.host}: name one of its servers.";
    }
    {
      assertion = model.server == null || model.vpn != null;
      message = "${subject} ${model.host}'s ${model.name}, but ${host} shares no vpn with ${model.host}: add one of ${model.host}'s vpns to [host.${host}] vpns.";
    }
    {
      assertion = model.server == null || !loopback model.server.host;
      message = "${subject} ${model.host}'s ${model.name}, which serves loopback alone: set host = \"::\" under [service.vllm.hosts.${model.host}.servers.${model.name}].";
    }
  ]) resolved;
}
