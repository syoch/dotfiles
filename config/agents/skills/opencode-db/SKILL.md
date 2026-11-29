---
name: opencode-db
description: Use when the opencode SQLite DB is the subject: it grew too large, you need past session content, or you must attribute files on disk to the session that wrote them. Not for editing application data.
---

# opencode-db

opencode の DB を読む・縮める・帰属を調べる。

## 判断

```
DB で何を知りたい？
├─ 何が容量を食っているか → references/opencode-db-size-management.md
├─ 過去セッションの内容 → references/db-session-history-query.md（10-17 以前のみ）
└─ /tmp の生成物がどのセッション由来か → references/db-artifact-attribution.md
```

## 参照

| `references/opencode-db-size-management.md` |
| `references/db-session-history-query.md` |
| `references/db-artifact-attribution.md` |

## やってはいけない

- **書き込みモードで開かない**（`mode=ro` / `-readonly` 必須。サーバが掴んでいる）
- **10-17 以降の履歴を DB で探さない**（V2 は `part` に書かない。API を使う）
- `VACUUM` を opencode 稼働中に実行しない
