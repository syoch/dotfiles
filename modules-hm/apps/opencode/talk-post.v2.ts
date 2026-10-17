import { Plugin } from "@opencode/plugin"

// The Talk side of the venue bridge, on the outbound half (OpenCode V2 plugin API).
//
// The bridge on sv01 stays the single registry: it holds the webhook secret for
// inbound HMAC verification, and the plugin asks it (GET /ctl/route) which
// venue a given opencode session speaks for. Nothing is duplicated here.
//
// Why session.idle rather than the bridge posting the reply: the bridge had to
// guess when a turn ended -- `idle`, then a text-stability timer, then a
// "newer turn appeared" signal -- and every version of that guess was wrong
// somewhere (posts commentary mid-tool, or holds a finished reply for minutes
// when a session sits in `retry`). `session.idle` is the edge-triggered signal
// the server already emits, so the question disappears.
//
// V2 port (see https://opencode.ai/docs/build/plugins/migrate-v1):
//   chat.message                        -> ctx.session.hook("prompt")
//   experimental.chat.system.transform  -> ctx.session.hook("context")
//   tool.execute.after                  -> ctx.tool.hook("execute.after")
//   event (session.idle)                -> ctx.event.subscribe()

/** Per opencode session: the turn in flight, and whether it already posted. */
type TurnState = { messageID: string; posted: boolean; nudged: boolean; fromTalk: boolean }
const turns = new Map<string, TurnState>()

/**
 * The name the model sees. In V1, a named export in tools/ became
 * `<file>_<export>` (so tools/talk-post.ts exporting `post` was
 * `talk-post_post`). V2 registers tools through plugins/tools.v2.ts and
 * sanitizes unsupported characters in a tool name to `_`, so the model sees
 * `talk_post_post`. Keep in sync with the registration in tools.v2.ts.
 */
const TALK_POST_TOOL = "talk_post_post"

/**
 * The delegation tool (registered in tools.v2.ts). It also speaks in the
 * conversation -- it posts the message it hands off -- so a turn that delegates
 * has "said something" and must not be nudged afterwards.
 */
const DELEGATE_TOOL = "talk_delegate"

/**
 * Tools whose execution counts as "this turn said something", matched by
 * suffix so a namespace/Code-Mode prefix does not hide them.
 */
const POSTING_TOOLS = [TALK_POST_TOOL, DELEGATE_TOOL]

// Guards the pairing with the registration in tools.v2.ts (name
// "talk_post_post"). If either side is renamed, every reply silently stops
// being treated as posted and the nudge fires on every turn.
if (TALK_POST_TOOL !== "talk_post_post") {
  throw new Error(
    `talk-post tool name drift: expected "talk_post_post" (registration in tools.v2.ts), got ${TALK_POST_TOOL}`,
  )
}

/**
 * Sentinel that identifies the nudge prompt.
 *
 * Without it the nudge's own turn resets `nudged` and the bridge nudges itself
 * forever: nudge -> idle -> nudge -> idle, which is exactly what a probe session
 * ended up doing. Checking the prompt text closes the loop without needing to
 * know the id of the nudge message.
 */
const NUDGE_MARKER = "[talk-bridge-nudge]"

const NUDGE =
  `${NUDGE_MARKER} System: 話すことがあれば talk_post_post ツールを実行してください。` +
  "なければ何もしなくてよいです"

/**
 * Prefix talk-poll.py puts on every prompt it delivers for a Talk message.
 *
 * It is the one signal that separates a turn which answers into Talk from a
 * turn typed locally into the same session, and it implies the session has a
 * venue at all (the receiver only delivers to talk_bind rows). Gating the
 * nudge on it stops the "nothing to say" churn in sessions that can never
 * post. Keep in sync with TALK_MSG_MARKER in talk-poll.py.
 */
const TALK_MSG_MARKER = "[talk-msg]"

const CTL_BASE = process.env.TALK_BRIDGE_CTL ?? "http://127.0.0.1:8788"

/**
 * V2 turn-completion events (the V1 `session.idle` replacement). A turn that
 * ends in any of these outcomes is done and may need the nudge.
 */
const TERMINAL_EXECUTION_EVENTS = new Set([
  "session.execution.succeeded",
  "session.execution.failed",
  "session.execution.interrupted",
])

type Route = { bound: boolean; token?: string; role?: string }

/**
 * Which venue this opencode session speaks for. Read-only: the bridge owns the
 * registry and the bot secret, and the nudge turn below needs only the names to
 * put in the briefing.
 */
async function resolveRoute(opencodeSessionId: string): Promise<Route> {
  // Never throw: V2 fails the whole Session drain when a hook throws (observed
  // as "Failed to drain Session" for every turn while the sv01 tunnel was
  // down), so an unreachable bridge must degrade to "not bound", not an error.
  // The timeout also keeps a hung bridge from stalling every model request.
  try {
    const res = await fetch(`${CTL_BASE}/ctl/route?session_id=${encodeURIComponent(opencodeSessionId)}`, {
      signal: AbortSignal.timeout(3000),
    })
    if (!res.ok) return { bound: false }
    return (await res.json()) as Route
  } catch {
    return { bound: false }
  }
}

/**
 * V2 hooks run on every request/turn, but the briefing block must be idempotent:
 * if a previous request already carried it, replace that entry in place instead
 * of appending a second copy. Entries in `event.system` are Part-like objects
 * ({ type: "text", text }), not plain strings.
 */
function systemMatches(entry: unknown, marker: string): boolean {
  const text =
    typeof entry === "string"
      ? entry
      : entry && typeof entry === "object" && typeof (entry as { text?: unknown }).text === "string"
        ? (entry as { text: string }).text
        : undefined
  return typeof text === "string" && text.includes(marker)
}

export default Plugin.define({
  id: "talk-post",
  async setup(ctx) {
    const controller = new AbortController()

    // Turn admission. V2's prompt hook gives the authoritative sessionID and
    // messageID directly (in V1 `input.messageID` arrived undefined and the id
    // had to be reconstructed from the user message via parentID).
    await ctx.session.hook("prompt", (event) => {
      const text = (event.prompt?.text ?? "")
      const isNudge = text.includes(NUDGE_MARKER)
      const fromTalk = text.includes(TALK_MSG_MARKER)
      turns.set(event.sessionID, {
        messageID: event.messageID,
        posted: false,
        nudged: isNudge,
        fromTalk,
      })
    })

    // Venue briefing. Runs on every agent-loop request (tool-driven
    // continuations included), so a compacted session still gets the briefing:
    // nothing here depends on conversation history.
    await ctx.session.hook("context", async (event) => {
      // A hook that throws fails the whole turn in V2, and the briefing is
      // optional: swallow unexpected errors rather than break the session.
      try {
        const route = await resolveRoute(event.sessionID)
        if (!route.bound || !route.token || !route.role) return
        const block = [
          `You are the \`${route.role}\` role agent for the NextCloud Talk conversation \`${route.token}\`.`,
          "",
          "Rules:",
          "- You are a PEER of the human in this conversation, not an approver.",
          "- Speak only when the topic concerns your role; otherwise stay silent.",
          "- Keep messages short, like an ordinary chat message.",
          "",
          "Speaking and delegation:",
          "- `talk_post_post`: post your final answer to the human. Call it once, then stop.",
          "- `talk_delegate`: hand a task to another role. It posts the message AND delivers it to that role, which answers you back. Call `talk_roles` first to see who exists.",
          "- If you have nothing to say, call nothing; silence is a valid answer.",
          "",
          "Venue control:",
          // A role agent was observed hunting 8787/9101/10002 for this and giving
          // up, because the bridge is only reachable at the forwarded port. Spell
          // the base URL, the token and the role out so binding never needs a guess.
          `- The bridge control API is at ${CTL_BASE} (env: TALK_BRIDGE_CTL).`,
          `- This venue token is \`${route.token}\`; your role is \`${route.role}\`.`,
          "- Read the `nextcloud-talk-venue` skill for the exact payloads.",
        ].join("\n")
        // Match on the token, not a `[role]` marker: the marker was read as the
        // sender and is gone.
        const marker = `NextCloud Talk conversation \`${route.token}\``
        const part = { type: "text", text: block } as { type: string; text: string }
        // Replace the previous briefing entry in place (keeps its position);
        // only append when no previous entry exists.
        let replaced = false
        for (let i = 0; i < event.system.length; i++) {
          if (systemMatches(event.system[i], marker)) {
            event.system[i] = part
            replaced = true
            break
          }
        }
        if (!replaced) event.system.push(part)
      } catch (err) {
        console.error(`[talk-post] briefing skipped for ${event.sessionID}: ${String(err)}`)
      }
    })

    // "Did this turn post?" must come from the tool hook, not from message
    // shape: every assistant reply carries the prompt id as its parent, so a
    // parent match says nothing about whether the tool ran.
    //
    // V2 advertises plugin tools through Code Mode as `tools.<name>`, and the
    // id in `event.tool` can carry that prefix/namespace, so match by suffix
    // rather than equality (see anomalyco/opencode#50312).
    await ctx.tool.hook("execute.after", (event) => {
      const name = event.tool ?? ""
      if (!POSTING_TOOLS.some((t) => name === t || name.endsWith(`.${t}`) || name.endsWith(`_${t}`))) return
      const state = turns.get(event.sessionID)
      if (state) state.posted = true
    })

    // Turn end -> maybe-nudge. V2 dropped the V1 `session.idle` event; a turn's
    // edge-triggered completion is now the terminal `session.execution.*` event
    // (verified against 2.0.32: session.execution.started / .succeeded / .failed,
    // with the session id at `data.sessionID`).
    void (async () => {
      for await (const raw of ctx.event.subscribe({ signal: controller.signal })) {
        const e = raw as {
          type?: string
          properties?: { sessionID?: string }
          sessionID?: string
          data?: { sessionID?: string }
        }
        if (!e?.type || !TERMINAL_EXECUTION_EVENTS.has(e.type)) continue
        const sessionID = e.data?.sessionID ?? e.properties?.sessionID ?? e.sessionID
        if (!sessionID) continue
        const state = turns.get(sessionID)
        turns.delete(sessionID)
        if (!state) continue

        // A nudge's own turn: its outcome is the feedback that says whether the
        // nudge earns its keep (it caught a forgotten reply) or was noise.
        if (state.nudged) {
          console.error(`[talk-post] nudge ${state.posted ? "accepted" : "declined"} session=${sessionID}`)
          continue
        }

        // Only a turn a Talk message started is expected to answer in Talk.
        // Local turns and sessions with no venue can never post, so nudging
        // them only produces "nothing to say" churn.
        if (state.posted || !state.fromTalk) continue

        // The turn ended without posting. Ask once whether the agent meant to
        // say something. If it declines, that is the answer: nothing is posted.
        state.nudged = true
        turns.set(sessionID, state)
        await ctx.session
          .prompt({ sessionID, text: NUDGE })
          .catch((err: unknown) => {
            console.error(`[talk-post] nudge failed for ${sessionID}: ${String(err)}`)
          })
      }
    })().catch((err: unknown) => {
      console.error(`[talk-post] event subscription stopped: ${String(err)}`)
    })

    return () => controller.abort()
  },
})
