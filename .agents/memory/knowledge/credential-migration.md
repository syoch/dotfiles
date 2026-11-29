# LDAP／role 資産の削除記録（2026-10-29 実行済み）

- エージェント LDAP 20 uid＋project group 7 件を削除。残りは admin のみ
- NC 側 orphan 行は残置（LDAP 同期に任せる）。`agent_role` テーブルは DROP 済み
- `~/.config/talk-venue/` は空にした（死んだ secrets の除去）
- 落とし穴：リモート実行は echo で件数を確認できる形にし、ループ変数展開に頼らない
  （変数ループが 1 件しか動かない事故あり。DN 明示で再実行して全削除を確認）
