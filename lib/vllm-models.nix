{ lib, org }:
{
  subject,
  host,
  models,
}:
let
  service = org.service.vllm;
  inherit (service) vpn;
  onVpn = vpn != null && lib.elem vpn org.host.${host}.vpns;

  resolved = map (
    model:
    let
      server = service.hosts.${model.host}.servers.${model.server} or null;
      entry = service.library.${server.serves};
    in
    {
      inherit (model) host;
      name = model.server;
      inherit server;
      offered = server != null && server.enable && server.run;
      url = "http://${entry.label}.${org.vpn.${vpn}.namespace}";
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
  models = lib.filter (model: model.offered) resolved;

  assertions = lib.concatMap (model: [
    {
      assertion = model.server != null;
      message = "${subject} ${model.host}'s ${model.name}, which is no server of service.vllm.hosts.${model.host}: name one of its servers.";
    }
    {
      assertion = model.offered -> vpn != null;
      message = "${subject} ${model.host}'s ${model.name}, but service.vllm serves on no vpn: set vpn under [service.vllm].";
    }
    {
      assertion = model.offered && vpn != null -> onVpn;
      message = "${subject} ${model.host}'s ${model.name}, which is served on ${toString vpn}, which ${host} isn't on: add it to [host.${host}] vpns.";
    }
    {
      assertion =
        model.offered && onVpn -> model.host == host || lib.elem model.host org.vpn.${vpn}.reaches.${host};
      message = "${subject} ${model.host}'s ${model.name}, but ${host} doesn't reach ${model.host} on ${toString vpn}: give one of them an endpoint there.";
    }
  ]) resolved;
}
