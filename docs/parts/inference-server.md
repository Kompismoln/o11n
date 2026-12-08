# Inference server

A host with the `inference-server` role serves models with vLLM: its role's `vllm` service runs each of the host's
`service.vllm.hosts.<host>.servers` in a container of its own, on the host's NVIDIA cards, from the models in the
`huggingface` store's cache. A server attaches an entry of `service.vllm.library`, a model on the vLLM of an input, to
the host, which downloads its model into the cache at the commit the org pins it to (`roles/inference-server.nix`,
`nixos/services/vllm.nix`, `nixos/huggingface.nix`).

```toml
[service.vllm]
id = 9
vpn = "wg1"
grants = ["host:inference-server"]
principal.hasHome = true
principal.groups = ["video", "render", "huggingface"]

[service.vllm.library.qwen3-8b]
id = 1
nixpkgs = "nixpkgs-vllm"
model = "Qwen/Qwen3-8B-AWQ"
extraArgs = ["--enable-prefix-caching"]

[service.vllm.library.qwen3-32b]
id = 2
model = "Qwen/Qwen3-32B-AWQ"

[service.vllm.hosts.web]
report.enable = true

[service.vllm.hosts.web.servers.qwen3-8b]
extraArgs = ["--max-model-len=8192"]

[service.vllm.hosts.web.servers.qwen3-32b]
run = false

[store.huggingface]
grants = ["host:inference-server"]

[role.inference-server]
services = ["vllm"]
stores = ["huggingface"]
```

## The host

`roles/inference-server.nix`: the host runs NVIDIA's driver, as any host with an NVIDIA card does (`nixos/nvidia.nix`),
its nixpkgs has `cudaSupport`, and it substitutes from `cache.nixos-cuda.org`, which holds what nixpkgs builds with
CUDA, before the org's nix-serve hosts, so that a build's CUDA libraries don't come over a vpn. `nixos/huggingface.nix`
keeps the cache in `/srv/models/huggingface`, the `huggingface` store's, and gives the host `hf` and `huggingface-cli`
with it as theirs.

## The library

`service.vllm.library.<name>` (`org/services/vllm-library.nix`) is a model on an engine, whichever hosts it's attached
to, if any:

- `id`, the entry's own among the library's, gives a server of it its addresses ("On the vpn"); a server of an entry
  without one fails evaluation
- `nixpkgs` names the org's input whose vLLM serves it, or null for the host's: each server's package set is imported
  from it with the host's nixpkgs config and overlays, so a server moves only when its input does
- `model` is a Hugging Face model ID, or a path in the Nix store; `revision`, the model's commit a host downloads and
<<<<<<< signed
  serves, and `chatTemplate`, the template every request goes through, are by default the org's
  `library/models--<org>--<name>/refs/main` and `chat_template.jinja`, which `o11n models` writes
=======
  serves, `files`, the sha256 of each of its files at that commit by its path there, and `chatTemplate`, the template
  every request goes through, are by default the org's `library/models--<org>--<name>/refs/main`, `files.json` and
  `chat_template.jinja`, which `o11n models` writes, and null for a model without `files.json`
>>>>>>> @stamp
- `servedModelNames`, `extraArgs` and `environment` are `vllm serve`'s, for the model on its vLLM.

## A server

`service.vllm.hosts.<host>.servers.<name>` (`org/services/vllm.nix`) attaches the entry it `serves`, by default the
entry of its own name, to the host:

- `allowedGPUs`, `extraArgs` and `environment` are `vllm serve`'s on the host, as what the host's cards hold: its
  `extraArgs` follow its entry's, and its `environment` goes over its entry's
- `enable`, true by default: a server that isn't enabled isn't on the host at all, neither built nor downloaded nor
  reported, and a chat or a home that names it leaves it out
- `run`, true by default: a server that doesn't run is built, its model downloaded and it's reported, with
  `"run": false`, but it has no container and nothing answers at its name, and a chat or a home that names it leaves it
  out
- an `extraArgs` of either that sets `--chat-template` or `--trust-request-chat-template` fails evaluation, as do a
  revision that isn't a commit and a model or template outside the store.

A host serves another model when a server `serves` another entry, or another server, of another name, replaces it: what
names the one it replaces, a chat's or a home's `models` (`docs/parts/chat.md`, `docs/parts/assistant.md`), then names
one that isn't there, which fails evaluation. An entry no server serves stays in the library, and its model in the
caches of the hosts that downloaded it: one served there again starts as soon as its container does.

## On the vpn

Each server that's enabled is on the service's `vpn`, over http, which the vpn encrypts, as two names in its namespace,
that of its entry's `label` and that of its entry's name, as `qwen3-8b-0123456.data.example.com` and
`qwen3-8b.data.example.com`; the report is at the service's own name there, `vllm-<host>.<namespace>`, as any service's
on its vpn (`org/vpn.nix`, `docs/parts/vpns.md`).

- An entry's `label` is `<name>-<revision>`, of the first 7 characters of its `revision`, or of the hash of its model's
  store path for a model in the store (`org/services/vllm-library.nix`): a new revision of its model is a new name, and
  its name alone is whichever revision the org pins.
- A server's address on the vpn is `<prefix>:fffe:<entry id>:<uid>:<id>`, of its entry's `id` and the service's, beside
  the `ffff` of the principals there, and it listens on port 8000 of `<loPrefix>:ffff:<entry id>:<uid>:<id>`, beside the
  0 of the principals' addresses on loopback, as the report does of the service's own, `<loPrefix>::<uid>:<id>`
  (`org/services/vllm.nix`, `org/principal.nix`). nginx, on port 80 of its address on the vpn (`nixos/nginx.nix`), hands
  what the vpn's addresses send there to its address on loopback, from that address, which is all its container lets in
  besides `localhost`; a server that doesn't run has none.
- A name on a vpn is one thing's: two servers of one entry, or an entry named as another thing on the vpn is, as a host,
  fail evaluation, as do two entries with one id.
- The weights of a model, its `model` at its `revision`, have one server that's enabled in the org, as what imports the
  reports keys them: two fail evaluation, whatever their entries.
- A server whose entry's name isn't lowercase letters, digits and inner hyphens, or whose `label` is longer than a DNS
  label's 63 characters, fails evaluation, as does a host with servers or a report but not on the service's `vpn`.

<<<<<<< signed
=======
## Its engine

chatddx names what a server serves by its engine, the sha256 of what pins how vLLM computes there: the card it runs on
and the host's driver, its vLLM's version and the store path of its runtime, its model's files at its revision, its chat
template's hash, its `extraArgs`, and its environment but the host's and the network's (chatddx-administration/chatddx,
`src/chatddx/factors/engine.py`). `chatddx import-engine` reads them from the report, and a server that doesn't answer
to its engine is reported as `endpoint.served_name`.

A server answers to its engine first, then to its entry's `servedModelNames`, or its model when the entry names none,
when evaluation knows all of it (`nixos/services/vllm.nix`, `lib/engine-digest.nix`):

- `service.vllm.hosts.<host>.gpus` (`org/services/vllm.nix`) declares the host's cards by index, each's `name`,
  `memoryMiB` and `computeCapability` as `nvidia-smi` has them, as
  `[{ name = "NVIDIA GeForce RTX 5090", memoryMiB = 32607, computeCapability = "12.0" }]`, of which the server's
  `allowedGPUs` is one; the driver is the version of the host's `hardware.nvidia.package`
- its entry's `files` and a commit as its `revision`.

A server without them, or on more than one card, answers as its entry says alone, and a server on a card `gpus` doesn't
declare, when it declares any, fails evaluation. Any of what an engine pins changes it, a nixpkgs that moves the
server's runtime as much as a new driver, and with it the name chatddx asks the server by.

>>>>>>> @stamp
## The models

`o11n models [entry]...` (`crates/o11n/src/models.rs`), on the operator's machine, asks the Hugging Face Hub, at
`HF_ENDPOINT` and with `HF_TOKEN` if they're set, for the commit the `main` of each entry's model is at, every entry's
<<<<<<< signed
but those in the store by default, and writes it as `refs/main` and the model's `chat_template.jinja` at that commit
beside it, in `library/`, and stages them; no host is asked. A model without a `chat_template.jinja` at that commit
fails it. `HF_TOKEN="$(o11n secret show store-huggingface hf-token)"` asks with the store's own.
=======
but those in the store by default, and writes it as `refs/main`, the sha256 of each of the model's files at that commit
as `files.json`, the Hub's own of those Git LFS keeps and of a download of the others, and the model's
`chat_template.jinja` at that commit beside it, in `library/`, and stages them; no host is asked. A model without a
`chat_template.jinja` at that commit fails it. `HF_TOKEN="$(o11n secret show store-huggingface hf-token)"` asks with the
store's own.
>>>>>>> @stamp

On the host, `vllm-download-<name>` downloads a server's model at its `revision` with `hf download`, as the
`huggingface` store and with its `hf-token`, a Hugging Face access token, which a gated model takes and which the store
grants the hosts that read it (`nixos/huggingface.nix`), unless its mark is there, and leaves a mark of it in
`/srv/models/downloaded`, which the server's container waits for: until it's there, the container's start is skipped,
and the download starts it once it has finished (`nixos/services/vllm.nix`). A switch or a boot starts the download and
doesn't wait for it, and one that fails is tried again every 5 minutes. A server whose `revision` changes is down until
its download finishes.

## A server's container

`nixos/services/vllm.nix`: a server's container, `vllm-<name>`, reaches loopback alone, with the host's cards, the cache
read-only and offline, and a home of its own for vLLM's caches. `vllm-report`, with `report.enable`, says what each
server that's enabled runs, from the store paths to the arguments, and its `url` on the vpn, and asks a server that runs
what it serves (`nixos/services/vllm-report.py`), as `o11n.vllm.report/2`, which has a server's `run`, `address`,
`label` and `url` where `/1` had its `host`.

vLLM 0.34.0's kernel warmup imports quack on CUDA, for MiniMax-M3's kernels, whatever the model. A vLLM of 0.34.0 or
later that leaves `quack-kernels` out of its dependencies, as NixOS/nixpkgs#572573's does, gets it on the server's
`PYTHONPATH` from its own package set, with what of its own vLLM lacks, and isn't rebuilt (`nixos/services/vllm.nix`).
FlashInfer compiles a kernel it has no ahead-of-time build of when it's first used, as the `xqa` decode kernel for
Qwen3.8 at `--attention-backend=FLASHINFER`, with nixpkgs' ninja, which runs its commands with the `sh` of `PATH` rather
than `/bin/sh`, so the server's `PATH` has bash; without it, ninja fails with `posix_spawn: No such file or directory`.
It links what it compiles from lib64 and lib64/stubs under its `CUDA_HOME`, where nixpkgs' `cudatoolkit` has lib and
lib/stubs alone, so the server's `FLASHINFER_EXTRA_LDFLAGS` adds those; without them, ld fails with
`cannot find -lcudart` and `-lcuda`.

## Building vLLM

What a server's vLLM takes to build depends on its nixpkgs, and building one with CUDA is the most a host's build asks
for:

- With `cudaSupport`, nixpkgs marks its vLLM `broken = cudaSupport` on nixos-unstable from 2026-08-20, 0.24.0 then, to
  0.34.0 on 2026-11-27, and at o11n's nixpkgs, 0.32.0; at NixOS/nixpkgs of 2026-08-15, 0.24.0 isn't, and
  `cache.nixos-cuda.org` holds it. A broken one evaluates with `allowBroken`, which changes no derivation, so it builds
  as nixpkgs would have.
- `cache.nixos-cuda.org` holds what a broken vLLM is built from, torch, nccl, cuDNN and FlashInfer among them, about 11
  GiB, so what's left to build is vLLM, vllm-flash-attn, flashmla, the sources they fetch and xgrammar where the overlay
  replaces it.
- vLLM builds its kernels for each of nixpkgs' `cudaCapabilities`, nine of them from 7.5 to 12.1, and where it takes
  `flashinfer-jit-cache`, as with NixOS/nixpkgs#572573, that builds FlashInfer's ahead-of-time kernels for each of them
  too, in a derivation each. `service.vllm.hosts.<host>.cudaCapabilities`, the capabilities of the host's cards, as
  `[ "12.0" ]` for an RTX 5090, builds both for those alone (`nixos/services/vllm.nix`): each server's vLLM gets the
  `cudaPackages` of its nixpkgs with those capabilities alone, and `gpuTargets` with them, as `TORCH_CUDA_ARCH_LIST` and
  `CUTLASS_NVCC_ARCHS_ENABLED` say, and `flashinfer-jit-cache` with them, but keeps the `nccl` of its own nixpkgs, which
  `cache.nixos-cuda.org` holds, as nccl and gdrcopy would build otherwise. `cudaCapabilities` in the nixpkgs config
  itself would rebuild torch.
- `overlays/xgrammar.nix` puts xgrammar 0.2.3 (`packages/xgrammar.nix`) where nixpkgs' own is older, as 0.1.33 at that
  nixpkgs; GCC 16 fails 0.2.3 with `-Werror=array-bounds`, which nixpkgs' 0.2.8 accommodates.
- A build doesn't swap: nix-daemon's unit has `MemorySwapMax=0` (`nixos/org/nix.nix`), so a build that outgrows RAM, as
  vLLM's can with a job for each core, is killed rather than thrash the host. `disk-layouts/main-server-ai.nix` gives
  swap 8G, and a host formatted with it before keeps the 64G it had.
- A host builds on its `builders` (`docs/parts/vpns.md`), a build handed to its nix-daemon included. A build started
  before the host has them stays on the host, and one its daemon drops, as when a switch changes its `nix.conf`, goes on
  from what it had built when it's started again.

## Before a build

What a new nixpkgs, vLLM, model or card asks of a server, as serving Qwen3.8-27B-NVFP4 with NixOS/nixpkgs#572573's vLLM
0.34.0 on an RTX 5090 found:

- Build what the server evaluates to, `nix path-info --derivation` of
  `nixosConfigurations.<host>.config.containers.vllm-<name>.path`, rather than a vLLM picked by hand: #572573's vLLM
  takes `python3Packages`, Python 3.14 at its nixpkgs, where nixpkgs' own takes `python313Packages`, and a vLLM of the
  other Python shares none of the server's Python closure, from torch to FlashInfer.
- `cache.nixos-cuda.org` holds nixpkgs' own builds, so a pull request's nixpkgs builds more than vLLM: at #572573's, the
  Python 3.14 set's nvidia-cudnn-frontend, flashinfer-python and `flashinfer-jit-cache` for 12.0, about 3300 compiler
  runs, were built too, and the build took hours.
- The host's driver has to run the PTX of the server's CUDA: `nvidia-smi`'s CUDA UMD version at least the
  `cudaPackages.cudaMajorMinorVersion` of the server's nixpkgs, 13.5 at #572573's, where R615.78.08's is 13.4.
  vllm-flash-attn builds FA2 for `8.0+PTX` alone, which vLLM's `cuda_archs_loose_intersection` picks for any target of
  8.0 or above, so on a 12.0 card FA2 runs from PTX the driver compiles at start, and a driver of an older CUDA fails it
  with `cudaErrorUnsupportedPtxVersion`; the rest of vLLM, and FlashInfer, has kernels for the card. On a 12.0 card FA2
  is vLLM's first attention backend for the decoder, and for the vision encoder of a multimodal model:
  `--attention-backend=FLASHINFER` and `--mm-encoder-attn-backend=TORCH_SDPA` keep a server off it.
- A model with linear attention layers, as Qwen3.8's, takes a Mamba cache block for each sequence it decodes, so
  `--max-num-seqs`, 256 by default, has to fit in what the weights leave.
- vLLM's engine holds about 3.5 GiB, its CUDA context and what loads into it, before it measures the card's free memory
  at start, and counts it as another process's: on an RTX 5090 with nothing else on it, 27.91 of 31.44 GiB are free
  then. `--gpu-memory-utilization`, 0.92 by default, above that share, 0.888, fails at start ("less than desired GPU
  memory utilization"), and up to it leaves the KV cache nothing once warmup has run ("No available memory for the cache
  blocks"), as it plans for memory the engine already holds.
- What's left after warmup is the KV cache's, which `--kv-cache-memory` sets in bytes, skipping vLLM's memory profiling
  but not the check at start: Qwen3.8-27B-NVFP4 at `--max-num-seqs=4` took 24.27 GiB for its weights and non-torch
  memory, 1.73 GiB for its peak activation and 0.17 GiB for CUDA graphs, which leaves 1.6 GiB,
  `--kv-cache-memory=1715515904`, with `--gpu-memory-utilization=0.88` to pass the check at start. In the model's bf16,
  that holds 17472 tokens, about 96 KiB each.
- `--kv-cache-dtype=fp8` halves a token's share: the same 1.6 GiB holds 34952 tokens, about 48 KiB each. FlashInfer's
  `nvfp4` KV cache takes a 10.0 card.
- With the KV cache's size set, `nvidia-smi` tells what's left of the card. With `--language-model-only`, which leaves
  the vision tower out, and `--max-num-seqs=2`, 2055 MiB were free after start, and 1793 MiB once a 25034-token prompt
  had run, the first of which takes 262 MiB more. `--kv-cache-memory=3058696192`, 2917 MiB, about 62k tokens, leaves 493
  MiB free after it, and a prompt of about 58k tokens leaves as much, so `--max-model-len=61440`. A smaller
  `--max-num-batched-tokens` lowers the peak activation, which a longer `--max-model-len` would need.
- `--enable-prefix-caching` keeps the state of a linear attention layer at block boundaries alone (vLLM's
  `mamba_cache_mode`, `align`): the second of two of the same 25034-token prompt reused all but about 1000 of its
  tokens.
- FlashInfer's autotuning runs out of CUDA memory at start on an RTX 5090 unless `--no-enable-flashinfer-autotune`.

## Work in progress

- vLLM 0.32.0 with CUDA fails at vllm-flash-attn's FA3 (`hopper/utils.h`: "argument list for class template
  `cute::SM100_MMA_F8F6F4_SS` is missing"), where nixpkgs links vLLM's CUTLASS, v4.7.1, in place of flash-attention's
  own submodule. With that submodule, a commit of 2025-03-21 just before v3.9, FA3 fails too (`hopper/epilogue_fwd.hpp`:
  no `sm90_get_smem_store_op_for_accumulator` matches), so it needs a newer CUTLASS than its own.
- NixOS/nixpkgs#553566 marked vLLM broken with CUDA, saying no more than that its 0.28.0 update would fix it, which it
  didn't. NixOS/nixpkgs#572573, a draft, builds it at nixpkgs' 0.34.0: it keeps CUTLASS v4.7.1 and backports two
  flash-attention commits for it, fixes the builds of DeepGEMM and DeepJIT, gives vLLM CUDA_HOME at runtime, and unmarks
  it. Its author served Qwen3.8-27B-NVFP4 with it on a Blackwell card with `cudaCapabilities = [ "12.0" ]`, on NVIDIA's
  R615 driver; on R595, vLLM crashed at start with `cudaErrorUnsupportedPtxVersion`, as a driver of an older CUDA than
  the PTX's does ("Before a build"). It leaves `quack-kernels` out of vLLM's dependencies, as only FA4's, which vLLM
  0.34.0's warmup imports too ("A server's container").
- No driver `nixos/nvidia.nix` pins runs the PTX of CUDA 13.5, nor does vllm-flash-attn build FA2 for the host's
  `cudaCapabilities`, either of which would let a server at #572573's nixpkgs run FA2.
- vLLM and `flashinfer-jit-cache` run a compiler for each of `NIX_BUILD_CORES`, the `cores` of the host that builds
  them, a builder's own for a build handed to it: FlashInfer's sm120 kernels, with 24, outgrew a builder's 64 GB.
- Evaluation doesn't know what an entry takes of a host, its cards' memory and capability, nor what a host has: a server
  whose entry doesn't fit its host fails at start, with what vLLM says.
- Nothing removes a model from a host's cache: an entry no server there serves keeps its model's tens of GB, until a
  garbage collection that weighs what else a host keeps does.
