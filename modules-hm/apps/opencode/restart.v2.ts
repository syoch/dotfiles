import { Plugin } from "@opencode/plugin"
import { spawn } from "node:child_process"
import { writeFileSync, unlinkSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"

// Server restart with automatic resume. Restarting is needed after changing
// plugin files, which only load on a fresh process.

const log = (msg: string) => console.error(`[restart] ${msg}`)

const SERVER_BASE = process.env.OPENCODE_SERVER_URL ?? `http://127.0.0.1:${process.env.OPENCODE_PORT ?? "12000"}`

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
  id: "restart",
  async setup(ctx) {
    await ctx.tool.transform((editor) => {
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
  },
})
