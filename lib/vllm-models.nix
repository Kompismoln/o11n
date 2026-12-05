{ lib, org }:
{
  subject,
  host,
  vpns,
  models,
}:
let
  inherit (import ./served.nix { inherit lib org; }) loopback reach;

  resolved = map (
    model:
    let
      server = org.service.vllm.hosts.${model.host}.servers.${model.server} or null;
      entry = org.service.vllm.library.${server.serves};
      reached = reach {
        inherit vpns;
        inherit (model) host;
        inherit (server) port;
      };
    in
    {
      inherit (model) host;
      name = model.server;
      inherit server;
      inherit (reached) vpn url;
      # Fact: vLLM answers to its served model names alone when it has any, and to its model otherwise.
      id =
        if entry.servedModelNames == [ ] || lib.elem entry.model entry.servedModelNames then
          entry.model
        else
          lib.head entry.servedModelNames;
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
