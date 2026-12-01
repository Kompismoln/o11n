<<<<<<< signed
=======
# Location

A location app keeps where each user of a Keycloak realm has been, as their phones send it with OwnTracks or Overland,
in PostGIS, and answers it as GeoJSON, to the user alone; it has no map of its own (`crates/location`,
`nixos/apps/location.nix`, `org/apps/location.nix`). The realm's login is in front of it, the app's gate
(`docs/parts/gate.md`).

```toml
[app.maps]
id = 27
endpoint = "maps.example.com"
run-on-hosts = ["web"]
grants = ["host:app-scheduler"]
kind = "location"
keycloak = "auth"
realm = "example"
```

Its `access` is `public`, the default, unless each phone is on the org's network: a phone sends from wherever it is, and
the gate keeps anyone else out.

## Devices

A phone sends with a password of its own, which the gate makes as its user sets the app up, at the gate's
`/gate/devices`, where `/` sends a browser, and which lists and revokes them:

- `/gate/owntracks` links to `owntracks:///config`, which sets OwnTracks, on Android or iOS, to post to `/owntracks` in
  its HTTP mode, with the user's name and the password as Basic authentication.
- `/gate/overland` links to `overland://setup`, which sets Overland, on iOS, to post to `/overland`, with the password
  as a bearer token.

The page has the link opened on the phone, where the app is; each time it's asked, the gate makes another password.

## Ingest

nginx passes the gate's `X-User` and `X-Device`, the device's id in the gate, over what the request had, and drops
`Authorization`; the backend listens on `/run/<name>-location.sock`, a socket of systemd's, which only nginx and the app
connect to, as it takes the user nginx passes.

- Only a device sends: a request with no `X-Device`, as a browser's session has, is refused with 403.
- `POST /owntracks` takes an OwnTracks message, and answers `[]`, which OwnTracks takes as received and as no friends to
  show; an empty body, which OwnTracks posts as it deletes a friend, is answered alike.
- `POST /overland` takes an Overland batch, `{"locations": [...]}`, and answers `{"result":"ok"}`, which Overland alone
  takes as received; it shows the `error` of any other answer, and sends the batch again.
- A body that isn't the format's, a JSON object with `_type` or with `locations`, is refused with 400.

What's sent is kept as it came, `payload`, in the app's database:

- A **fix** is an OwnTracks `location` with `lat`, `lon` and `tst`, or an Overland location, a GeoJSON `Point` with a
  `timestamp` and no `type` or `action`, and Overland's `current`, where it is as it has more queued than a batch holds.
  Each is a row of `fix`: its `time`, `lat`, `lon` and `position`, as `geography(Point, 4326)`, and its `accuracy` and
  `vertical_accuracy` in metres, `altitude` in metres, `speed` in m/s, from OwnTracks' km/h, `course` in degrees and
  `battery` in percent, from Overland's fraction, each where it's known: a negative one, Core Location's unknown, isn't,
  nor an altitude with a negative vertical accuracy.
- A **message** is anything else, such as an OwnTracks `transition` or `waypoint`, an Overland trip or visit, or a
  location that isn't a fix, with a place off the globe or a time before year 1 or from year 10000: a row of `message`,
  with its `kind`, OwnTracks' `_type` or Overland's `type` or `action`, or `feature`.
- Overland's `trip`, the trip it's on, isn't kept: it comes again as the trip ends, as a location of its own.
- A fix the same device sent before, at the same time and place, and a message it sent before, are kept once, as an app
  sends again what it isn't sure arrived.

## API

Each answers the user's own fixes alone, those of a device's or a browser's session alike:

- `GET /api/fixes`: a GeoJSON feature collection of fixes, in the order of their times, each a `Point` with its `time`,
  `device`, `format` and those of its measures that are known, and its `payload` with `payload=true`. `from` and `to`,
  each an RFC 3339 time or seconds since the epoch, bound their times, `from` included and `to` not; `device` names one
  device; `bbox`, `west,south,east,north` in degrees, west of east, a box they're in. It holds `limit` fixes at most,
  10000 by default and 100000 at most, and `next`, unless it holds the last, is the `after` of the query of the ones
  after them.
- `GET /api/last`: the last fix of each device, as a feature collection.
- `GET /api/devices`: each device, with how many fixes it sent and the times of its first and last.

A query that isn't as above is refused with 400, saying what of it isn't.

## State

The fixes and the messages are in the app's database in the host's PostgreSQL, whose dump the app's archive takes
(`docs/parts/state.md`); postgresql-setup makes postgis in it, as only a superuser can, and the backend its tables as it
starts. The gate keeps its devices in `<home>/gate`, which `<name>-state` makes.

## Testing

`build-location` builds the backend, whose tests run against PostGIS in the build: a fix of each app, kept once, a
message, a device's alone to send, a user's alone to read, and a query by time, device, box and page.

`vmTests.location` runs the app on a host, with a stand-in for the gate's check, which answers as the gate does: postgis
made, a fix of each app stored, a session refused, the user and the device nginx passes the gate's whatever the request
says, the socket refused to any other user, and the backend's connection made anew as PostgreSQL restarts.

## Setting up: Kompismoln/org's maps

1. Point `maps.kompismoln.se` at the app's host and declare the app in `org.toml`.
2. Make the app's keys, and apply the keycloak's host, which puts the client in the realm, and the app's:

   ```sh
   o11n identity create app-maps
   o11n secret generate app-maps oidc-secret
   o11n apply <host>
   ```

3. On the phone, with OwnTracks or Overland installed, a user of `kompismoln` goes to `https://maps.kompismoln.se`, logs
   in, and opens the app's link.
>>>>>>> @stamp
