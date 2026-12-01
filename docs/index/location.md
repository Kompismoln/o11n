<<<<<<< signed
=======
# `location`

Written by `o11n-dev index` from the options of an org that are declared in the part's code, as `dev/index.nix` reads
them, each by its place in `org.toml`, or, for a module that is in several places, once as a type, `<file>`, by its
place in that.

## Options

### `app.<location>.keycloak`

`org/apps/location.nix` · impossible (empty enum)

the keycloak app whose users keep their locations, through its gate

### `app.<location>.realm`

`org/apps/location.nix` · string

the keycloak realm of the gate's client, whose every user may keep their locations
>>>>>>> @stamp
