// Minimal OpenAI-compatible mock. Serves POST <base>/chat/completions, replaying
// a scripted sequence of assistant turns. Deterministic and offline: this is what
// makes a test that goes "through the model" hermetic.
//
//   MOCK_PORT       port to listen on (default 8787)
//   MOCK_SCENARIO   JSON file: [{ "content"?: string, "tool_calls"?: [...] }]
//                   (default: one plain text reply)
//   MOCK_LOG        append each request body here (for debugging)
const port = Number(process.env.MOCK_PORT ?? 8787)
const scenarioPath = process.env.MOCK_SCENARIO
const scenario = scenarioPath
  ? (JSON.parse(await Bun.file(scenarioPath).text()) as Array<Record<string, unknown>>)
  : [{ content: "mock reply" }]
const logPath = process.env.MOCK_LOG

let turn = 0
const nextReply = () => scenario[Math.min(turn++, scenario.length - 1)]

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
    const url = new URL(req.url)
    // a probe that does not consume the script (checks wait on this)
    if (url.pathname === "/health") return Response.json({ ok: true })
    if (!url.pathname.endsWith("/chat/completions")) {
      return Response.json({ error: { message: `no route ${url.pathname}` } }, { status: 404 })
    }
    const raw = await req.text()
    if (logPath) {
      // append every request so a check can assert what opencode sent back
      // (e.g. that a scripted tool call actually ran)
      const prev = (await Bun.file(logPath).exists()) ? await Bun.file(logPath).text() : ""
      await Bun.write(logPath, prev + raw + "\n")
    }
    let body: any = {}
    try {
      body = JSON.parse(raw)
    } catch {}
    // Auxiliary calls (session titles) must not consume the script: reply with a
    // plain string and leave the scenario untouched.
    const first = body?.messages?.[0]?.content
    if (typeof first === "string" && /title generator/i.test(first)) {
      const reply = { content: "mock title" }
      return body.stream ? sse(reply) : chat(reply, body.model)
    }
    const reply = nextReply()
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
