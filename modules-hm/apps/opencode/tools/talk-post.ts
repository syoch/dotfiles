import { tool } from "@opencode-ai/plugin"
import { openTalkDb, sendMessageAsUser } from "../talk-ctl.ts"

// Posts a message to the NextCloud Talk conversation this session belongs to.
//
// Two identities are possible, and the session's registry decides which:
//
//   - **user mode**: a session listed in `talk_bind` posts as its own NextCloud
//     *user* app password (read from the registry via talk-ctl.ts), so the reply
//     survives the bot being uninstalled. This used to be an HTTP call to the
//     python receiver on :8790; it is in-process now.
//   - **bot mode**: everything else goes through the bridge on sv01, which holds
//     the bot secret and looks the venue up from the opencode session id.
//
// Why the bridge and not a direct call for bot mode: the public instance URL is
// behind Cloudflare Access, which answers 302 to a sign-in page, so a direct
// call never reaches the Talk API. The bridge runs on sv01 beside Nextcloud and
// can reach it over loopback.
//
// NOTE: this file is imported by the tools.v2.ts plugin (V2 no longer discovers
// .opencode/tools/*.ts), and the tool the model sees is `talk_post_post`.

const CTL_BASE = process.env.TALK_BRIDGE_CTL ?? "http://127.0.0.1:8788"
/** spreed refuses anything longer; 413 comes back otherwise. */
const MAX_MESSAGE_CHARS = 32000

export const post = tool({
  description:
    "Post a message to the NextCloud Talk conversation this session belongs to. " +
    "Use it for the reply you want the human to read. Call it exactly once with " +
    "the final answer; if you have nothing to say, call nothing.",
  args: {
    text: tool.schema.string().describe("The message to post to Talk, as-is."),
  },
  async execute(args, ctx) {
    const message = args.text.trim()
    if (!message) return "talk_post: empty text, nothing posted."
    if (message.length > MAX_MESSAGE_CHARS) {
      return `talk_post: ${message.length} characters exceeds the ${MAX_MESSAGE_CHARS} limit; shorten the message.`
    }

    // User mode first: this session may be bound to a NextCloud user in
    // talk_bind, in which case the bot identity is either gone or unwanted.
    let binding = null
    try {
      const db = await openTalkDb()
      try {
        binding = db.bindingForSession(ctx.sessionID)
      } finally {
        db.close()
      }
    } catch {
      // Registry unreadable (no sqlite, wrong path): fall back to the bridge.
    }

    if (binding) {
      try {
        await sendMessageAsUser(binding, message)
        return "talk_post: posted (as user)."
      } catch (err) {
        return `talk_post: user-mode send failed: ${String(err).slice(0, 300)}`
      }
    }

    const body = JSON.stringify({ session_id: ctx.sessionID, message })
    const res = await fetch(`${CTL_BASE}/ctl/post`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body,
    })

    if (res.status === 200) return "talk_post: posted."
    const detail = (await res.text().catch(() => "")).slice(0, 300)
    if (res.status === 404) {
      return (
        "talk_post: this session is not bound to a Talk venue, so there is nowhere to post. " +
        "Answer normally; the human will see it where you were invoked from."
      )
    }
    return `talk_post: failed (${res.status}) ${detail}`
  },
})
