# opencode - managed harness: agents-bridge + global rules + catalog

This Home Manager module configures OpenCode with a deliberately small,
repo-managed harness. Skill creation is **knowledge-driven** (the global
AGENTS.md instructs the agent to skillify knowledge as it is gained), not
auto-generated from tool-call patterns.

## Feature options

| Option | Behavior |
|---|---|
| `agents` | `.agents` catalog: symlink `~/.agents`, activate agents-bridge plugin (skills are discovered by OpenCode itself) |
| `design-agent` | Consult-only primary agent for design discussions |
| `memory-tool` | Long-term memory tools at project/global scope |
| `global-agents` | Global behavioral rules file (`AGENTS.md`) |
| `openchamber` | OpenChamber web UI as a systemd user service (prebuilt npm tarball), runs its bundled OpenCode server on port 12002 |

## What's enabled

| Feature | Source | Behavior |
|---|---|---|
| Agents-bridge | `agents-bridge.v2.ts` (V2 plugin) | Appends the "Memory Candidates" instruction to compaction summaries. Memory topics are **not** injected into the system prompt (see Memory tools). |
| Global agent rules | `AGENTS.global.md` -> `~/.config/opencode/AGENTS.md` | Behavioral rules: native-first processing, lossless collection, /tmp workspace protection, `.agents` catalog management, and the knowledge-driven skillification flow (§4). |
| Design agent | `agents/design.md` -> `~/.config/opencode/agents/design.md` | Consult-only primary agent (`design`) for design discussions. Requirements elicitation, logic/architecture design, tradeoff analysis. Never implements or pushes toward implementation; records settled design decisions to `<project>/.agents/memory/`. |
| User-scope catalog | `config/agents/skills/` -> `~/.agents/skills/` | Tech-stack-categorized reusable assets (`<category>/<skill>/SKILL.md`), symlinked into the home dir. Catalog is derived dynamically from the SKILL.md tree (no MANIFEST). |
| Memory tools | `memory.ts` (implementations) | Durable long-term memory at project (`.agents/memory/`) and global (`~/.agents/memory/`) scope: `memory_save` (save/overwrite/replace) / `memory_get` / `memory_list` / `memory_find` / `memory_remove`. Registered by `tools.v2.ts` (V2). |

auto-skill / auto-notes were **removed**: repetition-based auto-generation
produced noisy, unmanaged SKILL.md files (see
`opencode-harness-review-20260819.md`). Knowledge is now captured by the
agent itself per the global AGENTS.md §4 flow.

## OpenCode 2.x plugin and tool layout

The harness targets **OpenCode 2.x** (the prebuilt release binary in
`packages/opencode-prebuilt`, exposed as `opencode2`), where the
plugin API is a different contract: V1 plugin implementations do not run, hooks
are registered on a domain (`ctx.session.hook("context", …)` instead of
`experimental.chat.system.transform`), and `.opencode/tools/*.ts` files are no
longer discovered.

- **Plugins** (all V2): `agents-bridge.v2.ts` (the compaction "Memory
  Candidates" instruction) and `roles.v2.ts` (role registry + role-to-role
  delivery).
- **Tools**: `tools.v2.ts` registers every custom tool through
  `ctx.tool.transform(editor => editor.add({…}))`. A registered tool is
  Code-Mode-only unless it sets `options: { codemode: false }`, which these do
  because the model must call them directly. The implementations stay as plain
  modules (`memory.ts`, `tools/*.ts`) that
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

It renders a compact list (`category/name: desc`), so the agent knows which
reusable assets exist and where to read the full details. No MANIFEST.md is
maintained — the directory tree + frontmatter is the single source of truth.

Long-term memory is **not** injected here. An injected topic list changed on
every `memory_save` (invalidating the prompt prefix), was capped after a
directory-order walk (16 of 46 global notes silently dropped), and grew with
every note. Discovery is now the search order in `AGENTS.global.md`.

## Skills

Skills are discovered natively by OpenCode from `~/.agents/skills/<name>/SKILL.md`
and `<repo>/.agents/skills/<name>/SKILL.md` (flat, no category folders). The
description is injected every step; the body is read through the `skill` tool.
There is no catalog-management tool: write the files directly and validate with
`verify skill-shape` (name == directory, description budget, references exist).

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
- Notes hold the **current state only**. History belongs to git; dated
  measurements and run logs belong to project docs. A note that accumulates
  dated sections is a note that grew by accretion.
- `memory_save` — write with `mode`:
  - `save` (new only, error if the topic exists)
  - `overwrite` (replace the whole note)
  - `replace` (swap whole sections named by `replaces`, exact heading match;
    duplicates need `all=true`). There is **no `append`** — adding to a note
    requires reading it and writing the current state.
- Structure rules (violations are counted, never inferred from size):
  - the first H2 must be `## TL;DR`
  - dated headings and `追記`/`訂正`/`修正`/`追加` headings are violations
  - `save`/`overwrite` require zero violations; `replace` requires the count
    not to increase, so pre-existing notes can be repaired section by section
  - `replace` also rejects a write that would leave duplicate headings
- `memory_find` — body search across `project`, `global`, or `both` (default).
  Returns, per matching note, the **headings** of the sections that matched,
  never line text, so the caller can decide whether to `memory_get`.
- `memory_list` — without `prefix`, namespace counts only
  (`knowledge(26) conventions(9)`); with `prefix`, the topics in that namespace
  and their age. Splitting notes therefore does not grow the listing.
- `memory_get` / `memory_remove`
- Write responses carry `bytes` and `percentileInScope` (relative to the
  scope's own distribution), never an absolute size threshold.
- Memory topics are **not** injected into the system prompt. Discovery is the
  search order in `AGENTS.global.md` (`memory_find` → `memory_list` →
  `websearch` → `rg`/`git`), so the prompt prefix stays stable as notes are
  added.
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
  into `<scope>/.agents/skills/<name>/SKILL.md` directly, then verify it is
  reproducible and passes `verify skill-shape`.

## OpenChamber (second web UI)

OpenChamber comes from the published npm tarball `@openchamber/web`
(`packages/openchamber-prebuilt`), which already contains the vite output. The
runtime dependencies are a fixed-output derivation (`bun install
--production` against the committed `bun.lock`) and the CLI runs on
nixpkgs-unstable's Bun (>= 1.4.4). Replacing the upstream source build turned
an ~65-minute rebuild per bump into ~20 seconds.

The tarball ships a bundled OpenCode server matching its `@opencode/client`
pin, but both the agent VM units (`components/vm/agent-vm.nix`) and
`hm-module.opencode.openchamber` run OpenChamber in **external-server mode**:
it proxies the standalone `opencode.service` on `127.0.0.1:12000` instead of
spawning its own managed server, so both UIs share one OpenCode process, its
SSE event stream, and its in-memory state. Both versions still live in
`nix/versions.json`; `.github/workflows/bump.yml` keeps them current.

```
ExecStart = <openchamber>/bin/openchamber serve --port 12002 --foreground
Environment = OPENCODE_CONFIG_DIR=%h/.config/opencode
              OPENCODE_HOST=http://127.0.0.1:12000
              OPENCODE_SKIP_START=true
              OPENCODE_SERVER_PASSWORD=<serverPassword>
              OPENCHAMBER_UI_PASSWORD=<serverPassword>
Wants/After = opencode.service
```

- `OPENCODE_HOST` (full URL with explicit port, no path) + `OPENCODE_SKIP_START=true`
  select the external server; `After=opencode.service` avoids a startup race.
- `OPENCODE_SERVER_PASSWORD` is forwarded as `Authorization: Basic opencode:<password>`
  to `:12000`; `OPENCHAMBER_UI_PASSWORD` protects the web UI itself.
- `OPENCODE_CONFIG_DIR` still points at the same config as `opencode.service`,
  so the custom V2 plugins/tools (agents-bridge, memory, ghidra/wine MCP) are
  loaded by the single shared OpenCode server.
- Trade-off: OpenChamber's injected `openchamber` agent tool, permission hook,
  session-title hook, agent-shell-env, and managed system-prompt optimizer are
  only injected into a managed server, not an external one (documented in the
  upstream README).
- Verify with `curl -u opencode:<serverPassword> localhost:12002/api/opencode/compatibility`
  → `{"state":"compatible","installation":"external",…}` and
  `/api/info` → same `pid` and `urls` as `:12000`.

### Bumping

`nix/versions.json` is the single input for the prebuilt pair: the derivations
read it, nothing is hard-coded in Nix. The bump workflow rewrites that file
(and `packages/openchamber-prebuilt/bun.lock` when the tarball moves).

| Key | Meaning |
|---|---|
| `opencode` | version / url / hash of the CLI tarball (`opencode-linux-x64.tar.gz`) |
| `openchamber` | version / url / hash / depsHash of the `@openchamber/web` npm tarball |
| `bun` | `minVersion`: the minimum nixpkgs-unstable Bun the server runs on |

Two rules are enforced by the build:

- **opencode follows OpenChamber's pin.** The openchamber `installCheck`
  compares `opencode.version` with the tarball's `@opencode/client`
  dependency and fails with both versions when they differ (2.9.1 → 2.4.6).
  Bumping opencode alone is not possible.
- **Bun satisfies `bun.minVersion`** (eval-time assert), so a nixpkgs bump
  cannot silently ship a Bun that crashes the server at startup.

Bump by editing `nix/versions.json` only, then run
`nix build .#opencode2 .#openchamber`: a stale hash is reported verbatim by
the fixed-output derivation and can be pasted back.

## Roles (retired)

Roles (named sessions in `agent_role`, `role_send`/`role_list` delivery) were
retired: work goes to one-shot background subagents (skill
the `lead` agent definition), cross-session delivery is a direct
`POST /api/session/<id>/prompt`, and only `server_restart` remains as a plugin
(`restart.v2.ts`). The NextCloud/LDAP side is deleted with them.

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

opencode mcp.servers.playwright = {
  type = "remote";
  url = "http://localhost:8931/mcp";
  disabled = true; # enable at runtime with /mcps or in a project opencode.json
}
Python scripts          = p.chromium.connect_over_cdp("http://localhost:9222")
```

- `chromium-cdp.service` — `pkgs.chromium --headless --remote-debugging-port=9222
  --user-data-dir=~/.cache/chromium-cdp`, `Restart=on-failure`.
  Headed switch: `systemctl --user set-environment CHROMIUM_HEADED=1 &&
  systemctl --user restart chromium-cdp` (`0` + restart to go back).
- `playwright-mcp.service` — store node binary runs cli.js directly (the user
  service PATH has no node/npx). The server stays available on :8931, but the
  opencode client is disabled by default so the tool catalog stays small;
  enable it at runtime with `/mcps`. Its npm dep lives in an isolated prefix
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
  plus one warm browser, shared state, and no libstdc++ dance for Python.
  MCP tools are intentionally off by default; `/mcps` connects them when
  browser automation is needed.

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
- `modules-hm/apps/opencode/agents-bridge.v2.ts` - V2 plugin: compaction instruction
- `modules-hm/apps/opencode/tools.v2.ts` - V2 plugin: registers every custom tool
- `modules-hm/apps/opencode/memory.ts`, `tools/*.ts` - tool implementations imported by `tools.v2.ts`
- `modules-hm/apps/opencode/restart.v2.ts` - V2 plugin: server restart with resume
- `modules-hm/apps/opencode/AGENTS.global.md` - global behavioral rules
- `config/agents/**` - user-scope catalog (~/.agents)
- `packages/opencode-prebuilt`, `packages/openchamber-prebuilt` - the prebuilt
  OpenCode CLI and OpenChamber, wired into the overlay in `flake.nix` as
  `opencode2` and `openchamber`
- `components/home/syoch/default.nix` - enables the harness