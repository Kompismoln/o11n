# Chat

A chat app is a chat with the org's vLLM servers (`docs/parts/inference-server.md`) for each user of a Keycloak realm:
Open WebUI, as the app's user, with the realm's login in front of it, the app's gate (`docs/parts/gate.md`), at most one
on a host (`nixos/apps/chat.nix`, `org/apps/chat.nix`).

```toml
[app.ai]
id = 26
endpoint = "ai.example.com"
run-on-hosts = ["web"]
grants = ["host:app-scheduler"]
kind = "chat"
keycloak = "auth"
realm = "example"
admins = ["alice"]
models = [
  { host = "gpu", server = "qwen38-27b" },
  { host = "web", server = "qwen3-8b" },
]
```

## Models

`models` names the servers the chat offers, in its order, the first its default, each by its host and its name under
`service.vllm.hosts.<host>.servers`:

- Open WebUI reaches a server over the first of the chat's host's vpns that the server's host is on, at the server
  host's address there, which a server on any address but loopback is served at; a server that isn't, or one on a host
<<<<<<< signed
  the chat's shares no vpn with, or one that isn't there, fails evaluation.
=======
  the chat's shares no vpn with, or one that isn't there, fails evaluation (`lib/vllm-models.nix`, `lib/served.nix`,
  which an editor's models and a SearXNG go through too, `docs/parts/assistant.md`, `docs/parts/search.md`).
>>>>>>> @stamp
- It offers a server's model, or the first of its `servedModelNames` when those don't have it, as vLLM answers to those
  alone, and lists it without asking the server, so that a server that's down leaves the others' listed.
- Each user may chat with each model, and Open WebUI asks no Ollama.
- A server takes the context its `--max-model-len` allows: a chat that outgrows it fails with what vLLM says.

<<<<<<< signed
=======
## Web search

With `webSearch = true`, each user turns web search on for a chat, in the chat's integrations, as the realm's users may
(`ENABLE_WEB_SEARCH`, `USER_PERMISSIONS_FEATURES_WEB_SEARCH`, true by default). Without it, the default, no chat
searches.

- `search` names the host whose SearXNG Open WebUI searches with (`docs/parts/search.md`), at its address on the first
  of the chat's host's vpns that host is on (`SEARXNG_QUERY_URL`); `search` without `webSearch` fails evaluation.
- Without `search`, Open WebUI searches DuckDuckGo itself, through nixpkgs' `ddgs`, which refuses most of what comes
  from a data center's addresses.
- The chat's host fetches the results' pages, and those the model asks for, itself, and Open WebUI gives the model what
  of them its embedding model ranks closest to the query. It follows redirects (`AIOHTTP_CLIENT_ALLOW_REDIRECTS`), for
  everything it fetches, and checks the address of each connection, a redirect's included, as it does a page's.

>>>>>>> @stamp
## Login

The gate's client is confidential, with the app's `oidc-secret`, with PKCE, and returns to the gate's `/gate/callback`;
the keycloak keeps it in the realm (`docs/parts/keycloak.md`). nginx asks the gate of each request to the app, at
`/gate/check`, and Open WebUI trusts the user nginx passes it (`WEBUI_AUTH_TRUSTED_*`):

- A browser without a session is sent to log in with the realm as it goes to a page, and any other request without one
  is refused with 401, as a fetch can't follow the login; the realm's session ends the gate's (`docs/parts/keycloak.md`,
  "Sessions").
- nginx passes the gate's `X-User` as Open WebUI's email, so that a user is their Keycloak username, which the realm
  lets no one change; `X-Name` as their name; and `X-Role`, `admin` for one of the app's `admins` and `user` for any
  other, over whatever the request had, and drops `Authorization`, so that Open WebUI takes its own token from its
  cookie.
- Open WebUI makes a user of each user of the realm as they first come, with the role nginx passes, which it takes again
  each time they sign in to it: as the token it gives them expires, a day after, or as they come as another user than
  its token's.
- Signing out of Open WebUI goes to the gate's `/gate/logout`, which ends the gate's session and the realm's.
- On the host, only nginx and the app connect to Open WebUI's port, as any process there reaches the app's address and
  could pass any user: `<app>-open-webui-guard` rejects the others in an nftables table of its own,
  `inet o11n-<app>-open-webui`, and Open WebUI doesn't start without it. nginx in a container that shares the host's
  network has nginx's uid too. A refusal goes to the kernel's log, with the uid, 6 a minute at most, as
  `o11n-guard <app>-open-webui-guard: `, which `o11n logs` counts.

## Settings

What's declared is Open WebUI's settings, which it reads from its environment alone (`ENABLE_PERSISTENT_CONFIG`), its
admin pages changing nothing that lasts:

- no one signs up, nor logs in with a password, and the gate's user is the only way in
- no version check, no telemetry, and no sharing with the community
- its `WEBUI_SECRET_KEY` is the app's `secret-key`.

<<<<<<< signed
Open WebUI's licence is nixpkgs' unfree, which the host allows (`nixos/unfree.nix`), so its host builds it.
=======
Open WebUI's licence is nixpkgs' unfree, which the host allows (`nixos/unfree.nix`), so its host builds it. It runs with
mcp 1.27.2, as Open WebUI 0.12.3 pins it, rather than nixpkgs' mcp 2, which nixpkgs' package builds with as it relaxes
its dependencies, and which it fails to start with.
>>>>>>> @stamp

## State

Open WebUI keeps its database, SQLite, and its uploads in `<home>/open-webui/data`, which the app's archive takes, but
the models it downloads and its caches (`docs/parts/state.md`); the gate its devices in `<home>/gate`. `<name>-state`, a
oneshot that both start after, makes them, as tmpfiles makes what its rules name only as the host boots, not as a switch
first starts what needs it.

## Setting up: Kompismoln/org's ai

1. Point `ai.kompismoln.se` at helsinki, declare the app in `org.toml` and list it among the portal's `services`, with
   its description in the site's front matter.
2. Make the app's keys, and apply helsinki, the keycloak's host, which puts the client in the realm:

   ```sh
   o11n identity create app-ai
   o11n secret generate app-ai oidc-secret
   o11n secret generate app-ai secret-key
   o11n secret generate app-ai mail
   o11n secret generate app-ai archive-passwd
   o11n secret generate app-ai restic-key
   o11n apply helsinki
   ```

3. A user of `kompismoln` goes to `https://ai.kompismoln.se` and logs in.
