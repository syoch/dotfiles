import { Plugin } from "@opencode/plugin"
import { readFile, readdir } from "fs/promises"
import { join } from "path"
import { existsSync } from "fs"

// Injects the .agents catalog (user/project skills and memory topics) into the
// system prompt, and appends the "Memory Candidates" instruction to compaction
// summaries. OpenCode V2 plugin API port of agents-bridge.ts.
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
const USER_SCOPE = join(HOME, ".agents", "skills")
const GLOBAL_MEMORY = join(HOME, ".agents", "memory")
const MAX_ENTRIES_PER_SCOPE = 40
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

type CatalogEntry = {
  name: string
  args: string
  desc: string
}

function parseFrontmatter(md: string): { name: string; description: string; args: string } {
  const out = { name: "", description: "", args: "" }
  const m = /^---\n([\s\S]*?)\n---/.exec(md)
  if (!m) return out
  let activeKey: keyof typeof out | null = null
  for (const rawLine of m[1].split("\n")) {
    const line = rawLine.trimEnd()
    const kv = /^([a-zA-Z_][\w-]*):\s*(.*)$/.exec(line)
    if (kv) {
      const key = kv[1] as keyof typeof out
      if (key in out) {
        out[key] = kv[2].trim()
        activeKey = key
        continue
      }
      activeKey = null
    } else if (activeKey && line.startsWith(" ") && out[activeKey]) {
      out[activeKey] += " " + line.trim()
    }
  }
  return out
}

async function scanSkills(base: string): Promise<CatalogEntry[]> {
  const entries: CatalogEntry[] = []
  let dirs: string[]
  try {
    dirs = (await readdir(base, { withFileTypes: true }))
      .filter((d) => d.isDirectory() && !d.name.startsWith("."))
      .map((d) => d.name)
      .sort()
  } catch {
    return entries
  }

  for (const dir of dirs) {
    const skillFile = join(base, dir, "SKILL.md")
    if (!existsSync(skillFile)) continue
    let md = ""
    try {
      md = await readFile(skillFile, "utf8")
    } catch {
      continue
    }
    const fm = parseFrontmatter(md)
    const name = fm.name || dir
    entries.push({ name, args: fm.args, desc: fm.description })
    if (entries.length >= MAX_ENTRIES_PER_SCOPE) break
  }
  return entries
}

function formatEntry(entry: CatalogEntry, prefix: string): string {
  const args = entry.args && entry.args !== "-" && entry.args !== "なし" ? ` (${entry.args})` : ""
  const desc = entry.desc.length > 140 ? entry.desc.slice(0, 140) + "..." : entry.desc
  return `${prefix}${entry.name}${args}: ${desc}`
}

async function readUserCatalog(): Promise<string[]> {
  const lines: string[] = []
  let categories: string[] = []
  try {
    categories = (await readdir(USER_SCOPE, { withFileTypes: true }))
      .filter((d) => d.isDirectory() && !d.name.startsWith("."))
      .map((d) => d.name)
      .sort()
  } catch {
    return lines
  }
  for (const category of categories) {
    const entries = await scanSkills(join(USER_SCOPE, category))
    for (const e of entries) {
      lines.push(formatEntry(e, `  - ${category}/`))
    }
  }
  return lines
}

async function readProjectCatalog(base: string): Promise<string[]> {
  const entries = await scanSkills(base)
  return entries.map((e) => formatEntry(e, "  - "))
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
      const projectScope = join(projectRoot, ".agents", "skills")
      const projectMemory = join(projectRoot, ".agents", "memory")

      const [userLines, projectLines, projectMem, globalMem] = await Promise.all([
        readUserCatalog(),
        readProjectCatalog(projectScope),
        readMemoryTopics(projectMemory),
        readMemoryTopics(GLOBAL_MEMORY),
      ])

      const blocks: string[] = []
      if (projectLines.length > 0) {
        blocks.push(`[agents-bridge] Project-scope asset catalog (${projectScope}/):\n${projectLines.join("\n")}`)
      }
      if (userLines.length > 0) {
        blocks.push(`[agents-bridge] User-scope asset catalog (${USER_SCOPE}/):\n${userLines.join("\n")}`)
      }
      if (projectMem.length > 0) {
        blocks.push(`[agents-bridge] Project memory topics: ${projectMem.join(", ")} (read with memory_get)`)
      }
      if (globalMem.length > 0) {
        blocks.push(`[agents-bridge] Global memory topics: ${globalMem.join(", ")} (read with memory_get)`)
      }
      if (blocks.length === 0) return

      const block =
        blocks.join("\n") +
        "\nRead the corresponding SKILL.md under .agents/ or memory topic when a task matches."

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
