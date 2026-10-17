import { Plugin } from "@opencode/plugin"
import { spawn } from "node:child_process"
import { writeFileSync, unlinkSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { openRegistry, type Registry, type Role } from "./role-registry.ts"

// Role collaboration and the harness primitives around it.
//
// A "role" is a named session inside a **logical project** (`agent_role` in the
// OpenCode DB). The logical project spans repositories — dotfiles-lead lives in
// dotfiles, dotfiles-ocdesk in the ocdesk repo, dotfiles-portal in
// infrastructure — and they must find each other, so the key is the logical
// name, not the opencode project id.
//
// Because every role session lives in this same server, delivery is an
// in-process `ctx.session.prompt` — no venue, no bridge, no HTTP, no endpoint
// discovery, and no delegation budget (autonomy first).
//
//   role_list      — roles of a logical project (or every project)
//   role_send      — fire-and-forget hand-off (`role`, or `project/role`)
//   session_wait   — block until another session's turn ends (or time out)
//   server_restart — restart the opencode server and resume this session

const log = (msg: string) => console.error(`[roles] ${msg}`)

const SERVER_BASE = process.env.OPENCODE_SERVER_URL ?? `http://127.0.0.1:${process.env.OPENCODE_PORT ?? "12000"}`

/** Logical project of the calling session: its own role row, else its repo dir. */
function projectOf(reg: Registry, sessionID: string | undefined): string | null {
  if (!sessionID) return null
  const self = reg.roleForSession(sessionID)
  if (self) return self.project
  // Unregistered caller: fall back to the repository it runs in.
  const dir = reg.sessionDirectory(sessionID)
  if (!dir) return null
  return dir.replace(/\/+$/, "").split("/").pop()?.toLowerCase() ?? null
}

/**
 * Resolve `role` / `project/role` to a registry row.
 *
 * A bare name is looked up in the caller's logical project first, then across
 * every project (ambiguous names must be qualified).
 */
function resolveRole(reg: Registry, spec: string, home: string | null): { role?: Role; error?: string } {
  const slash = spec.indexOf("/")
  if (slash > 0) {
    const found = reg.roleByName(spec.slice(0, slash), spec.slice(slash + 1))
    return found ? { role: found } : { error: `no role \`${spec}\`.` }
  }
  if (home) {
    const found = reg.roleByName(home, spec)
    if (found) return { role: found }
  }
  const matches = reg.allRoles().filter((r) => r.role === spec)
  if (matches.length === 1) return { role: matches[0] }
  if (matches.length > 1)
    return { error: `\`${spec}\` exists in several projects (${matches.map((m) => m.project).join(", ")}); use \`project/role\`.` }
  const known = home ? reg.roles(home).map((r) => r.role) : []
  return {
    error: `no role \`${spec}\`${home ? ` in \`${home}\`` : ""}${known.length ? ` (known: ${known.join(", ")})` : ""}. Use role_list(all) to see every project.`,
  }
}

/** Accept a raw session id, `project/role`, or a bare role name. */
function resolveSession(reg: Registry, spec: string, home: string | null): { sessionID?: string; label?: string; error?: string } {
  if (spec.startsWith("ses_")) return { sessionID: spec, label: spec }
  const { role, error } = resolveRole(reg, spec, home)
  if (!role) return { error }
  return { sessionID: role.session_id, label: `${role.project}/${role.role}` }
}

function describe(role: Role, self: string | null): string {
  const marks = [role.role === self ? "self" : null, role.is_leader ? "leader" : null].filter(Boolean).join(",")
  const desc = role.description ? ` — ${role.description}` : ""
  return `${role.role}${marks ? ` [${marks}]` : ""} (session ${role.session_id})${desc}`
}

/**
 * Restart the opencode server without losing the caller's turn.
 *
 * The restart kills this process, so the work is handed to a detached shell
 * that survives it: wait a moment, restart the unit, poll until the API answers,
 * then post a resume prompt back into the calling session.
 */
function scheduleRestart(sessionID: string, resumeText: string): void {
  const password = process.env.OPENCODE_SERVER_PASSWORD ?? ""
  const body = join(tmpdir(), `opencode-resume-${Date.now()}.json`)
  writeFileSync(body, JSON.stringify({ text: resumeText, delivery: "queue" }))
  const script = [
    "sleep 2",
    "systemctl --user restart opencode.service",
    `for i in $(seq 1 60); do sleep 1;`,
    `  code=$(curl -s -o /dev/null -w '%{http_code}' '${SERVER_BASE}/api/session' -u 'opencode:${password}');`,
    `  [ "$code" = "200" ] && break;`,
    "done",
    `curl -s -o /dev/null -X POST '${SERVER_BASE}/api/session/${sessionID}/prompt' -u 'opencode:${password}' -H 'content-type: application/json' -d @'${body}'`,
    `rm -f '${body}'`,
    `rm -f "$0"`,
  ].join("\n")
  const file = join(tmpdir(), `opencode-restart-${Date.now()}.sh`)
  writeFileSync(file, `#!/bin/sh\n${script}\n`)
  // A plain detached child would be killed with this service: systemd's
  // default KillMode=control-group kills every process in the unit's cgroup on
  // restart, so the helper must live in its own transient unit.
  try {
    const child = spawn(
      "systemd-run",
      ["--user", "--collect", "--quiet", `--unit=opencode-restart-${Date.now()}`, "/bin/sh", file],
      { detached: true, stdio: "ignore" },
    )
    child.unref()
  } catch (err) {
    log(`restart spawn failed: ${String(err)}`)
    try {
      unlinkSync(file)
    } catch {}
    throw err
  }
}

export default Plugin.define({
  id: "roles",
  async setup(ctx) {
    let registry: Registry | null = null
    try {
      registry = await openRegistry()
    } catch (err) {
      log(`registry unavailable: ${String(err)}`)
      return
    }
    const reg = registry

    await ctx.tool.transform((editor) => {
      editor.add({
        name: "role_list",
        description:
          "List roles (named sessions). Defaults to the caller's logical project (across its repositories); " +
          "pass `all: true` to list every project. Use it to find the role to hand work to with role_send.",
        input: {
          type: "object",
          properties: {
            project: { type: "string", description: "Logical project to list (default: the caller's)." },
            all: { type: "boolean", description: "List every project instead." },
          },
          additionalProperties: false,
        },
        options: { codemode: false },
        async execute(input: any, context: any) {
          const self = context?.sessionID ? (reg.roleForSession(context.sessionID)?.role ?? null) : null
          if (input?.all === true) {
            const lines = reg.projects().map((p) => {
              const names = reg.roles(p).map((r) => `${r.role}${r.is_leader ? "(leader)" : ""}`).join(", ")
              return `- ${p}: ${names}`
            })
            return { content: lines.length ? `roles by project:\n${lines.join("\n")}` : "role_list: no roles registered." }
          }
          const project = String(input?.project ?? "").trim() || projectOf(reg, context?.sessionID)
          if (!project) return { content: "role_list: cannot resolve this session's project." }
          const roles = reg.roles(project)
          if (!roles.length) return { content: `role_list: no roles registered for \`${project}\`.` }
          return { content: `roles in \`${project}\`:\n${roles.map((r) => `- ${describe(r, self)}`).join("\n")}` }
        },
      })

      editor.add({
        name: "role_send",
        description:
          "Hand a task to another role. The message is delivered to that role's session as a turn " +
          "(fire-and-forget: returns immediately, does not wait for an answer). Accepts `role` or the qualified " +
          "`project/role`; a bare name is looked up in the caller's project first, then across all projects. " +
          "Use session_wait afterwards if you need the answer.",
        input: {
          type: "object",
          properties: {
            role: { type: "string", description: "Target role (`role` or `project/role`)." },
            message: { type: "string", description: "The instruction for that role, as-is." },
          },
          required: ["role", "message"],
          additionalProperties: false,
        },
        options: { codemode: false },
        async execute(input: any, context: any) {
          const spec = String(input?.role ?? "").trim()
          const message = String(input?.message ?? "").trim()
          if (!spec || !message) return { content: "role_send: role and message are required." }
          const home = projectOf(reg, context?.sessionID)
          const { role: target, error } = resolveRole(reg, spec, home)
          if (!target) return { content: `role_send: ${error}` }
          if (target.session_id === context?.sessionID) return { content: "role_send: that is this session." }

          const self = context?.sessionID ? reg.roleForSession(context.sessionID)?.role : null
          const text = `From: ${self ?? "unknown role"} (via role_send)\n\n${message}`
          try {
            await ctx.session.prompt({ sessionID: target.session_id, text, delivery: "queue" })
          } catch (err) {
            return { content: `role_send: delivery failed: ${String(err).slice(0, 200)}` }
          }
          return { content: `role_send: delivered to ${target.project}/${target.role} (session ${target.session_id}).` }
        },
      })

      editor.add({
        name: "session_wait",
        description:
          "Block until another session's current turn ends (its execution finishes), then return. Accepts a " +
          "session id, `project/role`, or a bare role name. Use it after role_send when you need the answer " +
          "before continuing. Returns `timeout` if the turn is still running when the timeout elapses.",
        input: {
          type: "object",
          properties: {
            session: { type: "string", description: "Session id, `project/role`, or role name." },
            timeout: { type: "number", description: "Seconds to wait before giving up (default 300)." },
          },
          required: ["session"],
          additionalProperties: false,
        },
        options: { codemode: false },
        async execute(input: any, context: any) {
          const spec = String(input?.session ?? "").trim()
          if (!spec) return { content: "session_wait: session is required." }
          const home = projectOf(reg, context?.sessionID)
          const { sessionID, label, error } = resolveSession(reg, spec, home)
          if (!sessionID) return { content: `session_wait: ${error}` }

          const seconds = Number(input?.timeout ?? 300)
          const timeoutMs = Number.isFinite(seconds) && seconds > 0 ? seconds * 1000 : 300_000
          let timer: ReturnType<typeof setTimeout> | undefined
          try {
            await Promise.race([
              ctx.session.wait({ sessionID }),
              new Promise((_, reject) => {
                timer = setTimeout(() => reject(new Error("timeout")), timeoutMs)
              }),
            ])
            return { content: `session_wait: ${label} finished its turn.` }
          } catch (err) {
            const message = String(err)
            if (message.includes("timeout")) return { content: `session_wait: timeout after ${seconds}s; ${label} is still running.` }
            return { content: `session_wait: failed: ${message.slice(0, 200)}` }
          } finally {
            if (timer) clearTimeout(timer)
          }
        },
      })

      editor.add({
        name: "server_restart",
        description:
          "Restart the opencode server. The restart would kill this turn, so it is handed to a detached helper " +
          "that restarts the service, waits for the API, then posts `resume` back into THIS session — so the " +
          "session continues by itself. Use it after changing plugin files, which only load on a fresh process.",
        input: {
          type: "object",
          properties: {
            resume: {
              type: "string",
              description: "Prompt to send back into this session after the restart (default: a generic resume note).",
            },
          },
          additionalProperties: false,
        },
        options: { codemode: false },
        async execute(input: any, context: any) {
          const sessionID = context?.sessionID
          if (!sessionID) return { content: "server_restart: no session to resume." }
          const resume =
            String(input?.resume ?? "").trim() ||
            "再開してください。opencode サーバーを再起動しました（プラグインの再読込）。直前の作業の続きを実行してください。"
          try {
            scheduleRestart(sessionID, resume)
          } catch (err) {
            return { content: `server_restart: failed to schedule: ${String(err).slice(0, 200)}` }
          }
          return {
            content: `server_restart: scheduled (restart in ~2s, then a resume prompt into ${sessionID}). This turn will be cut; the session resumes automatically.`,
          }
        },
      })
    })

    return () => {
      reg.close()
    }
  },
})
