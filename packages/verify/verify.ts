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
 * Results are recorded in SQLite at $XDG_DATA_HOME/opencode/verify/verify.db and
 * logs are kept per run at <state>/<repo>/logs/<name>/<ts>-<pid>.log, so the
 * caller never has to know a path:
 *   verify log <name>        show the latest log for a check
 *   verify status --failed   what is red right now
 */
import { Database } from "bun:sqlite";
import { existsSync, mkdirSync, readdirSync, readFileSync, statSync, unlinkSync, writeFileSync } from "node:fs";
import { basename, join, resolve } from "node:path";
import { homedir } from "node:os";

const XDG_DATA = process.env.XDG_DATA_HOME ?? join(homedir(), ".local/share");
const STATE = join(XDG_DATA, "opencode", "verify");
const RUNNER_VERSION = "1";
const DEFAULT_TIMEOUT = 120;

type Status = "pass" | "fail" | "skip" | "error";
type Check = { name: string; dir: string; run: string; tags: string[]; timeout: number };
type Result = {
  name: string;
  status: Status;
  durationMs: number;
  message: string;
  evidence: unknown;
  logPath: string;
  logBytes: number;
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
  log_path: string | null;
  log_bytes: number | null;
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
    const tags = existsSync(join(dir, "tags"))
      ? readFileSync(join(dir, "tags"), "utf8").split(/\s+/).filter(Boolean)
      : [];
    const raw = existsSync(join(dir, "timeout")) ? Number(readFileSync(join(dir, "timeout"), "utf8").trim()) : NaN;
    out.push({ name, dir, run, tags, timeout: Number.isFinite(raw) && raw > 0 ? raw : DEFAULT_TIMEOUT });
  }
  return out.sort((a, b) => a.name.localeCompare(b.name));
}

function openDb(): Database {
  mkdirSync(STATE, { recursive: true });
  const db = new Database(join(STATE, "verify.db"));
  db.exec("PRAGMA journal_mode=WAL");
  db.exec("PRAGMA busy_timeout=5000");
  db.exec(`CREATE TABLE IF NOT EXISTS runs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    ts TEXT NOT NULL, repo TEXT NOT NULL, name TEXT NOT NULL, status TEXT NOT NULL,
    duration_ms INTEGER, rev TEXT, message TEXT, evidence TEXT,
    log_path TEXT, log_bytes INTEGER, runner TEXT)`);
  db.exec("CREATE INDEX IF NOT EXISTS runs_repo_name_ts ON runs(repo, name, ts DESC)");
  return db;
}

async function runCheck(check: Check, ctx: { root: string; repo: string }): Promise<Result> {
  const stamp = new Date().toISOString().replace(/[:.]/g, "-");
  const logDir = join(STATE, ctx.repo, "logs", check.name);
  mkdirSync(logDir, { recursive: true });
  const stem = `${stamp}-${process.pid}`;
  const logPath = join(logDir, `${stem}.log`);
  const resPath = join(logDir, `${stem}.result.json`);

  const exclusive = check.tags.includes("exclusive");
  let cmd = [check.run, resPath];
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
      CHECK_RESULT: resPath,
      CHECK_NAME: check.name,
      CHECK_REPO: ctx.repo,
      CHECK_ROOT: ctx.root,
    },
    stdout: "pipe",
    stderr: "pipe",
  });
  let timedOut = false;
  const timer = setTimeout(() => {
    timedOut = true;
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
  writeFileSync(logPath, log);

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
  } else {
    status = "fail";
    message = `exit ${code}`;
  }

  let evidence: unknown = null;
  if (existsSync(resPath)) {
    try {
      const r = JSON.parse(readFileSync(resPath, "utf8"));
      if (r && typeof r === "object") {
        if (typeof r.message === "string" && r.message) message = r.message;
        if (r.evidence !== undefined) evidence = r.evidence;
      }
    } catch {
      // a malformed result file is not itself a failure; the exit code rules
    }
  }

  return { name: check.name, status, durationMs, message, evidence, logPath, logBytes: Buffer.byteLength(log) };
}

function record(db: Database, repo: string, rev: string | null, r: Result) {
  db.query(
    `INSERT INTO runs (ts, repo, name, status, duration_ms, rev, message, evidence, log_path, log_bytes, runner)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
  ).run(
    new Date().toISOString(),
    repo,
    r.name,
    r.status,
    r.durationMs,
    rev,
    r.message,
    r.evidence === null ? null : JSON.stringify(r.evidence),
    r.logPath,
    r.logBytes,
    RUNNER_VERSION,
  );
}

function tail(path: string | null, lines = 20): string {
  if (!path || !existsSync(path)) return "(no log)";
  const all = readFileSync(path, "utf8").split("\n");
  return all.slice(Math.max(0, all.length - lines)).join("\n").replace(/\n+$/, "");
}

function fmtRow(r: RunRow): string {
  const dur = r.duration_ms != null ? `${(r.duration_ms / 1000).toFixed(1)}s` : "-";
  return `${r.repo}/${r.name}\t${r.status}\t${dur}\t${r.message ?? ""}`;
}

// ── subcommands ─────────────────────────────────────────────────────────────

async function cmdRun(argv: string[]): Promise<void> {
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
  if (names.length) checks = checks.filter((c) => names.includes(c.name));
  if (checks.length === 0) {
    die(`no checks found under ${join(root, ".agents", "checks")}`, 1);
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
    console.log(tail(r.logPath, 15));
    console.log(`    log: ${r.logPath}`);
    console.log(`    see: verify log ${r.name}`);
  }
  const skipped = results.filter((r) => r.status === "skip" && r.message && r.message !== "skipped");
  for (const r of skipped) console.log(`note: ${r.name} skipped — ${r.message}`);
  process.exit(bad.length ? 1 : 0);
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
  ].filter(Boolean).join(" AND ");
  const rows = db
    .query(`SELECT * FROM runs WHERE ${where} ORDER BY repo, name`)
    .all(...(repo ? [repo] : [])) as RunRow[];
  if (!rows.length) return void console.log("verify: no runs recorded");
  for (const r of rows) console.log(fmtRow(r));
}

function cmdLog(argv: string[]): void {
  let repo: string | undefined;
  let runId: number | undefined;
  let lines = 60;
  const names: string[] = [];
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--repo") repo = argv[++i];
    else if (a === "--run") runId = Number(argv[++i]);
    else if (a === "-n") lines = Number(argv[++i]) || lines;
    else if (a.startsWith("-")) die(`unknown option ${a}`);
    else names.push(a);
  }
  const db = openDb();
  const row = runId != null
    ? (db.query("SELECT * FROM runs WHERE id = ?").get(runId) as RunRow | null)
    : (db
        .query(
          `SELECT * FROM runs WHERE name = ?${repo ? " AND repo = ?" : ""} ORDER BY id DESC LIMIT 1`,
        )
        .get(...(repo ? [names[0], repo] : [names[0]])) as RunRow | null);
  if (!row) die(`no run recorded for ${names[0] ?? runId}`, 1);
  console.log(`# ${row.repo}/${row.name} ${row.status} @ ${row.ts}${row.rev ? ` (${row.rev})` : ""}`);
  console.log(tail(row.log_path, lines));
}

function cmdShow(argv: string[]): void {
  const id = Number(argv[0]);
  if (!Number.isFinite(id)) die("show needs a run id");
  const lines = argv.includes("-n") ? Number(argv[argv.indexOf("-n") + 1]) || 40 : 40;
  const db = openDb();
  const row = db.query("SELECT * FROM runs WHERE id = ?").get(id) as RunRow | null;
  if (!row) die(`no run ${id}`, 1);
  console.log(`#${row.id} ${row.repo}/${row.name} ${row.status} (${row.duration_ms ?? "-"}ms) @ ${row.ts}`);
  if (row.rev) console.log(`rev: ${row.rev}`);
  if (row.message) console.log(`message: ${row.message}`);
  if (row.evidence) console.log(`evidence: ${row.evidence}`);
  console.log(tail(row.log_path, lines));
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
    .query(
      `SELECT * FROM runs WHERE name = ?${repo ? " AND repo = ?" : ""} ORDER BY id DESC LIMIT ?`,
    )
    .all(...(repo ? [names[0], repo, limit] : [names[0], limit])) as RunRow[];
  for (const r of rows) console.log(`#${r.id}\t${r.ts}\t${r.repo}\t${r.status}\t${(r.duration_ms ?? 0) / 1000}s\t${r.message ?? ""}`);
}

function cmdGc(argv: string[]): void {
  const days = argv.includes("--days") ? Number(argv[argv.indexOf("--days") + 1]) || 30 : 30;
  const db = openDb();
  const before = db.query("SELECT count(*) AS n FROM runs").get() as { n: number };
  db.query("DELETE FROM runs WHERE ts < ?").run(new Date(Date.now() - days * 86400_000).toISOString());
  const after = db.query("SELECT count(*) AS n FROM runs").get() as { n: number };
  let files = 0;
  const cutoff = Date.now() - days * 86400_000;
  const walk = (dir: string) => {
    if (!existsSync(dir)) return;
    for (const e of readdirSync(dir)) {
      const p = join(dir, e);
      const st = statSync(p);
      if (st.isDirectory()) walk(p);
      else if (st.mtimeMs < cutoff) {
        try {
          unlinkSync(p);
          files++;
        } catch {}
      }
    }
  };
  walk(STATE);
  console.log(`verify gc: rows ${before.n} -> ${after.n}, logs removed ${files} (older than ${days}d)`);
}

function usage(): void {
  console.log(`verify — run repository checks (.agents/checks/<name>/run)

  verify [options] [name...]     run checks (default: all except \`slow\`)
    -C, --dir <dir>              repository root (default: cwd)
    -j, --jobs <n>               run up to n checks in parallel
    --all                        include checks tagged \`slow\`
  verify status [--repo R] [--failed]
  verify log <name> [--repo R] [--run ID] [-n lines]
  verify show <id> [-n lines]
  verify history <name> [--repo R] [-n limit]
  verify gc [--days N]`);
}

// ── entrypoint ──────────────────────────────────────────────────────────────

const [sub, ...rest] = process.argv.slice(2);
switch (sub) {
  case undefined:
  case "run":
    await cmdRun(sub === "run" ? rest : process.argv.slice(2));
    break;
  case "status":
    cmdStatus(rest);
    break;
  case "log":
    cmdLog(rest);
    break;
  case "show":
    cmdShow(rest);
    break;
  case "history":
    cmdHistory(rest);
    break;
  case "gc":
    cmdGc(rest);
    break;
  case "-h":
  case "--help":
  case "help":
    usage();
    break;
  default:
    if (sub.startsWith("-")) await cmdRun(process.argv.slice(2));
    else await cmdRun(process.argv.slice(2));
}
