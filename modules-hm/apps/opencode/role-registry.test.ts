import { expect, test } from "bun:test"

// DB_PATH is read at import time, so point it at the ephemeral workspace before
// importing the module (CHECK_TMP is created and removed by the verify runner).
process.env.OPENCODE_DB = `${process.env.CHECK_TMP ?? "/tmp"}/role-registry.db`

const { logicalProject, openRegistry } = await import("./role-registry.ts")

const entry = (project: string, role: string, session: string, leader = 0) => ({
  project,
  role,
  session_id: session,
  nc_uid: role,
  nc_secret: `secret-${role}`,
  description: null,
  is_leader: leader,
})

test("logicalProject strips only the last segment", () => {
  expect(logicalProject("dotfiles-lead")).toBe("dotfiles")
  expect(logicalProject("dotfiles-ocdesk")).toBe("dotfiles")
  expect(logicalProject("procon")).toBe("procon")
})

test("upsert + lookup by project, name and session", async () => {
  const reg = await openRegistry()
  reg.upsert(entry("dotfiles", "dotfiles-lead", "ses_a", 1))
  reg.upsert(entry("dotfiles", "dotfiles-ocdesk", "ses_b"))
  reg.upsert(entry("procon", "procon-lead", "ses_c", 1))

  // leaders sort first, then alphabetically
  expect(reg.roles("dotfiles").map((r) => r.role)).toEqual(["dotfiles-lead", "dotfiles-ocdesk"])
  expect(reg.projects()).toEqual(["dotfiles", "procon"])
  expect(reg.allRoles().length).toBe(3)
  expect(reg.roleByName("dotfiles", "dotfiles-lead")?.session_id).toBe("ses_a")
  expect(reg.roleForSession("ses_c")?.role).toBe("procon-lead")
  // the credentials the Deck/Files tools authenticate with survive the round trip
  expect(reg.roleByName("dotfiles", "dotfiles-ocdesk")?.nc_secret).toBe("secret-dotfiles-ocdesk")
  reg.close()
})

test("upsert updates on (project, role) instead of duplicating", async () => {
  const reg = await openRegistry()
  reg.upsert(entry("kumo", "kumo-lead", "ses_1"))
  reg.upsert(entry("kumo", "kumo-lead", "ses_2"))
  expect(reg.roles("kumo").length).toBe(1)
  expect(reg.roleByName("kumo", "kumo-lead")?.session_id).toBe("ses_2")
  reg.close()
})

test("remove deletes exactly one role", async () => {
  const reg = await openRegistry()
  reg.upsert(entry("iwara-rev", "iwara-rev-lead", "ses_x"))
  reg.remove("iwara-rev", "iwara-rev-lead")
  expect(reg.roleByName("iwara-rev", "iwara-rev-lead")).toBeNull()
  reg.close()
})
