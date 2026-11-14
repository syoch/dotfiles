import { Plugin } from "@opencode/plugin"

// Registers the dotfiles custom tools under OpenCode V2.
//
// V2 no longer discovers `.opencode/tools/*.ts` files (verified against 2.0.32:
// the tool catalog contained only built-ins). Custom tools must be registered
// through a plugin's `ctx.tool.transform` editor, and a registered tool is
// Code-Mode-only unless it opts out with `options.codemode = false` — without
// that, the model cannot call it directly (anomalyco/opencode#50312).
//
// The implementations are reused unchanged from the V1 tool modules: the V1
// `tool()` helper is the identity function, so each module exports a plain
// `{ description, args, execute }`. This file supplies the V2 JSON Schema for
// each tool and adapts the V2 tool context to the shape the V1 execute
// functions expect.
//
// V1 effective names are preserved (`<file>_<export>` for named exports,
// `<file>` for a default export), but V2 sanitizes unsupported characters in a
// tool name to `_` (hyphens become underscores).
//
// Cross-session delivery is a direct POST /api/session/<id>/prompt;
// see the `lead` agent definition (agents/lead.md) for the procedure.

import * as memory from "./memory.ts"

type V1Tool = {
  description: string
  args: Record<string, unknown>
  execute: (args: any, ctx: any) => unknown | Promise<unknown>
}

const str = (description: string) => ({ type: "string", description })
const num = (description: string) => ({ type: "number", description })
const bool = (description: string) => ({ type: "boolean", description })

function object(
  properties: Record<string, unknown>,
  required: string[] = [],
): Record<string, unknown> {
  return { type: "object", properties, required, additionalProperties: false }
}

export default Plugin.define({
  id: "dotfiles-tools",
  async setup(ctx) {
    // V2 Tool.Context carries no directory/worktree, so resolve the session's
    // own location once per session and present the V1 context shape to the
    // reused execute functions (memory project scope) need the project root.
    const dirs = new Map<string, string>()
    const sessionDir = async (sessionID: string): Promise<string> => {
      const cached = dirs.get(sessionID)
      if (cached !== undefined) return cached
      let dir = ""
      try {
        const s: any = await ctx.session.get({ sessionID })
        dir = s?.location?.directory ?? s?.data?.location?.directory ?? ""
      } catch {
        dir = ""
      }
      dirs.set(sessionID, dir)
      return dir
    }

    const wrap =
      (impl: V1Tool) =>
      async (input: unknown, context: any) => {
        const dir = await sessionDir(context?.sessionID ?? "")
        const v1ctx = {
          sessionID: context?.sessionID,
          messageID: context?.messageID,
          agent: context?.agent,
          directory: dir,
          worktree: dir,
        }
        const out = await impl.execute(input as any, v1ctx)
        return { content: typeof out === "string" ? out : JSON.stringify(out) }
      }

    const tools: Array<{ name: string; impl: V1Tool; input: Record<string, unknown> }> = [
      // long-term memory (memory_*)
      {
        name: "memory_save",
        impl: memory.save as V1Tool,
        input: object(
          {
            scope: str("'project' or 'global'"),
            topic: str("Topic name (lowercase alphanumeric, '/' allowed)"),
            content: str("Memory content (markdown)"),
            mode: str("'save' | 'overwrite' | 'replace'"),
            replaces: {
              type: "array",
              items: { type: "string" },
              description: "replace only: exact heading lines to remove, e.g. ['## 追記 (2026-10-19)']",
            },
            all: bool("replace only: allow removing every occurrence of a duplicated heading"),
          },
          ["scope", "topic", "content", "mode"],
        ),
      },
      {
        name: "memory_get",
        impl: memory.get as V1Tool,
        input: object({ scope: str("'project' or 'global'"), topic: str("Topic name") }, ["scope", "topic"]),
      },
      {
        name: "memory_list",
        impl: memory.list as V1Tool,
        input: object(
          {
            scope: str("'project' or 'global'"),
            prefix: str("Namespace or topic prefix (e.g. 'design'). Omit for a namespace summary."),
          },
          ["scope"],
        ),
      },
      {
        name: "memory_find",
        impl: memory.find as V1Tool,
        input: object(
          {
            scope: str("'project' | 'global' | 'both' (default 'both')"),
            keywords: { type: "array", items: { type: "string" }, description: "Keywords; OR match, case-insensitive" },
          },
          ["keywords"],
        ),
      },
      {
        name: "memory_remove",
        impl: memory.remove as V1Tool,
        input: object(
          {
            scope: str("'project' or 'global'"),
            topic: str("Topic name to delete"),
            force: bool("Must be true to delete"),
          },
          ["scope", "topic", "force"],
        ),
      },

    ]

    await ctx.tool.transform((editor) => {
      for (const { name, impl, input } of tools) {
        editor.add({
          name,
          description: impl.description,
          input,
          // Code Mode is the V2 default; these tools are meant to be called
          // directly by the model, so opt out of the catalog-only path.
          options: { codemode: false },
          execute: wrap(impl),
        })
      }
    })
  },
})
