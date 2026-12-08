// Minimal OpenAI-compatible mock. Serves POST <base>/chat/completions, replaying
// a scripted sequence of assistant turns. Deterministic and offline: this is what
// makes a test that goes "through the model" hermetic.
//
//   MOCK_PORT       port to listen on (default 8787)
//   MOCK_SCENARIO   JSON file: [{ "content"?: string, "tool_calls"?: [...] }]
//                   (default: one plain text reply)
//   MOCK_LOG        append each request body here (for debugging)
//
// Multi-session routing (e.g. parent + background subagent):
//   MOCK_PARENT_SCENARIO / MOCK_CHILD_SCENARIO
//                   JSON files like MOCK_SCENARIO. Sessions are told apart by the
//                   `x-opencode-session` request header; the first session seen is
//                   the parent, every later one is a child. Each role has its own
//                   turn counter. When unset, everything uses MOCK_SCENARIO.
//   A scenario step may carry "sleepMs" to delay its reply (e.g. keep the parent
//   busy while the child finishes).
//   MOCK_LOG lines are prefixed with "<epoch-ms> role=<parent|child|?> sid=<...>"
//   followed by the raw request body on the next line (raw-body lines keep the
//   old format so existing greps still match).
const port = Number(process.env.MOCK_PORT ?? 8787)
const scenarioPath = process.env.MOCK_SCENARIO
const scenario = scenarioPath
  ? (JSON.parse(await Bun.file(scenarioPath).text()) as Array<Record<string, unknown>>)
  : [{ content: "mock reply" }]
const parentScenarioPath = process.env.MOCK_PARENT_SCENARIO
const childScenarioPath = process.env.MOCK_CHILD_SCENARIO
const parentScenario = parentScenarioPath
  ? (JSON.parse(await Bun.file(parentScenarioPath).text()) as Array<Record<string, unknown>>)
  : null
const childScenario = childScenarioPath
  ? (JSON.parse(await Bun.file(childScenarioPath).text()) as Array<Record<string, unknown>>)
  : null
const logPath = process.env.MOCK_LOG

const seenSessions: string[] = []
const turnByRole: Record<string, number> = { parent: 0, child: 0, default: 0 }
let turn = 0
const nextReply = (role: string) => {
  const table = role === "parent" ? parentScenario ?? scenario
    : role === "child" ? childScenario ?? scenario
    : scenario
  const n = turnByRole[role] ?? 0
  turnByRole[role] = n + 1
  // legacy global counter keeps advancing for checks that read it
  turn++
  return table[Math.min(n, table.length - 1)]
}

function sse(reply: Record<string, any>): Response {
  const delta = reply.tool_calls
    ? { role: "assistant", tool_calls: reply.tool_calls.map((tc: any, i: number) => ({ index: i, ...tc })) }
    : { role: "assistant", content: reply.content ?? "" }
  const chunk = (d: unknown, finish: string | null = null) => ({
    id: "chatcmpl-mock",
    object: "chat.completion.chunk",
    created: Math.floor(Date.now() / 1000),
    model: "mock",
    choices: [{ index: 0, delta: d, finish_reason: finish }],
  })
  const body =
    `data: ${JSON.stringify(chunk({ role: "assistant" }))}\n\n` +
    `data: ${JSON.stringify(chunk(delta))}\n\n` +
    `data: ${JSON.stringify(chunk({}, reply.tool_calls ? "tool_calls" : "stop"))}\n\n` +
    `data: [DONE]\n\n`
  return new Response(body, { headers: { "content-type": "text/event-stream" } })
}

Bun.serve({
  port,
  async fetch(req) {
    const tRecv = Date.now()
    const url = new URL(req.url)
    // a probe that does not consume the script (checks wait on this)
    if (url.pathname === "/health") return Response.json({ ok: true })
    if (!url.pathname.endsWith("/chat/completions")) {
      return Response.json({ error: { message: `no route ${url.pathname}` } }, { status: 404 })
    }
    const raw = await req.text()
    let body: any = {}
    try {
      body = JSON.parse(raw)
    } catch {}
    // Auxiliary calls (session titles) must not consume the script: reply with a
    // plain string and leave the scenario untouched.
    const allText = (body?.messages ?? []).map((m: any) => (typeof m?.content === "string" ? m.content : "")).join("\n")
    const isTitle = /title generator|You name conversations|Reply with only the title/i.test(allText)
    // Route parent vs child by the session header opencode sends. The first
    // session seen is the parent; title calls never register a session.
    // NOTE: a background child's own chat/completions request carries the
    // PARENT's x-opencode-session (verified 2026-10-29). The child is told
    // apart by the x-opencode-parent-session-id header it carries instead.
    const sid = req.headers.get("x-opencode-session") ?? ""
    const parentOf = req.headers.get("x-opencode-parent-session-id") ?? ""
    let role = "default"
    if (!isTitle && (sid || parentOf)) {
      if (parentOf) {
        role = "child"
        if (!seenSessions.includes("child:" + parentOf)) seenSessions.push("child:" + parentOf)
      } else {
        if (!seenSessions.includes(sid)) seenSessions.push(sid)
        role = seenSessions[0] === sid ? "parent" : "child"
      }
    }
    if (logPath) {
      // append every request so a check can assert what opencode sent back
      // (e.g. that a scripted tool call actually ran)
      const prev = (await Bun.file(logPath).exists()) ? await Bun.file(logPath).text() : ""
      const hdr: Record<string, string> = {}
      req.headers.forEach((v, k) => { if (k.startsWith("x-opencode-")) hdr[k] = v })
      await Bun.write(logPath,
        prev + `${Date.now()} role=${role} sid=${sid.slice(0, 24)} ` +
        `model=${body.model ?? "?"} hdrs=${JSON.stringify(hdr)}\n${raw}\n`)
    }
    if (isTitle) {
      const reply = { content: "mock title" }
      return body.stream ? sse(reply) : chat(reply, body.model)
    }
    const reply = nextReply(role)
    if (reply.sleepMs) await Bun.sleep(Number(reply.sleepMs))
    if (logPath) {
      const prev = (await Bun.file(logPath).exists()) ? await Bun.file(logPath).text() : ""
      await Bun.write(logPath, prev + `${Date.now()} respond role=${role} sleep=${reply.sleepMs ?? 0} kind=${reply.tool_calls ? "tool" : "text"}\n`)
    }
    if (body.stream) return sse(reply)
    return chat(reply, body.model)
  },
})

function chat(reply: Record<string, any>, model: unknown): Response {
  return Response.json({
    id: "chatcmpl-mock",
    object: "chat.completion",
    created: Math.floor(Date.now() / 1000),
    model: model ?? "mock",
    choices: [
      {
        index: 0,
        message: {
          role: "assistant",
          content: reply.content ?? null,
          ...(reply.tool_calls ? { tool_calls: reply.tool_calls } : {}),
        },
        finish_reason: reply.tool_calls ? "tool_calls" : "stop",
      },
    ],
    usage: { prompt_tokens: 1, completion_tokens: 1, total_tokens: 2 },
  })
}
console.log(`mock-llm listening on http://127.0.0.1:${port} (${scenario.length} scripted turns)`)
