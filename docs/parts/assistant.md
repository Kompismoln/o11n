# Assistant

A home's `models` are the org's vLLM servers (`docs/parts/inference-server.md`) its editor chats with: with any, a home
whose roles take `home/org/ide.nix`, as `cli-devstation`'s do, has CodeCompanion in its Neovim, for a chat beside the
code, edits of a selection and the command line (`home/org/codecompanion.nix`, `org/home.nix`).

```toml
[host.pelle.home]
alice.roles = ["cli-devstation"]
alice.models = [
  { host = "gpu", server = "qwen38-27b" },
  { host = "pelle", server = "qwen3-8b" },
]
```

## Models

`models` names the servers in its order, each by its host and its name under `service.vllm.hosts.<host>.servers`, as a
chat's do (`docs/parts/chat.md`, "Models"):

- The editor reaches a server at the name of its entry's `label` on the service's vpn, the home's own host's included; a
  home whose host isn't on that vpn, or doesn't reach the server's host there, or a server that isn't there, fails
  evaluation (`lib/vllm-models.nix`). A server that isn't enabled, or doesn't run, is left out, and a home with none
  left has no CodeCompanion.
- Each is an adapter of CodeCompanion's `openai_compatible` named `<host>-<server>`, which asks for the name vLLM
  answers to and lists it without asking the server; CodeCompanion's own adapters, for hosted models, aren't offered.
- The first is the adapter of each of CodeCompanion's interactions, its chat, its inline edits, its command line and
  what it runs in the background; another is picked in the chat.
- A model's thinking, which vLLM's reasoning parser streams apart, as `--reasoning-parser` has it, shows as the answer's
  reasoning. A server without one streams it within the answer.
- CodeCompanion's tools, and their descriptions, go with each request of a chat that uses them: a server's
  `--max-model-len` has to hold them, and with tools a server needs `--enable-auto-tool-choice` and a
  `--tool-call-parser`.

## Web search

CodeCompanion's `web_search` tool searches with the SearXNG of the host the home's `search` names
(`docs/parts/search.md`), as the five results it ranks first, or, without one, DuckDuckGo, from the home's host, and its
`fetch_webpage` tool reads a page with `markitdown`, which the home has. A chat uses them as it's given them, with
`@{web_search}` and `@{fetch_webpage}`. CodeCompanion has no adapter for SearXNG, so the home has one of its own, which
asks SearXNG for JSON (`home/org/codecompanion.nix`); a home that searches and chats with no model fails evaluation.
