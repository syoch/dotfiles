import { Plugin } from "@opencode/plugin"

// Appends the "Memory Candidates" instruction to compaction summaries.
// OpenCode V2 plugin API port of agents-bridge.ts.
//
// Skills are NOT handled here at all: OpenCode discovers ~/.agents/skills and
// .agents/skills itself, advertises id/name/description at each model step, and
// loads bodies through the `skill` tool (see https://opencode.ai/v2/docs/skills/).
// The old catalog injection duplicated that list, costing ~10.5k chars
// (~2.6k tokens) per step. To keep a skill out of the advertised list while
// still allowing explicit loads, set `metadata.opencode/autoinvoke: false` in
// its SKILL.md instead of listing skills here.
//
// V2 mapping (https://opencode.ai/docs/build/plugins/migrate-v1):
//   experimental.session.compacting     -> ctx.session.hook("compaction")
//
const MEMORY_CANDIDATES = [
  "In addition to the required sections, append a final section titled '## Memory Candidates'.",
  "List there any decisions, policies, or important discoveries from the conversation that are worth keeping beyond this session but may not yet be recorded in long-term memory.",
  "One terse bullet each; write 'none' if there are none.",
].join(" ")

export default Plugin.define({
  id: "agents-bridge",
  async setup(ctx) {
    // Memory topics used to be injected into the system prompt here. Dropped:
    // the block changed on every memory_save (invalidating the prompt prefix),
    // it was capped at 30 *after* a directory-order walk, so 16
    // of 46 global notes silently disappeared, and it grew with every note.
    // Discovery now lives in AGENTS.global.md as search order (memory_find ->
    // memory_list -> websearch -> rg/git), which is a static few lines.

    // Compaction hook (V2 replaces experimental.session.compacting). The hook
    // owns the request's system parts and OpenCode appends its summary prompt
    // after hooks run, so injecting here survives every compaction.
    await ctx.session.hook("compaction", (event) => {
      event.system.push({ type: "text", text: MEMORY_CANDIDATES } as { type: string; text: string })
    })
  },
})
