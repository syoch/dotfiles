import { Plugin } from "@opencode/plugin"
import { Schema } from "effect"
import { mkdir, readFile, readdir, writeFile, rm, stat } from "fs/promises"
import { join, resolve, dirname } from "path"
import { existsSync } from "fs"

const HOME = process.env.HOME ?? "~"
const GLOBAL_MEMORY = resolve(join(HOME, ".agents", "memory"))
const STALE_DAYS = 7

// ── structure rules ──────────────────────────────────────────────────────
//
// Memory notes hold the *current* state only: history lives in git, dated
// measurements live in project docs. Two things enforce that:
//
//   * the first H2 must be "## TL;DR" (a note that cannot state its own
//     conclusion in one place is a note that grew by accretion)
//   * dated / history-word headings ("## 追記 (2026-10-19)", "## 訂正") count
//     as violations
//
// Violations are counted, never inferred by size. `save`/`overwrite` demand
// zero; `replace` accepts a non-increasing count so existing notes can be
// repaired one section at a time (they all predate this rule).
const TLDR = "TL;DR"
const DATE_RE = /\b\d{4}-\d{2}-\d{2}\b/
const HISTORY_WORD_RE = /(追記|訂正|修正|追加)/

type Heading = { idx: number; level: number; raw: string; text: string }

const HEADING_RE = /^(#{1,6})\s+(\S.*)$/

function headingsOf(lines: string[]): Heading[] {
  const out: Heading[] = []
  lines.forEach((ln, idx) => {
    const m = HEADING_RE.exec(ln.trim())
    if (m) out.push({ idx, level: m[1].length, raw: ln.trim(), text: m[2].trim() })
  })
  return out
}

function violationsOf(content: string): {
  total: number
  missingTldr: boolean
  offending: string[]
} {
  const hs = headingsOf(content.split("\n"))
  const h2 = hs.filter((h) => h.level === 2)
  const missingTldr = h2.length === 0 || h2[0].text !== TLDR
  const offending = hs
    .filter((h) => DATE_RE.test(h.text) || HISTORY_WORD_RE.test(h.text))
    .map((h) => h.raw)
  return { total: (missingTldr ? 1 : 0) + offending.length, missingTldr, offending }
}

function duplicateHeadings(content: string): string[] {
  const counts = new Map<string, number>()
  for (const h of headingsOf(content.split("\n"))) counts.set(h.raw, (counts.get(h.raw) ?? 0) + 1)
  return [...counts.entries()].filter(([, n]) => n > 1).map(([raw]) => raw)
}

// Project root must come from the tool context (per-session worktree), NOT
// process.cwd(): custom tools run in the opencode server process whose cwd
// is the server's start dir (e.g. $HOME for the systemd webui unit), which
// silently collided project scope into ~/.agents/memory.
function projectMemoryBase(directory: string): string {
  return resolve(join(directory, ".agents", "memory"))
}

function ageDaysOf(mtimeMs: number): number {
  return Math.max(0, Math.floor((Date.now() - mtimeMs) / 86400000))
}

async function ageDaysOfFile(file: string): Promise<number> {
  try {
    return ageDaysOf((await stat(file)).mtimeMs)
  } catch {
    return -1
  }
}

const TOPIC_RE = /^[a-z0-9][a-z0-9/-]*$/
type Scope = "project" | "global"
const SCOPES: Scope[] = ["project", "global"]

function resolveBase(scope: string, directory: string): string {
  if (scope === "project") return projectMemoryBase(directory)
  if (scope === "global") return GLOBAL_MEMORY
  throw new Error(`invalid scope: ${scope} (must be 'project' or 'global')`)
}

function resolveTopicFile(base: string, topic: string): { file: string; rel: string } {
  if (!TOPIC_RE.test(topic)) throw new Error(`invalid topic: ${topic} (must match ${TOPIC_RE})`)
  const file = resolve(join(base, `${topic}.md`))
  const rBase = resolve(base)
  if (!file.startsWith(rBase + "/")) throw new Error(`topic escapes memory base: ${topic}`)
  return { file, rel: `${topic}.md` }
}

async function ensureBase(base: string) {
  await mkdir(base, { recursive: true })
}

async function walkMds(dir: string, prefix: string, acc: string[]): Promise<void> {
  let entries
  try {
    entries = await readdir(dir, { withFileTypes: true })
  } catch {
    return
  }
  for (const e of entries) {
    if (e.name.startsWith(".") || e.name === "README.md") continue
    const p = join(dir, e.name)
    if (e.isDirectory()) {
      await walkMds(p, prefix, acc)
    } else if (e.name.endsWith(".md")) {
      const rel = p.slice(prefix.length).replace(/\.md$/, "")
      acc.push(rel.replace(/^\//, ""))
    }
  }
}

// Percentile of this note's size within its own scope. Deliberately relative:
// an absolute byte threshold would need tuning every few months, while "this
// note is the 95th percentile of your notes" stays meaningful as the corpus
// grows. Excludes the note being written so a rewrite cannot rank itself.
async function sizeStats(
  base: string,
  file: string,
  bytes: number,
): Promise<{ bytes: number; percentileInScope: number; scopeNotes: number }> {
  const topics: string[] = []
  await walkMds(base, base, topics)
  const sizes: number[] = []
  for (const t of topics) {
    const p = join(base, `${t}.md`)
    if (p === file) continue
    try {
      sizes.push((await stat(p)).size)
    } catch {
      // vanished mid-walk; ignore
    }
  }
  sizes.sort((a, b) => a - b)
  const le = sizes.filter((s) => s <= bytes).length
  return {
    bytes,
    percentileInScope: sizes.length ? Math.round((le / sizes.length) * 100) : 100,
    scopeNotes: sizes.length,
  }
}

function sectionEnd(lines: string[], hs: Heading[], i: number): number {
  const h = hs[i]
  for (let j = i + 1; j < hs.length; j++) {
    if (hs[j].level <= h.level) return hs[j].idx
  }
  return lines.length
}

type RemovedSection = { heading: string; start: number; lines: number }

// Replaces whole sections. Matching is exact on the heading line (trimmed) so
// table-of-contents style near-misses never delete the wrong thing. Every
// requested heading must match at least once, and duplicates require
// all=true — but *pre-existing* duplicates are removable, otherwise a note
// that already accreted identical headings could never be repaired.
function applyReplace(
  content: string,
  replaces: readonly string[],
  replacement: string,
  all: boolean,
): { content: string; removed: RemovedSection[] } {
  const lines = content.split("\n")
  const hs = headingsOf(lines)
  const wanted = replaces.map((r) => r.trim()).filter((r) => r.length > 0)
  if (wanted.length === 0) throw new Error("replace requires at least one non-empty heading in 'replaces'")

  const found = wanted.map((raw) => ({
    raw,
    idxs: hs.map((h, i) => (h.raw === raw ? i : -1)).filter((i) => i >= 0),
  }))

  const missing = found.filter((f) => f.idxs.length === 0)
  if (missing.length > 0) {
    throw new Error(`heading not found: ${missing.map((m) => m.raw).join(", ")}`)
  }
  const dup = found.filter((f) => f.idxs.length > 1)
  if (dup.length > 0 && !all) {
    throw new Error(
      `heading matches multiple sections (pass all=true to remove every match): ` +
      dup.map((d) => `${d.raw} x${d.idxs.length}`).join(", "),
    )
  }

  const ranges = found
    .flatMap((f) => f.idxs.map((i) => ({ heading: hs[i].raw, start: hs[i].idx, end: sectionEnd(lines, hs, i) })))
    .sort((a, b) => a.start - b.start)

  const remove = new Set<number>()
  for (const r of ranges) for (let i = r.start; i < r.end; i++) remove.add(i)

  const insertAt = ranges[0].start
  const out: string[] = []
  for (let i = 0; i < lines.length; i++) {
    if (i === insertAt) {
      const repl = replacement.split("\n")
      out.push(...repl)
      // keep one blank line between the replacement and whatever followed the
      // removed sections, so headings never end up glued to the previous block
      const nextKept = (() => {
        for (let j = i; j < lines.length; j++) if (!remove.has(j)) return lines[j]
        return ""
      })()
      if (nextKept.trim() !== "" && repl[repl.length - 1].trim() !== "") out.push("")
    }
    if (remove.has(i)) continue
    out.push(lines[i])
  }

  const removed: RemovedSection[] = []
  for (const r of ranges) {
    const prev = removed.find((x) => x.heading === r.heading)
    if (prev) prev.lines += r.end - r.start
    else removed.push({ heading: r.heading, start: r.start + 1, lines: r.end - r.start })
  }
  return { content: out.join("\n"), removed }
}

function err(message: string, extra?: Record<string, unknown>) {
  return { content: JSON.stringify({ status: "error", message, ...(extra ?? {}) }) }
}

const SCAFFOLD = "# <topic>\n\n## TL;DR\n<the conclusion, current tense>\n\n## 詳細\n<evidence, procedure, measurements>\n\n## 未解決\n<if any>"

const MEMORY_CANDIDATES = [
  "In addition to the required sections, append a final section titled '## Memory Candidates'.",
  "List there any decisions, policies, or important discoveries from the conversation that are worth keeping beyond this session but may not yet be recorded in long-term memory.",
  "One terse bullet each; write 'none' if there are none.",
].join(" ")

const MAX_MATCHES = 20
const MAX_HEADINGS = 5

type FindMatch = {
  scope: Scope
  topic: string
  ageDays: number
  headings: string[]
  moreHeadings: number
}

// Returns the *headings* whose sections contain a match, not the matching
// lines. The point is "which note and which section", so the caller can decide
// whether to memory_get. Line text was dropped deliberately: it made the
// response an order of magnitude larger, and a "representative line" would
// have to be picked by an arbitrary rule.
async function findInScope(base: string, scope: Scope, keywords: string[]): Promise<FindMatch[]> {
  const topics: string[] = []
  await walkMds(base, base, topics)
  topics.sort()

  const out: FindMatch[] = []
  for (const t of topics) {
    const file = join(base, `${t}.md`)
    let content: string
    try {
      content = await readFile(file, "utf8")
    } catch {
      continue
    }
    const lines = content.split("\n")
    const hs = headingsOf(lines)
    // heading in effect for each line index
    const headAt: string[] = new Array(lines.length).fill("(先頭)")
    for (let i = 0; i < hs.length; i++) {
      const end = sectionEnd(lines, hs, i)
      for (let j = hs[i].idx; j < end; j++) headAt[j] = hs[i].raw
    }

    const hit = new Set<string>()
    for (let i = 0; i < lines.length; i++) {
      const low = lines[i].toLowerCase()
      if (keywords.some((k) => low.includes(k))) hit.add(headAt[i])
    }
    if (hit.size === 0) continue

    const headings = [...hit]
    out.push({
      scope,
      topic: t,
      ageDays: await ageDaysOfFile(file),
      headings: headings.slice(0, MAX_HEADINGS),
      moreHeadings: Math.max(0, headings.length - MAX_HEADINGS),
    })
  }
  return out
}

export default Plugin.define({
  id: "agents-bridge",
  async setup(ctx) {
    await ctx.session.hook("compaction", (event) => {
      event.system.push({ type: "text", text: MEMORY_CANDIDATES })
    })
    await ctx.tool.transform(editor => {
      editor.add({
        name: "memory_save",
        description:
          "Save a long-term memory note at project (.agents/memory/) or global (~/.agents/memory/) scope. " +
          "mode: 'save' creates only if the topic does not exist, 'overwrite' replaces the whole note, " +
          "'replace' swaps one or more whole sections named by `replaces` (exact heading lines). " +
          "There is no append mode: notes hold the current state only, history belongs to git and dated " +
          "measurements to project docs. The first H2 must be '## TL;DR'; dated or 追記/訂正/修正/追加 " +
          "headings are violations. save/overwrite require zero violations; replace requires the count not " +
          "to increase (so existing notes can be repaired section by section).",
        input: Schema.Struct({
          scope: Schema.Enum({
            project: "project",
            global: "global",
          }),
          topic: Schema.String,
          content: Schema.String,
          mode: Schema.Enum({
            save: "save",
            overwrite: "overwrite",
            replace: "replace",
          }),
          replaces: Schema.optional(
            Schema.Array(Schema.String)
          ),
          all: Schema.optional(Schema.Boolean),
        }),
        async execute({ scope, topic, content, mode, replaces: replaces_, all: all_ }, context) {
          const replaces = replaces_ ?? []
          const all = all_ === true
          const session = await ctx.session.get(context)

          let base: string
          let file: string
          try {
            base = resolveBase(scope, session.location.directory);
            file = resolveTopicFile(base, topic).file
            await ensureBase(base)
          } catch (e: any) {
            return err(e?.message ?? String(e))
          }

          const exists = existsSync(file)
          if (mode === "save" && exists) {
            return err(
              `topic '${topic}' already exists at ${scope} scope. Use mode 'replace' (section update) or 'overwrite' (full rewrite).`,
            )
          }
          if (mode === "replace" && !exists) {
            return err(`topic '${topic}' does not exist at ${scope} scope; use mode 'save'`)
          }

          const body = content.trim() + "\n"
          let next: string
          let removed: RemovedSection[] = []
          let before = 0
          let after = 0

          try {
            if (mode === "replace") {
              const prev = await readFile(file, "utf8")
              before = violationsOf(prev).total
              const r = applyReplace(prev, replaces, body.trim(), all)
              next = r.content.endsWith("\n") ? r.content : r.content + "\n"
              removed = r.removed
              after = violationsOf(next).total
              if (after > before) {
                return err(
                  `replace would increase violations (${before} -> ${after}); this note may only be repaired, not grown. ` +
                  `Use 'overwrite' for a full rewrite.`,
                  { violationsBefore: before, violationsAfter: after, remaining: violationsOf(next).offending },
                )
              }
            } else {
              next = body
              after = violationsOf(next).total
              if (after > 0) {
                const v = violationsOf(next)
                return err(
                  `note has ${v.total} structure violation(s): ` +
                  [
                    v.missingTldr ? "first H2 must be '## TL;DR'" : "",
                    v.offending.length ? `dated/history headings: ${v.offending.join(", ")}` : "",
                  ]
                    .filter(Boolean)
                    .join("; "),
                  { violations: v.total, required: SCAFFOLD },
                )
              }
            }
          } catch (e: any) {
            return err(e?.message ?? String(e))
          }

          const dup = duplicateHeadings(next)
          if (dup.length > 0) {
            return err(`duplicate headings after write: ${dup.join(", ")}`, { duplicates: dup })
          }

          try {
            await mkdir(dirname(file), { recursive: true })
            await writeFile(file, next, { flag: "w" })
          } catch (e: any) {
            return err(e?.message ?? String(e))
          }

          const size = await sizeStats(base, file, Buffer.byteLength(next, "utf8"))
          return {
            content: JSON.stringify({
              status: "ok",
              scope,
              topic,
              mode,
              path: file,
              ...size,
              ...(mode === "replace"
                ? {
                  removed,
                  violationsBefore: before,
                  violationsAfter: after,
                  remaining: violationsOf(next).offending,
                }
                : {}),
            })
          }
        },
      })
      editor.add({
        name: "memory_get",
        description: "Read a long-term memory note from project or global scope.",
        input: Schema.Struct({
          scope: Schema.Enum({
            project: "project",
            global: "global",
          }),
          topic: Schema.String,
        }),
        async execute({ scope, topic }, context) {
          const session = await ctx.session.get(context)
          let file: string
          try {
            file = resolveTopicFile(resolveBase(scope, session.location.directory), topic).file
          } catch (e: any) {
            return err(e?.message ?? String(e))
          }
          if (!existsSync(file)) {
            return err(`not found: ${scope}/${topic}`)
          }
          try {
            const ageDays = await ageDaysOfFile(file)
            const stale = ageDays >= STALE_DAYS
            return {
              content: JSON.stringify({
                status: "ok",
                scope,
                topic,
                content: await readFile(file, "utf8"),
                ageDays,
                ...(stale
                  ? { note: `This note is ${ageDays} days old - verify it is still accurate before relying on it.` }
                  : {}),
              })
            }
          } catch (e: any) {
            return err(e?.message ?? String(e))
          }
        },
      })
      editor.add({
        name: "memory_list",
        description:
          "List long-term memory at project or global scope. Without `prefix` it returns namespace counts only " +
          "(knowledge(26) conventions(9) ...) so the view stays small as notes are split; with `prefix` it returns " +
          "the topic names in that namespace and their age in days.",
        input: Schema.Struct({
          scope: Schema.Enum({
            project: "project",
            global: "global",
          }),
          prefix: Schema.String
        }),
        async execute({ scope, prefix }, context) {
          const session = await ctx.session.get(context)
          let base: string
          try {
            base = resolveBase(scope, session.location.directory)
          } catch (e: any) {
            return err(e?.message ?? String(e))
          }
          const all: string[] = []
          await walkMds(base, base, all)
          all.sort()

          const p = prefix?.trim()
          if (!p) {
            const byNs = new Map<string, number>()
            for (const t of all) {
              const ns = t.includes("/") ? t.slice(0, t.indexOf("/")) : "(root)"
              byNs.set(ns, (byNs.get(ns) ?? 0) + 1)
            }
            const namespaces = [...byNs.entries()]
              .map(([prefix, count]) => ({ prefix, count }))
              .sort((a, b) => (a.prefix < b.prefix ? -1 : a.prefix > b.prefix ? 1 : 0))
            return {
              content: JSON.stringify({ status: "ok", scope, total: all.length, namespaces })
            }
          }

          const topics = all.filter((t) => t.startsWith(p))
          const ages: Record<string, number> = {}
          for (const t of topics) ages[t] = await ageDaysOfFile(join(base, `${t}.md`))
          return {
            content: JSON.stringify({ status: "ok", scope, prefix: p, count: topics.length, topics, ages })
          }
        },
      })
      editor.add({
        name: "memory_find",
        description:
          "Search memory note bodies by keywords (OR match, case-insensitive) at project, global, or both scopes " +
          "(default both). Returns, per matching note, the headings of the sections that contain a match — never " +
          "line text. Use it before memory_save to find an existing note to update, and as the entry point when " +
          "you need prior decisions or policies.",
        input: Schema.Struct({
          scope: Schema.Enum({
            project: "project",
            global: "global",
            both: "both",
          }),
          keywords: Schema.Array(Schema.String),
        }),
        async execute({ scope, keywords: keywords_ }, context) {
          const session = await ctx.session.get(context)
          const keywords = (keywords_ ?? [])
            .map((k) => k.trim().toLowerCase())
            .filter((k) => k.length > 0)
          if (keywords.length === 0) {
            return err("keywords must not be empty")
          }

          let bases: { scope: Scope; base: string }[]
          try {
            if (scope === "both") {
              bases = SCOPES.map((s) => ({ scope: s, base: resolveBase(s, session.location.directory) }))
            } else {
              bases = [{ scope: scope, base: resolveBase(scope, session.location.directory) }]
            }
          } catch (e: any) {
            return err(e?.message ?? String(e))
          }

          const perScope = await Promise.all(
            bases.map(async ({ scope, base }) => ({ scope, matches: await findInScope(base, scope, keywords) })),
          )

          const counts: Record<string, number> = {}
          for (const { scope, matches } of perScope) counts[scope] = matches.length

          const all = perScope.flatMap((p) => p.matches)
          const truncated = all.length > MAX_MATCHES
          return {
            content: JSON.stringify({
              status: "ok",
              keywords,
              scopes: bases.map((b) => b.scope),
              counts,
              count: Math.min(all.length, MAX_MATCHES),
              truncated,
              matches: all.slice(0, MAX_MATCHES),
            })
          }
        },
      })
      editor.add({
        name: "memory_remove",
        description: "Delete a long-term memory note (project or global scope). force must be true.",
        input: Schema.Struct({
          scope: Schema.Enum({
            project: "project",
            global: "global",
          }),
          topic: Schema.String,
          force: Schema.Boolean,
        }),
        async execute({ scope, topic, force }, context) {
          const session = await ctx.session.get(context)
          if (!force) {
            return err("refusing to delete: pass force=true to remove the memory note")
          }
          let file: string
          try {
            file = resolveTopicFile(resolveBase(scope, session.location.directory), topic).file
          } catch (e: any) {
            return err(e?.message ?? String(e))
          }
          if (!existsSync(file)) {
            return err(`not found: ${scope}/${topic}`)
          }
          try {
            await rm(file, { force: true })
            return { content: JSON.stringify({ status: "ok", removed: `${scope}/${topic}` }) }
          } catch (e: any) {
            return err(e?.message ?? String(e))
          }
        },
      })
    })
  },
})
