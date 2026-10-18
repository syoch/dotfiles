// A tiny deterministic HTTP service for venue checks: no network, no state, no
// real product. It exists so `net=venue` (name-based DNS to a service that
// several checks share) can be tested and used without dragging in NextCloud.
//
//   PORT  port to listen on (default 8080)
const port = Number(process.env.PORT ?? 8080)

Bun.serve({
  port,
  fetch(req) {
    const url = new URL(req.url)
    if (url.pathname === "/health") return Response.json({ ok: true })
    if (url.pathname === "/catalog") {
      return Response.json({
        models: [
          { model_id: "stub-1", name: "Stub One", provider_id: "stub", variants: [] },
          { model_id: "stub-2", name: "Stub Two", provider_id: "stub", variants: [] },
        ],
        synced_at: 0,
      })
    }
    return Response.json({ error: `no route ${url.pathname}` }, { status: 404 })
  },
})
console.log(`venue stub listening on http://0.0.0.0:${port}`)
