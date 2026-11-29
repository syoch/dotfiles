# opencode のプロジェクトルート解決（process.cwd を使わない）

- カスタムツール：`execute(args, ctx)` の `ctx.worktree || ctx.directory` を基準にする
- プラグイン：`input.worktree || input.directory`、フック内は
  `client.session.get({ path: { id: sessionID } })` → `res.data.directory`
- **症状が出にくい**：TUI を repo 直下から起動すると cwd===worktree で正しく動く。
  WebUI（systemd unit）では cwd=$HOME になり、project 書き込みが `~/.agents/...` に静かに衝突する
- 実例：2026-08 に memory.ts / agents.ts / agents-bridge.ts の 3 ファイルで発生
