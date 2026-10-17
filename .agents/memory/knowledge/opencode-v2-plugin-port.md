# OpenCode V2 plugin port (verified against opencode 2.0.32)

Verified by running opencode2 in a Docker container (network=host) with a mock
openai-compatible LLM + mock talk-bridge control API, driving real sessions over
the V2 HTTP API (`/api/session`, `/api/session/{id}/prompt`). Also verified on
the live `opencode.service` after the binary migration.

## API surface (authoritative, from tag v2.0.32 `packages/plugin/src/promise/*`)
- `import { Plugin } from "@opencode/plugin"`; `export default Plugin.define({ id, async setup(ctx) {...} })`.
- `@opencode/plugin` is a host-provided runtime module (like `effect`) — no node_modules needed.
- Global discovery still works: `~/.config/opencode/plugins/*.ts`; project: `.opencode/plugins/`.
- Hooks are registered per-domain: `ctx.session.hook(name, cb, {providerID?})`, `ctx.tool.hook(...)`,
  `ctx.shell.hook(...)`, `ctx.permission.hook(...)`.
- V1→V2 hook map: `chat.message`→`session.hook("prompt")`; `experimental.chat.system.transform`→
  `session.hook("context")` (edit `event.system`, entries are `{type:"text",text}`, not strings);
  `experimental.session.compacting`→`session.hook("compaction")` (event extends context: has `system`);
  `tool.execute.after`→`tool.hook("execute.after")`; `event`→`ctx.event.subscribe({signal})`.
- `session.hook("prompt")` event carries `sessionID` + `messageID` + `prompt.text` (V1 had no messageID).
- `ctx.session.prompt({sessionID, text})`, `ctx.session.switchModel({sessionID, model})`,
  `ctx.session.get({sessionID})` → `session.location.directory` (no `data` wrapper).
- `ctx.location.project.canonical` / `ctx.location.directory`. V2 `Tool.Context` = {sessionID, agent,
  messageID, id, progress} — NO directory/worktree; resolve it via `ctx.session.get` if a tool needs it.

## CRITICAL: `session.idle` no longer exists
V2 emits `session.execution.started` / `session.execution.succeeded` / `.failed` (+ step/text/inbox
events). sessionID is at `event.data.sessionID` (envelope: `{id,created,type,durable,location,data}`).
The V1 `session.idle` nudge trigger is replaced with the terminal `session.execution.*` set.

## CRITICAL: custom tool FILES are not loaded in V2
`.opencode/tools/*.ts` (and `.opencode/tool/`) are NOT discovered — verified: a tool file is not
advertised to the model. V2 registers tools via a plugin's `ctx.tool.transform(editor => editor.add({
name, description, input: <JSON Schema>, options, execute}))`. Registered tools are Code-Mode-only by
default (advertised as `tools.<name>`); set `options: { codemode: false }` to make them directly
callable by the model (anomalyco/opencode#50312). Hook name matching must tolerate the `tools.` prefix.

## Tool names are sanitized
V2 replaces unsupported characters in a tool name with `_`, so the old V1 effective names change:
`talk-post_post`→`talk_post_post`, `talk-delegate`→`talk_delegate`, `talk-roles`→`talk_roles`,
`nextcloud-deck`→`nextcloud_deck`, `nextcloud-files`→`nextcloud_files`. Prompt/skill text and the
talk-post POSTING_TOOLS match must use the underscore names.

## CRITICAL: server CLI renamed
`opencode web` no longer exists; the server command is `opencode serve --hostname H --port P`.

## dotfiles registration (implemented)
- `modules-hm/apps/opencode/talk-post.v2.ts`  → installed as `plugins/talk-post.ts`
- `modules-hm/apps/opencode/agents-bridge.v2.ts` → installed as `plugins/agents-bridge.ts`
- `modules-hm/apps/opencode/tools.v2.ts` → installed as `plugins/tools.v2.ts`; imports the existing
  V1 tool modules (tools/*.ts, agents.ts, memory.ts, tasks.ts) and registers all 23 tools with
  `options.codemode=false`, adapting the V2 tool context to the V1 `{sessionID, messageID, agent,
  directory, worktree}` shape (directory from ctx.session.get). V1 `tool()` is the identity function,
  so the V1 modules are reused unchanged.
- `modules-hm/apps/opencode.nix`: service ExecStart `web`→`serve`; the `~/.config/opencode/tools/*.ts`
  symlinks are GONE (V2 ignores them); plugin symlinks point at the .v2.ts sources.
- free-fallback: the ocdesk HM module still bundles the V1 plugin.ts, so the dotfiles overlay builds
  `pkgs.free-fallback-v2` from `inputs.ocdesk` (`bun build ... --external @opencode/plugin`) and
  `services.ocdesk.plugin.package` points at it (no ocdesk push needed; the pinned ocdesk rev already
  contains plugin.v2.ts).
- Verified on the live service: all four plugins load with no warnings; the model sees all 23 custom
  tools directly and `agents_categories` executes correctly.

## Pre-existing bug found (not a port issue)
`agents.ts` `categories`: `project ? ["project"] : []` — `[]` is truthy in JS, so `scopes.project` is
always `["project"]` even when there is no project scope (the authoritative `categories` list is
correct).

## Test harness (reusable)
- Container: `docker run --rm --network host -v <proj>:/work -w /work -e HOME=/tmp
  -e TALK_BRIDGE_CTL=http://127.0.0.1:<port> opencode2:2.0.32 opencode serve --hostname 127.0.0.1 --port 19998`
- Auth: HTTP Basic `opencode:<password printed in docker logs / journalctl>` (NOT Bearer).
- Create session: `POST /api/session {"model":{...},"location":{"directory":"/work"}}`; prompt:
  `POST /api/session/{id}/prompt {"text":"..."}`. Session must specify a model or the default
  (quota-limited free model) fails with AI.Error Rate limit.
- Plugin `console.error` is not captured in docker logs; use file logging under the mounted volume.

## Live verification on the migrated host (2026-10-17, opencode v2.0.32)
Deployment state after the user migrated the binary:
- `~/.config/opencode/plugins/{talk-post,agents-bridge,free-fallback,tools.v2}.ts` all V2 files
  (talk-post.ts -> talk-post.v2.ts, agents-bridge.ts -> agents-bridge.v2.ts, free-fallback.ts ->
  ocdesk `free-fallback-v2.ts` via services.ocdesk, tools.v2.ts -> registers every custom tool).
- service ExecStart changed `opencode web` -> `opencode serve` (V2 renamed the server command;
  `web --hostname` fails with "Unrecognized flag").

Confirmed live (mock LLM + mock bridge, temp serve with the real HOME so global plugins load):
- tools.v2.ts registers all custom tools and the model sees them **directly** with `options.codemode:false`:
  `talk_post_post`, `talk_delegate`, `agents_categories`, `memory_save`, `tasks_start`, `nextcloud_files`.
- tool execution works through the V1-reuse adapter (agents_categories returned the real category list);
  the adapter resolves the project root per session via `ctx.session.get({sessionID})` -> `location.directory`
  (V2 Tool.Context has no directory/worktree).
- agents-bridge.v2.ts injects `[agents-bridge]`; talk-post.v2.ts injects the venue briefing when the bridge
  answers `/ctl/route` (mock bridge `bound:true`).
- V2 sanitizes tool names: `talk-post_post` -> `talk_post_post` (hyphens become `_`). Plugin code that
  matches `event.tool` must use the sanitized name.

### Gotcha: a throwing V2 hook fails the whole turn
`session.execution`/`context` hook exceptions surface as `Failed to drain Session` and the user's turn dies
(observed for every turn while the sv01 tunnel was down: `resolveRoute` fetch threw). V1 tolerated a throwing
`experimental.chat.system.transform`; V2 does not. Every hook body must be defensive — wrap in try/catch and
use `AbortSignal.timeout(...)` on network calls. Fixed in talk-post.v2.ts (resolveRoute + context hook).

### Reusable live-test harness (host, no docker)
- temp project + `.opencode/opencode.json` with an openai-compatible mock provider; mock LLM on a local port
  that echoes `body.tools` names and system markers; optional mock bridge for `/ctl/route`.
- run `opencode serve --hostname 127.0.0.1 --port 199xx` from the temp project **with the real HOME** so the
  global config + plugins load; auth is HTTP Basic `opencode:<password printed on stdout>`.
- `POST /api/session {"model":{...},"location":{"directory":"<dir>"}}` then
  `POST /api/session/{id}/prompt {"text":"..."}`; `DELETE /api/session/{id}` cleans up.
- CAUTION: with the real HOME the temp server shares `~/.local/share/opencode` (the production DB) — delete
  the test sessions afterwards.
