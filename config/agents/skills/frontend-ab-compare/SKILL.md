---
name: frontend-ab-compare
description: Use when comparing a rebuilt frontend against the original server: run both side by side, probe with Playwright over CDP, and diff DOM state, console/page errors, and failed requests.
---

# frontend-ab-compare

リビルドしたフロントエンドを元サーバと比較し、差分を機械的に潰す。


## 旧サーバと新サーバを並べて差分を取る

### When to use
Use when you rebuilt or modified a frontend/server and must confirm functional parity with the original, or when you need to compare two server modes (local mock backend vs remote proxy backend) for identical browser-visible behavior. The goal is to catch JS pageerrors, console errors, and failed network requests that only appear under real Chromium.

### Setup: run both servers side by side
Start each variant as a background shell (`shell` with background=true), one per variant:
- Rebuilt/local: `nix develop -c bash -c 'cd server && ROOT_DIR=../client/dist PORT=8082 node index.js'`
- Original: `nix develop -c bash -c 'cd server && node index.js'`
- Proxy mode: `BACKEND=proxy ROOT_DIR=../client/dist PORT=8084 node index.js`
Give each a distinct name and port. `sleep 4` before probing.

### Browser: attach to the shared chromium-cdp service
Do NOT launch Chromium. Attach once per script run:
```python
from playwright.sync_api import sync_playwright

with sync_playwright() as p:
    browser = p.chromium.connect_over_cdp("http://localhost:9222")
    context = browser.new_context()
    page = context.new_page()
    ...
    context.close()  # never browser.close() — it kills the shared service
```
Confirm the service first: `systemctl --user is-active chromium-cdp.service`. Headed switch if you need to watch it: `systemctl --user set-environment CHROMIUM_HEADED=1 && systemctl --user restart chromium-cdp` (back: `...CHROMIUM_HEADED=0...`). No LD_LIBRARY_PATH / CHROMIUM_PATH / executable_path needed in CDP mode.

### Script the probes (reusable pattern)
Write standalone Playwright scripts under /tmp/opencode/ that attach three listeners before navigation:
```python
ce, pe, rf = [], [], []
page.on("console", lambda m: ce.append(m.text) if m.type=="error" else None)
page.on("pageerror", lambda e: pe.append(str(e)))
page.on("requestfailed", lambda r: rf.append((r.url, r.failure)))
```
- Route probe: `goto` each route with `wait_until="networkidle", timeout=60000`, wait 1-2s, record status.
- Interaction probe: click first `a[href^='/video/']`, goto `/images`, fill a search `input` then `press("Enter")`, hit a nonexistent 404 route.
- Print `json.dumps(..., default=str)` for stable parsing.

### Verify
- Run the same script against BOTH servers (different BASE_URL) and diff console_errors, pageerrors, requestfailed hosts (use `Counter(u.split("/")[2]...)` to aggregate failed hosts).
- Kill each background shell (its PID) after each run.

### Pitfalls
- Keep each browser session fresh; stale listeners accumulate across routes.
- `wait_until="networkidle"` can hang on long-poll pages — cap with timeout.
- Aggregate failed hosts before printing, or output is noisy.
- Kill background tasks when done (`ss -tlnp | grep -E ':(PORT)'` to confirm none listening).
- Python venv with playwright: `/tmp/opencode/pw-venv/bin/python`; recreate via `nix shell nixpkgs#python3 -c 'python3 -m venv <dir> && <dir>/bin/pip install playwright'`.

## 描画 DOM が同一であることを証明する

### When to use
Use when you rebuilt/rewrote a frontend (React/SSR clone) and must prove its DOM matches the original server per route. Distinct from the sibling skill `nginx-mock-ab-diff` (which diffs console errors / requestfailed): this one asserts **structural DOM equality** via `page.evaluate` returning a serializable info dict, compared with `json.dumps(sort_keys=True)`. Works for any clone-parity task.

### Procedure

1. **Run both servers side by side** (see the A/B skill for the background shell + `nix develop` + PORT/ROOT_DIR pattern). Original on port A (e.g. 8090), rebuilt on port B (8091). `sleep 4`, curl both.
2. **Browser**: attach to the shared chromium-cdp service — `browser = p.chromium.connect_over_cdp("http://localhost:9222")`, fresh `context`/`page` per route, `context.close()` at end (NEVER `browser.close()`; it kills the shared systemd service). Check service first: `systemctl --user is-active chromium-cdp.service`.
3. **Enumerate real route slugs from the homepage** instead of hardcoding: evaluate `[...new Set(Array.from(document.querySelectorAll('a[href^="/video/"]')).map(a=>a.getAttribute('href')))]` (and `/image/`) on the rebuilt server, then probe `["/", "/videos", "/images", "/login", ...] + videoSlugs + imageSlugs`.
4. **Probe function** (one fresh context per route, desktop UA, dark scheme):
   - Attach `console` (type=="error") and `pageerror` listeners.
   - `page.goto(url+route, wait_until="networkidle", timeout=45000)`, `page.wait_for_timeout(1200)`, then `page.reload(networkidle)` + `wait_for_timeout(2500)` — reload catches client-render/hydration differences.
   - `page.evaluate("""() => {...}""")` returning counts + selective classNames: `document.querySelector('.menu').className`, `querySelectorAll('.videoTeaser,.imageTeaser').length`, sidebar item counts (`.likesList__item`, `.moreFromUser__item`, `.moreLikeThis__item`), `body.className`, computed `body` backgroundColor, h1 text, not-found marker classes.
   - Also attach a `response` listener collecting `(status, url)` for `status>=400`.
5. **Compare**: `same = json.dumps(o, sort_keys=True) == json.dumps(r, sort_keys=True)` for orig vs rebuilt; print `DOM=SAME|DIFF` plus the two payloads when different, and the rebuilt console/page errors.
6. **Fix, rebuild, loop**: edit source/mock (`server/lib/file.js` placeholders, JSX), rebuild `client/dist`, restart the rebuilt task, rerun — until all routes `DOM=SAME` with no 4xx responses on rebuilt.
7. **Regression**: re-run the project's route-probe / no-cors / e2e scripts against the rebuilt port with `BASE_URL=http://127.0.0.1:8091`, then kill tasks and confirm ports free (`ss -tlnp | grep -E '8090|8091'`).

### Environment
Python venv with playwright: `/tmp/opencode/pw-venv/bin/python` (recreate via `nix shell nixpkgs#python3 -c 'python3 -m venv <dir> && <dir>/bin/pip install playwright'`). CDP mode needs no CHROMIUM_PATH / LD_LIBRARY_PATH / launch args. Scripts live in `/tmp/opencode/`.

### Pitfalls
- Vary fields by route — always keep the evaluated schema identical between both servers or the count itself diverges.
- `networkidle` can hang; cap timeout. Use `page.wait_for_timeout`, never `time.sleep`.
- Restart servers after source/mock edits, or you diff stale output.
- Failures often show as 404 on rebuilt only (e.g. missing `/_files/image/large/...` placeholder route); fix the mock, not the component.
- Compare the *set* of each homepage's hrefs too — this catches wrong asset classes (e.g. image links leaking `/video/` slugs).