# `chat`

Written by `o11n-dev index` from the options of an org that are declared in the part's code, as `dev/index.nix` reads
them, each by its place in `org.toml`, or, for a module that is in several places, once as a type, `<file>`, by its
place in that.

## Types

### `<chat>`

`org/apps/chat.nix`

had by `app.<chat>`, `app.<chat>.models.*`

### `<chat>.admins`

`org/apps/chat.nix` · list of string

Default: `[ ]`

the Keycloak usernames that are Open WebUI's admins; any other user of the realm is a user

### `<chat>.host`

`org/apps/chat.nix` · string

the host of the server, under service.vllm.hosts

### `<chat>.keycloak`

`org/apps/chat.nix` · impossible (empty enum)

the keycloak app the chat's users log in with, through its gate

### `<chat>.models`

`org/apps/chat.nix` · list of (submodule)

Default: `[ ]`

the org's vLLM servers the chat offers, in its order, each by its host and its name there

### `<chat>.realm`

`org/apps/chat.nix` · string

the keycloak realm of the gate's client, whose every user may chat

### `<chat>.server`

`org/apps/chat.nix` · string

the server's name, under service.vllm.hosts.<host>.servers
