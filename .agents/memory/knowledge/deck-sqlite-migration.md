# 摩擦ループの記録先（SQLite）

- DB：`$XDG_DATA_HOME/opencode/harness/harness.db`（`verify.db` と分離。gc 巻き添え防止）
- スキーマ：`findings(fingerprint TEXT PRIMARY KEY, title, detail, source,
  status, stack, created, updated, measurement)`
- seed 規則：manual のみ。scan は再検出に任せる。除外は Done 列・Rejected・`[scan]` 付き
- fingerprint は description の `fingerprint: ` 行、無ければ `manual-card-<id>`
- 運用：timer（月曜 09:00）が `scan --create` を書き込む。Board 10 は凍結
  （ダンプは archive 済み）。手順は skill `harness-feedback`
