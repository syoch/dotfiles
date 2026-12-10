{
  pkgs,
  ...
}:
{
  home.username = "syoch";
  home.homeDirectory = "/home/syoch";
  home.stateVersion = "25.05";

  programs.home-manager.enable = true;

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
  hm-module.opencode.verify.enable = true;

  hm-module.zsh.enable = true;

  programs.zsh.shellAliases."opencode" = "OPENCODE_ENABLE_EXA=1 opencode";
}
