{
  pkgs,
  lib,
  config,
  ...
}:
let
  cfg = config.hm-module.playwright-mcp;
in
{
  options.hm-module.playwright-mcp = {
    enable = lib.mkEnableOption "playwright-mcp";
  };

  config = lib.mkIf cfg.enable {
    systemd.user.services.chromium-cdp = {
      Unit.Description = "Chromium CDP Server";
      Service = {
        ExecStart =
          let
            chromium-headless = "${pkgs.chromium}/bin/chromium --headless --remote-debugging-port=9222 --user-data-dir=%h/.cache/chromium-cdp --no-first-run --disable-gpu --no-sandbox";
            chromium-headed = "${pkgs.chromium}/bin/chromium --remote-debugging-port=9222 --user-data-dir=%h/.cache/chromium-cdp --no-first-run --no-sandbox";
          in
          "${pkgs.bash}/bin/bash -c 'if [ \"$CHROMIUM_HEADED\" = \"1\" ]; then exec ${chromium-headed}; else exec ${chromium-headless}; fi'";
        Restart = "on-failure";
        RestartSec = 5;
      };
      Install.WantedBy = [ "default.target" ];
    };

    systemd.user.services.chromium-cdp-restart = {
      Unit.Description = "Restart the shared CDP browser (reap zombie service workers)";
      Service = {
        Type = "oneshot";
        ExecStart = "${pkgs.systemd}/bin/systemctl --user restart chromium-cdp.service";
      };
    };

    systemd.user.timers.chromium-cdp-restart = {
      Unit.Description = "Daily restart of the shared CDP browser";
      Timer = {
        OnCalendar = "*-*-* 03:00:00";
        Persistent = false;
      };
      Install.WantedBy = [ "timers.target" ];
    };

    # Playwright MCP server, always-on with HTTP transport (:8931).
    # Attaches every browser session to the shared chromium-cdp instance.
    # Provisioned by home.activation.opencodeMcp (~/.local/share/opencode-mcp);
    # store node binary is used because the user service PATH lacks node.
    systemd.user.services.playwright-mcp = {
      Unit = {
        Description = "Playwright MCP Server (HTTP transport)";
        Requires = [ "chromium-cdp.service" ];
        After = [ "chromium-cdp.service" ];
      };
      Service = {
        ExecStart = "${pkgs.nodejs}/bin/node ${config.home.homeDirectory}/.local/share/opencode-mcp/node_modules/@playwright/mcp/cli.js --port 8931 --host 0.0.0.0 --cdp-endpoint http://localhost:9222";
        Restart = "on-failure";
        RestartSec = 5;
      };
      Install.WantedBy = [ "default.target" ];
    };

    programs.mcp.enable = true;
    programs.mcp.servers."playwright" = {
      enabled = true;
      url = "http://localhost:8931/mcp";
    };

    # Ensure @playwright/mcp is installed for the playwright-mcp.service.
    # IMPORTANT: this lives in its own prefix (~/.local/share/opencode-mcp),
    # NOT in ~/.config/opencode/package.json — opencode rewrites that file on
    # startup and strips dependencies it does not manage itself.
    # The package.json is written via node (no shell heredoc: indented
    # terminators inside the Nix string silently swallow the rest of the
    # activation script).
    # Provisions the @playwright/mcp npm package used by
    # playwright-mcp.service.
    home.activation.opencodeMcp = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      mkdir -p "$HOME/.local/share/opencode-mcp"
      if [ ! -f "$HOME/.local/share/opencode-mcp/package.json" ]; then
        ${pkgs.nodejs}/bin/node -e 'require("fs").writeFileSync(process.env.HOME + "/.local/share/opencode-mcp/package.json", JSON.stringify({ type: "module", dependencies: { "@playwright/mcp": "latest" }, devDependencies: {} }, null, 2) + "\n")'
      fi

      if [ ! -d "$HOME/.local/share/opencode-mcp/node_modules/@playwright/mcp" ]; then
        ${lib.getExe pkgs.bun} install --cwd "$HOME/.local/share/opencode-mcp" --no-save
      fi
    '';
  };
}
