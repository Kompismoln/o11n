# `chat`

Written by `o11n-dev index` from the options of an org that are declared in the part's code, as `dev/index.nix` reads
them, each by its place in `org.toml`, or, for a module that is in several places, once as a type, `<file>`, by its
place in that.

<<<<<<< signed
## Types
=======
## Options
>>>>>>> @stamp

<<<<<<< signed
### `<chat>`

`org/apps/chat.nix`

had by `app.<chat>`, `app.<chat>.models.*`

### `<chat>.admins`
=======
### `app.<chat>.admins`
>>>>>>> @stamp

`org/apps/chat.nix` · list of string

Default: `[ ]`

the Keycloak usernames that are Open WebUI's admins; any other user of the realm is a user

<<<<<<< signed
### `<chat>.host`

`org/apps/chat.nix` · string

the host of the server, under service.vllm.hosts

### `<chat>.keycloak`
=======
### `app.<chat>.keycloak`
>>>>>>> @stamp

`org/apps/chat.nix` · impossible (empty enum)

the keycloak app the chat's users log in with, through its gate

<<<<<<< signed
### `<chat>.models`
=======
### `app.<chat>.models`
>>>>>>> @stamp

`org/apps/chat.nix` · list of (submodule)

Default: `[ ]`

the org's vLLM servers the chat offers, in its order, each by its host and its name there

<<<<<<< signed
### `<chat>.realm`
=======
### `app.<chat>.realm`
>>>>>>> @stamp

`org/apps/chat.nix` · string

the keycloak realm of the gate's client, whose every user may chat

<<<<<<< signed
### `<chat>.server`
=======
### `app.<chat>.search`
>>>>>>> @stamp

<<<<<<< signed
`org/apps/chat.nix` · string
=======
`org/apps/chat.nix` · null or impossible (empty enum)

Default: `null`

the host whose SearXNG a chat searches the web with, or null for DuckDuckGo, from the chat's host

### `app.<chat>.webSearch`

`org/apps/chat.nix` · boolean

Default: `false`
>>>>>>> @stamp

<<<<<<< signed
the server's name, under service.vllm.hosts.<host>.servers
=======
whether a user may have a chat search the web, which they turn on for each chat
>>>>>>> @stamp
