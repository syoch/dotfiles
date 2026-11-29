# agents_* tools and opencode SKILL.md requirements

## TL;DR
- `agents_*` の project スコープには 2 つの既知バグがあった: (1) `PROJECT_SCOPE` 参照残り（`hasProjectScope` と category なし `agents_list`）は ctx ベースの `projectScope(ctx)` に修正済み（HM switch で反映）、(2) `agents_add(category="project")` はカテゴリ検証が project スコープを見ずに失敗する。
- 回避策: プロジェクトカタログはフラットなので `<repo>/.agents/skills/<name>/SKILL.md` を直接書けばよい（`.agents/skills/` を掘れば次ターンで自動的に載る）。
- SKILL.md は frontmatter の `name`（= ディレクトリ名）+ `description` が必須。unknown フィールドは無言で無視される。

## Project-scope bug: root cause found & fixed in dotfiles (needs rebuild)

`agents_list(category="project")` と `agents_update(category="project", ...)` は動くが、
`agents_categories`（および category なしの `agents_list`）は
`PROJECT_SCOPE is not defined` で失敗する。

**Root cause:** a refactor replaced the module const `PROJECT_SCOPE` with
`projectScope(ctx)` (project root must come from the tool ctx, not `process.cwd()`), but left
`hasProjectScope()` and the no-category branch of `agents_list` referencing the removed
`PROJECT_SCOPE`. Those two call sites are the only failures; the ctx-based handlers were fine.

**Fix applied** in `dotfiles/modules-hm/apps/opencode/agents.ts`: `hasProjectScope(ctx)` now uses
`projectScope(ctx)`, `categories.execute` takes `(_args, ctx)`, and the `agents_list` no-category
branch uses `projectScope(ctx)`. Takes effect only after `home-manager switch` (the installed
`~/.config/opencode/tools/agents.ts` is a nix-store symlink).

## project カテゴリは `agents_add` では作れない

`agents_categories` は `scopes.project = ["project"]` を返すのに、
`agents_add(category="project", ...)` は
`category 'project' not found. Run agents_categories for valid categories.` で失敗する
（カテゴリ検証が project スコープを見ていない）。

**回避策（これで動く）**: プロジェクトカタログはフラットなので
`<repo>/.agents/skills/<name>/SKILL.md` を直接書く。`.agents/skills/` を掘れば
agents-bridge が次ターンで自動的にカタログへ載せる（実績あり）。
frontmatter は `name`（ディレクトリ名と一致）+ `description` のみでよい。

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

検証はこれで一括（frontmatter の name がディレクトリ名と一致するか）:

```bash
for f in .agents/skills/*/SKILL.md; do
  d=$(basename $(dirname "$f")); n=$(sed -n '2p' "$f" | sed 's/^name: *//')
  printf '%-28s first=%-4s %s\n' "$d" "$(head -1 "$f")" "$([ "$d" = "$n" ] && echo OK || echo NG)"
done
```
