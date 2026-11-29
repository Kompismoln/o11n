# nixos/services/remote-builder-relay.nix
{
  config,
  host,
  lib,
  org,
  ...
}:
let
  builders = lib.filter (peer: lib.any (service: service.name == "nix-remote") peer.services) (
    lib.attrValues org.host
  );

  builder = lib.throwIfNot (lib.length builders == 1) ''
    The remote-builder-relay service relays to the host with the nix-remote service, and there are ${toString (lib.length builders)}.
  '' (lib.head builders);

  network = lib.throwIf (host.reach.${builder.name} == null) ''
    ${host.name} relays to ${builder.name} over a vpn, and they share none.
  '' host.reach.${builder.name};
in
{
  imports = [
    ../nginx.nix
  ];

  assertions = [
    {
      assertion = host.endpoint != null;
      message = "The remote-builder-relay service serves on the host's endpoint, and ${host.name} has none.";
    }
  ];

  # Policy: a tunnel sends a request per write, so connections to the builder are kept open.
  services.nginx.upstreams.nix-remote-builder = {
    servers."[${network.address}]:443" = { };
    extraConfig = "keepalive 8;";
  };

  # Policy: for clients that can't reach the builder themselves, such as an IPv4-only one when the
  # builder has only IPv6: its daemon, its builds and its evaluations. The builder checks their bearer.
  services.nginx.virtualHosts.${host.endpoint} = {
    forceSSL = true;
    enableACME = true;
    locations =
      lib.genAttrs
        (
          [
            "/nix-daemon/"
            "/nix-build/"
          ]
          ++ lib.optional (org.repository != { }) "/nix-eval/"
        )
        (_: {
          proxyPass = "https://nix-remote-builder";
          # Fact: the builder's nginx picks its vhost by Host, so it gets the builder's endpoint.
          recommendedProxySettings = false;
          extraConfig = ''
            proxy_http_version 1.1;
            proxy_set_header Connection "";
            proxy_buffering off;
            proxy_request_buffering off;
            gzip off;
            brotli off;
            proxy_set_header Host ${builder.endpoint};
            proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
            proxy_ssl_server_name on;
            proxy_ssl_name ${builder.endpoint};
            proxy_ssl_verify on;
            proxy_ssl_verify_depth 2;
            proxy_ssl_trusted_certificate ${config.security.pki.caBundle};
          '';
        });
  };
}
