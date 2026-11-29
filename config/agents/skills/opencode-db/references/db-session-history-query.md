# Query opencode session history

**まずどちらの経路かを決める**（2026-10-29 実測）:

| 対象 | 経路 |
|---|---|
| 直近（10-17 以降） | **HTTP API**（`GET /api/session/<id>/message?limit=200`）。skill `opencode/code-mode-http` |
| 10-17 以前の履歴 | SQLite `part` / `message`（本 skill） |

`part` / `message` / `session` テーブルは **2026-10-17 12:57 で停止**している。
V2 は `event` に集約状態だけを持つため、DB を見て「無い」と判断しないこと。

## When to use
- 10-17 以前のセッションで「何を聞かれ、何をしたか」を復元する
- セッションのタイムラインやメッセージの流れを見る
- opencode のストレージ構造を調べる

## Procedure

1. **DB を特定**（現行は `opencode.db`。`opencode-stable.db` は旧チャネル）:
   ```
   ls -la ~/.local/share/opencode/
   ```

2. **sqlite3 は HM の `pkgs.sqlite` で入る**。無ければ `nix shell nixpkgs#sqlite -c ...`。
   読み取り専用のラッパーを使うと事故が減る:
   ```
   ~/dotfiles/scripts/ocdb "select count(*) from part"
   ```

3. **まずスキーマを見る** — バージョンで変わる:
   ```
   SELECT sql FROM sqlite_master WHERE name IN ('session','message','part');
   ```
   - `session`: id, parent_id, title, directory, time_created, time_updated
   - `message`: id, session_id, time_created, data (JSON)
   - `part`: message_id, time_created, data (JSON; `type=='text'` が本文)

4. **セッションを特定**:
   ```
   SELECT id, parent_id, title, directory FROM session WHERE directory='<cwd>'
   ```

5. **user メッセージを列挙**（`data` の JSON を抽出）:
   ```
   SELECT id, time_created, data FROM message
   WHERE session_id='...' AND json_extract(data,'$.role')='user' ORDER BY time_created;
   ```

6. **本文を取る** — `message.data` はメタデータ、本文は `part`:
   ```python
   for (pdata,) in cur.execute("SELECT data FROM part WHERE message_id=? ORDER BY time_created", (mid,)):
       p = json.loads(pdata)
       if p.get('type')=='text': texts.append(p.get('text',''))
   ```

7. **タイムスタンプは epoch ミリ秒** — `datetime.fromtimestamp(ts/1000)`。

8. プレビューは `substr(data,1,200)`、全文が要るなら `data` を丸ごと読む（切り詰めはフィールドを隠す）。

## Pitfalls
- **10-17 以降は 0 件**。期間を広げても出てこない（API を使う）
- `opencode2.db` は破損していて全走査で `database disk image is malformed` になる
- `message.data` は JSON 文字列。`json.loads` してから `role`/`time` を読む
- `part` は `message_id` で紐づく（メッセージ PK ではない）。各自 `time_created` を持つ
- 5000+ メッセージのセッションがある。`time_created` で絞る／メッセージ単位で引く
- `json_extract(data,'$.role')` が効かない行もある。1 行覗いてから複雑なクエリを書く
- フィルタが最後の活動より後だと 0 行。範囲を広げてから「無い」と結論する

## Verification
- スキーマクエリがテーブルを返す（Python sqlite3 が動く証明）
- 既知のセッション id で期待どおりの title/directory が返る
- 抽出した user テキストがタイムスタンプ順に並ぶ
