{
  pkgs,
  config,
  inputs,
  ...
}:
{
  home.username = "syoch";
  home.homeDirectory = "/home/syoch";
  home.stateVersion = "25.05";

  programs.home-manager.enable = true;

  imports = [
    inputs.ocdesk.homeManagerModules.ocdesk
  ];

  services.ocdesk = {
    enable = true;
    opencodeDb = "${config.home.homeDirectory}/.local/share/opencode/opencode.db";
    # OpenCode V2 needs the V2 plugin implementation; the ocdesk module default
    # still bundles the V1 plugin.ts. Point it at the V2 bundle.
    plugin.package = pkgs.free-fallback-v2;
  };

  nix.settings.allow-import-from-derivation = true;

  hm-module.opencode.enable = true;
  hm-module.opencode.package = pkgs.opencode2;
  hm-module.opencode.openchamber.enable = true;
  hm-module.opencode.restart.enable = true;
  hm-module.opencode.tasks.enable = true;
  hm-module.opencode.agents.enable = true;
  hm-module.opencode.design-agent.enable = true;
  hm-module.opencode.lead-agent.enable = true;
  hm-module.opencode.memory-tool.enable = true;
  hm-module.opencode.global-agents.enable = true;
  hm-module.opencode.free-fallback.enable = true;
  hm-module.opencode.verify.enable = true;

  hm-module.zsh.enable = true;

  programs.zsh.shellAliases."opencode" = "OPENCODE_ENABLE_EXA=1 opencode";
}
