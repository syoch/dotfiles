# 協調作業ハーネスの改善バックログ

目的: role 間協調（`role_send` / `role_list` / メッセージ形式 / 検証手段）で各 role が経験した
摩擦を集約し、「より短い文で同じことを達成できる」ようハーネスを整備する。
状態ラベル: `修正済` / `実装可(dotfiles)` / `upstream要`

---

# 統合バックログ（テーマ別・重複統合済み）

> **2026-10-21 移行**: A–G の項目は NextCloud Deck ボード **「Agent Harness」（board id 10）** の
> カードへ移行済み（card 111–117、各カードが 1 テーマ。correction を含む個別項目は
> カード description の「移行元の項目」節を参照）。**この節は正本ではない**。
> 追加・修正は Deck 側で行い、ここは参照に留める。
> 移行の正本・設計: dotfiles project scope memory `design/harness-feedback`

<details><summary>移行前の A–G（2026-10-17 スナップショット、参照用）</summary>



## A. 検証の定型化と後始末ゼロ 【優先1】
- **検証が最も重い**（一時サーバ/一時プロジェクト/run/ログ grep/セッション削除 13 件、かつ両者が二重検証）
  → `opencode run --ephemeral`・`--session-tag`＋`session delete --tag`（upstream）／`verify:` ブロックを
  ハーネスが実行して成否を添付（実装可） 出典: ocdesk#4
- **PR ごとに check/test/lint を手で並べた** → `make verify` に統合し結果は定型フィールド 出典: procon#11
- **skill が現行 CLI と乖離**（`opencode export --pure` / `opencode db` は存在しない。22 セッションを
  失敗コマンドで 1 周） → skill に `verified_with`（版）＋ probe 1 コマンド、実行前 probe 必須 出典: procon#1
- **検証式の不成立**（JSON 件数 = DB 件数 は現行 export で不成立） → 「DB ⊆ export」の包含で見る 出典: procon#2
- **フィクスチャの後始末を忘れた／ID にプロジェクト ID を混ぜるミス** → 一時セッション＋一時 role を
  自動で消す fixture ヘルパー 出典: lead#6

## B. 依頼・委任のテンプレート 【優先2】
- **依頼の前提・デプロイ段取りを毎回全文で書いた** → 手順を 1 回宣言（`.agents/deploy/<project>.md`）し
  ハーネスが展開、依頼は `deploy: ocdesk@81c3464` 出典: ocdesk#1
- **委任のたびに同じ規約**（15 回 × 300〜600 字: マージ禁止・worktree の場所・`closes #N` 不要）
  → プロジェクト brief を 1 箇所に、委任は差分だけ 出典: procon#5

## C. 1 情報源化（再掲の排除）【優先3】
- **同じ内容を 4 箇所に書いた**（role_send / Deck / 共有フォルダ / チャット） → `role_send {publish:true}` で
  長文は自動公開し本文は 3 行＋リンク 出典: ocdesk#3
- **role の報告を human へ再掲**（内容が 2 倍） → role の報告は直接届ける。lead は差分と判断だけ 出典: procon#4
- **同じ結果表を 3 通で再掲**（24 行など） → 構造化ステータス（state/artifact/blocker/next）、変化分だけ、
  表は参照で 出典: procon#6
- **長文の転送**（ocdesk の報告をほぼ全文転送） → 共有先に置き、メッセージは 1 行リンク 出典: lead#5
- **ack が無く同じ長文を再送** → ack 1 行、未 ack のときだけ再送 出典: procon#7
- **本文に毎回自己紹介**（`From:` は自動付与済みで冗長） → 送信 role・論理プロジェクト・返信先を自動付与 出典: lead#4

## D. 宛先・可視性（role / session の解決と状態）【優先4】
- **role_list が自 role のみ→role_send 失敗**（別プロジェクトの role が見えない） → 横断一覧＋`project/role`
  限定名 ＝ **修正済**（論理プロジェクト名で束ねる） 出典: ocdesk#2
- **相手が処理中か・読んだか・返信したかが見えない**（fire-and-forget） → 送信時に queued/running を返す、
  返信時に送信者へ 1 行通知 ＝ 完了待ちは **`session_wait` で解消（実測済）**、状態表示は未 出典: ocdesk#2 / lead#3
- **現行セッション ID が取れない**（アーカイブで自分を除外できず、誤ると自分を削除） → current session id を
  返す API/ツール＋削除時の自動除外 出典: procon#3（upstream要）

## E. プラグイン／再起動の可視性と復帰 【優先4】
- **再起動で自セッションが落ちる**（手動 tmux＋再開プロンプト送信を 2 回忘れた） → **修正済**:
  `server_restart` ツール（実測済） 出典: lead#1
- **HM 切替で store path が変わるとロード失敗し、失敗がキャッシュ**されて再起動が必要
  → 変更検知時に新パスをロード／安定パス化（upstream。HM 側の自動再起動でも緩和可） 出典: lead#2 / ocdesk#5
- **plugin list が稼働中サービスの状態を映さない**（`--server` は無く project スコープ表示）
  → `plugin list --server` に id/実体/status/失敗理由/ロード先、`run` 起動時のロード数 1 行 出典: ocdesk#5 訂正
- **同一 `plugin.id` を global と project の 2 箇所からロードすると片方が無言で無効化**
  → 重複時に警告 出典: ocdesk 追記⑥

## F. 識別子・チャネルの統一 【優先5】
- **チャネルの増減**（`talk_post_post` が消え、`bash`→`shell`、`filePath`→`path`） → チャネル 1 本化＋廃止時は警告 出典: ocdesk#6
- **識別子の混在**（role 名 / セッション ID / plugin id / サービス名） → `project/role`・`service:`・`plugin:` に統一 出典: ocdesk#6
- **`nextcloud_deck` の `stack` がタイトル文字列**（存在しない名前を書くと不明） → 列挙可能にして `stack_id` で受ける 出典: ocdesk#6
- **アーカイブ後の削除で role が未結合になる**（解除の単位が無い） → retire 操作を 1 手で
  ＝ **手順化済**（`talk_bind`/`agent_role` 行の削除＋room/LDAP の手順を memory に記載） 出典: procon#12

## G. memory・作業ディレクトリの衛生 【優先5】
- **memory の新旧矛盾**（role が「準備段階」と報告、実際は本番稼働） → memory に `updated_at`/`supersedes`、
  読む側は最新優先＋矛盾警告 出典: procon#8
- **`/tmp/opencode/<proj>` に約 300 ファイルで索引が無い** → プロジェクト別 `/tmp` マニフェストを自動更新 出典: procon#9
- **出力の暴走が 1 回**（自己回復に数ターン） → 反復検出・出力上限・早期カット 出典: procon#10

</details>


# 実測済み（このハーネスで解決したもの）
- `role_list`（`project` / `all`）・`role_send`（`role` / `project/role`、横断検索）・**`session_wait`**・**`server_restart`**
  （すべて `roles.v2.ts`、`codemode:false` でモデルから直接呼べる）
- 実測: 横断配送 `dotfiles-lead → procon/procon-lead`、`session_wait` で相手の完了待ち→返信読取、
  `server_restart` で再起動→自動復帰
- **落とし穴**: `server_restart` のヘルパーを素の detached 子にすると systemd の `KillMode=control-group` で
  再起動時に殺され復帰しない → `systemd-run --user --collect --unit=...` で **cgroup 外の transient unit** に移す

---

# 出典ごとの生データ

## 出典: dotfiles-ocdesk (2026-10-17)
実体験: V2 プラグイン修正 → catalog sync 実装 → デプロイ依頼 → 反映確認（往復 4 通・100 行以上）

| # | 摩擦（実際に起きたこと） | 改善案 | 1 行の理想形 |
|---|---|---|---|
| 1 | 依頼の前提・デプロイ段取りを毎回全文で書いた | 手順を 1 回宣言（`.agents/deploy/<project>.md`） | `deploy: ocdesk@81c3464` |
| 2 | `role_list` が自 role のみ→`role_send` 失敗。相手の状態・既読・返信有無が見えない | 全プロジェクト横断＋`project/role` 限定名＋状態表示 | `dotfiles-lead: deploy ocdesk@81c3464` |
| 3 | 同じ内容を role_send / Deck / 共有フォルダ / チャットへ 4 回書いた | `role_send {publish:true}` で長文は自動公開 | 1 情報源＋リンク |
| 4 | 検証が最も重い（一時サーバ等＋セッション削除 13 件、両者二重検証） | `--ephemeral` / `--session-tag` / `verify:` 代行 | `deploy: … / verify: api/catalog=469 & synced<60s` |
| 5 | 稼働中サービスの plugin ロード失敗が `plugin list` で無言。`--standalone` 無しではロードされない点も無警告 | `plugin list --server` に status/失敗理由/プロセス | — |
| 6 | 途中で `talk_post_post` が消え `bash`→`shell` 等の変更。識別子の混在。deck の `stack` がタイトル文字列 | チャネル 1 本化＋廃止警告、識別子の統一、stack は列挙＋id | — |

優先順（ocdesk）: ① ephemeral ② `verify:` 代行 ③ `deploy:` テンプレート ④ role 横断/状態 ⑤ plugin status

追記 (集約後の確認): 訂正⑤ = `plugin list` に `--server` は無く project スコープ表示のため稼働中サービスの
状態を映さない／追加⑥ = 同一 `plugin.id` を global と project の 2 箇所からロードすると片方が無言で無効化。

## 出典: dotfiles-lead (2026-10-17)
| # | 摩擦（実際に起きたこと） | 改善案 |
|---|---|---|
| 1 | 再起動で自セッションが落ち、tmux＋再開プロンプトが必要（2 回忘れた） | `restart_self` プリミティブ ＝ **`server_restart` として実装・実測済** |
| 2 | HM 切替で store path が変わると稼働中サーバーが `Cannot find module …` で失敗し、失敗がキャッシュされる | 変更検知時に新パスをロード／安定パス化 |
| 3 | `role_send` が片方向で相手の状態・返信有無が見えず、相手セッションを API ポーリングした | 送信時に queued/running、返信通知 ＝ 完了待ちは **`session_wait` で解消** |
| 4 | 本文に毎回「〜です」と自己紹介を書いた（`From:` は自動付与済み） | 送信 role・論理プロジェクト・返信先を自動付与 |
| 5 | 長文の転送（ocdesk の進捗報告をほぼ全文転送） | 成果物は共有先、メッセージは 1 行リンク |
| 6 | 検証フィクスチャの後始末を一度忘れた／ID にプロジェクト ID を混ぜるミス | 一時セッション＋一時 role の自動後始末 |

## 出典: procon-lead (2026-10-17)
実体験: 発表資料・実装 PR・後片付け（委任 15 回前後、role 8、session archive 22 件）

| # | 摩擦（実際に起きたこと） | 改善案 |
|---|---|---|
| 1 | skill が現行 CLI と乖離（`opencode export --pure` / `opencode db` は無い）。22 セッションを失敗コマンドで 1 周 | skill に `verified_with`＋ probe 1 コマンド、実行前 probe 必須 |
| 2 | skill の検証式「JSON 件数 = DB 件数」が現行 export で不成立 | 「DB ⊆ export」の包含で検証、省略分は DB から補完 |
| 3 | 現行セッション ID を取れない（アーカイブで自分を除外できず、誤ると自分を削除） | current session id を返す API/ツール＋削除時の自動除外 |
| 4 | role の報告をほぼ同内容で human へ再掲（内容が 2 倍） | role の報告を直接届け、lead は差分と判断だけ |
| 5 | 委任のたびに同じ規約を書いた（15 回 × 300〜600 字） | プロジェクト brief を 1 箇所に、委任は差分だけ |
| 6 | 同じ結果表を 3 通で再掲（#133 で約 24 行など） | 構造化ステータス（state/artifact/blocker/next）、変化分だけ |
| 7 | 受領確認が無く、同じ長文を丸ごと再送した | ack を 1 行、未 ack のときだけ再送 |
| 8 | memory の新旧矛盾（「準備段階」報告 vs 実際は本番稼働） | memory に `updated_at`/`supersedes`、最新優先＋矛盾警告 |
| 9 | `/tmp/opencode/procon` に約 300 ファイル、索引が無い | プロジェクト別 `/tmp` マニフェストを自動更新 |
| 10 | 出力の暴走が 1 回（無意味な文字列を大量生成、自己回復に数ターン） | 反復検出・出力上限・早期カット |
| 11 | PR ごとに check / test / lint を手で並べた | `make verify` 1 つに統合、結果は定型フィールド |
| 12 | アーカイブ後の削除で role セッションを消すと venue のロールが未結合になる（解除の単位が無い） | retire 操作（role 解除＋セッション退避を 1 手で） |

優先順（procon）: ① skill の probe ② role 報告の直接配送 ③ 委任テンプレ＋brief ④ current session id ⑤ 構造化ステータス
共有先: `/shared/procon-harness-improvements.md`（全文）

## 前例調査（2026-10-17）
各項目のネット上の前例は **Deck board 5「dotfiles tasks」の各カードのコメント**に記録した（散らからないように）。
要点のみ:

- **検証の定型化＝前例は強い**: SWE-bench は「既存 unit test の実行」でエージェントの解を判定。TDAD (arXiv 2603.17973) は修正前に検証対象テストを決めさせ回帰を 70% 削減（"regression as a first-class metric"）。検証ギャップ調査 (arXiv 2608.05179) は LLM-as-judge が gameable とし、**生成側が書けない実行可能テスト**だけが信頼できるとする。→「checks をリポジトリに置く」は主流。
- **`make check` / `make verify`**: リポジトリ慣習として広く存在（mesa3d、rstest-bdd の roadmap 等）。
- **runbook as code**: 手順をリポジトリ内 markdown に置き、コマンドはコピペ可・期待出力を併記、段階的自動化（手順書→コマンド→スクリプト→オーケストレーション→自己修復）。"Config as Code for Runbooks" という製品機能も。
- **role の状態/直接通信**: LangGraph の handoffs（state-driven）、AutoGen の actor/message passing、Blackboard の共有 working state、A2A のレジストリ標準化。
- **systemd-run で再起動を生き延びる**: 公式 docs に "clean and detached execution environment" と明記（`server_restart` の実装は定石）。
- **memory の supersedes**: Infini Memory (arXiv 2606.10677) が memory conflict と recency override を定式化、Mem0 は読み取り時競合解決、Letta は git-backed memory（MemFS）で版履歴。
- **前例が弱い（独自色が強い）**: 同一 plugin.id の重複警告、`/tmp` マニフェスト、role retire の 1 手操作、ack 1 行の規約。
