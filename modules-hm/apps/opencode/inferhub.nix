{
  lib,
  config,
  ...
}:
let
  cfg = config.hm-module.opencode.inferhub;
  modelDefinition = name: contextLimit: outputLimit: {
    name = name;
    limit.context = contextLimit;
    limit.output = outputLimit;
  };
in
{
  options.hm-module.opencode.inferhub = {
    enable = lib.mkEnableOption "inferhub";
  };

  config = lib.mkIf cfg.enable {
    programs.opencode.settings.providers.inferhub = {
      name = "inferhub.sh";
      package = "@opencode/ai/providers/openai-compatible";
      settings.baseURL = "https://api.inferhub.sh/v1";

      models."deepseek-v4.1-flash" = modelDefinition "DeepSeek V4.1 Flash" 1048576 393216;
      models."deepseek-v4.1-flash-1017" = modelDefinition "DeepSeek V4.1 Flash 1017" 1048576 393216;
      models."deepseek-v4.1-flash-1214" = modelDefinition "DeepSeek V4.1 Flash 1214" 1048576 393216;
      models."qwen3.8-27b" = modelDefinition "Qwen 3.8 27B (qwen3.8-27b)" 262000 131072;
      models."qwen-3.8-27b" = modelDefinition "Qwen 3.8 27B (qwen-3.8-27b)" 262000 131072;
      models."hy4-flash" = modelDefinition "Hy4 Flash" 960000 64000;
      models."gpt-6-luna" = modelDefinition "GPT 6 Luna" 960000 64000;
      models."cerebras/inkling-2-small" = (modelDefinition "Cerebras Inkling 2 Small" 960000 64000) // {
        settings.reasoningEffort = "max";
        variants = [
          {
            id = "low";
            reasoningEffort = "low";
          }
          {
            id = "high";
            reasoningEffort = "high";
          }
          {
            id = "max";
            reasoningEffort = "max";
          }
        ];
      };
    };
  };
}
