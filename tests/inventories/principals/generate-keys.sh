#!/usr/bin/env bash
# Usage: from an inventory without enc/ or keys/, with nix, o11n and sops on PATH, creates what its hosts' systems
# read. keys/root-1 is committed on purpose: a throwaway root identity that protects nothing but this inventory's
# secrets.

set -euo pipefail

cd "$(dirname "$(readlink -f "$0")")"
export SOPS_AGE_KEY_FILE=$PWD/keys/root-1

# Accommodating for an inventory, which is no flake: the tools read its export from a file.
export O11N_EXPORT O11N_ORG_ROOT=$PWD
O11N_EXPORT=$(mktemp)
trap 'rm -f "$O11N_EXPORT"' EXIT
nix eval --json --impure --expr "(builtins.getFlake \"git+file://$(cd ../../.. && pwd)\").fromInventory { path = $PWD; inputs = import ./inputs.nix; }" \
    --apply 'outputs: outputs.org.export' >"$O11N_EXPORT"

mkdir -p enc keys public-keys

o11n identity create root-1
o11n identity create host-test-host
o11n identity create store-huggingface
o11n secret generate store-huggingface hf-token --from <(printf %s hf_principals)
