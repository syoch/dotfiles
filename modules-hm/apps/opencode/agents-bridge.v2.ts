import { Plugin } from "@opencode/plugin"
import { readdir } from "fs/promises"
import { join } from "path"

// Injects the .agents *memory* topic list into the system prompt, and appends
// the "Memory Candidates" instruction to compaction summaries. OpenCode V2
// plugin API port of agents-bridge.ts.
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
//   experimental.chat.system.transform  -> ctx.session.hook("context")
//   experimental.session.compacting     -> ctx.session.hook("compaction")
//
// Project paths must be resolved per session, NOT via process.cwd(): plugins
// run in the opencode server process whose cwd is the server's start dir
// (e.g. $HOME for the systemd service). Prefer the session's own location;
// fall back to the plugin-level project root.

const HOME = process.env.HOME ?? "~"
const GLOBAL_MEMORY = join(HOME, ".agents", "memory")
const MAX_MEMORY_TOPICS = 30

/**
 * V2's ctx is an OpenCode client: session.get takes { sessionID } and the
 * Session.Info carries `location: { directory, project }`. The fallbacks cover
 * the shapes observed in V1 wrappers and raw JSON (data.directory etc.).
 */
async function resolveProjectRoot(
  client: { session: { get(input: unknown): Promise<unknown> } },
  pluginRoot: string,
  sessionID?: string,
): Promise<string> {
  if (sessionID) {
    const tries: unknown[] = [{ sessionID }, { path: { id: sessionID } }]
    for (const input of tries) {
      try {
        const s: any = await client.session.get(input)
        const d = s?.location?.directory ?? s?.data?.location?.directory ?? s?.data?.directory ?? s?.directory
        if (typeof d === "string" && d.length > 0) return d
      } catch {
        // try next shape
      }
    }
  }
  return pluginRoot || process.cwd()
}

async function walkMarkdownTopics(root: string, dir: string, acc: string[], max: number): Promise<void> {
  let entries
  try {
    entries = await readdir(dir, { withFileTypes: true })
  } catch {
    return
  }
  for (const e of entries) {
    if (e.name.startsWith(".") || e.name === "README.md") continue
    if (acc.length >= max) return
    const p = join(dir, e.name)
    if (e.isDirectory()) {
      await walkMarkdownTopics(root, p, acc, max)
    } else if (e.name.endsWith(".md")) {
      acc.push(p.slice(root.length).replace(/^[/\\]/, "").replace(/\.md$/, ""))
    }
  }
}

async function readMemoryTopics(base: string): Promise<string[]> {
  const acc: string[] = []
  await walkMarkdownTopics(base, base, acc, MAX_MEMORY_TOPICS)
  return acc.sort()
}

const MEMORY_CANDIDATES = [
  "In addition to the required sections, append a final section titled '## Memory Candidates'.",
  "List there any decisions, policies, or important discoveries from the conversation that are worth keeping beyond this session but may not yet be recorded in long-term memory.",
  "One terse bullet each; write 'none' if there are none.",
].join(" ")

export default Plugin.define({
  id: "agents-bridge",
  async setup(ctx) {
    // The plugin instance's location, not every session's location; sessions
    // are resolved per event via ctx.session.get in the project-root helper.
    const pluginRoot = ctx.location?.project?.canonical ?? ctx.location?.directory ?? process.cwd()

    await ctx.session.hook("context", async (event) => {
      const projectRoot = await resolveProjectRoot(ctx, pluginRoot, event?.sessionID)
      const projectMemory = join(projectRoot, ".agents", "memory")

      const [projectMem, globalMem] = await Promise.all([
        readMemoryTopics(projectMemory),
        readMemoryTopics(GLOBAL_MEMORY),
      ])

      const blocks: string[] = []
      if (projectMem.length > 0) {
        blocks.push(`[agents-bridge] Project memory topics: ${projectMem.join(", ")}`)
      }
      if (globalMem.length > 0) {
        blocks.push(`[agents-bridge] Global memory topics: ${globalMem.join(", ")}`)
      }
      if (blocks.length === 0) return

      const block =
        blocks.join("\n") + "\nLong-term memory: memory_get to read, memory_find to search."

      const blockMatches = (entry: unknown): boolean => systemEntryText(entry).includes("[agents-bridge]")
      const part = { type: "text", text: block } as { type: string; text: string }
      let replaced = false
      for (let i = 0; i < event.system.length; i++) {
        if (blockMatches(event.system[i])) {
          event.system[i] = part
          replaced = true
          break
        }
      }
      if (!replaced) event.system.push(part)
    })

    // Compaction hook (V2 replaces experimental.session.compacting). The hook
    // owns the request's system parts and OpenCode appends its summary prompt
    // after hooks run, so injecting here survives every compaction.
    await ctx.session.hook("compaction", (event) => {
      event.system.push({ type: "text", text: MEMORY_CANDIDATES } as { type: string; text: string })
    })
  },
})

function systemEntryText(entry: unknown): string {
  if (typeof entry === "string") return entry
  if (entry && typeof entry === "object" && typeof (entry as { text?: unknown }).text === "string") {
    return (entry as { text: string }).text
  }
  return ""
}
