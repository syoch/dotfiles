# 協調作業ハーネスの改善バックログ

役割間協調（`role_send` / `role_list` / `session_wait` / メッセージ形式 / 検証手段）で各 role が
経験した摩擦の集約。

## TL;DR
- 摩擦項目の正本は NextCloud Deck ボード「**Agent Harness**」（board id 10）のカード 111–117（各カード 1 テーマ）。
  追加・修正は Deck 側で行い、移行の正本・設計は dotfiles project scope memory `design/harness-feedback`。
- 旧 A–G の統合バックログ・per-role の生データ（ocdesk / lead / procon-lead）・前例調査は同カードへ移行済み。
- 実装・実測済み: `role_list`（`project` / `all`）・`role_send`（`role` / `project/role` 横断）・`session_wait`・`server_restart`（すべて `roles.v2.ts`、`codemode:false`）。
- `server_restart` の落とし穴: ヘルパーを素の detached 子にすると systemd の `KillMode=control-group` で再起動時に殺される。`systemd-run --user --collect --unit=...` で **cgroup 外の transient unit** に移す。
