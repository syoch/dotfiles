## TL;DR
OpenChamber (:12002) connects to the standalone OpenCode server (:12000) in external-server mode via OPENCODE_HOST=http://127.0.0.1:12000 + OPENCODE_SKIP_START=true (+ After/Wants=opencode.service), so both UIs share one OpenCode process, SSE stream, and config. Commit 80b1d89 wired this in components/vm/agent-vm.nix and modules-hm/apps/opencode/default.nix.

## Why
Previously OpenChamber spawned a second bundled OpenCode child on a random loopback port with OPENCODE_CONFIG=.../opencode.managed.json (different plugins/permissions/skills) while both processes used the same ~/.local/share/opencode/opencode.db; live events and injected tools diverged between UIs. External mode removes the second process entirely.

## Trade-offs and constraints
- Auth: OpenChamber forwards OPENCODE_SERVER_PASSWORD as Authorization: Basic opencode:<password> to :12000; OPENCHAMBER_UI_PASSWORD protects the UI.
- OpenChamber's injected openchamber agent tool, permission hook, session-title hook, agent-shell-env, and managed system-prompt optimizer are not available in external-server mode (upstream README).
- Minimum external OpenCode version is 2.2.4; 2.4.6 and 2.6.7 pass.
- NixOS agent VMs have a read-only /etc, so systemd drop-ins cannot be used for live tests; verify with an isolated OpenChamber instance on a free port using OPENCHAMBER_DATA_DIR=<tmpdir> and the two external-server env vars, leaving :12002 and the DB untouched.
