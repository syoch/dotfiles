# opencode の使用量計測は API が正（DB は 10-17 で止まっている）

## 事実（2026-10-29 実測、opencode2 2.0.32）

- `~/.local/share/opencode/opencode.db` の `part` / `message` / `session` は
  **2026-10-17 12:57 が最終**。それ以降のセッションは入っていない。
- `event` テーブルは現行セッション 1 本の**圧縮状態**のみ（1,286 行、`created` は NULL）。
  V2 は append-only ログではなく集約状態を保持する。
- `opencode2.db`（3.6GB）は `database disk image is malformed` で全走査できない。
- したがって `token-report`（`part` を読む）は **10-17 以降 0 件**を返す。数字が急に
  減ったらこれを疑う。

## API が権威（basic auth 必須）

- `GET /api/session` → `{data:[{id,directory,cost,tokens,time}]}`
- `GET /api/session/<id>/message?limit=200` → `{data:[msg]}`
  - **上限 200**（`?limit=500`/`-1` は 400）、**`offset` は無視**される
  - `/messages`（複数形）は 404
  - メッセージは `m.content[]`（`parts` ではない）
  - tool 要素は `{type:"tool", name, state:{status,input,metadata}}`
  - assistant には `m.tokens{input,output,reasoning,cache.read}` と `m.cost`
  - `state.metadata.output` は無いことが多い（`status,truncated,exit` のみ）
- 認証: `Basic base64("opencode:<OPENCODE_SERVER_PASSWORD>")`。ローカルでも 401。
  パスワードは HM `modules-hm/apps/opencode.nix` の `serverPassword`。

## 実装

- `config/agents/skills/opencode/token-usage-report/scripts/token-report-api`
  （Python stdlib。`--days/--top/--json`。実トークンとコストを出す）
- Code Mode からは `fetch` で同じ API を叩ける（`opencode/code-mode-http` skill）。
  実測: 50 セッション / 3,716 メッセージ / 56MB を取得して **返却 1KB 未満・3 秒**。
  生データを return しないのが要点。

## 落とし穴

- API は「直近 200 メッセージ」しか返さないので、長いセッションの古い部分は
  どちらの経路でも取れない。**期間比較は 200 メッセージに収まる範囲で行う**
- Code Mode には `bash`/`read`/`sqlite` が無い（`search()` で 0 件）。FS・DB・
  サブプロセスはシェル側（`scripts/ocdb`）に残す
