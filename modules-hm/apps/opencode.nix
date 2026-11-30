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

    tasks = {
      enable = mkEnableOption "opencode tasks tool (tmux-backed background tasks)";
    };

    agents = {
      enable = mkEnableOption ''
        .agents catalog management + bridge plugin.
        Symlinks ~/.agents to config/agents, enables agents_* tools for
        catalog management, and activates agents-bridge plugin that scans
        SKILL.md trees and injects a compact catalog block into the system prompt.
      '';
    };

    design-agent = {
      enable = mkEnableOption ''
        design agent: consult-only primary agent for design discussions
        (requirements elicitation, logic/architecture design, tradeoff
        analysis). Never implements or pushes toward implementation; records
        settled design decisions via the memory tool (design/<topic>).
      '';
    };

    lead-agent = {
      enable = mkEnableOption ''
        lead agent: project lead that plans, delegates to background subagents,
        and accepts results by machine check. Does not do the work itself.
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

    free-fallback = {
      enable = mkEnableOption ''
        wire the opencode service to the ocdesk free-fallback control plane by
        exporting OCDESK_URL. The plugin file itself is placed by ocdesk's own
        home-manager module (services.ocdesk). The plugin tries the free/stealth
        opencode.ai models first and, when the free tier is exhausted, switches
        the session to the paid model ocdesk serves; it returns to free when the
        tier recovers.
      '';

      ocdeskUrl = mkOption {
        type = types.str;
        default = "http://127.0.0.1:12001";
        description = ''
          ocdesk base URL the free-fallback plugin uses for policy lookup and
          event reporting (exported to the opencode service as OCDESK_URL).
        '';
      };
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
        OpenChamber web UI (from the upstream openchamber flake, built with
        bun2nix from its committed bun.lock). Spawns its own pinned opencode-cli
        using the same config dir as opencode.service.
      '';

      package = mkOption {
        type = types.package;
        default = pkgs.openchamber;
        description = ''
          The OpenChamber package. Defaults to the flake's
          packages.<system>.openchamber (requires the dotfiles overlay).
        '';
      };

      port = mkOption {
        type = types.port;
        default = 12002;
        description = "Port the OpenChamber web server listens on (loopback).";
      };
    };

    restart = {
      enable = mkEnableOption ''
        the server-restart tool (restart.v2.ts). Restarts opencode.service via
        a detached helper and resumes the calling session afterwards.
      '';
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
    programs.opencode = {
      enable = true;
      package = cfg.package;
      settings = {
        experimental.subagent_depth = 3;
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
        }
        // lib.optionalAttrs cfg.agents.enable {
          # catalog management custom tools (agents_*) run without per-use prompts
          "agents_*" = "allow";
        }
        // lib.optionalAttrs cfg.memory-tool.enable {
          # long-term memory custom tools (memory_*) run without per-use prompts
          "memory_*" = "allow";
        };

        providers.logfare = {
          name = "logfare";
          package = "@opencode/ai/providers/openai-compatible";
          settings.baseURL = "https://logfare.ai/v1";

          models."deepseek-v4.1-flash" = {
            name = "DeepSeek V4.1 Flash (Logfare)";
            limit.context = 1048576;
            limit.output = 393216;
          };

          models."qwen4-max" = {
            name = "Qwen4 Max (Logfare)";
            limit.context = 1000000;
            limit.output = 131072;
          };
          models."minimax-m3.1-flash" = {
            name = "MiniMax M3.1 Flash (Logfare)";
            limit.context = 1048576;
            limit.output = 524288;
          };

          models."gpt-6.2-astra" = {
            name = "GPT 6.2 Astra (Logfare)";
            limit.context = 1050000;
            limit.output = 128000;
          };

          models."gpt-6.2-sol" = {
            name = "GPT 6.2 Sol (Logfare)";
            limit.context = 1050000;
            limit.output = 128000;
          };

          models."Grok 4.7" = {
            name = "Grok 4.7 (Logfare)";
            limit.context = 500000;
            limit.output = 450000;
          };

          models."kimi-k3.1-pro" = {
            name = "Kimi K3.1 Pro (Logfare)";
            limit.context = 1048576;
            limit.output = 943718;
          };

          models."stealth/autistic-parrot" = {
            name = "Autistic parrot (Logfare)";
            limit.context = 24576;
            limit.output = 24576;
          };

          models."auto".modelID = "logfare/auto";
          models."auto".name = "Auto (Logfare)";
          models."auto".limit.context = 1048576;
        };

        mcp.servers.playwright = {
          type = "remote";
          url = "http://localhost:8931/mcp";
          disabled = true;
        };
        mcp.servers.ghidra = {
          type = "remote";
          url = "http://ghidra.syoch.org:8931/mcp";
        };
        mcp.servers.wine = {
          type = "remote";
          url = "http://wine.syoch.org:8932/mcp";
        };

      };
    };

    # `verify` — repository check runner (see hm-module.opencode.verify).
    # Checks are declared in each repository under .agents/checks/<name>/run.
    # sqlite3 backs scripts/ocdb (read-only inspection of the opencode DB).
    home.packages = [ pkgs.sqlite ] ++ optionals cfg.verify.enable [ cfg.verify.package ];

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

    # The shared browser accumulates zombie service-worker targets: a Chrome
    # quirk where the registration is gone (getRegistrations() is empty) but the
    # target lingers, and Target.closeTarget does not remove it. Every local dev
    # server the tests touch registers one (measured origins: 8090, 10003,
    # 10004, 12002, 3001), so the accumulation is unbounded over a long uptime.
    #
    # A daily restart is the backstop (verified: a restart leaves zero
    # service-worker targets). Harnesses still clean up before connecting and may
    # block /service-worker.js themselves; 03:00 keeps the restart out of the way.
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

    # Weekly harness-friction scan: the detectors in scripts/feedback look for
    # degradation in the agent environment (exploration cost, unused skills,
    # stale CLI references, instructions that bypass the tools) and file the
    # findings as cards on the Deck board "Agent Harness" (id 10).
    #
    # The scan is stateless: the board is the only mutable state, and a
    # fingerprint that is already on the board is never proposed again. It
    # authenticates as the existing dotfiles-lead role, so no new secret and
    # no new role row is involved -- and it stays a user unit for the same
    # reason opencode.service is one: a root-owned credential would still be
    # readable by everything running as this user.
    systemd.user.services.harness-feedback-scan = {
      Unit.Description = "Scan the agent harness for friction and file SQLite findings";
      Service = {
        Type = "oneshot";
        WorkingDirectory = "%h/dotfiles";
        ExecStart = "${pkgs.bun}/bin/bun %h/dotfiles/scripts/feedback scan --create";
        Environment = [
          "OPENCODE_DB=%h/.local/share/opencode/opencode.db"
          "DOTFILES_REPO=%h/dotfiles"
          "HARNESS_DB=%h/.local/share/opencode/harness/harness.db"
        ];
        # Reads the opencode DB and the skill catalog, writes only to the
        # local findings database (no Deck involved).
        NoNewPrivileges = true;
        PrivateTmp = true;
      };
    };
    systemd.user.timers.harness-feedback-scan = {
      Unit.Description = "Weekly harness-friction scan (Mondays 09:00)";
      Timer = {
        OnCalendar = "Mon 09:00";
        # Run the missed scan after a reboot, so a week is never skipped.
        Persistent = true;
        RandomizedDelaySec = "10min";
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
        ExecStart = "${pkgs.nodejs}/bin/node ${config.home.homeDirectory}/.local/share/opencode-mcp/node_modules/@playwright/mcp/cli.js --port 8931 --cdp-endpoint http://localhost:9222";
        Restart = "on-failure";
        RestartSec = 5;
      };
      Install.WantedBy = [ "default.target" ];
    };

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
      #
      # The free-fallback plugin reads OCDESK_URL for policy lookup + event
      # reporting; without it the plugin still works from its built-in policy.
      Service.Environment = [
        "OPENCODE_SERVER_PASSWORD=${cfg.serverPassword}"
      ]
      ++ lib.optional cfg.free-fallback.enable "OCDESK_URL=${cfg.free-fallback.ocdeskUrl}";
      Install.WantedBy = [ "default.target" ];
    };

    # OpenChamber: a second web UI for the same opencode server. It runs in
    # external-attach mode (OPENCODE_SKIP_START) so it never spawns its own
    # opencode; it proxies the loopback server and needs the same basic auth
    # password the API now requires.
    systemd.user.services.openchamber = mkIf cfg.openchamber.enable {
      Unit = {
        Description = "OpenChamber web UI for OpenCode";
        # OpenChamber spawns its own pinned opencode-cli (bundled in the
        # upstream package) — no dependency on the standalone opencode.service.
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
        ];
        Restart = "on-failure";
        RestartSec = 5;
      };
      Install.WantedBy = [ "default.target" ];
    };

    # ── Declarative out-of-store symlinks ──────────────────────────────
    # All plugin/tool sources are symlinked directly into this repo so
    # edits are reflected immediately without a rebuild.
    #
    # OpenCode V2 note: V1 plugins do not run, and `.opencode/tools/*.ts` files
    # are no longer discovered. Everything is therefore a V2 plugin:
    #   plugins/agents-bridge.ts (agents-bridge.v2.ts) catalog injection
    #   plugins/restart.v2.ts      server restart with resume
    #   plugins/tools.v2.ts      registers every custom tool via ctx.tool.transform
    # The tool implementations still live in tools/ and agents.ts/memory.ts/
    # tasks.ts as plain modules imported by tools.v2.ts; they are NOT symlinked
    # into ~/.config/opencode/tools anymore (V2 would ignore them).
    home.file = mkMerge [
      # agents catalog tools + bridge + ~/.agents symlink
      (mkIf cfg.agents.enable {
        ".config/opencode/plugins/agents-bridge.ts".source =
          config.lib.file.mkOutOfStoreSymlink "${opencodeSrc}/agents-bridge.v2.ts";
        ".agents".source = config.lib.file.mkOutOfStoreSymlink "${dotfiles}/config/agents";
      })

      # Server restart with resume (replaces the old roles plugin).
      (mkIf cfg.restart.enable {
        ".config/opencode/plugins/restart.v2.ts".source =
          config.lib.file.mkOutOfStoreSymlink "${opencodeSrc}/restart.v2.ts";
      })

      # V2 custom tools: one plugin registers all of them (tools/ and
      # agents.ts/memory.ts/tasks.ts are imported by it, not discovered).
      (mkIf (cfg.agents.enable || cfg.tasks.enable || cfg.memory-tool.enable) {
        ".config/opencode/plugins/tools.v2.ts".source =
          config.lib.file.mkOutOfStoreSymlink "${opencodeSrc}/tools.v2.ts";
      })

      # global AGENTS.md
      (mkIf cfg.global-agents.enable {
        ".config/opencode/AGENTS.md".source =
          config.lib.file.mkOutOfStoreSymlink "${opencodeSrc}/AGENTS.global.md";
      })

      # free-tier fallback plugin: the file is placed by ocdesk's home-manager
      # module (services.ocdesk, imported in components/home/syoch/default.nix);
      # this module only exports OCDESK_URL below.

      # design agent
      (mkIf cfg.design-agent.enable {
        ".config/opencode/agents/design.md".source =
          config.lib.file.mkOutOfStoreSymlink "${opencodeSrc}/agents/design.md";
      })

      # lead agent (project lead: plans and delegates, does not do the work)
      (mkIf cfg.lead-agent.enable {
        ".config/opencode/agents/lead.md".source =
          config.lib.file.mkOutOfStoreSymlink "${opencodeSrc}/agents/lead.md";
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
          echo "updating @opencode-ai/plugin (installed: \${"installed:-none"})"
          ${lib.getExe pkgs.bun} install --cwd "$HOME/.config/opencode" --no-save
        fi
      ''
    );

    # opencode resolves imports of symlinked plugin/tool sources from their
    # realpath (this repo) — expose the config-dir node_modules there so
    # runtime imports like '@opencode-ai/plugin' keep resolving.
    home.activation.opencodeNodeModules =
      mkIf (cfg.tasks.enable || cfg.agents.enable || cfg.memory-tool.enable)
        (
          lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            ln -sfn "$HOME/.config/opencode/node_modules" "${opencodeSrc}/node_modules"
          ''
        );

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
