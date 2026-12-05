{
  config,
  context,
  lib,
  ...
}:
{
  options = {
    keycloak = lib.mkOption {
      description = "the keycloak app the chat's users log in with, through its gate";
      type = context.types.app.ref;
    };
    realm = lib.mkOption {
      description = "the keycloak realm of the gate's client, whose every user may chat";
      type = lib.types.str;
    };
    admins = lib.mkOption {
      description = "the Keycloak usernames that are Open WebUI's admins; any other user of the realm is a user";
      type = lib.types.listOf lib.types.str;
      default = [ ];
    };
    models = lib.mkOption {
      description = "the org's vLLM servers the chat offers, in its order, each by its host and its name there";
      type = lib.types.listOf context.types.model.module;
      default = [ ];
    };
    webSearch = lib.mkOption {
      description = "whether a user may have a chat search the web, which they turn on for each chat";
      type = lib.types.bool;
      default = false;
    };
    search = lib.mkOption {
      description = "the host whose SearXNG a chat searches the web with, or null for DuckDuckGo, from the chat's host";
      type = lib.types.nullOr context.types.host.ref;
      default = null;
    };
    client = lib.mkOption {
      description = "the gate's client, which the keycloak app keeps in the realm, as Keycloak's admin API represents it";
      internal = true;
      readOnly = true;
      type = lib.types.raw;
      # Dependency: nixos/apps/chat.nix serves the gate under /gate, whose callback, back-channel logout and return
      # from a logout these are.
      default = {
        inherit (config) keycloak realm;
        app = config.handle;
        secret = {
          name = "${config.name}/oidc-secret";
          inherit (config.secrets) sopsFile;
        };
        representation = {
          clientId = config.name;
          enabled = true;
          protocol = "openid-connect";
          publicClient = false;
          standardFlowEnabled = true;
          implicitFlowEnabled = false;
          directAccessGrantsEnabled = false;
          serviceAccountsEnabled = false;
          fullScopeAllowed = false;
          redirectUris = [ "${config.url}/gate/callback" ];
          attributes = {
            "pkce.code.challenge.method" = "S256";
            "post.logout.redirect.uris" = "${config.url}/";
            "backchannel.logout.url" = "${config.url}/gate/backchannel-logout";
            "backchannel.logout.session.required" = "true";
          };
        };
      };
      defaultText = lib.literalMD "a confidential client with the app's `oidc-secret`, with PKCE, which returns to the gate's callback and logs out of the gate as the realm does";
    };
  };
}
