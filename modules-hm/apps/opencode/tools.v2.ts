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
// tool name to `_`, so hyphens become underscores: `talk-post_post` becomes
// `talk_post_post`. Keep tools/talk-post.v2.ts (POSTING_TOOLS) and any prompt
// text in sync with the sanitized names.

import * as agents from "./agents.ts"
import * as memory from "./memory.ts"
import * as tasks from "./tasks.ts"
import { post as talkPost } from "./tools/talk-post.ts"
import talkDelegate from "./tools/talk-delegate.ts"
import talkRoles from "./tools/talk-roles.ts"
import nextcloudDeck from "./tools/nextcloud-deck.ts"
import nextcloudFiles from "./tools/nextcloud-files.ts"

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
    // reused execute functions (agents project scope, memory project scope,
    // and the tasks service-definition lookup all need the project root).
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
      // .agents catalog management (agents_*)
      { name: "agents_categories", impl: agents.categories as V1Tool, input: object({}) },
      {
        name: "agents_list",
        impl: agents.list as V1Tool,
        input: object({ category: str("Filter by category (e.g. 'nix') or 'project' for project scope") }),
      },
      {
        name: "agents_add",
        impl: agents.add as V1Tool,
        input: object(
          {
            category: str("Category: 'project' or an existing user-scope category"),
            name: str("Skill name (lowercase alphanumeric with single hyphens)"),
            description: str("Short description; ideally each sentence starting with 'Use when'"),
            body: str("Markdown body: when to use, procedure, verification, pitfalls"),
            args: str("Optional usage arguments, e.g. '<file> <out>'"),
            force: bool("Overwrite an existing skill if true (default false)"),
          },
          ["category", "name", "description", "body"],
        ),
      },
      {
        name: "agents_update",
        impl: agents.update as V1Tool,
        input: object(
          {
            category: str("Category: 'project' or an existing user-scope category"),
            name: str("Skill name to update"),
            description: str("New description (frontmatter)"),
            body: str("New markdown body"),
            args: str("New args (frontmatter); empty string clears it"),
          },
          ["category", "name"],
        ),
      },
      {
        name: "agents_rename",
        impl: agents.rename as V1Tool,
        input: object(
          {
            category: str("Current category: 'project' or a user-scope category"),
            name: str("Current skill name"),
            newName: str("New skill name"),
            newCategory: str("Target category; defaults to current"),
          },
          ["category", "name"],
        ),
      },
      {
        name: "agents_remove",
        impl: agents.remove as V1Tool,
        input: object(
          {
            category: str("Category: 'project' or a user-scope category"),
            name: str("Skill name to remove"),
            force: bool("Must be true to delete"),
          },
          ["category", "name", "force"],
        ),
      },
      {
        name: "agents_show",
        impl: agents.show as V1Tool,
        input: object({ category: str("Category"), name: str("Skill name") }, ["category", "name"]),
      },

      // long-term memory (memory_*)
      {
        name: "memory_save",
        impl: memory.save as V1Tool,
        input: object(
          {
            scope: str("'project' or 'global'"),
            topic: str("Topic name (lowercase alphanumeric, '/' allowed)"),
            content: str("Memory content (markdown)"),
            mode: str("'save' | 'overwrite' | 'append'"),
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
        input: object({ scope: str("'project' or 'global'"), prefix: str("Topic prefix filter") }, ["scope"]),
      },
      {
        name: "memory_find",
        impl: memory.find as V1Tool,
        input: object(
          {
            scope: str("'project' or 'global'"),
            keywords: { type: "array", items: { type: "string" }, description: "Keywords; OR match, case-insensitive" },
          },
          ["scope", "keywords"],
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

      // tmux-backed background tasks (tasks_*)
      {
        name: "tasks_start",
        impl: tasks.start as V1Tool,
        input: object(
          { name: str("Task name"), command: str("Command to execute (omit to use .agents/services/<name>.sh)") },
          ["name"],
        ),
      },
      {
        name: "tasks_wait",
        impl: tasks.wait as V1Tool,
        input: object({ taskId: str("Task ID"), timeout: num("Timeout in seconds (default 60)") }, ["taskId"]),
      },
      {
        name: "tasks_log",
        impl: tasks.log as V1Tool,
        input: object(
          {
            taskId: str("Task ID"),
            tail: num("Return only the last N lines"),
            offset: num("Skip first N lines"),
            limit: num("Return at most N lines from offset"),
          },
          ["taskId"],
        ),
      },
      { name: "tasks_kill", impl: tasks.kill as V1Tool, input: object({ taskId: str("Task ID") }, ["taskId"]) },
      { name: "tasks_list", impl: tasks.list as V1Tool, input: object({}) },
      { name: "tasks_cleanup", impl: tasks.cleanup as V1Tool, input: object({}) },

      // NextCloud Talk venue tools
      {
        name: "talk_post_post",
        impl: talkPost as V1Tool,
        input: object({ text: str("The message to post to Talk, as-is.") }, ["text"]),
      },
      {
        name: "talk_delegate",
        impl: talkDelegate as V1Tool,
        input: object(
          { role: str("The target role name, e.g. `procon-docs`."), message: str("The instruction for that role.") },
          ["role", "message"],
        ),
      },
      { name: "talk_roles", impl: talkRoles as V1Tool, input: object({}) },
      {
        name: "nextcloud_deck",
        impl: nextcloudDeck as V1Tool,
        input: object(
          {
            action: {
              type: "string",
              enum: ["mine", "take", "create", "move", "boards", "stacks", "cards"],
              description: "What to do.",
            },
            board_id: num("Board to act on."),
            card_id: num("Card to act on, for 'take' and 'move'."),
            title: str("For 'create': the card title."),
            description: str("For 'create': optional body."),
            stack: str("For 'create' and 'move': stack title."),
            include_archived: bool("Include archived cards in listings."),
          },
          ["action"],
        ),
      },
      {
        name: "nextcloud_files",
        impl: nextcloudFiles as V1Tool,
        input: object(
          {
            action: { type: "string", enum: ["ls", "shares", "publish"], description: "What to do." },
            path: str("Defaults to '/shared/<title>.md' for publish."),
            content: str("For publish: the file body (markdown)."),
            title: str("For publish: filename to derive from."),
            note: str("Optional note attached to a share."),
          },
          ["action"],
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
