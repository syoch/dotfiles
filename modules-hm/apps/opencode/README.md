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

## What's enabled

| Feature | Source | Behavior |
|---|---|---|
| Agents-bridge | `agents-bridge.ts` (local plugin) | Reads the `.agents` catalog manifests and injects a compact `[agents-bridge]` block into the system prompt on every session start. |
| Global agent rules | `AGENTS.global.md` -> `~/.config/opencode/AGENTS.md` | Behavioral rules: native-first processing, lossless collection, /tmp workspace protection, `.agents` catalog management, and the knowledge-driven skillification flow (§4). |
| Design agent | `agents/design.md` -> `~/.config/opencode/agents/design.md` | Consult-only primary agent (`design`) for design discussions. Requirements elicitation, logic/architecture design, tradeoff analysis. Never implements or pushes toward implementation; records settled design decisions to `<project>/.agents/memory/`. |
| User-scope catalog | `config/agents/skills/` -> `~/.agents/skills/` | Tech-stack-categorized reusable assets (`<category>/<skill>/SKILL.md`), symlinked into the home dir. Catalog is derived dynamically from the SKILL.md tree (no MANIFEST). |
| Agents tools | `agents.ts` (tools) | `agents_categories` / `agents_list` / `agents_add` / `agents_update` / `agents_rename` / `agents_remove` / `agents_show` — manage the `.agents` catalogs by scanning the directory tree and SKILL.md frontmatter. |
| Memory tools | `memory.ts` (tools) | Durable long-term memory at project (`.agents/memory/`) and global (`~/.agents/memory/`) scope: `memory_save` (save/overwrite/append) / `memory_get` / `memory_list` / `memory_remove`. |
| Task tool | `tasks.ts` (tools) | Background tasks run as one window per task inside the dedicated `oc-tasks` tmux session (the user's own windows are never touched). Status cross-checks the running marker against pane liveness (externally closed windows report `terminated`). With `command` omitted, `tasks_start` runs the project service definition `.agents/services/<name>.sh`. |

auto-skill / auto-notes were **removed**: repetition-based auto-generation
produced noisy, unmanaged SKILL.md files (see
`opencode-harness-review-20260819.md`). Knowledge is now captured by the
agent itself per the global AGENTS.md §4 flow.

## Agents-bridge plugin

On session start, `experimental.chat.system.transform` dynamically scans the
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

`free-fallback.ts` is built by the **ocdesk flake**
(`inputs.ocdesk.packages.<system>.free-fallback`, a single bundled file) and
placed at `~/.config/opencode/plugins/free-fallback.ts` by ocdesk's own
home-manager module (`services.ocdesk`, imported in
`components/home/syoch/default.nix`). It tries the free/stealth opencode.ai
models first and, when the free tier is exhausted, switches the session to the
paid model ocdesk serves; it returns to free when the tier recovers.

- **Why a plugin**: opencode.ai's `*-free` models reject every non-opencode
  client (curl / bun / `@opencode/sdk` / the ocdesk proxy) with `403
  FreeTierError`; only the opencode app passes the gate, so the switch must run
  in-process.
- **Sticky switch**: the plugin switches the *session model* via
  `POST {serverUrl}/api/session/{id}/model` (opencode 1.19.0). If that endpoint
  is unreachable (e.g. `opencode run`'s in-process server) it falls back to
  abort + replay on the paid model.
- **Behaviour**: on `session.created` / the first turn it routes the session
  free-first (or straight to the project target model when free is disabled);
  on a free-tier failure (`session.error` / `session.status` retry) it switches
  to paid; after a backoff the next user turn switches back to free.
- **ocdesk contract**: policy `GET {ocdeskUrl}/api/resolve?session_id=…`, model
  catalog `POST {ocdeskUrl}/api/catalog/sync`, events
  `POST {ocdeskUrl}/api/free-fallback/events` — all best-effort, with a
  built-in default policy when ocdesk is unreachable.
- **ocdesk server + plugin placement**: `services.ocdesk` (ocdesk's HM module)
  runs the control plane and places the plugin file. dotfiles' opencode module
  only exports `OCDESK_URL` (default `http://127.0.0.1:12001`,
  `hm-module.opencode.free-fallback.ocdeskUrl`) to the opencode service;
  `OCDESK_TOKEN`, `OCDESK_FREE_FALLBACK` (inline policy JSON) and
  `OCDESK_FREE_FALLBACK_BACKOFF_MS` / `_BACKOFF_MAX_MS` are also read from the
  environment. On opencode 1.x, plugin options passed in the config tuple are
  **not** delivered to a local plugin file, so configure via env or the ocdesk
  policy endpoint.
- **Gotcha**: the V1 plugin loader treats every named export as a plugin; the
  ocdesk bundle inlines its helpers and exports only `FreeTierFallback`.
- The paid leg needs the `ocdesk` provider (`provider.ocdesk`, `baseURL` with
  `/v1`). The offline test harness (`test/`) stays in ocdesk because it depends
  on ocdesk's server source.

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
  (@opencode-ai/plugin) exist under `~/.config/opencode`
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
- `modules-hm/apps/opencode/tasks.ts` - tmux-backed task tool
- `modules-hm/apps/opencode/agents-bridge.ts` - the catalog bridge plugin
- `free-fallback.ts` (at `~/.config/opencode/plugins/`) - provided by the ocdesk flake's home-manager module, not a file in this repo
- `modules-hm/apps/opencode/AGENTS.global.md` - global behavioral rules
- `config/agents/**` - user-scope catalog (~/.agents)
- `components/home/syoch/default.nix` - enables the harness