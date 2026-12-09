# `org`

Written by `o11n-dev index` from the options of an org that are declared in the part's code, as `dev/index.nix` reads
them, each by its place in `org.toml`, or, for a module that is in several places, once as a type, `<file>`, by its
place in that.

## Options

### `allotment`

`org/default.nix` · attribute set of (submodule)

Default: `{ }`

record of all allotments, each by <handle>@<host>: room on a host for a principal

### `app`

`org/default.nix` · attribute set of (app and the options of its kind)

record of all apps

### `app.<django>.input`

`org/apps/django.nix` · string

Default: `name`

the org's input whose packages.<system> has the app's django-app and scripts

### `app.<django>.locationProxy`

`org/apps/django.nix` · string

Default: `"/"`

the nginx location that django serves, the rest being static

### `app.<django>.module`

`org/apps/django.nix` · string

the app's django module

### `app.<django>.timeout`

`org/apps/django.nix` · signed integer

Default: `30`

gunicorn's timeout, in seconds

### `app.<django>.trustedOrigins`

`org/apps/django.nix` · list of string

Default: `[ ]`

django's CSRF_TRUSTED_ORIGINS

### `app.<jitsi>.keycloak`

`org/apps/jitsi.nix` · impossible (empty enum)

the keycloak app jitsi authenticates with

### `app.<jitsi>.realm`

`org/apps/jitsi.nix` · string

the keycloak realm of jitsi's client

### `app.<mobilizon>.from`

`org/apps/mobilizon.nix` · string

Default: `principal.mail.address`

the address mobilizon's mail is from, which its principal sends as

### `app.<mobilizon>.input`

`org/apps/mobilizon.nix` · string

Default: `name`

the org's input whose packages.<system>.default is the app's mobilizon

### `app.<mobilizon>.registration-denylist`

`org/apps/mobilizon.nix` · list of string matching the pattern [a-z0-9.-]+

Default: `[ ]`

the domains whose addresses can't sign up, beside the disposable ones o11n refuses for every mobilizon

### `app.<name>.access`

`org/app.nix` · one of "public", "org", "key"

Default: `"public"`

whom the app's endpoint answers: everyone (`public`), the org's addresses alone (`org`), or those and whoever has the
app's access-key (`key`)

### `app.<name>.access-until`

`org/app.nix` · null or string matching the pattern [0-9]{4}-[0-9]{2}-[0-9]{2}

Default: `null`

the last day, as `YYYY-MM-DD` in the time of the app's hosts, that the app's access-key lets in, or null for as long as
it's the app's

### `app.<name>.altpoints`

`org/app.nix` · list of string

Default: `[ ]`

alternative access points that should be redirected to endpoint

### `app.<name>.configurationFile`

`org/app.nix` · null or (path of a file in the org)

Default: the org's `apps/<name>.nix`, if it exists

the org's own configuration of the app, beside its kind's, or null

### `app.<name>.database`

`org/app.nix` · string

Default: `"‹name›"`

app's database

### `app.<name>.endpoint`

`org/app.nix` · string

canonical name on internet

### `app.<name>.kind`

`org/app.nix` · null or one of "chat", "django", "drive", "jitsi", "keycloak", "location", "mail", "mobilizon",
"photos", "portal", "rolf", "status", "wordpress"

Default: `null`

the kind of the app, whose options it has and whose configuration in o11n's nixos/apps/ it gets, or null

### `app.<name>.location`

`org/app.nix` · string

Default: `"/"`

canonical path

### `app.<name>.run-on-hosts`

`org/app.nix` · list of string

Default: `[ ]`

hosts that this app should run on

### `app.<name>.scheme`

`org/app.nix` · string

Default: `"https"`

http or https

### `app.<name>.ssl`

`org/app.nix` · boolean

Default: `true`

let's encrypt and force https

### `app.<name>.url`

`org/app.nix` · string

Default: `"${scheme}://${endpoint}"`

public url including scheme

### `app.<rolf>.input`

`org/apps/rolf.nix` · string

Default: `name`

the org's input whose packages.<system> has the site's packages

### `app.<rolf>.source`

`org/apps/rolf.nix` · string

Default: `"files"`

the folder in the app's home the site is built from

### `authSessionLength`

`org/default.nix` · positive integer, meaning >0

Default: `14`

days a browser's login with a keycloak's realm lasts, from the password typed to the next, which each app's session in
the browser lasts no longer than; a device's own credentials last until they're revoked

### `build-hosts`

`org/default.nix` · list of impossible (empty enum)

Default: `[ ]`

list of designated build hosts

### `certs`

`org/default.nix` · attribute set of raw value

Default: each service whose `namespace` isn't null, by it

the service that holds each namespace's tls-cert, by namespace

### `contact`

`org/default.nix` · string

Default: `"info@${endpoint}"`

contact

### `domain`

`org/default.nix` · attribute set of (submodule)

Default: `{ }`

domains managed by organisation

### `endpoint`

`org/default.nix` · string

canonical name on internet

### `entities`

`org/default.nix` · lazy attribute set of raw value

Default: each of `host`, `user`, `service`, `app` and `store` by its `handle`

every host, user, service, app and store, by its handle

### `host`

`org/default.nix` · attribute set of (`<entity>` and its own options)

record of all hosts

### `host.<name>.allotments`

`org/host.nix` · list of raw value

Default: the org's `allotment`s whose `host` is the host, in the order of their name

the allotments on the host

### `host.<name>.behind`

`org/host.nix` · null or impossible (empty enum)

Default: `null`

the router whose NAT the host is behind, a host with `router`, which forwards to it the ports it listens on for its
vpns, or null

### `host.<name>.boot`

`org/host.nix` · one of "grub", "systemd"

Default: `"systemd"`

boot method

### `host.<name>.buildHosts`

`org/host.nix` · list of string

Default: the org's `build-hosts` the host is or reaches

the org's `build-hosts` the host fetches a build from, as o11n tries them: itself, those it reaches without another host
between, then those through another host's hub, each in the org's order

### `host.<name>.builders`

`org/host.nix` · list of impossible (empty enum)

Default: `[ ]`

the hosts the host's nix-daemon hands its builds to, as nix-push, on the most direct vpn it reaches each on

### `host.<name>.configurationFile`

`org/host.nix` · absolute path

Default: `"<org>/hosts/‹name›/configuration.nix"`

path to specific configuration

### `host.<name>.desktop`

`org/host.nix` · attribute set of anything

Default: `{ }`

attrset of desktop settings

### `host.<name>.devices`

`org/host.nix` · list of attribute set of anything

Default: `[ ]`

list of devices possibly connected to the host

### `host.<name>.disk-layouts`

`org/host.nix` · attribute set of (submodule)

Default: `{ }`

record of disk layouts that applies to host

### `host.<name>.disk-layouts.<name>.devices`

`org/disk.nix` · string or list of string

unix path to device(s)

### `host.<name>.disk-layouts.<name>.encrypted`

`org/disk.nix` · boolean

Default: `true` but for the `single-xfs` and `raid1-xfs` layouts

whether the layout encrypts the disk with the host's luks-key

### `host.<name>.disk-layouts.<name>.layout`

`org/disk.nix` · string

layout in disk-layouts/ that partitions the disk

### `host.<name>.disk-layouts.<name>.mountpoint`

`org/disk.nix` · null or string

Default: `null`

where the layout mounts the disk, for a layout that takes one

### `host.<name>.disk-layouts.<name>.name`

`org/disk.nix` · string

Default: `"‹name›"`

name of the disk in disko

### `host.<name>.endpoint`

`org/host.nix` · null or string

Default: `null`

maybe canonical name on internet

### `host.<name>.facterFile`

`org/host.nix` · absolute path

Default: `"<org>/hosts/‹name›/facter.json"`

facter report path

### `host.<name>.fqdns`

`org/host.nix` · list of string

Default: its name on each of its `vpns`

the host's names on its vpns, the most direct to dial first: on the vpns it's the gateway of, on a mesh, then on a hub
through another host, each in the order of its vpns

### `host.<name>.hardwareReport`

`org/host.nix` · one of "standard", "facter"

Default: `"facter"`

hardware report method

### `host.<name>.home`

`org/host.nix` · attribute set of (submodule)

Default: `{ }`

list of home configurations for a user

### `host.<name>.home.<name>.configurationFile`

`org/home.nix` · absolute path

Default: `"<org>/homes/‹name›@‹name›.nix"`

path to specific configuration

### `host.<name>.home.<name>.hostname`

`org/home.nix` · string

Default: `"‹name›"`

host the home is on

### `host.<name>.home.<name>.models`

`org/home.nix` · list of (submodule)

Default: `[ ]`

the org's vLLM servers the home's editor chats with, in its order, the first its default, each by its host and its name
there

### `host.<name>.home.<name>.name`

`org/home.nix` · string

Default: `"‹name›@‹name›"`

name of the home configuration

### `host.<name>.home.<name>.roles`

`org/home.nix` · list of string

Default: `[ ]`

roles the home has

### `host.<name>.home.<name>.search`

`org/home.nix` · null or impossible (empty enum)

Default: `null`

the host whose SearXNG the home's editor searches the web with, or null for DuckDuckGo, from the home's host

### `host.<name>.home.<name>.stateVersion`

`org/home.nix` · null or string

Default: `null`

nixos state version

### `host.<name>.home.<name>.username`

`org/home.nix` · string

Default: `"‹name›"`

user the home belongs to

### `host.<name>.luksKeyFile`

`org/host.nix` · string

Default: `"/luks-key"`

path in the initrd to the key that unlocks the host's luks devices

### `host.<name>.monitors`

`org/host.nix` · list of attribute set of anything

Default: `[ ]`

list of monitors possibly connected to the host

### `host.<name>.network`

`org/host.nix` · attribute set of (submodule)

Default: `{ }`

networks to configure on host

### `host.<name>.nixos`

`org/host.nix` · boolean

Default: `openwrt == null`

whether o11n builds the host's NixOS system, rather than only its keys, vpns and homes

### `host.<name>.nvidiaDriver`

`org/host.nix` · one of "595", "615"

Default: `"595"`

the branch of NVIDIA's driver the host runs if it has an NVIDIA card, of those nixos/nvidia.nix pins

### `host.<name>.nvidiaPowerLimit`

`org/host.nix` · null or (positive integer, meaning >0)

Default: `null`

the power limit in watts each of the host's NVIDIA cards runs at, within the range its firmware allows, or null for its
default

### `host.<name>.openwrt`

`org/host.nix` · null or (submodule)

Default: `null`

the OpenWrt the host runs, or null

### `host.<name>.principals`

`org/host.nix` · list of raw value

Default: the host's `users`, the apps whose `run-on-hosts` has it, and the `services` and `stores` of its `roles`, but
for those without a principal, in the order of their `handle`

the principals on the host: its users, the apps that run on it, and its roles' services and stores

### `host.<name>.reach`

`org/host.nix` · lazy attribute set of (null or raw value)

Default: `{ }`

each host's network on the first vpn it shares with this host, in the order of this host's vpns, or null

### `host.<name>.replicas`

`org/host.nix` · list of raw value

Default: the org's `allotment`s whose `replicas` have the host, in the order of their name

the allotments the host keeps a replica of

### `host.<name>.rescueMode`

`org/host.nix` · boolean

Default: `false`

Whether to enable insecure rescue mode..

### `host.<name>.roles`

`org/host.nix` · list of impossible (empty enum)

Default: `[ ]`

roles that this host has

### `host.<name>.router`

`org/host.nix` · null or (submodule)

Default: `null`

the router the host is, for the hosts behind it, or null

### `host.<name>.routes`

`org/host.nix` · lazy attribute set of list of raw value

Default: for each host, its network on each vpn this host reaches it on

each host's networks on the vpns this host reaches it on, the most direct first: the vpn it's the gateway of, the vpn
this host is the gateway of, a mesh, then a hub through another host, each in the order of this host's vpns

### `host.<name>.services`

`org/host.nix` · list of raw value

Default: the `services` of its `roles`, in the order of their name

the services of the host's roles, whose configuration it imports

### `host.<name>.shares`

`org/host.nix` · lazy attribute set of (null or string)

Default: for each host, the first of this host's `vpns` that is in its `vpns`, or `null`

each host's first vpn it shares with this host, in the order of this host's vpns, or null

### `host.<name>.stateVersion`

`org/host.nix` · null or string

Default: `null`

nixos state version

### `host.<name>.system`

`org/host.nix` · string

host platform

### `host.<name>.users`

`org/host.nix` · list of impossible (empty enum)

Default: `[ ]`

users

### `host.<name>.vpns`

`org/host.nix` · list of impossible (empty enum)

Default: `[ ]`

list of interface names for vpns

### `loCidr`

<<<<<<< signed
`org/default.nix` · string matching the pattern ^[0-9a-f]{1,4}:[0-9a-f]{1,4}:[0-9a-f]{1,4}:[0-9a-f]{1,4}::/(64|128)$
=======
`org/default.nix` · ipv6 subnet, as RFC 5952 writes it, /64 or /128
>>>>>>> @stamp

<<<<<<< signed
Default: `"${loPrefix}::/${toString prefixLength}"`
=======
Default: `<loPrefix>::/<prefixLength>`, as RFC 5952 writes it
>>>>>>> @stamp

CIDR route of loPrefix

### `loPrefix`

`org/default.nix` · string matching the pattern ^[0-9a-f]{1,4}:[0-9a-f]{1,4}:[0-9a-f]{1,4}:[0-9a-f]{1,4}$

Default: `"${prefix}:ffff"`

ULA reserved for host-local service addresses on lo

### `locale`

`org/default.nix` · string

default locale

### `logRetention`

`org/default.nix` · positive integer, meaning >0

Default: `14`

days each host keeps its logs, the journal and nginx's, and fail2ban its record of bans, by which a repeat offender's
ban grows

### `name`

`org/default.nix` · string

name for organisation

### `namespaces`

`org/default.nix` · list of string

Default: `[ endpoint ]`

namespaces for hosts in the organisation

### `postgres`

`org/default.nix` · string matching the pattern [0-9]+

postgresql major version of every server and client

### `prefix`

`org/default.nix` · string matching the pattern ^[0-9a-f]{1,4}:[0-9a-f]{1,4}:[0-9a-f]{1,4}$

ipv6 private prefix

### `prefix4`

`org/default.nix` · string matching the pattern ^[0-9]{1,3}.[0-9]{1,3}$

ipv4 private prefix

### `prefixLength`

`org/default.nix` · signed integer

Default: `64`

ipv6 private prefix length

### `prefixLength4`

`org/default.nix` · signed integer

Default: `24`

ipv4 private prefix length

### `repository`

`org/default.nix` · attribute set of string

Default: `{ }`

the organisation's own flake, where the remote builder fetches its revisions

### `role`

`org/default.nix` · attribute set of (submodule)

Default: `{ }`

role declaration

### `role.<name>.name`

`org/role.nix` · string

Default: `"‹name›"`

domain name

### `role.<name>.services`

`org/role.nix` · list of impossible (empty enum)

Default: `[ ]`

services bundled in this role

### `role.<name>.stores`

`org/role.nix` · list of impossible (empty enum)

Default: `[ ]`

stores bundled in this role

### `root`

`org/default.nix` · attribute set of anything

Default: `{ }`

attrs of root identities

### `root-identities`

`org/default.nix` · list of string

Default:

```nix
[
  "root-0"
  "root-1"
]
```

list of root identities

### `service`

`org/default.nix` · attribute set of (`<entity>` and its own options)

record of all services

### `service.<name>.configurationFile`

`org/service.nix` · null or absolute path

Default: o11n's `nixos/services/<name>.nix`, or else the org's `services/<name>.nix`, if either exists

the configuration a host with the service imports, or null

### `service.<name>.data`

`org/service.nix` · attribute set of anything

Default: `{ }`

arbitrary data to service

### `service.<name>.endpoint`

`org/service.nix` · null or string

Default: `null`

maybe canonical name on internet

### `service.<name>.hosts`

`org/service.nix` · attribute set of attribute set of anything

Default: `{ }`

the service's settings on each host it's on, which its configuration reads, typed by o11n's org/services/<name>.nix when
that exists

### `service.<name>.library`

`org/service.nix` · attribute set of attribute set of anything

Default: `{ }`

what the service's hosts' settings can name, by name, typed by o11n's org/services/<name>-library.nix when that exists

### `service.<name>.namespace`

`org/service.nix` · null or string

Default: `<namespace>` for the service `domain-<namespace>`, of a namespace in the org's `namespaces` or a vpn's
`namespace`, or else `null`

the namespace whose tls-cert the service holds, for it and its subdomains, or null

### `service.<name>.vpn`

`org/service.nix` · null or impossible (empty enum)

Default: `null`

the vpn the service serves on, at its address on each host it's on, or null

### `store`

`org/default.nix` · attribute set of (`<entity>` and its own options)

record of all stores

### `store.<name>.smb`

`org/store.nix` · null or (submodule)

Default: `null`

the SMB share the store is, which it logs in to with its smb-password, or null

### `store.<name>.smb.host`

`org/store.nix` · string

the SMB server

### `store.<name>.smb.login`

`org/store.nix` · string

the user it logs in as

### `store.<name>.smb.share`

`org/store.nix` · string

the share on the server

### `storePath`

`org/default.nix` · absolute path

Default: `"<org>"`

nix store path to org as a package

### `theme`

`org/default.nix` · null or (submodule)

Default: `null`

colors, wallpaper and fonts

### `theme.colors`

`org/theme.nix` · attribute set of string

Default: `{ }`

flat color mapping with semantic colors attached

### `theme.fonts`

`org/theme.nix` · attribute set of (submodule)

fonts by their use

### `theme.fonts.<name>.name`

`org/theme.nix` · string

font name

### `theme.fonts.<name>.package`

`org/theme.nix` · string

font package

### `theme.logo`

`org/theme.nix` · null or (path of a file in the org)

Default: `null`

the org's logo, by the path of a file in the org, as the icon of what o11n puts on a desktop, or null

### `theme.vim-colorscheme`

`org/theme.nix` · null or string

Default: `null`

name of vim colorscheme to use (check nixvim for supported schemes)

### `theme.wallpaper`

`org/theme.nix` · path of a file in the org

the org's wallpaper, by the path of a file in the org

### `timezone`

`org/default.nix` · string

timezone

### `user`

`org/default.nix` · attribute set of (`<entity>` and its own options)

record of all users

### `user.<name>.email`

`org/user.nix` · null or string

Default: `null`

user's email address

### `vpn`

`org/default.nix` · attribute set of (submodule)

Default: `{ }`

attrset of vpn configurations

## Types

### `<entity>`

`org/entity.nix`

had by `app.<name>`, `host.<name>`, `service.<name>`, `store.<name>`, `user.<name>`

### `<entity>.actors`

`org/entity.nix` · list of (one of "root-0", "root-1")

Default: `[ ]`

the users and root identities that may act as the entity: its identity is encrypted to them and to the root identities

### `<entity>.class`

`org/entity.nix` · one of "app", "host", "root", "service", "store", "user"

entity class

### `<entity>.description`

`org/entity.nix` · string

Default: `"[${class}] ${name}"`

full name or short purpose description

### `<entity>.grants`

`org/entity.nix` · list of string

Default: `[ ]`

entity groups whose members get to decrypt the entity's secrets

### `<entity>.handle`

`org/entity.nix` · string

Default: `"${class}-${name}"`

the entity's handle, as o11n, the org's files and its other entities name it

### `<entity>.id`

`org/entity.nix` · null or signed integer

Default: `null`

numeric internal id used to seed other id's, of the entity's class alone

### `<entity>.ids`

`org/entity.nix` · null or (`<ids>`)

Default: `{ int = id; }`, or `null` without an `id`

entity id in various formats

### `<entity>.keys`

`org/entity.nix` · attribute set of (one of "age", "ssh", "ssh-rsa", "wireguard", "nix-sign", "tls-cert", "syncthing",
"password", "htpasswd", "luks", "passphrase", "file")

Default: the `keys` `org/classes.nix` gives the entity's class, an age-key, and a user an ssh-key; a principal's
`passwd` with `hasPasswd` and its `ssh-key` with `hasPublicKey`; a host's vpn `key` for each of its `vpns`, and its
`luks-key` if one of its `disk-layouts` is `encrypted`; the keys its principal's `mail` and `state` give it; a service's
`tls-cert` with a `namespace`, a host's `syncthing-<id>` for each allotment it has or keeps a replica of, an `sftp-key`
for an app or host an allotment's `sftp` has and for an entity a drive's `sftp.key` names, a store's `smb-password` with
an `smb`, the huggingface store's `hf-token`, and the keys o11n's modules read of the services they name

the entity's keys, each with its type: its class's, those its configuration adds, and those the org declares for it

### `<entity>.name`

`org/entity.nix` · string

Default: `"‹name›"`

name

### `<entity>.principal`

`org/entity.nix` · null or (`<principal>`)

Default: `{ }` for an entity with an `id` but a host, or else `null`

optional attached principal

### `<entity>.publicKeys`

`org/entity.nix` · attribute set of absolute path

Default: `<org>/public-keys/<class>-<name>-<key>.<ext>` for each of its `keys`, `<ext>` being `pem` for a tls-cert,
`sha512` for a passwd, `htpasswd` for an archive-passwd and `pub` for the rest

paths to the entity's public keys, one for each of its keys

### `<entity>.secrets`

`org/entity.nix` · `<secrets>`

where the entity's secrets are, and the key that decrypts them

### `<entity>.settings`

`org/entity.nix` · attribute set of anything

Default: `{ }`

entity-specific options, passed through as-is to the entity's configuration

### `<ids>`

`org/ids.nix`

had by `<entity>.ids`, `vpn.<name>.ids`

### `<ids>.hex`

`org/ids.nix` · string matching the pattern ^[0-9a-f]{1,4}$

Default: `lib.toLower (lib.toHexString int)`

id as hex

### `<ids>.hex32`

`org/ids.nix` · string matching the pattern ^[0-9a-f]{32}$

Default: `lib.fixedWidthString 32 "0" hex`

id as hex with fixed length 32

### `<ids>.hex4`

`org/ids.nix` · string matching the pattern ^[0-9a-f]{4}$

Default: `lib.fixedWidthString 4 "0" hex`

id as hex with fixed length 4

### `<ids>.hex8`

`org/ids.nix` · string matching the pattern ^[0-9a-f]{8}$

Default: `lib.fixedWidthString 8 "0" hex`

id as hex with fixed length 8

### `<ids>.int`

`org/ids.nix` · signed integer

id

### `<ids>.str`

`org/ids.nix` · string

Default: `toString int`

id as string

### `<model>`

`org/model.nix`

had by `app.<chat>.models.*`, `host.<name>.home.<name>.models.*`

### `<model>.host`

`org/model.nix` · string

the host of the server, under service.vllm.hosts

### `<model>.server`

`org/model.nix` · string

the server's name, under service.vllm.hosts.<host>.servers

### `<principal>`

`org/principal.nix`

had by `<entity>.principal`

### `<principal>.bindAddress`

<<<<<<< signed
`org/principal.nix` · string matching the pattern
^[0-9a-f]{1,4}:[0-9a-f]{1,4}:[0-9a-f]{1,4}:[0-9a-f]{1,4}:(:[0-9a-f]{1,4}){1,3}$
=======
`org/principal.nix` · ipv6 address, as RFC 5952 writes it
>>>>>>> @stamp

<<<<<<< signed
Default: `"${org.loPrefix}::${toString uid}:${ids.hex4}"`
=======
Default: `<org.loPrefix>::<uid>:<ids.hex4>`, as RFC 5952 writes it
>>>>>>> @stamp

unique ipv6 loopback address for entity to bind to

### `<principal>.gid`

`org/principal.nix` · signed integer

Default: `uid`

posix group id

### `<principal>.groups`

`org/principal.nix` · list of string

Default: `[ ]`

principal's extra groups

### `<principal>.hasBash`

`org/principal.nix` · boolean

Default: true for a user

Whether to enable force bash shell for non-normal users.

### `<principal>.hasHome`

`org/principal.nix` · boolean

Default: true for a user, store or app

Whether to enable endow entity with a home.

### `<principal>.hasPasswd`

`org/principal.nix` · boolean

Default: true for a user

Whether to enable endow entity with a password.

### `<principal>.hasPublicKey`

`org/principal.nix` · boolean

Default: true for a user, service, store or app

Whether to enable endow entity with a cryptographic identity.

### `<principal>.hasSFTP`

`org/principal.nix` · boolean

Default: true for an app or store

Whether to enable restrict the entity's ssh logins to sftp.

### `<principal>.home`

`org/principal.nix` · string

Default: `/home/<name>` for a user and `/var/lib/<name>` for the rest, if it `hasHome`, or else `/var/empty`

endow entity with /home (for users) or /var/lib (for non-users)

### `<principal>.homeMode`

`org/principal.nix` · string

Default: `"0750"`

permissions of the principal's home

### `<principal>.mail`

`org/principal.nix` · `<mail>`

Default: `{ }`

the principal's mail

### `<principal>.members`

`org/principal.nix` · list of string

Default: `[ ]`

members of the principal's groups

### `<principal>.state`

`org/principal.nix` · null or (`<state>`)

Default: `{ }` for a principal with a `home`, or else `null`

the settings of the principal's state, its home, which only a principal with a home has

### `<principal>.uid`

`org/principal.nix` · signed integer

Default: the block `org/classes.nix` gives the entity's class, plus the entity's `id`

posix user id

### `<roots>`

`org/apps/roots.nix`

had by `app.<drive>`, `app.<photos>`

### `<roots>.roots`

`org/apps/roots.nix` · attribute set of ((submodule) or string convertible to it)

Default: `{ }`

each user's root, by user: where the app keeps the user's data in its own layout, a directory, `path`, of the store or
the home that `entity` names, or just that entity

### `<roots>.roots.<name>.entity`

`org/apps/roots.nix` · string

the entity, by its handle, the root is in: a store with an `smb` share, or, for a drive, a principal whose home is on
the app's hosts

### `<roots>.roots.<name>.path`

`org/apps/roots.nix` · string

Default: `kind`

the directory in the share or the home that is the root, which has to be there
