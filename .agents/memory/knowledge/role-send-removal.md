# role_send 削除時の教訓（E2E）

- `POST /api/session/<id>/prompt` は未知セッションに **404 SessionNotFoundError**。
  in-process 版（`ctx.session.prompt`）は自動作成していた
- テストで他セッションへ送る場合は `opencode run --session <id>` で事前作成する。
  mock の role 別カウンタにより台本の消費順序は変わらない
