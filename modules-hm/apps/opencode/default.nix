{
  pkgs,
  lib,
  config,
  ...
}:
with lib;
let
  cfg = config.hm-module.opencode;
  dotfiles = "${config.home.homeDirectory}/dotfiles";
  opencodeSrc = "${dotfiles}/modules-hm/apps/opencode";

in
{
  options.hm-module.opencode = {
    enable = mkEnableOption "opencode";
    package = mkOption {
      type = types.package;
      default = pkgs.opencode;
      description = "The opencode package to use.";
    };
    agents = {
      enable = mkEnableOption ''
        .agents catalog management + bridge plugin.
        Symlinks ~/.agents to config/agents, enables agents_* tools for
        catalog management, and activates agents-bridge plugin that scans
        SKILL.md trees and injects a compact catalog block into the system prompt.
      '';
    };

    memory-tool = {
      enable = mkEnableOption ''
        memory tools: durable long-term memory at project (.agents/memory/) and global (~/.agents/memory/)
        scope. memory_save (save|overwrite|append) / get / list / remove.
      '';
    };

    global-agents = {
      enable = mkEnableOption ''
        manage ~/.config/opencode/AGENTS.md (global agent instructions:
        native-first processing, lossless collection, /tmp workspace
        protection, .agents catalog and knowledge-driven skill promotion
        flow). Source: opencode/AGENTS.global.md.
      '';
    };

    serverPassword = mkOption {
      type = types.str;
      default = "HVSetRjgsqIV9ttSIKCGDPKiF8dGreBf";
      description = ''
        Fixed HTTP basic auth password for the opencode server
        (OPENCODE_SERVER_PASSWORD). OpenCode V2 requires basic auth on its own
        API and generates a random password on every start when none is given,
        so a fixed value is what lets the local clients (the desktop nginx
        vhost, the Talk receiver on sv01) authenticate without scraping the
        journal.
      '';
    };

    openchamber = {
      enable = mkEnableOption ''
        OpenChamber web UI (prebuilt @openchamber/web npm tarball, see
        packages/openchamber-prebuilt). Runs its bundled OpenCode server against
        the same config dir as opencode.service.
      '';

      package = mkOption {
        type = types.package;
        default = pkgs.openchamber;
        description = ''
          The OpenChamber package. Defaults to the dotfiles overlay's
          openchamber (packages/openchamber-prebuilt).
        '';
      };

      port = mkOption {
        type = types.port;
        default = 12002;
        description = "Port the OpenChamber web server listens on (loopback).";
      };
    };

    verify = {
      enable = mkEnableOption ''
        the `verify` CLI (packages/verify.nix). Runs the checks a repository
        declares under `.agents/checks/<name>/run` (exit 0 = pass, 77 = skip),
        records results in $XDG_DATA_HOME/opencode/verify/verify.db, and keeps
        per-run logs so `verify log <name>` works without knowing a path.
      '';

      package = mkOption {
        type = types.package;
        default = pkgs.verify;
        description = ''
          The verify CLI package. Defaults to the flake's
          packages.<system>.verify (requires the dotfiles overlay).
        '';
      };
    };

  };

  config = mkIf cfg.enable {
    hm-module.playwright-mcp.enable = true;
    hm-module.opencode.inferhub.enable = true;

    programs.opencode = {
      enable = true;
      package = cfg.package;
      enableMcpIntegration = true;
      settings = {
        experimental.subagent_depth = 3;
        experimental.full_codemode = true;
        experimental.codemode_repl = true;
        agents.general.permissions = [
          {
            action = "subagent";
            resource = "*";
            effect = "allow";
          }
        ];
        permission = {
          webfetch = "allow";
          websearch = "allow";
          "memory_*" = "allow";
        };
      };
    };

    programs.mcp.enable = true;
    programs.mcp.servers."ghidra" = {
      enabled = true;
      url = "http://ghidra.syoch.org:8931/mcp";
    };
    programs.mcp.servers."wine" = {
      enabled = true;
      url = "http://wine.syoch.org:8932/mcp";
    };

    # `verify` — repository check runner (see hm-module.opencode.verify).
    # Checks are declared in each repository under .agents/checks/<name>/run.
    # sqlite3 backs scripts/ocdb (read-only inspection of the opencode DB).
    home.packages = [ pkgs.sqlite ] ++ optionals cfg.verify.enable [ cfg.verify.package ];

    systemd.user.services.opencode = {
      Unit = {
        Description = "OpenCode WebUI";
        Wants = [
          "playwright-mcp.service"
          "chromium-cdp.service"
        ];
        After = [
          "playwright-mcp.service"
          "chromium-cdp.service"
        ];
      };
      Service.ExecStart = "${cfg.package}/bin/opencode serve --hostname 127.0.0.1 --port 12000";
      # OpenCode V2 requires HTTP basic auth on its own API and generates a
      # random password per start when none is given, so a fixed value is what
      # lets the local clients (the desktop nginx vhost, the Talk receiver on
      # sv01) authenticate without scraping the journal.
      #
      # The value is deliberately a committed constant rather than a sops
      # secret: the public entry point (opencode.syoch.org through the
      # Cloudflare tunnel) is gated by Cloudflare Access, and the paths that
      # bypass CF Access are limited to this host's loopback, its nginx over
      # Tailscale, and the reverse tunnel onto sv01's loopback — i.e. this
      # machine, sv01, and Tailscale-authenticated devices. The API password is
      # therefore a protocol requirement, not the security boundary. If the
      # direct path ever becomes reachable by an untrusted network, move this
      # to sops and stop committing it.
      Service.Environment = [
        "OPENCODE_SERVER_PASSWORD=${cfg.serverPassword}"
      ];
      Install.WantedBy = [ "default.target" ];
    };

    # OpenChamber: a second web UI for the same opencode configuration. It
    # starts its own managed OpenCode server (bundled in the package) on a
    # loopback port and proxies it, so it needs the same basic auth password
    # the API requires.
    systemd.user.services.openchamber = mkIf cfg.openchamber.enable {
      Unit = {
        Description = "OpenChamber web UI for OpenCode";
        # OpenChamber runs the OpenCode server bundled in its npm tarball
        # (2.4.6, same version as opencode2) — no dependency on the
        # standalone opencode.service.
        After = [ "network.target" ];
      };
      Service = {
        ExecStart = "${cfg.openchamber.package}/bin/openchamber serve --port ${toString cfg.openchamber.port} --foreground";
        Environment = [
          # Read the same config as opencode.service so the custom V2
          # plugins/tools (agents-bridge, memory, ghidra/wine MCP) are loaded.
          "OPENCODE_CONFIG_DIR=%h/.config/opencode"
          "LANG=C.UTF-8"
          "NODE_ENV=production"
          "OPENCODE_SERVER_PASSWORD=${cfg.serverPassword}"
          "OPENCHAMBER_UI_PASSWORD=syoch-oc" # temporary password (should not be commited).
        ];
        Restart = "on-failure";
        RestartSec = 5;
      };
      Install.WantedBy = [ "default.target" ];
    };

    home.file = mkMerge [
      # agents catalog tools + bridge + ~/.agents symlink
      (mkIf cfg.agents.enable {
        ".agents".source = config.lib.file.mkOutOfStoreSymlink "${dotfiles}/config/agents";
      })

      (mkIf cfg.memory-tool.enable {
        ".config/opencode/plugins/memory".source =
          config.lib.file.mkOutOfStoreSymlink "${opencodeSrc}/memory";
      })

      # global AGENTS.md
      (mkIf cfg.global-agents.enable {
        ".config/opencode/AGENTS.md".source = config.lib.file.mkOutOfStoreSymlink ./AGENTS.global.md;
      })
    ];

    # ── Imperative activation scripts ──────────────────────────────────

    # Ensure package.json and bun install for plugin runtime imports.
    home.activation.opencodePlugins = mkIf cfg.agents.enable (
      lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        # Ensure package.json declares @opencode-ai/plugin.
        # Written via node — no shell heredoc (indented terminators inside
        # the Nix string silently swallow the rest of the script).
        if [ ! -f "$HOME/.config/opencode/package.json" ]; then
          ${pkgs.nodejs}/bin/node -e 'require("fs").writeFileSync(process.env.HOME + "/.config/opencode/package.json", JSON.stringify({ type: "module", dependencies: { "@opencode-ai/plugin": "1.18.31" }, devDependencies: { "@types/bun": "latest" } }, null, 2) + "\n")'
        else
          # Ensure @opencode-ai/plugin is declared. Use a tiny node
          # script to avoid pulling in jq.
          ${pkgs.nodejs}/bin/node -e '
            const fs = require("fs");
            const p = process.env.HOME + "/.config/opencode/package.json";
            const pkg = JSON.parse(fs.readFileSync(p, "utf8"));
            pkg.dependencies = pkg.dependencies || {};
            delete pkg.dependencies["mem0ai"];
            if (!pkg.dependencies["@opencode-ai/plugin"]) pkg.dependencies["@opencode-ai/plugin"] = "1.18.31";
            fs.writeFileSync(p, JSON.stringify(pkg, null, 2) + "\n");
          '
        fi

        # Compare the INSTALLED version, not just its presence. A directory
        # existence check cannot see a version bump, so raising the pin would
        # silently keep the old package on disk.
        installed=$(${pkgs.nodejs}/bin/node -e '
          try {
            const p = process.env.HOME + "/.config/opencode/node_modules/@opencode-ai/plugin/package.json";
            process.stdout.write(require("fs").existsSync(p) ? JSON.parse(require("fs").readFileSync(p, "utf8")).version : "");
          } catch { process.stdout.write(""); }
        ')
        if [ "$installed" != "1.18.31" ]; then
          ${lib.getExe pkgs.bun} install --cwd "$HOME/.config/opencode" --no-save
        fi
      ''
    );

    # opencode resolves imports of symlinked plugin/tool sources from their
    # realpath (this repo) — expose the config-dir node_modules there so
    # runtime imports like '@opencode-ai/plugin' keep resolving.
    home.activation.opencodeNodeModules =
      mkIf (cfg.enable || cfg.agents.enable || cfg.memory-tool.enable)
        (
          lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            ln -sfn "$HOME/.config/opencode/node_modules" "./node_module"
          ''
        );
  };
}
