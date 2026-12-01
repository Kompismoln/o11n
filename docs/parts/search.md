<<<<<<< signed
=======
# Search

A host with the `searxng` service searches the web for the org's chats and editors with SearXNG, a metasearch engine, as
JSON on its vpns (`nixos/services/searxng.nix`, `org/services/searxng.nix`). A chat's `search` and a home's `search`
name the host they search with (`docs/parts/chat.md`, "Web search", `docs/parts/assistant.md`, "Web search").

```toml
[service.searxng]

[service.searxng.hosts.pelle]
host = "::"
port = 12020
removeEngines = ["yandex", "yandex images", "yandex api", "yandex music"]

[role.search-server]
services = ["searxng"]
```

## Why a host of its own

Search engines refuse what comes from a data center's addresses, or ask it to prove it's no bot. From helsinki, on
2026-12-01, DuckDuckGo answered with its challenge, HTTP 202, and of the engines nixpkgs' `ddgs` 9.16.0 asks, only
Yandex answered most queries; its `auto`, which Open WebUI's DuckDuckGo search uses, found something for 3 queries of 8.
SearXNG on a host on a home's connection, as pelle, asks the engines from there, for each host that searches with it.

## The server

`service.searxng.hosts.<host>`:

- `host` is the loopback address SearXNG binds to, or any other to serve the host's vpns, at each of the host's
  addresses there, on `port`, through `nixos/org/vpn-proxy.nix`; a chat or a home that searches with one that serves
  loopback alone, or on a host it shares no vpn with, or one that runs no SearXNG, fails evaluation (`lib/searxng.nix`),
  as does a host with the service and no settings.
- `removeEngines` names SearXNG's engines it leaves out, by their names in its `settings.yml`
  (`use_default_settings.engines.remove`), which no one can turn on in its preferences then.
- SearXNG answers as JSON too, has no limiter and no image proxy, and isn't a public instance.
- The host makes SearXNG's secret key as it starts it, `searxng-secret`, in `/run/searxng-secret/env`, which
  `searx-init` puts in its settings: with the limiter and the image proxy off, it signs nothing that outlasts the host's
  boot, and the org keeps none.
- SearXNG logs once that a request had neither `X-Forwarded-For` nor `X-Real-IP`, as `systemd-socket-proxyd` passes
  connections, not requests.

`vmTests.searxng` serves a peer on the vpn addresses, with the engines the org leaves out left out.
>>>>>>> @stamp
