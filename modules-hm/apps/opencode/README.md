# opencode - managed harness: agents-bridge + global rules + catalog

This Home Manager module configures OpenCode with a deliberately small,
repo-managed harness. Skill creation is **knowledge-driven** (the global
AGENTS.md instructs the agent to skillify knowledge as it is gained), not
auto-generated from tool-call patterns.

## Feature options

| Option | Behavior |
|---|---|
| `tasks` | tmux-backed background task tool (`tasks.ts`) |
| `agents` | `.agents` catalog: symlink `~/.agents`, enable `agents_*` tools, activate agents-bridge plugin |
| `design-agent` | Consult-only primary agent for design discussions |
| `memory-tool` | Long-term memory tools at project/global scope |
| `global-agents` | Global behavioral rules file (`AGENTS.md`) |
| `free-fallback` | Export `OCDESK_URL` to the opencode service so the ocdesk free-fallback plugin can reach the control plane |
| `openchamber` | OpenChamber web UI as a systemd user service (`packages/openchamber.nix`), external-attach against the opencode service on port 12002 |

## What's enabled

| Feature | Source | Behavior |
|---|---|---|
| Agents-bridge | `agents-bridge.v2.ts` (V2 plugin) | Reads the `.agents` catalog and injects a compact `[agents-bridge]` block into the system prompt on every agent-loop request. |
| Global agent rules | `AGENTS.global.md` -> `~/.config/opencode/AGENTS.md` | Behavioral rules: native-first processing, lossless collection, /tmp workspace protection, `.agents` catalog management, and the knowledge-driven skillification flow (§4). |
| Design agent | `agents/design.md` -> `~/.config/opencode/agents/design.md` | Consult-only primary agent (`design`) for design discussions. Requirements elicitation, logic/architecture design, tradeoff analysis. Never implements or pushes toward implementation; records settled design decisions to `<project>/.agents/memory/`. |
| User-scope catalog | `config/agents/skills/` -> `~/.agents/skills/` | Tech-stack-categorized reusable assets (`<category>/<skill>/SKILL.md`), symlinked into the home dir. Catalog is derived dynamically from the SKILL.md tree (no MANIFEST). |
| Agents tools | `agents.ts` (implementations) | `agents_categories` / `agents_list` / `agents_add` / `agents_update` / `agents_rename` / `agents_remove` / `agents_show` — manage the `.agents` catalogs by scanning the directory tree and SKILL.md frontmatter. Registered by `tools.v2.ts` (V2). |
| Memory tools | `memory.ts` (implementations) | Durable long-term memory at project (`.agents/memory/`) and global (`~/.agents/memory/`) scope: `memory_save` (save/overwrite/append) / `memory_get` / `memory_list` / `memory_remove`. Registered by `tools.v2.ts` (V2). |
| Task tool | `tasks.ts` (implementations) | Background tasks run as one window per task inside the dedicated `oc-tasks` tmux session (the user's own windows are never touched). Status cross-checks the running marker against pane liveness (externally closed windows report `terminated`). With `command` omitted, `tasks_start` runs the project service definition `.agents/services/<name>.sh`. Registered by `tools.v2.ts` (V2). |

auto-skill / auto-notes were **removed**: repetition-based auto-generation
produced noisy, unmanaged SKILL.md files (see
`opencode-harness-review-20260819.md`). Knowledge is now captured by the
agent itself per the global AGENTS.md §4 flow.

## OpenCode 2.x plugin and tool layout

The harness targets **OpenCode 2.x** (`packages/opencode2.nix`), where the
plugin API is a different contract: V1 plugin implementations do not run, hooks
are registered on a domain (`ctx.session.hook("context", …)` instead of
`experimental.chat.system.transform`), and `.opencode/tools/*.ts` files are no
longer discovered.

- **Plugins** (all V2): `agents-bridge.v2.ts` (catalog injection + the
  compaction "Memory Candidates" instruction), `roles.v2.ts` (role registry +
  role-to-role delivery), and the ocdesk `free-fallback` bundle.
- **Tools**: `tools.v2.ts` registers every custom tool through
  `ctx.tool.transform(editor => editor.add({…}))`. A registered tool is
  Code-Mode-only unless it sets `options: { codemode: false }`, which these do
  because the model must call them directly. The implementations stay as plain
  modules (`agents.ts`, `memory.ts`, `tasks.ts`, `tools/*.ts`) that
  `tools.v2.ts` imports — they are no longer symlinked into
  `~/.config/opencode/tools/`.
- **Tool names are sanitized**: V2 replaces unsupported characters in a tool
  name with `_` (hyphens become underscores). Plugin code that matches on the
  executed tool name must use the sanitized spelling.
- **API auth**: V2 requires HTTP basic auth on its own API and generates a
  random password per start when none is given, so the unit pins
  `OPENCODE_SERVER_PASSWORD` (`hm-module.opencode.serverPassword`). The value is
  a committed constant on purpose — see the comment on the service unit.

## Agents-bridge plugin

On every agent-loop request, `ctx.session.hook("context")` dynamically scans the
SKILL.md trees and reads each file's frontmatter (`name`/`description`):

- **User scope** `~/.agents/skills/<category>/<name>/SKILL.md`
- **Project scope** `<cwd>/.agents/skills/<name>/SKILL.md`

It also indexes **long-term memory topics** (`<cwd>/.agents/memory/**`,
`~/.agents/memory/**`) and injects them so agents autonomously
consult `memory_get`/`memory_save` without being told to.

It renders a compact list (`category/name: desc`) plus the memory
topic index, so the agent knows which reusable assets and stored context
exist and where to read the full details. No MANIFEST.md is maintained — the
directory tree + frontmatter is the single source of truth.

## Agents tools

`agents_*` tools manage the catalogs by operating on the SKILL.md tree
(never editing a MANIFEST):

- `agents_categories` — list valid categories (`project` = project root, plus
  existing user-scope categories)
- `agents_list` — list entries (optionally filtered by category)
- `agents_add` — create a skill (`SKILL.md` with generated frontmatter);
  rejects unknown categories; `force=true` overwrites
- `agents_update` — replace description/body
- `agents_rename` — rename/move a skill to another category (incl. `project`)
- `agents_remove` — delete a skill (requires `force=true`)
- `agents_show` — read a skill's full content

New categories are **not** auto-created by the tools (unknown categories are
rejected); create them with the Shell tool when the user requests it.

## Design agent (design)

A consult-only `primary` agent for design discussions — the first step in a
**Design → Plan → Build** workflow. Switch to it with **Tab** from anywhere;
as a primary agent it shares the current session context, so a Design→Plan
handoff within the same session needs no copying.

- **Consult only**: never implements, never pushes toward implementation
  ("if you agree, I'll implement" style output is forbidden), never writes
  code or implementation steps. Redirects implementation needs to Plan/Build.
- **Investigation**: may use `read`/`glob`/`grep`/`list` and `bash` for
  read-only investigation. Mutating commands (including ambiguous
  build/rebuild/cleanup-style scripts) are never run; side-effect-ambiguous
  commands are proposed in chat for the human to run.
- **Design record**: settled decisions are saved with the memory tool
  (`memory_save scope=project, topic=design/<topic>` ->
  `<project>/.agents/memory/design/<topic>.md`) as
  `決定事項 / 未決事項 / 残存懸念`, so design conclusions survive
  compaction/session switches.
- **Output format**: 分析 → 考慮した点（要約）→ 選択肢比較 → 推奨 →
  未決論点・確認質問, closing with explicit decisions/open points/pending
  risks.

Source: `modules-hm/apps/opencode/agents/design.md`
(symlinked to `~/.config/opencode/agents/design.md`).

## Memory tools

Durable long-term memory across sessions, distinct from the `.agents` skill
catalog (reusable procedures) — memory holds **context/knowledge** notes.

- Scopes: `project` (`<cwd>/.agents/memory/<topic>.md`, git-managed) and
  `global` (`~/.agents/memory/<topic>.md`, git-managed)
- `memory_save` — write with `mode`: `save` (new only, error if exists),
  `overwrite` (replace), `append` (extend)
- `memory_get` / `memory_list` / `memory_remove`
- Used by the design agent for design records (`design/<topic>`) and by any
  agent for lasting context.

## Global agent rules

`~/.config/opencode/AGENTS.md` is a symlink to
`modules-hm/apps/opencode/AGENTS.global.md`. Key sections:

- Command/data processing principles (native-first, lossless collection,
  no inline scripts, search-first on problems)
- Workspace protection (intermediate files under `/tmp/opencode/<project>`;
  search roots limited to project root + that dir)
- `.agents` catalog layout (SKILL.md tree + frontmatter as the source of truth)
- Knowledge-driven skillification: when knowledge is gained (non-obvious
  procedure, pitfalls, recovery steps, repetition), skillify it immediately
  into `<scope>/.agents/skills/<category>/<name>/SKILL.md` via the `agents_*` tools,
  then verify it is reproducible.

## Free-tier fallback plugin

`free-fallback.ts` is the **ocdesk V2 plugin** (`plugin.v2.ts`), bundled by
dotfiles' flake as the `free-fallback-v2` package (with `@opencode/plugin` left
external — V2 provides that module at runtime) and placed at
`~/.config/opencode/plugins/free-fallback.ts` by ocdesk's own home-manager
module (`services.ocdesk`, imported in `components/home/syoch/default.nix`,
`plugin.package = pkgs.free-fallback-v2`). It tries the free/stealth
opencode.ai models first and, when the free tier is exhausted, switches the
session to the paid model ocdesk serves; it returns to free when the tier
recovers.

- **Why a plugin**: opencode.ai's `*-free` models reject every non-opencode
  client (curl / bun / `@opencode/sdk` / the ocdesk proxy) with `403
  FreeTierError`; only the opencode app passes the gate, so the switch must run
  in-process.
- **Free → paid** (`ctx.session.hook("retry")`): on a free-tier error the hook
  sets `event.decision = { retry: false }` and switches the *session model* with
  `ctx.session.switchModel(...)` — V2 exposes a real model switch, so the change
  is sticky (the V1 abort+replay fallback is gone).
- **Paid → free** (`ctx.session.hook("prompt")`): after a backoff the next user
  turn probes the free models with `ctx.generate.text` (a transient generation,
  no throwaway session) and switches back to the first that answers.
- **Backoff**: 5 min base, doubling per attempt, capped at 30 min.
- **ocdesk contract (V2)**: policy `GET {ocdeskUrl}/api/free-fallback/policy`,
  events `POST {ocdeskUrl}/api/free-fallback/events` — best-effort, with a
  built-in default policy when ocdesk is unreachable.
- **ocdesk server + plugin placement**: `services.ocdesk` (ocdesk's HM module)
  runs the control plane and places the plugin file. dotfiles' opencode module
  only exports `OCDESK_URL` (default `http://127.0.0.1:12001`,
  `hm-module.opencode.free-fallback.ocdeskUrl`) to the opencode service;
  `OCDESK_TOKEN` and `OCDESK_FREE_FALLBACK` (inline policy JSON) are also read
  from the environment. V2 delivers plugin options through a `plugins` config
  entry, but this plugin is a discovered local file, so configure via env or the
  ocdesk policy endpoint.
- The paid leg needs the `ocdesk` provider (`provider.ocdesk`, `baseURL` with
  `/v1`). The offline test harness (`test/`) stays in ocdesk because it depends
  on ocdesk's server source.

## OpenChamber (second web UI)

`packages/openchamber.nix` wraps the published `@openchamber/web` bundle with
`buildNpmPackage`. The tarball already contains the built server and frontend,
so the derivation only materializes the dependency tree (`dontNpmBuild`), pinned
by a committed `package-lock.json` (`packages/openchamber/package-lock.json`)
and `npmDepsHash`. `--include=optional` pulls `@vscode/ripgrep-linux-x64` (the
`rg` binary); `autoPatchelfHook` fixes the prebuilt `node-pty` and
`libonnxruntime.so` (sherpa-onnx, dictation only). It runs under `nodejs_24`
(node-pty is the PTY backend; bun-pty is unused).

`hm-module.opencode.openchamber` adds a `systemd.user.services.openchamber` unit
that runs it in **external-attach** mode against the opencode service:

```
ExecStart = <openchamber>/bin/openchamber serve --port 12002 --host 127.0.0.1
Environment = OPENCODE_SKIP_START=true OPENCODE_PORT=12000
              OPENCODE_SERVER_PASSWORD=<serverPassword>
Requires/After = opencode.service
```

- It never spawns its own opencode (`OPENCODE_SKIP_START`), so there is one
  server and one session database.
- It proxies the loopback API and therefore needs the same basic auth password.
- Loopback only; the UI password (`OPENCHAMBER_UI_PASSWORD`) is left unset.
- Verify with `curl -s localhost:12002/api/opencode/compatibility` →
  `{"state":"compatible","version":"2.0.32",…}`.

## Roles (role registry + delivery)

Roles replaced the Talk venue. A role is a **named session inside a logical
project**, kept in the OpenCode DB (`agent_role`: project, role, session_id,
nc_uid, nc_secret, description, is_leader). The key is the logical project
(`dotfiles`, `procon`, ...), not the opencode project id, because one logical
project spans repositories — `dotfiles-lead` lives in dotfiles,
`dotfiles-ocdesk` in the ocdesk repo and `dotfiles-portal` in infrastructure,
and they must find each other. `roles.v2.ts` registers two tools:

- `role_list` — the roles of the caller's logical project (its own role row,
  else the repository it runs in)
- `role_send` — hand work to another role's session with an in-process
  `ctx.session.prompt` (fire-and-forget; no delegation budget, no copy post)

Because every role session lives in this same server there is no endpoint
discovery, no bridge and no HTTP round trip. The NextCloud side stays: each role
is an LDAP-backed NextCloud user, `nc_uid`/`nc_secret` is what
`nextcloud_deck` / `nextcloud_files` authenticate with, and the logical project
is the NextCloud group the role shares into.

The human UI is OpenChamber (`:12002`), not Talk.

## Playwright MCP + chromium-cdp service
Browser automation runs against a **single shared headless Chromium**, with
the MCP server itself also always-on:

```
systemd user services:
  chromium-cdp.service   Chromium --headless, CDP http://localhost:9222
  playwright-mcp.service @playwright/mcp --port 8931 --cdp-endpoint :9222
                         (Requires+After chromium-cdp)
  opencode.service       (Requires+After both above)

opencode mcp.playwright = { type="remote"; url="http://localhost:8931/mcp" }
Python scripts          = p.chromium.connect_over_cdp("http://localhost:9222")
```

- `chromium-cdp.service` — `pkgs.chromium --headless --remote-debugging-port=9222
  --user-data-dir=~/.cache/chromium-cdp`, `Restart=on-failure`.
  Headed switch: `systemctl --user set-environment CHROMIUM_HEADED=1 &&
  systemctl --user restart chromium-cdp` (`0` + restart to go back).
- `playwright-mcp.service` — store node binary runs cli.js directly (the user
  service PATH has no node/npx). Its npm dep lives in an isolated prefix
  `~/.local/share/opencode-mcp` provisioned by the `opencodeMcp` activation
  script — NOT in `~/.config/opencode/package.json`, because opencode rewrites
  that file on startup and strips deps it does not manage.
- Python side attaches with `p.chromium.connect_over_cdp("http://localhost:9222")`
  and must close only contexts/pages — never the browser.
  See the `nix/nix-playwright-e2e-setup` skill.
- Rationale (2026-08): per-run end-to-end latency is on par with spawning a
  dedicated Chromium (~2.2-2.4s, dominated by page load; note launch() itself
  benefits from the page-cache warmth the resident browser provides). The
  accepted win is **no Chromium spawn spikes** — the desktop never hiccups —
  plus one warm browser, warm MCP tools for every session, shared state, and
  no libstdc++ dance for Python.

## Activation

All managed sources (plugins, tools, AGENTS.md) are declared as out-of-store
symlinks via `home.file` with `config.lib.file.mkOutOfStoreSymlink`, so edits
are live without a rebuild. Only imperative operations remain in activation:

- `opencodePlugins` — ensures `package.json` and `node_modules`
  (@opencode-ai/plugin) exist under `~/.config/opencode`. The tool
  implementations still import the V1 `tool()` helper from it (an identity
  function returning `{description, args, execute}`); V2 itself provides
  `@opencode/plugin` at runtime.
- `opencodeNodeModules` — symlinks the config-dir node_modules into the repo
  source dir so runtime imports of symlinked sources keep resolving
- `opencodeMcp` — provisions `@playwright/mcp` under
  `~/.local/share/opencode-mcp` (isolated prefix; opencode strips unknown
  deps from its own config-dir package.json) for the playwright-mcp service

## Disable

Set per-feature in your component config:

```nix
hm-module.opencode.agents.enable = false;
```

## Files

- `modules-hm/apps/opencode.nix` - the module
- `modules-hm/apps/opencode/agents-bridge.v2.ts` - V2 plugin: catalog injection + compaction instruction
- `modules-hm/apps/opencode/tools.v2.ts` - V2 plugin: registers every custom tool
- `modules-hm/apps/opencode/tasks.ts` - tmux-backed task tool (implementation)
- `modules-hm/apps/opencode/agents.ts`, `memory.ts`, `tools/*.ts` - tool implementations imported by `tools.v2.ts`
- `modules-hm/apps/opencode/roles.v2.ts` - V2 plugin: role registry + `role_list` / `role_send`
- `modules-hm/apps/opencode/role-registry.ts` - `agent_role` access shared by the plugin and the NextCloud tools
- `free-fallback.ts` (at `~/.config/opencode/plugins/`) - the ocdesk V2 plugin, bundled by `flake.nix` and placed by ocdesk's home-manager module, not a file in this repo
- `modules-hm/apps/opencode/AGENTS.global.md` - global behavioral rules
- `config/agents/**` - user-scope catalog (~/.agents)
- `packages/opencode2.nix` - the OpenCode 2.x package
- `packages/openchamber.nix` (+ `packages/openchamber/package-lock.json`) - the OpenChamber package
- `components/home/syoch/default.nix` - enables the harness