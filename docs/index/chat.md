# `chat`

Written by `o11n-dev index` from the options of an org that are declared in the part's code, as `dev/index.nix` reads
them, each by its place in `org.toml`, or, for a module that is in several places, once as a type, `<file>`, by its
place in that.

## Options

### `app.<chat>.admins`

`org/apps/chat.nix` · list of string

Default: `[ ]`

the Keycloak usernames that are Open WebUI's admins; any other user of the realm is a user

### `app.<chat>.keycloak`

`org/apps/chat.nix` · impossible (empty enum)

the keycloak app the chat's users log in with, through its gate

### `app.<chat>.models`

`org/apps/chat.nix` · list of (submodule)

Default: `[ ]`

the org's vLLM servers the chat offers, in its order, each by its host and its name there

### `app.<chat>.realm`

`org/apps/chat.nix` · string

the keycloak realm of the gate's client, whose every user may chat

### `app.<chat>.search`

`org/apps/chat.nix` · null or impossible (empty enum)

Default: `null`

the host whose SearXNG a chat searches the web with, or null for DuckDuckGo, from the chat's host

### `app.<chat>.webSearch`

`org/apps/chat.nix` · boolean

Default: `false`

whether a user may have a chat search the web, which they turn on for each chat
