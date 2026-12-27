{
  lib,
  pkgs,
  ...
}:
{
  home.username = "syoch";
  home.homeDirectory = "/home/syoch";
  home.stateVersion = "25.05";

  programs.home-manager.enable = true;

  #* Desktop environment
  hm-module.theme-setting.enable = true;
  hm-module.hyprland-utils.enable = true; # DE
  hm-module.ags.enable = true; # Bar Implementation
  hm-module.mako.enable = true; # Notifications
  hm-module.wayvnc.enable = true; # VNC Server
  hm-module.i18n.enable = true;

  # Apps
  hm-module.zsh.enable = true;
  hm-module.nvim.enable = true;
  hm-module.tmux.enable = true;
  hm-module.git.enable = true;
  hm-module.ssh.enable = true;
  hm-module.wezterm.enable = true;
  hm-module.firefox.enable = true;
  # hm-module.obs-studio.enable = true;
  hm-module.syncthing.enable = true;
  hm-module.prismlauncher.enable = true;
  programs.joplin-desktop.enable = true;
  programs.vscode.enable = true;
  programs.vscode.package = pkgs.unstable.vscode;
  services.tailscale-systray.enable = true;

  hm-module.gpg-agent.enable = true;
  nix.package = pkgs.nix;
  nix.settings.allow-import-from-derivation = true;
  nix.extraOptions = ''
    !include access-tokens.conf
  '';

  home.packages = [
    pkgs.nwg-displays
    pkgs.nwg-look
    pkgs.vlc

    pkgs.ghidra
    pkgs.pkgs.gimp
    pkgs.pavucontrol

    pkgs.p7zip
    pkgs.nixd
    pkgs.libreoffice
    pkgs.imhex
    pkgs.github-cli
    # pkgs.nix-auth
  ];
  hm-module.opencode.enable = true;
  hm-module.opencode.package = pkgs.opencode2;
  hm-module.opencode.openchamber.enable = true;
  hm-module.opencode.agents.enable = true;
  hm-module.opencode.memory-tool.enable = true;
  hm-module.opencode.global-agents.enable = true;
  hm-module.opencode.verify.enable = true;
  # opencode / openchamber servers now run in laptop.agent.syoch.org.
  systemd.user.services.opencode = lib.mkForce { };
  systemd.user.services.openchamber = lib.mkForce { };
  programs.zsh.shellAliases."opencode" = "OPENCODE_ENABLE_EXA=1 opencode";
}
