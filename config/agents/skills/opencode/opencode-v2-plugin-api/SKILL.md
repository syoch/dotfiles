---
name: opencode-v2-plugin-api
description: Use when writing or debugging an OpenCode 2.x plugin file (plugin.v2.ts, .opencode/plugin/*.ts), especially one that switches the session model from the retry hook: covers the verified ctx surface (session.hook/switchModel/get, model.list, generate.text), probing the runtime instead of trusting docs, and the two hard rules that a session died from (never switch with a ref missing `id`; never veto a retry without a successful switch). Trigger keywords: opencode v2 plugin, plugin.v2.ts, ctx.session.switchModel, retry hook, event.decision, SchemaError Missing key at ["model"]["id"], @opencode/plugin, model ref id vs modelID, free tier gate, OCDESK.
---

# OpenCode 2.x plugin API (verified on 2.0.32)

Use this when a plugin must switch the session model, react to provider
failures, or when a plugin file behaves nothing like the docs say.

## Rule 0: probe the runtime, don't trust the docs

The V2 plugin API is delivered to plugin files as a virtual module
(`import { Plugin } from "@opencode/plugin"`); the types are not published to us
and the docs lag. Two cheap probes, both used to write/verify `plugin.v2.ts`:

1. **Project-scoped probe plugin.** Create `<project>/.opencode/plugin/probe.ts`
   and run `opencode run --standalone -m <model> hi` in that project. The plugin
   runs (project scope works for `run` and for `serve`, unlike V1 headless serve)
   and can `appendFileSync` what it sees:
   ```ts
   import { Plugin } from "@opencode/plugin"
   export default Plugin.define({ id: "probe", async setup(ctx: any) {
     appendFileSync("/tmp/probe.log", JSON.stringify({
       ctxKeys: Object.keys(ctx), modelKeys: Object.keys(ctx.model ?? {}),
       list: (await ctx.model.list())?.data?.slice(0, 2),
       providerKeys: Object.keys(ctx.provider ?? {}),
     }, null, 1))
     return () => {}
   }})
   ```
2. **Static strings in the shipped binary.** `opencode` is a bun-compiled
   binary, so its (minified) source is inside it:
   ```sh
   b="${HOME}/.nix-profile/bin/.opencode-wrapped"   # or the real binary path
   grep -abo "missing key" "$b"                      # byte offsets
   dd if="$b" bs=1 skip=$((off-800)) count=1600 2>/dev/null | tr -d '\0'
   ```
   This is how the retry decision code (`if(!T.decision.retry) return T.decision`)
   and the `SessionStep.attempt` frame in the stack trace were read.

## Verified surface (2.0.32)

| member | shape |
|---|---|
| `ctx.session.hook(name, handler)` | `name` = `"retry"` \| `"prompt"` (also `"session"`); `await`ed at setup |
| `retry` event | `{ sessionID, agent, model: {providerID,id,variant?}, error, attempt, decision: {retry, delay?} }` — mutate `event.decision.retry = false` to veto |
| `prompt` event | `{ sessionID, messageID, prompt, metadata, delivery }` (fires **before** the turn: a safe switch boundary) |
| `ctx.session.switchModel` | `({ sessionID, model: { providerID, id, variant? } })` — sticky; **no validation** |
| `ctx.session.get` | `({ sessionID }) -> { model, … }` |
| `ctx.model.list()` | `{ data: [{ id, modelID, providerID, name, variants: [{id}], cost: [{input,output}], status, enabled }] }` (517 entries here) — availability + free-tier detection (`input===0 && output===0`) |
| `ctx.generate.text` | `({ model, prompt }) -> { text }` — session-free, usable as a cheap probe |
| `ctx.options`, `ctx.location.directory` | plugin options / cwd |

`opencode`'s own CLI shows the canonical ref shape: `-m provider/model#variant`
becomes `{ providerID, id, variant }` (i.e. `id`, **not** `modelID`).

## The two hard rules (learned from a real outage)

1. **Never pass a ref whose `id` is empty/undefined.** `switchModel` accepts it,
   persists it, and the *next* step fails with
   `SchemaError: Missing key at ["model"]["id"]` — masking the real provider
   error. Guard with one function used by every switch path:
   ```ts
   const id = String(spec?.modelID ?? "").trim() || String(spec?.id ?? "").trim()
   if (!providerID || !id) return null   // refuse; do not switch
   ```
   The classic source of `undefined`: a server/API answering `modelID` while the
   plugin reads `id` (names differ *within the same product*).
2. **Veto only after a successful switch.** `event.decision = { retry: false }`
   before/independently of the switch swallows the original error; if the switch
   fails (or there is no usable target), leave the decision alone so the user
   sees the provider error.

Corollaries: check the target exists in `ctx.model.list()` before switching
(otherwise the session points at a provider the instance does not have); treat a
tier-wide gate (`403 … free tier can only be used from within OpenCode`) as
tier-wide, not per model, or you burn a doomed turn per model; export **only**
`default` from the plugin file.

## Testing

- **Offline**: a stub package for `@opencode/plugin`
  (`devDependencies: { "@opencode/plugin": "file:test/stubs/opencode-plugin" }`)
  plus a fake `ctx` that records `switchModel` calls. Assert on the calls
  (every ref has a non-empty `providerID` and `id`; no veto without a switch) —
  that is where the regression is caught, with no runtime needed.
- **Runtime**: `bun build plugin.v2.ts --target=bun --external @opencode/plugin`,
  copy the single file to `<scratch>/.opencode/plugin/`, then
  `opencode run --log-level all --print-logs --standalone -m <model> hi` and grep
  the log for the plugin's own prefix. To prove a switch is *sticky* use a real
  server (`opencode serve --port N`, project plugin loaded) and run a second turn
  against it with `opencode run --server http://127.0.0.1:N -s <session> …`:
  `--standalone` is one-shot and does not persist the session.
- To keep a broken plugin out of the way during a probe, disable it via its own
  env kill-switch (e.g. `OCDESK_FREE_FALLBACK='{"enabled":false}'`) instead of
  editing `~/.config/opencode/plugins/` — the shared server serves your own
  agent session from that directory.
