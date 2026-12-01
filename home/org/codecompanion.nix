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
  config = lib.mkIf (home.models != [ ]) {
    inherit (served) assertions;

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
        );
        interactions = lib.genAttrs [ "chat" "inline" "cmd" "background" ] (_: {
          adapter = default;
        });
      };
    };
  };
}
