# agents_* tools and opencode SKILL.md requirements

## Project-scope bug: root cause found & fixed in dotfiles (needs rebuild)

Earlier state as of 2026-10-05: `agents_list(category="project")` and
`agents_update(category="project", ...)` worked, but `agents_categories` (and `agents_list` with
no category) still failed with `PROJECT_SCOPE is not defined`.

**Root cause (2026-10-17):** a refactor replaced the module const `PROJECT_SCOPE` with
`projectScope(ctx)` (project root must come from the tool ctx, not `process.cwd()`), but left
`hasProjectScope()` and the no-category branch of `agents_list` referencing the removed
`PROJECT_SCOPE`. Those two call sites are the only failures; the ctx-based handlers were fine.

**Fix applied** in `dotfiles/modules-hm/apps/opencode/agents.ts`: `hasProjectScope(ctx)` now uses
`projectScope(ctx)`, `categories.execute` takes `(_args, ctx)`, and the `agents_list` no-category
branch uses `projectScope(ctx)`. Takes effect only after `home-manager switch` (the installed
`~/.config/opencode/tools/agents.ts` is a nix-store symlink).

Fallback if it regresses: the project catalog is flat — `<repo>/.agents/skills/<name>/SKILL.md`.

## SKILL.md hard requirements (from https://opencode.ai/docs/skills/)

Each `SKILL.md` must begin with YAML frontmatter:

- `name` (required): must equal the containing directory name; `^[a-z0-9]+(-[a-z0-9]+)*$`;
  1-64 chars.
- `description` (required): 1-1024 chars. Write it specifically enough that the agent
  picks the right skill.
- Only `license`, `compatibility`, `metadata` (string->string map) are additionally
  recognized. **Unknown frontmatter fields are silently ignored.**

Search locations: `.opencode/skills/`, `~/.config/opencode/skills/`, `.claude/skills/`,
`~/.claude/skills/`, `.agents/skills/`, `~/.agents/skills/` -- each as `<name>/SKILL.md`.

A skill that does not show up: check the filename is `SKILL.md` in caps, frontmatter has
`name` + `description`, names are unique across locations, and no `permission.skill` `deny`.

## Trap

A `SKILL.md` that starts with `# Title` and no frontmatter still reads like plain prose, so
it is easy to miss. Treat "first line is not `---`" as the violation signal, and verify all
skills at once:

```bash
for f in .agents/skills/*/SKILL.md; do printf '%-55s ' "$f"; head -1 "$f"; done
```
