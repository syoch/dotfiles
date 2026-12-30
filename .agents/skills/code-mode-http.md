---
name: code-mode-http
description: Use when investigating or operating opencode (or any HTTP service) from Code Mode `execute`: what the runtime can reach (fetch only, no bash/fs), the verified API surface, returning under ~1KB.
---

## いつ使うか

- 大量の JSON を集計したいが、生データを context に載せたくないとき
- opencode 自体（セッション・メッセージ・コスト）を調べる／操作するとき
- Deck / OCS / GitHub など HTTP API を、認証プリアンブル付きの python heredoc なしで叩きたいとき
- 「シェルで書くより JS の方が素直」なデータ加工（配列・グルーピング・正規表現）

**使えないもの**（実測: `search()` で 0 件）: `bash` / `shell` / `read` / `glob` / `grep` / `sqlite`。
ファイル I/O・サブプロセス・DB 読み書きは Code Mode では不可能。そこはシェル側に残す。

## 手順

1. まず `execute` の中で `search({query:"..."})` を呼び、必要なツールが本当にあるか確認する
   （カタログは部分集合。推測でパスを書かない）
2. HTTP は `fetch` で直接。OpenChamber `:12002` は UI セッション Cookie 必須
   （Basic auth は不可）:
   ```js
   const base = "http://127.0.0.1:12002";
   const auth = await fetch(base + "/auth/session", {
     method: "POST",
     headers: { "Content-Type": "application/json" },
     body: JSON.stringify({ password: OPENCHAMBER_UI_PASSWORD }),
   });
   const cookie = auth.headers.get("set-cookie")?.split(";")[0];
   const get = async (p) => (await fetch(base + p, { headers: { Cookie: cookie } })).json();
   ```
   パスワードは `components/vm/agent-vm.nix` の `serverPassword`
   （`OPENCHAMBER_UI_PASSWORD` として同じ値）。skill に直書きしない。
3. 並列取得は 5–6 本ずつ（`Promise.all` をバッチで回す）。50 セッションで 3 秒程度
4. **集計してから返す**。生データを return すると context を食い、シェル版と変わらなくなる

```js
const out = {};
for (const s of (await get("/api/session")).data) {
  for (const m of (await get(`/api/session/${s.id}/message?limit=200`)).data)
    for (const c of m.content || [])
      if (c.type === "tool") out[c.name] = (out[c.name] || 0) + 1;
}
return out;  // 数百バイト
```

### 検証済みの opencode API（2026-10-29, opencode2 2.0.32）

| エンドポイント | 結果 |
|---|---|
| `GET /api/session` | 200, `{data:[...]}`（id / directory / cost / tokens / time） |
| `GET /api/session/<id>` | 200, `{data:{...}}` |
| `GET /api/session/<id>/message?limit=200` | 200, `{data:[msg]}` |
| `GET /api/session/<id>/messages` | **404**（複数形は無い） |
| `?limit=500` / `?limit=-1` | **400**（上限は 200 未満） |
| `?offset=N` | **無視される**（同じ先頭ページが返る） |
| `POST /api/session?directory=<abs>` | 201, `{data:{id}}` |
| `DELETE /api/session/<id>` | 204 |

メッセージの形：`m.type`（assistant/user/compaction…）、**`m.content[]`**（`parts` ではない）、
assistant には `m.tokens{input,output,reasoning,cache.read}` と `m.cost` が付く。
tool 要素は `{type:"tool", name, state:{status,input,metadata}}`。

## 検証方法

- 返り値のサイズを意識する：生データ数十 MB を取得しても return が 1 KB 未満なら成功
- 同じ集計をシェル版（DB/スクリプト）と突き合わせる。例：`token-report-api` と `token-report`
- 実行時間を `Date.now()` で測る（タイマー API は無いが Date は使える）

## 落とし穴

- **`offset` が効かない**ので、1 セッション 200 メッセージより古い履歴は API から取れない
- `state.metadata.output` が無い呼び出しが多い（`status,truncated,exit` のみ）。出力量は過小評価
- 認証なしは 401（ローカルでも）。`POST /auth/session` で `Set-Cookie` を取り、以降 `Cookie` ヘッダで送る
- FS もサブプロセスも無いので、`nix` / `git` / `sqlite3` は呼べない → シェルに委譲
- 大量 fetch はメモリと時間を食う。数百 MB 級は分割するか CLI にする
- 監視系（`systemctl` 等）は無い。サービス状態は HTTP 応答かシェル側で見る
