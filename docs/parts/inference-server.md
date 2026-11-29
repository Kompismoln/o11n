# Inference server

A host with the `inference-server` role serves models with vLLM: its role's `vllm` service runs each of the host's
`service.vllm.hosts.<host>.servers` in a container of its own, on the host's NVIDIA cards, from the models in the
`huggingface` store's cache, and nothing downloads a model but its operator (`roles/inference-server.nix`,
`nixos/services/vllm.nix`, `nixos/huggingface.nix`).

```toml
[service.vllm]
id = 9
grants = ["host:inference-server"]
principal.hasHome = true
principal.groups = ["video", "render", "huggingface"]

[service.vllm.hosts.web]
report = { enable = true, host = "::" }

[service.vllm.hosts.web.servers.qwen3-8b]
nixpkgs = "nixpkgs-vllm"
model = "Qwen/Qwen3-8B-AWQ"
host = "::"
port = 12009
extraArgs = ["--max-model-len=8192", "--enable-prefix-caching"]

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

## A server

`service.vllm.hosts.<host>.servers.<name>` (`org/services/vllm.nix`):

- `nixpkgs` names the org's input whose vLLM the server runs, or null for the host's: each server's package set is
  imported from it with the host's nixpkgs config and overlays, so a server moves only when its input does
- `model` is a Hugging Face model ID, or a path in the Nix store; `revision`, the model's commit in the host's cache,
  and `chatTemplate`, the template every request goes through, are by default the org's
  `hosts/<host>/details/models--<org>--<name>/refs/main` and `chat_template.jinja`, which the operator copies from the
  host's cache once `hf download` has put the model there
- `servedModelNames`, `host`, `port`, `extraArgs`, `environment` and `allowedGPUs` are `vllm serve`'s, but that
  `extraArgs` can't set `--chat-template` or `--trust-request-chat-template`, which fail evaluation, as do a revision
  that isn't a commit and a model or template outside the store.

`nixos/services/vllm.nix`: a server's container, `vllm-<name>`, reaches loopback alone, with the host's cards, the cache
read-only and offline, and a home of its own for vLLM's caches; a server on any address but loopback is served at the
host's addresses on its vpns. `vllm-report`, with `report.enable`, says what each server runs, from the store paths to
the arguments (`nixos/services/vllm-report.py`).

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

## Work in progress

- vLLM 0.32.0 with CUDA fails at vllm-flash-attn's FA3 (`hopper/utils.h`: "argument list for class template
  `cute::SM100_MMA_F8F6F4_SS` is missing"), where nixpkgs links vLLM's CUTLASS, v4.7.1, in place of flash-attention's
  own submodule. With that submodule, a commit of 2025-03-21 just before v3.9, FA3 fails too (`hopper/epilogue_fwd.hpp`:
  no `sm90_get_smem_store_op_for_accumulator` matches), so it needs a newer CUTLASS than its own.
- NixOS/nixpkgs#553566 marked vLLM broken with CUDA, saying no more than that its 0.28.0 update would fix it, which it
  didn't. NixOS/nixpkgs#572573, a draft, builds it at nixpkgs' 0.34.0: it keeps CUTLASS v4.7.1 and backports two
  flash-attention commits for it, fixes the builds of DeepGEMM and DeepJIT, gives vLLM CUDA_HOME at runtime, and unmarks
  it. Its author served Qwen3.8-27B-NVFP4 with it on a Blackwell card with `cudaCapabilities = [ "12.0" ]`, on NVIDIA's
  R615 driver; on R595, which `nixos/nvidia.nix` pins, vLLM crashed at start with `cudaErrorUnsupportedPtxVersion`, and
  FlashInfer's autotuning ran out of CUDA memory at start unless `--no-enable-flashinfer-autotune`.
- vLLM and `flashinfer-jit-cache` run a compiler for each of `NIX_BUILD_CORES`, the `cores` of the host that builds
  them, a builder's own for a build handed to it: FlashInfer's sm120 kernels, with 24, outgrew a builder's 64 GB.
