## TL;DR
OpenChamber (:12002) runs in **fully managed mode**: it spawns and manages exactly one OpenCode child on its own loopback port. There is no standalone `opencode.service`, no `OPENCODE_PORT=12000` pin, and no external-server env (`OPENCODE_HOST` / `OPENCODE_SKIP_START`). `components/vm/agent-vm.nix` and `hm-module.opencode.openchamber` carry this configuration; `80b1d89` (external-server mode) was reverted.

## Why
Running a standalone `opencode.service` on :12000 alongside OpenChamber's bundled child caused state divergence: two OpenCode processes shared `~/.local/share/opencode/opencode.db` but had different plugins, permissions, and SSE streams. An external-server bridge removed the second process but also disabled OpenChamber's managed-mode features and required local clients to use Basic auth on :12000. Fully managed mode leaves a single process owned by OpenChamber and one auth scheme (`POST /auth/session` → session cookie on :12002).

## Trade-offs and constraints
- Auth: `OPENCHAMBER_UI_PASSWORD` protects :12002; `OPENCODE_SERVER_PASSWORD` is pinned for the managed child's API. Local API clients (`.agents/checks/plugin-load/run`, `token-report-api`, Code Mode examples) use `POST /auth/session` with a cookie jar, not Basic auth.
- Managed mode intentionally disables `-opencode.tool.codemode-agents` (`agent()`/`llm()` is an unapproved fan-out path beside `openchamber_workflow`) and the headless built-in browser (Playwright MCP covers browser automation). OpenChamber's injected `openchamber` agent tool, permission hook, session-title hook, agent-shell-env, and managed system-prompt optimizer are active.
- Verify with `POST /auth/session` then `GET /api/opencode/compatibility` → `{"state":"compatible","installation":"bundled",…}` and `/api/info` (single child pid, loopback URL on a random port); no :12000 listener, `opencode.service` absent.
