import { Plugin } from "@opencode/plugin"
import {
  CLOUD,
  DB_PATH,
  fetchNewMessages,
  openTalkDb,
  ownId,
  type Binding,
  type TalkDb,
  type TalkMessage,
} from "./talk-ctl.ts"

// The inbound half of the NextCloud Talk bridge, as an OpenCode V2 plugin.
//
// Users get no webhook (only bots do), so the receiver long-polls the spreed
// chat endpoint as each bound NextCloud user and feeds what the humans wrote
// into the matching opencode session. This replaces the python `talk-poll.py`
// service: the loop, the routing rules, the delivery and the cursor all live in
// the opencode process now, so there is no HTTP API contract to keep in sync.
//
// Differences from the python receiver:
//   - delivery is `ctx.session.prompt({ delivery: "queue" })` in-process, not
//     POST /api/session/{id}/prompt with basic auth (no directory lookup, no
//     auth, no V2 path coupling)
//   - `talk_bind` is read/written directly (see talk-ctl.ts) instead of through
//     the receiver's own HTTP endpoint
//
// Per-row state (the cursor) stays in `talk_bind`, so a restart resumes exactly
// where it left off instead of replaying history.

const POLL_TIMEOUT = 20
const ROLE_INDEX_TTL_MS = 300_000
const SUPERVISE_INTERVAL_MS = 10_000

// Prefix for prompts injected on a Talk message's behalf. talk-post.v2.ts
// matches on it to decide whether a turn answers into Talk. Keep in sync with
// TALK_MSG_MARKER there.
const TALK_MSG_MARKER = "[talk-msg]"

const log = (msg: string) => console.error(`[talk-poll] ${msg}`)

/** Turn spreed's raw message template into readable text. */
function render(msg: TalkMessage): string {
  let text = msg.message ?? ""
  for (const [key, param] of Object.entries(msg.messageParameters ?? {})) {
    if (!param || typeof param !== "object") continue
    const token = `{${key}}`
    if (!text.includes(token)) continue
    const entry = param as { name?: string; id?: string }
    const name = entry.name ?? entry.id ?? ""
    text = text.replaceAll(token, key.startsWith("mention") ? `@${name}` : name)
  }
  return text.split(/\s+/).filter(Boolean).join(" ")
}

function mentionsSelf(msg: TalkMessage, myUid: string): boolean {
  for (const param of Object.values(msg.messageParameters ?? {})) {
    if (!param || typeof param !== "object") continue
    const entry = param as { id?: string; "mention-id"?: string }
    if (entry.id === myUid || entry["mention-id"] === myUid) return true
  }
  return false
}

/**
 * Who may speak to whom. A role's message only reaches another role when it
 * mentions it (bot-to-bot delivery does not exist in Talk); the leader and
 * mentioned humans reach everyone. Mirrors `should_deliver` in talk-poll.py.
 */
function shouldDeliver(
  msg: TalkMessage,
  me: string,
  myUid: string,
  isLeader: boolean,
  roles: Record<string, string>,
): { ok: boolean; why?: string } {
  const actor = String(msg.actorId ?? "")
  if (actor === String(me)) return { ok: false, why: "own message" }
  if (msg.systemMessage) return { ok: false, why: "system notice" }
  const mentioned = mentionsSelf(msg, myUid)
  if (actor in roles) {
    if (!mentioned) return { ok: false, why: `role ${roles[actor]} without mention` }
    return { ok: true }
  }
  if (isLeader || mentioned) return { ok: true }
  return { ok: false, why: "human message, not addressed to me" }
}

function sleep(ms: number, signal: AbortSignal): Promise<void> {
  return new Promise((resolve) => {
    const timer = setTimeout(resolve, ms)
    signal.addEventListener(
      "abort",
      () => {
        clearTimeout(timer)
        resolve()
      },
      { once: true },
    )
  })
}

export default Plugin.define({
  id: "talk-poll",
  async setup(ctx) {
    // opencode instantiates a *global* plugin once per location, so without a
    // claim every location would start its own poller and messages would be
    // delivered once per location. All instances share the process, so a
    // globalThis claim elects exactly one; the cleanup releases it.
    const g = globalThis as Record<string, unknown>
    if (g.__talkPollController) return
    const controller = new AbortController()
    g.__talkPollController = controller

    let db: TalkDb
    try {
      db = await openTalkDb()
    } catch (err) {
      delete g.__talkPollController
      log(`cannot open ${DB_PATH}: ${String(err)}`)
      return
    }

    const pollers = new Map<string, AbortController>()
    const roleCache: { at: number; value: Record<string, string> } = { at: 0, value: {} }

    const roleIndex = async (signal: AbortSignal): Promise<Record<string, string>> => {
      const now = Date.now()
      if (now - roleCache.at < ROLE_INDEX_TTL_MS) return roleCache.value
      const out: Record<string, string> = {}
      for (const row of db.bindings()) {
        try {
          out[String(await ownId(row.uid, row.secret, signal))] = row.uid
        } catch (err) {
          log(`role_index: cannot resolve ${row.uid}: ${String(err)}`)
        }
      }
      roleCache.value = out
      roleCache.at = now
      return out
    }

    const deliver = async (sessionId: string, author: string, text: string) => {
      await ctx.session.prompt({ sessionID: sessionId, text: `${TALK_MSG_MARKER} ${text}`, delivery: "queue" })
      log(`delivered ${author} -> ${sessionId}: ${JSON.stringify(text.slice(0, 60))}`)
    }

    const pollOnce = async (row: Binding, roles: Record<string, string>, signal: AbortSignal): Promise<number> => {
      const me = await ownId(row.uid, row.secret, signal)
      const { messages, cursor } = await fetchNewMessages(
        row.talk_token,
        row.uid,
        row.secret,
        row.last_message_id,
        POLL_TIMEOUT,
        signal,
      )
      let acted = 0
      for (const msg of messages) {
        const verdict = shouldDeliver(msg, me, row.uid, Boolean(row.is_leader), roles)
        if (!verdict.ok) {
          log(`${row.uid}: skip ${verdict.why}`)
          continue
        }
        const body = render(msg)
        if (!body) continue
        const author = msg.actorDisplayName ?? `actor${msg.actorId ?? "?"}`
        await deliver(row.session_id, author, body)
        acted += 1
      }
      if (cursor) db.saveCursor(row.session_id, cursor)
      if (acted) log(`${row.uid}: ${acted} message(s) processed`)
      return acted
    }

    /** Poll one binding forever, isolating its failures from the others. */
    const runPoller = async (sessionId: string, signal: AbortSignal) => {
      let delay = 1_000
      while (!signal.aborted) {
        try {
          const roles = await roleIndex(signal)
          const current = db.bindingForSession(sessionId)
          if (!current) {
            log(`${sessionId}: talk_bind row vanished; stopping this poller`)
            return
          }
          // Re-read the cursor each pass: another process may have moved it.
          await pollOnce(current, roles, signal)
          delay = 1_000
        } catch (err) {
          const message = String(err)
          if (/\b(401|403)\b/.test(message)) {
            log(`${sessionId}: AUTH FAILED; retry in 60s`)
            delay = 60_000
          } else {
            log(`${sessionId}: ${message}; retry in ${Math.round(delay / 1000)}s`)
            delay = Math.min(delay * 2, 60_000)
          }
        }
        await sleep(delay, signal)
      }
    }

    const supervise = async () => {
      while (!controller.signal.aborted) {
        try {
          const live = new Set<string>()
          for (const row of db.bindings()) {
            live.add(row.session_id)
            if (pollers.has(row.session_id)) continue
            const poller = new AbortController()
            controller.signal.addEventListener("abort", () => poller.abort(), { once: true })
            pollers.set(row.session_id, poller)
            log(`polling ${row.uid} -> ${row.session_id}`)
            void runPoller(row.session_id, poller.signal).finally(() => pollers.delete(row.session_id))
          }
          for (const [sessionId, poller] of pollers) {
            if (live.has(sessionId)) continue
            poller.abort()
            pollers.delete(sessionId)
          }
        } catch (err) {
          log(`supervise: ${String(err)}`)
        }
        await sleep(SUPERVISE_INTERVAL_MS, controller.signal)
      }
    }

    log(`started (db=${DB_PATH}, cloud=${CLOUD})`)
    void supervise()

    return () => {
      controller.abort()
      for (const poller of pollers.values()) poller.abort()
      pollers.clear()
      db.close()
      delete g.__talkPollController
    }
  },
})
