# logfare プロバイダ: 同時リクエスト上限 = 6（現在）

## 現在の仕様（2026-11-08 ユーザー確認）

- **同時 6 リクエストまで並列可**。下記 2026-11-06 の「2 件」は
  **アカウント登録初期 24 時間だけの制限**であり、現在の仕様ではない。
- したがって「logfare subagent は 1 件ずつ」という古い運用ルールは**完全に廃止**。
- 残る制約は**レート制限（RPM / TPM）**のみ（下記 2026-11-07 の実測を参照）。
  並列数を増やすときは RPM/TPM の死亡に注意し、死んだら新規 spawn で再実行する。

## 歴史的記録: 登録初期 24h の上限 2（2026-11-06 実測・2 ラウンド確認）
- logfare アカウントは**同時進行リクエスト 2 件**まで。3 件目には `Your account already has 2 requests in progress. Wait for one to finish.` で即エラー（subagent は state=error で終了）。
- **2 つの logfare subagent を並行しても持続しない**: 2 ラウンド連続で片方（deepseek → glm-5.3 側）が数分以内にエラー終了、もう片方（qwen-3.8-27b 側）は生存。
  - ラウンド1: D(deepseek) + E(qwen) → D 死亡
  - ラウンド2: D(glm-5.3) + E2(qwen) → D 死亡
- 原因推測: カウンターの解放遅延（完了直後のリクエストがまだ計上される）+ 非 qwen モデルのリクエストが長いことによる重なり。または glm/deepseek 系のモデル別制限。

## 歴史的運用ルール（2026-11-06・現在は廃止）
- **logfare subagent は常に 1 件ずつ**。前が完了通知を出してから次を spawn すること。
- 2 件並列は「qwen + 非 qwen」でも不可と実測された（2 ラウンド連続失敗）。
- lead セッション自体が logfare モデルの場合、lead のターン中もリクエスト 1 件を消費する可能性あり（並行窓を短くする = lead の応答を短く）。
- 並列が必要なら**別プロバイダ**（opencode-go / google / openrouter）に分散させる。
- 失敗したら: 生存している方を待ってから、死亡タスクを新規 spawn（context 継承しない）。

## モデル状況（2026-11-06）
- 速度: qwen-3.8-27b が最速（ユーザー報告）。qwen は並行衝突で生存率が高い（実測 2/2）。
- GLM 系（glm-5.3 / glm-5.3-flash）は動作するが不安定（ユーザー報告＋並行で 2 回連続死亡）。単独運用なら再試行の価値あり（重い実装タスク向け最有力）。
- nemotron-3.5-super-vl-free は free 上限到達（2026-11-06 時点）。

# 運用方針（2026-11-06 ユーザー指示）

## logfare budget 問題への対処
- logfare の予算（quota）エラーが出たら、**無料モデルを適当に探してそれで委任して OK**（ユーザー承認済み）。
- 選定基準: 性能と速度が出るもの（リリース日が新しいもの ／ サイズが大きいものを優先）。
- 2026-11-06 時点の無料モデル（新しい順）:
  1. opencode/crouton-alpha-free（2026-11-03、最新）← 第一候補
  2. opencode/pulse-alpha-free（2026-11-02）
  3. opencode/flint-40b-free（40B サイズ明示、次点）
  4. opencode/nemotron-3.5-super-vl-free（**free 上限到達済みで使用不可の実績あり**）
  5. opencode/beam-free / mimo-v2.6-flash-free / deepseek-v4.1-flash-free / glm-5.3-flash-free
  6. opencode-go/iceman-contributor-free
  7. openrouter/*:free 系（flint-v1.0:free, xing4.0-29b-a4b:free 等）
- opencode 無料系にも free 上限（レート制限）があるため、死亡したら次候補に変えて再 spawn。

## logfare が使えるとき（2026-11-06 時点の記録・現在は下記「上限変更」が優先）
- ~~logfare サブagent は常に 1 件ずつ~~ → 2026-11-07 以降は 6 並列可（本ノート冒頭）。

# 上限変更（2026-11-07 ユーザー指示）

- **logfare に 6 個まで並列リクエストを送れる**（ユーザー明言「6 個まで並列してリクエストを送信できます。効率化できるところはしていきましょう」）。
- 上記「1 件ずつ」運用ルールは**廃止**。並列 spawn は 6 件まで可。
- 経緯: 2026-11-06 実測では 2 件同時で衝突したが、翌 11-07 にユーザーが上限 6 を明言。アカウント側の制限変更と解釈する。
- 実測注意: 並列で衝突エラー（`Your account already has N requests in progress` 等）が出た場合のみ、旧知見（1 件ずつ逐次）に戻すこと。

## RPM 制限の実測（2026-11-07 追記）

- 6 並列（worker 5 + lead セッション）で運用開始した直後、1 worker（glm-5.3）が
  `AiError: rate limiting: inference request per min rate reached` で state=error で即死。
- **同時進行 6 件の上限とは別に「分あたり推論リクエスト数 (RPM) の制限」が存在する**。
  複数 agent が同時に活発に推論すると 1 個が犠牲になる（最初に spawn した glm-5.3 worker）。
- 対処: **同じセッションを再開する**（`subagent(sessionID=...)` で「続きを」と送る）。レート制限は再開不能ではなく context も保持されているので、新規 spawn して読み直させるのは無駄。Ghidra 等の長時間 shell 実行中は推論リクエストが発生しないため、少し待ってから再開すれば自然と RPM は緩和される。
- 短時間に 2 回連続で同じタスクが rate limit 死亡する場合は、spawn を 1 本ずつに戻し、完了通知を待ってから次を投入すること。

## レート制限死亡の 2 例目（2026-11-07 追記）

- 1 例目: savestate-tags（glm-5.3）= "inference request per min rate reached"（RPM）。即再 spawn で成功。
- 2 例目: ctrlsurf-code（glm-5.3）= "Serverless token-per-minute limit reached"（**TPM**）。3 worker 並列中に発生。
- 教訓: logfare は RPM と TPM の**両方**のレート制限がある。並列 3〜5 worker で glm-5.3 が同時に活発に推論すると、どれか 1 個が犠牲になる。
- **再開は同じセッションで**（2026-11-08 ユーザー指示）: レート制限死は「失敗」ではなく「中断」。
  `subagent(sessionID=...)` に続きを頼めば、作業ツリー・判断・既読ファイルがそのまま残る。
  新規 spawn は context を捨てて読み直すので、**セッション自体が失われた場合の最終手段**。
- 補助: 成果物はファイルに残るため、万一セッションが失われても「既存成果物を確認して
  再利用する」指示で実質レジュームできる。

## Logfare Pro の同時実行数（2026-11-09 実測追記）

- **Logfare Pro アカウントの同時実行は実測 3 件**。4 件目の spawn で
  `Your account already has 3 requests in progress` で即エラー（subagent は state=error）。
- 上記 11-07 の「6 並列可」は一般枠の理論値。**Pro では実効 3** として計画すること。
- 運用: lead が 3 本 spawn したら、完了通知（ack）が来るまで追加 spawn しない。
  4 本目が必要な場合は枠が空くまで待つか、別プロバイダへ分散。
