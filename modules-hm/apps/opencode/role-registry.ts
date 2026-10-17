// Role registry: logical project → role → session, plus the NextCloud
// credentials the role uses for Deck/Files.
//
// This replaces the Talk-era `talk_bind` table. Talk is no longer the frontend
// (OpenChamber is), so a role is just "a named session inside a logical
// project" and agent-to-agent delivery is an in-process `ctx.session.prompt` —
// no venue, no bridge, no endpoint discovery (every role session lives in this
// server).
//
// The key is the **logical project** (e.g. `dotfiles`), not the opencode project
// id: one logical project can span several repositories (dotfiles-lead lives in
// dotfiles, dotfiles-ocdesk in the ocdesk repo, dotfiles-portal in
// infrastructure) and those roles must find each other.
//
// The NextCloud part stays: each role is a NextCloud (LDAP-backed) user and its
// app password is what `nextcloud_deck` / `nextcloud_files` authenticate with.
// The logical project is also the NextCloud group the role shares into.

const HOME = process.env.HOME ?? "~"
export const DB_PATH = process.env.OPENCODE_DB ?? `${HOME}/.local/share/opencode/opencode.db`

export type Role = {
  project: string
  role: string
  session_id: string
  nc_uid: string | null
  nc_secret: string | null
  description: string | null
  is_leader: number
}

const CREATE = `
CREATE TABLE IF NOT EXISTS agent_role (
  project     TEXT NOT NULL,
  role        TEXT NOT NULL,
  session_id  TEXT NOT NULL,
  nc_uid      TEXT,
  nc_secret   TEXT,
  description TEXT,
  is_leader   INTEGER NOT NULL DEFAULT 0,
  created_at  INTEGER NOT NULL,
  updated_at  INTEGER NOT NULL,
  PRIMARY KEY (project, role)
)`
const SELECT_COLS = "project, role, session_id, nc_uid, nc_secret, description, is_leader"

/** `<logical-project>-<role>`: the prefix is the group the role belongs to. */
export const logicalProject = (role: string): string => role.replace(/-[^-]+$/, "") || role

export type Registry = {
  roles(project: string): Role[]
  /** Every role, grouped by logical project (for cross-project lookup). */
  allRoles(): Role[]
  projects(): string[]
  roleByName(project: string, role: string): Role | null
  roleForSession(sessionId: string): Role | null
  /** Working directory of a session, for callers that are not registered. */
  sessionDirectory(sessionId: string): string | null
  upsert(entry: Role): void
  remove(project: string, role: string): void
  close(): void
}

export async function openRegistry(): Promise<Registry> {
  const now = () => Math.floor(Date.now() / 1000)
  const shape = (db: any, kind: "bun" | "node"): Registry => {
    const query = (sql: string, ...args: unknown[]) =>
      kind === "bun" ? db.query(sql).all(...args) : db.prepare(sql).all(...args)
    const get = (sql: string, ...args: unknown[]) =>
      kind === "bun" ? (db.query(sql).get(...args) ?? null) : (db.prepare(sql).get(...args) ?? null)
    const run = (sql: string, ...args: unknown[]) =>
      kind === "bun" ? db.query(sql).run(...args) : db.prepare(sql).run(...args)
    return {
      roles: (project) => query(`SELECT ${SELECT_COLS} FROM agent_role WHERE project = ? ORDER BY is_leader DESC, role`, project) as Role[],
      allRoles: () => query(`SELECT ${SELECT_COLS} FROM agent_role ORDER BY project, is_leader DESC, role`) as Role[],
      projects: () => (query("SELECT DISTINCT project FROM agent_role ORDER BY project") as { project: string }[]).map((r) => r.project),
      roleByName: (project, role) => get(`SELECT ${SELECT_COLS} FROM agent_role WHERE project = ? AND role = ?`, project, role) as Role | null,
      roleForSession: (sessionId) => get(`SELECT ${SELECT_COLS} FROM agent_role WHERE session_id = ?`, sessionId) as Role | null,
      sessionDirectory: (sessionId) => {
        const row = get("SELECT directory FROM session_v2 WHERE id = ?", sessionId) as { directory?: string } | null
        return row?.directory ?? null
      },
      upsert: (entry) => {
        run(
          `INSERT INTO agent_role (${SELECT_COLS}, created_at, updated_at) VALUES (?,?,?,?,?,?,?,?,?)
           ON CONFLICT(project, role) DO UPDATE SET
             session_id=excluded.session_id, nc_uid=excluded.nc_uid, nc_secret=excluded.nc_secret,
             description=excluded.description, is_leader=excluded.is_leader, updated_at=excluded.updated_at`,
          entry.project,
          entry.role,
          entry.session_id,
          entry.nc_uid,
          entry.nc_secret,
          entry.description,
          entry.is_leader,
          now(),
          now(),
        )
      },
      remove: (project, role) => run("DELETE FROM agent_role WHERE project = ? AND role = ?", project, role),
      close: () => db.close(),
    }
  }
  try {
    const { Database } = await import("bun:sqlite")
    const db = new Database(DB_PATH)
    db.exec(CREATE)
    return shape(db, "bun")
  } catch {
    const { DatabaseSync } = await import("node:sqlite")
    const db = new DatabaseSync(DB_PATH)
    db.exec(CREATE)
    return shape(db, "node")
  }
}
