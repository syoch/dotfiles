# subagent 委譲の規約

## TL;DR
`subagent` は **`background: true` を既定**にし、**`model` を必ず明示する**（省略するとセッション既定へ静かに切り替わる）。モデルは `knowledge/logfare-provider` / `knowledge/opencode-provider` の live 値で選ぶ。子の最終報告は N 行以内（結果＋証拠パスのみ）。worker は `question` ツールを使わない。完了通知は親ターン終了まで届かない（正常）。

## 起動

- **`background: true` を既定**にする。実行中に別タスクが割り込んでも lead をブロックしない。
- **`model` を必ず明示する**（`model: "logfare/<id>"`）。省略・resume 時の省略は**セッション既定へ再解決**される（実測: 5 本が `logfare/glm-5.3` で走った）。**resume でも `model` を付ける**。
- モデルは `logfare` を優先。選定は両 provider の status live 値で行う:
  - logfare: `knowledge/logfare-provider`（`bin/logfare-status.py`）
  - opencode: `knowledge/opencode-provider`（`bin/opencode-status.py`）
- 既定は `logfare/deepseek-v4.1-flash-1017`。品質を比べたい時は `knowledge/model-bench-tool`。

## 並列と待機

- 直列の鎖（ビルド→実行→検証）は分割せず 1 セッションにまとめる。並列化してよいのは**互いにファイルが重ならない独立タスクだけ**。
- **worktree を分離して委譲する**（spawn 時に作成、検収後に削除）。手順は `conventions/delegate-worktree-workflow`。
- 完了通知が来るまでポーリング・sleep・進捗確認はしない。lead は別作業を進めるか応答を終える。
- 上限の詳細は `knowledge/logfare-provider`（Pro concurrent 24・**concurrency 超過は自動キューイング**・**リクエストレート 160/min は別枠**なので一斉起動は 429）。
- FL/Wine のレンダーは **prefix（slot）単位で並列可**。同じ slot は同時 1 本。着手前に「slot N を使います」と宣言する（`conventions/render-slots`）。

## 再開と中断

- **resume（same-session）を優先**: 同じ `sessionID` で再開すれば履歴・文脈が継がる。成果ゼロで死んだ場合も resume が効率的。
- **fresh spawn は resume 不能なときだけ**: セッションが無い / 破損 / resume 失敗。新 brief は完全に書き直す。
- **interrupt**: OpenChamber `:12002` の UI セッション Cookie を使う
  （`curl -c "$jar" -X POST -H 'Content-Type: application/json' -d '{"password":"'"$OPENCHAMBER_UI_PASSWORD"'"}' http://127.0.0.1:12002/auth/session` の後
  `curl -b "$jar" -X POST http://127.0.0.1:12002/api/session/<id>/interrupt`）。
  新 spawn を止めて旧セッションを再開する時に使う。
- 同一モデルで連続失敗したら別モデルへ切り替える（同一 `sessionID` へのフォローアップで `model` だけ変えれば進捗は保たれる）。

## 通知と意味論（opencode2・落とし穴）

- 子完了の通知は**親ターン終了まで届かない**。`synthetic` メッセージ（`metadata.source=subagent`、**子の出力全文 inline**）で届き次ターンで処理される。→ **子の最終報告を短くさせる**のが重要。
- 追いプロンプト（`delivery:"steer"`）もターン終了まで保留される（受理は即時 201、materialize はターン終了後）。
- `subagent` は `agent` 必須。`run` 終了は実行中の background 子を abort する。
- 子のリクエストは**親の session header を運ぶ**。モックで判別する時は `x-opencode-parent-session-id` の有無を見る。
- メッセージ時刻は `created` だけでなく `completed` を見る（ハング判定は `time.completed` の欠落）。

## 報告

- 子の結果は完了通知で自動的に親へ届く。**改めて送り直さない**。
- 子の最終報告は **N 行以内（結果＋証拠パスのみ）**。詳細はファイルに書く。
- ack は冪等 1 行: `[done] <task-id>: PASS (n checks) / <path>`。
- lead 間の直接連絡が必要な場合のみ、相手セッションへ直接 prompt を送る。先頭行は `From: <自分の識別子> (via direct)`。

## worker の制約

- worker は `question` ツールを使わない。判断に迷う点は最終報告の「申し送り」に書く。
- brief の時点で lead 実測（数値・パス・判定基準）を焼き込むのが根本策。
