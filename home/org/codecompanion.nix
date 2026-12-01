{
  home,
  lib,
  org,
  pkgs,
  ...
}:
let
  served = import ../../lib/vllm-models.nix { inherit lib org; } {
    subject = "home ${home.name} chats with";
    host = home.hostname;
    inherit (org.host.${home.hostname}) vpns;
    inherit (home) models;
  };

  searxng = import ../../lib/searxng.nix { inherit lib org; } {
    subject = "home ${home.name} searches with";
    host = home.hostname;
    inherit (org.host.${home.hostname}) vpns;
    inherit (home) search;
  };

  # Fact: CodeCompanion's web_search tool asks an adapter of its own, which it has none of for SearXNG.
  searchAdapter = {
    __raw = ''
      function()
        return {
          name = "searxng",
          formatted_name = "SearXNG",
          roles = { llm = "assistant", user = "user" },
          opts = { method = "GET" },
          url = "''${url}/search?format=json&q=''${query}",
          env = { url = ${lib.generators.toLua { } searxng.url} },
          headers = { Accept = "application/json" },
          schema = { model = { default = "searxng" } },
          handlers = {},
          methods = {
            tools = {
              web_search = {
                setup = function(self, _, data)
                  self.env = vim.tbl_deep_extend("force", self.env or {}, { query = vim.uri_encode(data.query) })
                end,
                callback = function(_, data)
                  if data.status >= 300 then
                    return { status = "error", content = string.format("Error %s", data.status) }
                  end
                  local ok, body = pcall(vim.json.decode, data.body)
                  if not ok or type(body) ~= "table" or type(body.results) ~= "table" or #body.results == 0 then
                    return { status = "error", content = "No results found" }
                  end
                  local out = {}
                  for i, result in ipairs(body.results) do
                    if i > 5 then
                      break
                    end
                    table.insert(out, { title = result.title or "", url = result.url, content = result.content or "" })
                  end
                  return { status = "success", content = out }
                end,
              },
            },
          },
        }
      end
    '';
  };

  adapterName = model: "${model.host}-${model.name}";

  # Fact: vLLM's reasoning parser streams a model's thinking as `reasoning`, and older vLLMs as `reasoning_content`.
  adapter = model: {
    __raw = ''
      function()
        return require("codecompanion.adapters").extend("openai_compatible", ${
          lib.generators.toLua { } {
            formatted_name = "${model.host}'s ${model.name}";
            env = {
              inherit (model) url;
              api_key = "o11n";
            };
            schema.model = {
              default = model.id;
              choices = [ model.id ];
            };
            handlers.parse_message_meta = lib.generators.mkLuaInline ''
              function(self, data)
                local extra = data.extra
                local reasoning = extra and (extra.reasoning or extra.reasoning_content)
                if reasoning then
                  data.output.reasoning = { content = reasoning }
                  if data.output.content == "" then
                    data.output.content = nil
                  end
                end
                return data
              end
            '';
          }
        })
      end
    '';
  };

  default = adapterName (lib.head served.models);
in
{
  config = lib.mkMerge [
    {
      assertions = lib.optional (home.search != null) {
        assertion = home.models != [ ];
        message = "home ${home.name} searches with ${home.search}, but chats with no model: name the vLLM servers its editor chats with as models under [host.${home.hostname}.home.${home.username}].";
      };
    }
    (lib.mkIf (home.models != [ ]) {
      assertions = served.assertions ++ searxng.assertions;

      # Dependency: codecompanion's fetch_webpage tool runs `markitdown`.
      home.packages = [ pkgs.markitdown ];

      programs.nixvim.plugins.codecompanion = {
        enable = true;
        settings = {
          adapters.http = {
            opts.show_presets = false;
          }
          // lib.listToAttrs (
            map (model: lib.nameValuePair (adapterName model) (adapter model)) served.models
          )
          // lib.optionalAttrs (home.search != null) {
            searxng = searchAdapter;
          };
          interactions =
            lib.recursiveUpdate
              (lib.genAttrs [ "chat" "inline" "cmd" "background" ] (_: {
                adapter = default;
              }))
              (
                lib.optionalAttrs (home.search != null) {
                  chat.tools.web_search.opts.adapter = "searxng";
                }
              );
        };
      };
    })
  ];
}
