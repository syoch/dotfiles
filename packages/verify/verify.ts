#!/usr/bin/env bun
/**
 * verify — run repository checks and record what happened.
 *
 * Checks live at `<root>/.agents/checks/<name>/run` (executable, any language):
 *   exit 0  = pass
 *   exit 77 = skip   (precondition not met; GNU Automake convention)
 *   other   = fail   (exit 75 under an `exclusive` lock means "locked", reported as skip)
 * A check may write `{ "message": string, "evidence": object }` as JSON to the
 * path given as $1 / $CHECK_RESULT; the exit code stays authoritative.
 *
 * Optional files next to `run`:
 *   tags     whitespace-separated (`slow` = skipped unless --all, `exclusive` = flock)
 *   timeout  seconds (default 120)
 *
 * Everything is kept in one SQLite database at
 * $XDG_DATA_HOME/opencode/verify/verify.db — runs, their full logs, and (later)
 * fixture resources — so `verify gc` is a single cascade. Nothing is written
 * into the checked-out repository, and no log files are left behind.
 *
 * verify does not search: `verify log <name>` cats a log and `verify export`
 * writes logs+records to files, so `rg`/`less` do the analysing.
 */
import { Database } from "bun:sqlite";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, unlinkSync, writeFileSync } from "node:fs";
import { basename, join, resolve } from "node:path";
import { homedir, tmpdir } from "node:os";

const XDG_DATA = process.env.XDG_DATA_HOME ?? join(homedir(), ".local/share");
const STATE = join(XDG_DATA, "opencode", "verify");
const RUNNER_VERSION = "3";
const DEFAULT_TIMEOUT = 120;

// Pinned by digest. Only registry-pullable images may appear in a check's path:
// a `docker system prune` must never be able to break verification (the image is
// re-pulled on demand). Re-pin deliberately, never by a moving tag.
const SANDBOX_IMAGE =
  process.env.VERIFY_IMAGE ??
  "alpine@sha256:294b683cb724975bec92580e1e685676bd4b50bda910ddb8c51d4cabeaec77e6";

type Status = "pass" | "fail" | "skip" | "error";
/** `ambient` = run on the host (reads the real machine); `hermetic` = run in the sandbox. */
type Env = "ambient" | "hermetic";
/** `none` = no network at all; `venue` = the repo's venue network (compose). */
type Net = "none" | "venue";
type Check = {
  name: string;
  dir: string;
  run: string;
  tags: string[];
  timeout: number;
  env: Env;
  net: Net;
  /** A `health` marker moves the check out of the default run (see `verify health`). */
  health: boolean;
};
type Result = {
  name: string;
  status: Status;
  durationMs: number;
  message: string;
  evidence: unknown;
  log: string;
};
type RunRow = {
  id: number;
  ts: string;
  repo: string;
  name: string;
  status: Status;
  duration_ms: number | null;
  rev: string | null;
  message: string | null;
  evidence: string | null;
  log_bytes: number | null;
  log_path: string | null;
};

function die(msg: string, code = 2): never {
  console.error(`verify: ${msg}`);
  process.exit(code);
}

function repoKey(root: string): string {
  if (process.env.VERIFY_REPO) return process.env.VERIFY_REPO;
  const marker = join(root, ".agents", "project");
  if (existsSync(marker)) return readFileSync(marker, "utf8").trim();
  const r = Bun.spawnSync(["git", "-C", root, "rev-parse", "--show-toplevel"]);
  if (r.exitCode === 0) return basename(r.stdout.toString().trim());
  return basename(resolve(root));
}

function gitRev(root: string): string | null {
  const r = Bun.spawnSync(["git", "-C", root, "rev-parse", "--short", "HEAD"]);
  return r.exitCode === 0 ? r.stdout.toString().trim() : null;
}

function discover(root: string): Check[] {
  const base = join(root, ".agents", "checks");
  if (!existsSync(base)) return [];
  const out: Check[] = [];
  for (const name of readdirSync(base)) {
    const dir = join(base, name);
    if (!statSync(dir).isDirectory()) continue;
    const run = join(dir, "run");
    if (!existsSync(run)) continue;
    const one = (f: string) => (existsSync(join(dir, f)) ? readFileSync(join(dir, f), "utf8").trim() : "");
    const tags = one("tags").split(/\s+/).filter(Boolean);
    const raw = Number(one("timeout"));
    // `env` opts a check into the sandbox; `ambient` (the default) keeps the old
    // host behaviour. `net` selects the sandbox network.
    const env: Env = one("env") === "hermetic" ? "hermetic" : "ambient";
    const net: Net = one("net") === "venue" ? "venue" : "none";
    out.push({
      name,
      dir,
      run,
      tags,
      timeout: Number.isFinite(raw) && raw > 0 ? raw : DEFAULT_TIMEOUT,
      env,
      net,
      health: existsSync(join(dir, "health")),
    });
  }
  return out.sort((a, b) => a.name.localeCompare(b.name));
}

function openDb(): Database {
  mkdirSync(STATE, { recursive: true });
  const db = new Database(join(STATE, "verify.db"));
  db.exec("PRAGMA journal_mode=WAL");
  db.exec("PRAGMA busy_timeout=5000");
  db.exec("PRAGMA journal_size_limit=67108864");
  db.exec("PRAGMA foreign_keys=ON");
  // Incremental auto-vacuum: freed pages are returned to the filesystem by
  // `verify gc`, so the database behaves like a directory with auto-cleanup
  // instead of growing to its high-water mark forever.
  const av = db.query("PRAGMA auto_vacuum").get() as { auto_vacuum: number };
  if (av.auto_vacuum !== 2) {
    db.exec("PRAGMA auto_vacuum=INCREMENTAL");
    db.exec("VACUUM");
  }
  db.exec(`CREATE TABLE IF NOT EXISTS runs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    ts TEXT NOT NULL, repo TEXT NOT NULL, name TEXT NOT NULL, status TEXT NOT NULL,
    duration_ms INTEGER, rev TEXT, message TEXT, evidence TEXT,
    log_bytes INTEGER, log_path TEXT, runner TEXT)`);
  db.exec(`CREATE TABLE IF NOT EXISTS run_logs (
    run_id INTEGER PRIMARY KEY REFERENCES runs(id) ON DELETE CASCADE,
    body TEXT NOT NULL, bytes INTEGER NOT NULL)`);
  db.exec("CREATE INDEX IF NOT EXISTS runs_repo_name_ts ON runs(repo, name, ts DESC)");
  return db;
}

/** PATH with only the nix store entries: what a check may use inside the sandbox. */
function storePath(): string {
  return (process.env.PATH ?? "")
    .split(":")
    .filter((p) => p.startsWith("/nix/store/"))
    .join(":");
}

/** The sandbox entrypoint: the store's bash (the check's own shebang is ignored). */
function sandboxBash(): string {
  const w = Bun.which("bash");
  if (!w) die("bash not found on PATH (needed as the sandbox entrypoint)");
  return w;
}

/**
 * Unpatched (bun) binaries embed the FHS interpreter path
 * /lib64/ld-linux-x86-64.so.2. Provide it from the store (pinned by Nix) so
 * such a binary runs with /proc/self/exe pointing at itself — bun's self-exec
 * depends on that. NixOS does the same on the host with nix-ld.
 */
function sandboxLib64(): string {
  const g = process.env.VERIFY_GLIBC;
  if (!g) die("VERIFY_GLIBC is not set (needed to provide /lib64 in the sandbox)");
  return `${g}/lib64`;
}

/**
 * Everything that makes a container a sandbox (design 3.3). Kept in one place so
 * every check gets the same shape: read-only rootfs, only /work writable (the
 * ephemeral workspace), /nix/store and the repo read-only, no network unless
 * declared, HOME/TMPDIR inside the workspace, no capabilities.
 */
function sandboxArgs(check: Check, ctx: { root: string; repo: string }, work: string, name: string): string[] {
  return [
    "--name",
    name,
    "--user",
    `${process.getuid?.() ?? 1000}:${process.getgid?.() ?? 1000}`,
    "--read-only",
    "--tmpfs",
    "/tmp",
    // nix needs a *writable* state dir to initialise (`profiles`, `temproots`),
    // but it must not see the real one: an empty tmpfs keeps the store DB and the
    // daemon socket out of the sandbox, so a check cannot build, gc, or otherwise
    // reach the host store. `nix-instantiate --parse` (pure syntax) works this
    // way; a check that needs real evaluation must declare it.
    "--tmpfs",
    "/nix/var/nix",
    "--cap-drop",
    "ALL",
    "--security-opt",
    "no-new-privileges",
    "--network",
    check.net === "venue" ? `verify-${ctx.repo}` : "none",
    "-v",
    "/nix/store:/nix/store:ro",
    "-v",
    `${ctx.root}:/repo:ro`,
    "-v",
    `${work}:/work:rw`,
    // the FHS loader for unpatched (bun) binaries, from the store
    "-v",
    `${sandboxLib64()}:/lib64:ro`,
    "-e",
    "HOME=/work",
    "-e",
    "TMPDIR=/work",
    "-e",
    `PATH=${storePath()}`,
    // R4: a check that mutates must refuse to run without this marker.
    "-e",
    "CHECK_SANDBOX=1",
    "-e",
    `CHECK_NAME=${check.name}`,
    "-e",
    `CHECK_REPO=${ctx.repo}`,
    "-e",
    "CHECK_ROOT=/repo",
    "-e",
    "CHECK_TMP=/work",
    "-e",
    "CHECK_RESULT=/work/result.json",
    // forward the store-pinned runtime the checks may drive (the sandbox env is
    // built from scratch, so nothing else leaks in)
    ...Object.entries({ VERIFY_OPENCODE: process.env.VERIFY_OPENCODE, VERIFY_GLIBC: process.env.VERIFY_GLIBC })
      .filter(([, v]) => !!v)
      .flatMap(([k, v]) => ["-e", `${k}=${v}`]),
    "--entrypoint",
    sandboxBash(),
    SANDBOX_IMAGE,
    `/repo/.agents/checks/${check.name}/run`,
    "/work/result.json",
  ];
}

/**
 * R2: verify isolation by *reading the applied configuration* instead of trying
 * to do something harmful. The container is created (never started) and
 * inspected; if a property is missing the whole run aborts before a single check
 * executes (fail fast). Nothing here can touch the host.
 */
function sandboxGuard(checks: Check[], ctx: { root: string; repo: string }): { ok: boolean; detail: string } {
  const hermetic = checks.find((c) => c.env === "hermetic");
  if (!hermetic) return { ok: true, detail: "no hermetic checks" };
  if (!Bun.which("docker")) return { ok: false, detail: "docker not found on PATH" };
  const info = Bun.spawnSync(["docker", "info"], { stdout: "ignore", stderr: "ignore" });
  if (info.exitCode !== 0) return { ok: false, detail: "docker daemon unavailable" };

  const work = mkdtempSync(join(tmpdir(), "verify-guard-"));
  const name = `verify-guard-${process.pid}`;
  try {
    const created = Bun.spawnSync(["docker", "create", ...sandboxArgs(hermetic, ctx, work, name)], {
      stdout: "pipe",
      stderr: "pipe",
    });
    if (created.exitCode !== 0) {
      return { ok: false, detail: `docker create failed: ${created.stderr.toString().trim().slice(0, 200)}` };
    }
    const id = created.stdout.toString().trim();
    const insp = Bun.spawnSync(["docker", "inspect", "--format", "{{json .HostConfig}}", id], {
      stdout: "pipe",
      stderr: "pipe",
    });
    Bun.spawnSync(["docker", "rm", "-f", id], { stdout: "ignore", stderr: "ignore" });
    const hc = JSON.parse(insp.stdout.toString() || "{}") as Record<string, any>;
    const wantNet = hermetic.net === "venue" ? `verify-${ctx.repo}` : "none";
    const problems: string[] = [];
    if (hc.ReadonlyRootfs !== true) problems.push("rootfs is not read-only");
    if (hc.NetworkMode !== wantNet) problems.push(`network is '${hc.NetworkMode}', want '${wantNet}'`);
    if (!(hc.CapDrop ?? []).includes("ALL")) problems.push("capabilities not dropped");
    if (!(hc.SecurityOpt ?? []).some((s: string) => s.includes("no-new-privileges")))
      problems.push("no-new-privileges missing");
    const binds: string = (hc.Binds ?? []).join(" ");
    for (const need of [
      "/nix/store:/nix/store:ro",
      `${ctx.root}:/repo:ro`,
      `${work}:/work:rw`,
      `${sandboxLib64()}:/lib64:ro`,
    ]) {
      if (!binds.includes(need)) problems.push(`bind missing: ${need}`);
    }
    return problems.length ? { ok: false, detail: problems.join("; ") } : { ok: true, detail: "sandbox verified" };
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
}

async function runCheck(check: Check, ctx: { root: string; repo: string }): Promise<Result> {
  const work = mkdtempSync(join(tmpdir(), `verify-${check.name}-`));
  const hostResult = join(work, "result.json");
  const sandboxed = check.env === "hermetic";
  const containerName = `verify-${ctx.repo}-${check.name}-${process.pid}`;
  let cleanup: (() => void) | undefined;
  try {
    const exclusive = check.tags.includes("exclusive");
    let cmd: string[];
    if (sandboxed) {
      // R1 fail closed: nothing below runs a hermetic check on the host. If
      // docker cannot start the container this is an error, never a fallback.
      cmd = ["docker", "run", "--rm", ...sandboxArgs(check, ctx, work, containerName)];
      cleanup = () => {
        Bun.spawnSync(["docker", "rm", "-f", containerName], { stdout: "ignore", stderr: "ignore" });
      };
    } else {
      cmd = [check.run, hostResult];
    }
    if (exclusive) {
      const lockDir = join(STATE, "locks", ctx.repo);
      mkdirSync(lockDir, { recursive: true });
      // -E 75 makes "could not acquire" distinguishable from a check failure.
      cmd = ["flock", "-E", "75", "-n", join(lockDir, `${check.name}.lock`), ...cmd];
    }

    const started = Date.now();
    const proc = Bun.spawn(cmd, {
      cwd: check.dir,
      env: {
        ...process.env,
        // Containment over cleanup: anything a check puts in a temp file lands
        // inside $CHECK_TMP, which the runner always removes. (XDG_CACHE_HOME is
        // deliberately *not* redirected — caches are meant to persist.)
        TMPDIR: work,
        CHECK_RESULT: sandboxed ? "/work/result.json" : hostResult,
        CHECK_TMP: work,
        CHECK_NAME: check.name,
        CHECK_REPO: ctx.repo,
        CHECK_ROOT: sandboxed ? "/repo" : ctx.root,
      },
      stdout: "pipe",
      stderr: "pipe",
    });
    let timedOut = false;
    const timer = setTimeout(() => {
      timedOut = true;
      try {
        cleanup?.();
      } catch {}
      try {
        proc.kill();
      } catch {}
    }, check.timeout * 1000);
    const [stdout, stderr] = await Promise.all([
      new Response(proc.stdout).text(),
      new Response(proc.stderr).text(),
    ]);
    const code = await proc.exited;
    clearTimeout(timer);
    const durationMs = Date.now() - started;
    const log = stdout + stderr;

    let status: Status;
    let message = "";
    if (timedOut) {
      status = "error";
      message = `timeout after ${check.timeout}s`;
    } else if (code === 0) {
      status = "pass";
    } else if (code === 77) {
      status = "skip";
      message = "skipped";
    } else if (code === 75 && exclusive) {
      status = "skip";
      message = "exclusive lock held by another run";
    } else if (sandboxed && (code === 125 || code === 126 || code === 127)) {
      // docker's own failures (daemon down, image pull, cannot exec) are not
      // check failures and must not be reported as one.
      status = "error";
      message = `sandbox error (exit ${code})`;
    } else {
      status = "fail";
      message = `exit ${code}`;
    }

    let evidence: unknown = null;
    if (existsSync(hostResult)) {
      try {
        const r = JSON.parse(readFileSync(hostResult, "utf8"));
        if (r && typeof r === "object") {
          if (typeof r.message === "string" && r.message) message = r.message;
          if (r.evidence !== undefined) evidence = r.evidence;
        }
      } catch {
        // a malformed result file is not itself a failure; the exit code rules
      }
    }

    return { name: check.name, status, durationMs, message, evidence, log };
  } finally {
    cleanup?.();
    rmSync(work, { recursive: true, force: true });
  }
}

function record(db: Database, repo: string, rev: string | null, r: Result) {
  const bytes = Buffer.byteLength(r.log);
  db.transaction(() => {
    const info = db
      .query(
        `INSERT INTO runs (ts, repo, name, status, duration_ms, rev, message, evidence, log_bytes, runner)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      )
      .run(
        new Date().toISOString(),
        repo,
        r.name,
        r.status,
        r.durationMs,
        rev,
        r.message,
        r.evidence === null ? null : JSON.stringify(r.evidence),
        bytes,
        RUNNER_VERSION,
      );
    const id = Number(info.lastInsertRowid);
    db.query("INSERT INTO run_logs (run_id, body, bytes) VALUES (?, ?, ?)").run(id, r.log, bytes);
  })();
}

function logBody(db: Database, row: RunRow): string {
  const l = db.query("SELECT body FROM run_logs WHERE run_id = ?").get(row.id) as { body: string } | null;
  if (l) return l.body;
  // rows written by runner v1 kept their log on disk
  if (row.log_path && existsSync(row.log_path)) return readFileSync(row.log_path, "utf8");
  return "";
}

function tailText(text: string, lines: number): string {
  const all = text.replace(/\n+$/, "").split("\n");
  return all.slice(Math.max(0, all.length - lines)).join("\n");
}

function print(text: string) {
  process.stdout.write(text.endsWith("\n") || text === "" ? text : text + "\n");
}

function fmtRow(r: RunRow): string {
  const dur = r.duration_ms != null ? `${(r.duration_ms / 1000).toFixed(1)}s` : "-";
  return `${r.repo}/${r.name}\t${r.status}\t${dur}\t${r.message ?? ""}`;
}

// ── subcommands ─────────────────────────────────────────────────────────────

async function cmdRun(argv: string[], mode: "default" | "health" = "default"): Promise<void> {
  let root = process.cwd();
  let parallel = 1;
  let all = false;
  const names: string[] = [];
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "-C" || a === "--dir") root = resolve(argv[++i] ?? die("-C needs a directory"));
    else if (a === "-j" || a === "--jobs") parallel = Math.max(1, Number(argv[++i]) || 1);
    else if (a === "--all") all = true;
    else if (a.startsWith("-")) die(`unknown option ${a}`);
    else names.push(a);
  }

  const repo = repoKey(root);
  const rev = gitRev(root);
  let checks = discover(root);
  if (!all) checks = checks.filter((c) => !c.tags.includes("slow"));
  // Checks and health are different jobs: a check must be a function of the
  // code, a health check is allowed to observe the real machine. Neither is run
  // by the other's command, so `verify` never depends on ambient state.
  checks = checks.filter((c) => (mode === "health" ? c.health : !c.health));
  if (names.length) checks = checks.filter((c) => names.includes(c.name));
  if (checks.length === 0) {
    die(
      mode === "health"
        ? `no health checks found under ${join(root, ".agents", "checks")}`
        : `no checks found under ${join(root, ".agents", "checks")}`,
      1,
    );
  }

  // R2 + fail fast: prove the sandbox is actually applied before running
  // anything. If it is not, abort the whole run — never run a hermetic check
  // unsandboxed.
  const guard = sandboxGuard(checks, { root, repo });
  if (!guard.ok) {
    console.error(`verify: sandbox guard FAILED — ${guard.detail}`);
    console.error("verify: refusing to run checks (fail closed; there is no unsandboxed fallback)");
    process.exit(1);
  }

  // A check that declares `net=venue` needs the venue services up. Start them
  // here (idempotent) instead of relying on the caller to remember.
  if (checks.some((c) => c.net === "venue")) {
    if (!venueUp(root, repo)) {
      console.error("verify: the venue did not come up (verify venue up for details)");
      process.exit(1);
    }
  }

  const db = openDb();
  const queue = [...checks];
  const results: Result[] = [];
  await Promise.all(
    Array.from({ length: Math.min(parallel, checks.length) }, async () => {
      while (queue.length) {
        const check = queue.shift()!;
        const r = await runCheck(check, { root, repo });
        record(db, repo, rev, r);
        results.push(r);
      }
    }),
  );
  results.sort((a, b) => a.name.localeCompare(b.name));

  console.log(`verify: ${results.map((r) => `${r.name}=${r.status}`).join(" ")}`);
  const bad = results.filter((r) => r.status === "fail" || r.status === "error");
  for (const r of bad) {
    console.log(`\n--- ${r.name} (${r.status}, ${(r.durationMs / 1000).toFixed(1)}s)${r.message ? ` — ${r.message}` : ""}`);
    console.log(tailText(r.log, 15));
    console.log(`    see: verify log ${r.name}`);
  }
  const skipped = results.filter((r) => r.status === "skip" && r.message && r.message !== "skipped");
  for (const r of skipped) console.log(`note: ${r.name} skipped — ${r.message}`);
  process.exit(bad.length ? 1 : 0);
}

function latest(db: Database, name: string, repo?: string): RunRow | null {
  return db
    .query(`SELECT * FROM runs WHERE name = ?${repo ? " AND repo = ?" : ""} ORDER BY id DESC LIMIT 1`)
    .get(...(repo ? [name, repo] : [name])) as RunRow | null;
}

function cmdStatus(argv: string[]): void {
  let repo: string | undefined;
  let failed = false;
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--repo") repo = argv[++i];
    else if (argv[i] === "--failed") failed = true;
    else die(`unknown option ${argv[i]}`);
  }
  const db = openDb();
  const where = [
    "id IN (SELECT max(id) FROM runs GROUP BY repo, name)",
    repo ? "repo = ?" : null,
    failed ? "status NOT IN ('pass','skip')" : null,
  ]
    .filter(Boolean)
    .join(" AND ");
  const rows = db.query(`SELECT * FROM runs WHERE ${where} ORDER BY repo, name`).all(...(repo ? [repo] : [])) as RunRow[];
  if (!rows.length) return void console.log("verify: no runs recorded");
  for (const r of rows) console.log(fmtRow(r));
}

function cmdLog(argv: string[]): void {
  let repo: string | undefined;
  let runId: number | undefined;
  let lines = 0;
  const names: string[] = [];
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--repo") repo = argv[++i];
    else if (a === "--run") runId = Number(argv[++i]);
    else if (a === "-n") lines = Number(argv[++i]) || 0;
    else if (a.startsWith("-")) die(`unknown option ${a}`);
    else names.push(a);
  }
  const db = openDb();
  const row = runId != null
    ? (db.query("SELECT * FROM runs WHERE id = ?").get(runId) as RunRow | null)
    : latest(db, names[0], repo);
  if (!row) die(`no run recorded for ${names[0] ?? runId}`, 1);
  const body = logBody(db, row);
  print(lines > 0 ? tailText(body, lines) : body);
}

function cmdShow(argv: string[]): void {
  const id = Number(argv[0]);
  if (!Number.isFinite(id)) die("show needs a run id");
  const lines = argv.includes("-n") ? Number(argv[argv.indexOf("-n") + 1]) || 0 : 0;
  const db = openDb();
  const row = db.query("SELECT * FROM runs WHERE id = ?").get(id) as RunRow | null;
  if (!row) die(`no run ${id}`, 1);
  console.log(`#${row.id} ${row.repo}/${row.name} ${row.status} (${row.duration_ms ?? "-"}ms) @ ${row.ts}`);
  if (row.rev) console.log(`rev: ${row.rev}`);
  if (row.message) console.log(`message: ${row.message}`);
  if (row.evidence) console.log(`evidence: ${row.evidence}`);
  const body = logBody(db, row);
  print(lines > 0 ? tailText(body, lines) : body);
}

function cmdHistory(argv: string[]): void {
  let repo: string | undefined;
  let limit = 20;
  const names: string[] = [];
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--repo") repo = argv[++i];
    else if (argv[i] === "-n") limit = Number(argv[++i]) || limit;
    else names.push(argv[i]);
  }
  const db = openDb();
  const rows = db
    .query(`SELECT * FROM runs WHERE name = ?${repo ? " AND repo = ?" : ""} ORDER BY id DESC LIMIT ?`)
    .all(...(repo ? [names[0], repo, limit] : [names[0], limit])) as RunRow[];
  for (const r of rows)
    console.log(`#${r.id}\t${r.ts}\t${r.repo}\t${r.status}\t${(r.duration_ms ?? 0) / 1000}s\t${r.message ?? ""}`);
}

/**
 * Write logs and run records to files so `rg`/`less` can do the analysing.
 * verify deliberately has no search of its own.
 */
function cmdExport(argv: string[]): void {
  let repo: string | undefined;
  let name: string | undefined;
  let days = 0;
  let limit = 1000;
  let out = join(STATE, "export");
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--repo") repo = argv[++i];
    else if (a === "--name") name = argv[++i];
    else if (a === "--days") days = Number(argv[++i]) || 0;
    else if (a === "--limit") limit = Number(argv[++i]) || limit;
    else if (a === "--out") out = resolve(argv[++i] ?? die("--out needs a directory"));
    else die(`unknown option ${a}`);
  }
  const db = openDb();
  const where = [repo ? "repo = ?" : null, name ? "name = ?" : null, days ? "ts >= ?" : null].filter(Boolean).join(" AND ");
  const params = [
    ...(repo ? [repo] : []),
    ...(name ? [name] : []),
    ...(days ? [new Date(Date.now() - days * 86400_000).toISOString()] : []),
  ];
  const rows = db
    .query(`SELECT * FROM runs ${where ? "WHERE " + where : ""} ORDER BY id DESC LIMIT ?`)
    .all(...params, limit) as RunRow[];

  for (const r of rows) {
    const dir = join(out, r.repo, r.name);
    mkdirSync(dir, { recursive: true });
    const stem = `${r.id}-${r.ts.replace(/[:.]/g, "-")}`;
    Bun.write(join(dir, `${stem}.log`), logBody(db, r));
    Bun.write(
      join(dir, `${stem}.json`),
      JSON.stringify(
        {
          id: r.id,
          ts: r.ts,
          repo: r.repo,
          name: r.name,
          status: r.status,
          duration_ms: r.duration_ms,
          rev: r.rev,
          message: r.message,
          evidence: r.evidence ? JSON.parse(r.evidence) : null,
        },
        null,
        2,
      ) + "\n",
    );
  }
  console.log(`${out} (${rows.length} runs)`);
}

function cmdStats(argv: string[]): void {
  let repo: string | undefined;
  for (let i = 0; i < argv.length; i++) if (argv[i] === "--repo") repo = argv[++i];
  const db = openDb();
  const tot = db.query("SELECT count(*) AS n, coalesce(sum(log_bytes),0) AS bytes FROM runs").get() as {
    n: number;
    bytes: number;
  };
  console.log(`runs: ${tot.n}  logs: ${(tot.bytes / 1024).toFixed(1)} KiB`);
  const rows = db
    .query(
      `SELECT repo, name, count(*) AS n, coalesce(sum(log_bytes),0) AS bytes, coalesce(max(log_bytes),0) AS max_bytes
       FROM runs ${repo ? "WHERE repo = ?" : ""} GROUP BY repo, name ORDER BY bytes DESC`,
    )
    .all(...(repo ? [repo] : [])) as Array<{ repo: string; name: string; n: number; bytes: number; max_bytes: number }>;
  for (const r of rows)
    console.log(`${r.repo}/${r.name}\truns=${r.n}\t${(r.bytes / 1024).toFixed(1)} KiB\tlargest=${(r.max_bytes / 1024).toFixed(1)} KiB`);
}

function cmdGc(argv: string[]): void {
  let days = 30;
  let maxMb = 0;
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--days") days = Number(argv[++i]) || days;
    else if (argv[i] === "--max-mb") maxMb = Number(argv[++i]) || 0;
  }
  const db = openDb();
  const before = db.query("SELECT count(*) AS n FROM runs").get() as { n: number };

  if (days > 0) db.query("DELETE FROM runs WHERE ts < ?").run(new Date(Date.now() - days * 86400_000).toISOString());
  if (maxMb > 0) {
    const limit = maxMb * 1024 * 1024;
    for (;;) {
      const t = db.query("SELECT coalesce(sum(bytes),0) AS bytes FROM run_logs").get() as { bytes: number };
      if (t.bytes <= limit) break;
      const oldest = db.query("SELECT id FROM runs ORDER BY id LIMIT 1").get() as { id: number } | null;
      if (!oldest) break;
      db.query("DELETE FROM runs WHERE id = ?").run(oldest.id);
    }
  }
  // Deleting only frees pages; with WAL the space is not returned until the
  // pages are checkpointed back into the main file, so vacuum and checkpoint
  // together (this is what makes `verify gc` behave like `rm`).
  db.exec("PRAGMA wal_checkpoint(TRUNCATE)");
  db.exec("PRAGMA incremental_vacuum");
  db.exec("PRAGMA wal_checkpoint(TRUNCATE)");

  // leftover files from earlier runner versions (v1 kept logs as files) and
  // exported copies are derived data: drop whatever is past the retention
  let files = 0;
  const cutoff = Date.now() - days * 86400_000;
  const walk = (dir: string) => {
    if (!existsSync(dir)) return;
    for (const e of readdirSync(dir)) {
      if (e.startsWith("verify.db")) continue;
      const p = join(dir, e);
      if (statSync(p).isDirectory()) {
        if (e !== "locks") walk(p);
      } else if (statSync(p).mtimeMs < cutoff) {
        try {
          unlinkSync(p);
          files++;
        } catch {}
      }
    }
  };
  if (days > 0) walk(STATE);

  const after = db.query("SELECT count(*) AS n FROM runs").get() as { n: number };
  console.log(
    `verify gc: runs ${before.n} -> ${after.n}, leftover files removed ${files} (older than ${days}d${maxMb ? `, cap ${maxMb} MiB` : ""})`,
  );
}

/**
 * The venue is a compose project on a dedicated network. Its services get the
 * same isolation boilerplate as the checks (store bind, /lib64, PATH, no caps),
 * passed through an --env-file so the committed compose file stays free of
 * store paths.
 */
function venueEnvFile(root: string, repo: string): string {
  const dir = join(STATE, "venue");
  mkdirSync(dir, { recursive: true });
  const path = join(dir, `${repo}.env`);
  writeFileSync(
    path,
    [
      `VERIFY_BASH=${sandboxBash()}`,
      `VERIFY_BUN=${Bun.which("bun") ?? ""}`,
      `VERIFY_STORE_PATH=${storePath()}`,
      `VERIFY_LIB64=${sandboxLib64()}`,
      `REPO_ROOT=${root}`,
      `VERIFY_NET=verify-${repo}`,
    ].join("\n") + "\n",
  );
  return path;
}

/** Bring the venue up (idempotent). Returns false if it could not be started. */
function venueUp(root: string, repo: string, quiet = false): boolean {
  const file = join(root, ".agents", "verify", "compose.yaml");
  if (!existsSync(file)) return false;
  const envFile = venueEnvFile(root, repo);
  const run = (args: string[]) => {
    const p = Bun.spawnSync(args, {
      cwd: root,
      stdout: quiet ? "ignore" : "pipe",
      stderr: quiet ? "ignore" : "pipe",
    });
    if (!quiet) process.stdout.write(p.stdout.toString() + p.stderr.toString());
    return p.exitCode;
  };
  run(["docker", "network", "create", `verify-${repo}`], true); // exists is fine (quiet)
  return run(["docker", "compose", "-p", `verify-${repo}`, "-f", file, "--env-file", envFile, "up", "-d", "--wait"]) === 0;
}

function cmdVenue(argv: string[]): void {
  const action = argv[0] ?? "status";
  let root = process.cwd();
  for (let i = 1; i < argv.length; i++) {
    if (argv[i] === "-C" || argv[i] === "--dir") root = resolve(argv[++i] ?? die("-C needs a directory"));
    else die(`unknown option ${argv[i]}`);
  }
  const repo = repoKey(root);
  const file = join(root, ".agents", "verify", "compose.yaml");
  if (!existsSync(file)) die(`no venue definition at ${file}`, 1);
  const project = `verify-${repo}`;
  const net = `verify-${repo}`;
  const envFile = venueEnvFile(root, repo);
  const compose = (args: string[]) => ["docker", "compose", "-p", project, "-f", file, "--env-file", envFile, ...args];
  const run = (args: string[], quiet = false) => {
    const p = Bun.spawnSync(args, {
      cwd: root,
      stdout: quiet ? "ignore" : "pipe",
      stderr: quiet ? "ignore" : "pipe",
    });
    if (!quiet) process.stdout.write(p.stdout.toString() + p.stderr.toString());
    return p.exitCode;
  };

  switch (action) {
    case "up": {
      run(["docker", "network", "create", net], true); // idempotent: exists is fine
      process.exit(run(compose(["up", "-d", "--wait"])) === 0 ? 0 : 1);
    }
    case "down": {
      run(compose(["down", "-v", "--remove-orphans"]));
      run(["docker", "network", "rm", net], true);
      return;
    }
    case "status": {
      run(compose(["ps"]));
      return;
    }
    default:
      die(`unknown venue action: ${action} (up | down | status)`);
  }
}

function usage(): void {
  console.log(`verify — run repository checks (.agents/checks/<name>/run)

  verify [options] [name...]     run checks (default: all except \`slow\`)
    -C, --dir <dir>              repository root (default: cwd)
    -j, --jobs <n>               run up to n checks in parallel
    --all                        include checks tagged \`slow\`

  per-check files next to \`run\`:
    env      ambient (default: run on the host) | hermetic (run in the sandbox)
    net      none (default) | venue (the repo's venue network)
    health   present = belongs to the health run, not to the default run
    tags     slow | exclusive
    timeout  seconds (default 120)

  verify health [options] [name...]   run the health checks only (ambient
                                 observation of the real machine; NOT a gate)
  verify venue up | down | status     the shared venue services (.agents/verify/compose.yaml)
  verify status [--repo R] [--failed]         latest status per check
  verify log <name> [--repo R] [--run ID] [-n lines]   cat a log (verify does not search)
  verify show <id> [-n lines]                 one run: record + log
  verify history <name> [--repo R] [-n limit]
  verify export [--repo R] [--name N] [--days D] [--limit K] [--out DIR]
  verify stats [--repo R]                     counts and log sizes
  verify gc [--days N] [--max-mb M]

  hermetic checks run in ${SANDBOX_IMAGE}
  (read-only rootfs, only /work writable, /nix/store + the repo read-only, no
  network unless declared). The sandbox is verified before anything runs and the
  run aborts if it cannot be established — there is no unsandboxed fallback.`);
}

// ── entrypoint ──────────────────────────────────────────────────────────────

const argv = process.argv.slice(2);
const sub = argv[0];
switch (sub) {
  case undefined:
  case "run":
    await cmdRun(sub === "run" ? argv.slice(1) : argv);
    break;
  case "health":
    await cmdRun(argv.slice(1), "health");
    break;
  case "venue":
    cmdVenue(argv.slice(1));
    break;
  case "status":
    cmdStatus(argv.slice(1));
    break;
  case "log":
    cmdLog(argv.slice(1));
    break;
  case "show":
    cmdShow(argv.slice(1));
    break;
  case "history":
    cmdHistory(argv.slice(1));
    break;
  case "export":
    cmdExport(argv.slice(1));
    break;
  case "stats":
    cmdStats(argv.slice(1));
    break;
  case "gc":
    cmdGc(argv.slice(1));
    break;
  case "-h":
  case "--help":
  case "help":
    usage();
    break;
  default:
    await cmdRun(argv);
}
