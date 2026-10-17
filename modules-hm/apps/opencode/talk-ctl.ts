// Shared NextCloud Talk helpers for the inbound plugin (talk-poll.v2.ts) and
// the outbound tool (tools/talk-post.ts).
//
// Both live in the opencode process, so the `talk_bind` registry (uid, app
// password, room token, cursor) is read/written directly with `bun:sqlite`
// (opencode 2 is a bun-compiled binary) instead of going through the python
// receiver's local HTTP endpoint. `node:sqlite` is a fallback for a Node
// runtime.

const HOME = process.env.HOME ?? "~"
export const DB_PATH = process.env.OPENCODE_DB ?? `${HOME}/.local/share/opencode/opencode.db`
export const CLOUD = process.env.NEXTCLOUD_URL ?? "https://nextcloud.syoch.org"
// Nextcloud is behind Cloudflare Access; the OCS API is reached with a browser
// UA (same trick the python receiver used).
export const USER_AGENT = "Mozilla/5.0"

export type Binding = {
  session_id: string
  talk_token: string
  uid: string
  secret: string
  last_message_id: string | null
  is_leader: number
}

export type TalkMessage = {
  message?: string
  messageParameters?: Record<string, unknown>
  actorId?: string | number
  actorDisplayName?: string
  systemMessage?: string
}

const SELECT_BINDINGS =
  "SELECT session_id, talk_token, uid, secret, last_message_id, is_leader FROM talk_bind ORDER BY talk_token"
const SELECT_BINDING = `${SELECT_BINDINGS.replace("ORDER BY talk_token", "WHERE session_id = ?")}`
const UPDATE_CURSOR =
  "UPDATE talk_bind SET last_message_id=?, last_polled_at=?, updated_at=? WHERE session_id=?"

export type TalkDb = {
  bindings(): Binding[]
  bindingForSession(sessionId: string): Binding | null
  saveCursor(sessionId: string, cursor: string): void
  close(): void
}

export async function openTalkDb(): Promise<TalkDb> {
  const now = () => Math.floor(Date.now() / 1000)
  try {
    const { Database } = await import("bun:sqlite")
    const db = new Database(DB_PATH)
    return {
      bindings: () => db.query(SELECT_BINDINGS).all() as Binding[],
      bindingForSession: (sessionId) => (db.query(SELECT_BINDING).get(sessionId) as Binding) ?? null,
      saveCursor: (sessionId, cursor) => {
        db.query(UPDATE_CURSOR).run(String(cursor), now(), now(), sessionId)
      },
      close: () => db.close(),
    }
  } catch {
    const { DatabaseSync } = await import("node:sqlite")
    const db = new DatabaseSync(DB_PATH)
    return {
      bindings: () => db.prepare(SELECT_BINDINGS).all() as Binding[],
      bindingForSession: (sessionId) => (db.prepare(SELECT_BINDING).get(sessionId) as Binding) ?? null,
      saveCursor: (sessionId, cursor) => {
        db.prepare(UPDATE_CURSOR).run(String(cursor), now(), now(), sessionId)
      },
      close: () => db.close(),
    }
  }
}

export const b64 = (value: string) => Buffer.from(value, "utf8").toString("base64")

/** Combine a caller signal with a request timeout when supported. */
export function requestSignal(signal: AbortSignal | undefined, ms: number): AbortSignal | undefined {
  const any = (AbortSignal as unknown as { any?: (signals: AbortSignal[]) => AbortSignal }).any
  if (!signal) return undefined
  if (typeof any === "function") return any([signal, AbortSignal.timeout(ms)])
  return signal
}

export type OcsRequest = {
  path: string
  user: string
  secret: string
  method?: "GET" | "POST"
  body?: unknown
  signal?: AbortSignal
  timeoutMs?: number
}

export async function ocs({ path, user, secret, method = "GET", body, signal, timeoutMs }: OcsRequest): Promise<Response> {
  const headers: Record<string, string> = {
    "OCS-APIRequest": "true",
    Authorization: `Basic ${b64(`${user}:${secret}`)}`,
    "User-Agent": USER_AGENT,
  }
  if (body !== undefined) headers["Content-Type"] = "application/json"
  return fetch(`${CLOUD}${path}`, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
    signal: timeoutMs ? requestSignal(signal, timeoutMs) : signal,
  })
}

/** The bound user's own NextCloud id, used to ignore self-authored messages. */
export async function ownId(user: string, secret: string, signal?: AbortSignal): Promise<string> {
  const res = await ocs({ path: "/ocs/v2.php/cloud/user?format=json", user, secret, signal })
  if (!res.ok) throw new Error(`cloud/user HTTP ${res.status}`)
  const payload = (await res.json()) as { ocs?: { data?: { id?: string | number } } }
  return String(payload?.ocs?.data?.id ?? "")
}

/**
 * Long-poll the spreed chat endpoint. 304 means "nothing new", which is the
 * normal outcome and not an error.
 */
export async function fetchNewMessages(
  token: string,
  user: string,
  secret: string,
  cursor: string | null,
  timeoutSeconds: number,
  signal?: AbortSignal,
): Promise<{ messages: TalkMessage[]; cursor: string | null }> {
  let path = `/ocs/v2.php/apps/spreed/api/v1/chat/${token}?lookIntoFuture=1&limit=20&format=json&timeout=${timeoutSeconds}`
  if (cursor) path += `&lastKnownMessageId=${cursor}`
  const res = await ocs({ path, user, secret, signal, timeoutMs: (timeoutSeconds + 25) * 1000 })
  if (res.status === 304) return { messages: [], cursor: null }
  if (!res.ok) throw new Error(`chat HTTP ${res.status}`)
  const payload = (await res.json()) as { ocs?: { data?: TalkMessage[] } }
  return { messages: payload?.ocs?.data ?? [], cursor: res.headers.get("X-Chat-Last-Given") }
}

/** Post as the bound *user* (not as a bot), so the reply survives bot removal. */
export async function sendMessageAsUser(binding: Binding, text: string): Promise<string | number | undefined> {
  const res = await ocs({
    path: `/ocs/v2.php/apps/spreed/api/v1/chat/${binding.talk_token}?format=json`,
    user: binding.uid,
    secret: binding.secret,
    method: "POST",
    body: { message: text },
    timeoutMs: 30_000,
  })
  const payload = (await res.json().catch(() => null)) as
    | { ocs?: { meta?: { statuscode?: number }; data?: { id?: string | number } } }
    | null
  const status = payload?.ocs?.meta?.statuscode
  if (!res.ok || (status !== undefined && status !== 200 && status !== 201)) {
    throw new Error(`send failed (HTTP ${res.status}, statuscode ${status ?? "?"})`)
  }
  return payload?.ocs?.data?.id
}
