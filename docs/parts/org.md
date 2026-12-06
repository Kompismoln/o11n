# Org

## Ids

An entity's `id` is its class's alone, as its uid, its class's block plus its id, and its addresses derive from it: two
of a class with the same id, or an entity with a principal but no id, fail evaluation (`org/entity.nix`,
`org/principal.nix`). Another class's entity can have the same id. `o11n next-id <class>` prints the lowest id from 1 up
that none of the class has; some of Kompismoln/org's entities have 0, which stays theirs.

## Apps

An app's `kind`, one of o11n's (`org/types.nix`), gives it its kind's options, `org/apps/<kind>.nix`, beside its own
(`org/app.nix`), and its kind's configuration, `nixos/apps/<kind>.nix`; an app without one has its `configurationFile`
alone. Its kind is read from `org.toml` as it's written, as the options an app has can't depend on its config: an app
with a kind o11n has none of, or an option its kind doesn't have, fails evaluation.

```toml
[app.drive]
kind = "drive"
endpoint = "drive.example.com"
run-on-hosts = ["web"]
keycloak = "auth"
realm = "example"
roots.alice = "store-alice"
```

## Stores

A store is what the org keeps outside of its hosts. One with `smb`, a share on an SMB server, logs in to it as its
`login` with its `smb-password`, which it has while it has `smb` and grants to the hosts that mount it
(`org/store.nix`): a drive's or a photos app's roots each name a store, and are a directory of its share
(`docs/parts/drive.md`). The `huggingface` store, the cache of an inference server's models, has an `hf-token`, a
Hugging Face access token, which it grants to the hosts that download with it (`docs/parts/inference-server.md`).

```toml
[store.alice]
smb = { host = "box.example.com", share = "alice", login = "alice" }
grants = ["host-web"]
```

## Graphics

A host's `gpus` are its facter report's graphics cards, by PCI address and vendor, those with the most monitors attached
first, as the report has a monitor attached to a card (`org/host.nix`):

- a host with an NVIDIA card runs NVIDIA's driver, its open kernel modules at the version `nixos/nvidia.nix` pins for
  its `nvidiaDriver`, the branch `"595"` by default or `"615"`, and not nouveau (`nixos/org/system.nix`)
<<<<<<< signed
=======
- a host's `nvidiaPowerLimit`, in watts, null by default, limits each of its NVIDIA cards at boot and when it changes,
  with nvidia-persistenced, which keeps the driver from forgetting it, and stays on them until the host reboots once
  removed; a host that runs no NVIDIA driver, without an NVIDIA card in its facts or the inference-server role, fails
  evaluation with it (`nixos/nvidia.nix`)
>>>>>>> @stamp
- on a host with more than one, Hyprland renders on the first, the one the monitors are on, and copies to the others, as
  udev links each at `/dev/dri/o11n-gpu-<index>` for `AQ_DRM_DEVICES` (`nixos/org/hyprland.nix`)
- where the first is NVIDIA's, Hyprland draws the cursor itself, as NVIDIA's hardware cursor flickers and screen sharing
  leaves it out, and VA-API and GLX take NVIDIA's libraries (`home/org/hyprland.nix`).
