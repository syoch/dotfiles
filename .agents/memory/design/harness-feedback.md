> 2026-10-29 注記：記録先は SQLite（`harness.db` の `findings`）に移行済み。
> Deck 前提の記述は歴史的記録として残す。現行は skill `harness-feedback` と
> memory `knowledge/deck-sqlite-migration.md` を見ること。

# ハーネス・フィードバック基盤（Deck 正本 / ステートレス検出） — 2026-10-21（正本）

改善バックログの**唯一成正本は NextCloud Deck ボード「Agent Harness」（board id 10）**。
このドキュメントは**設計と実装の正本**（何を作るか・どう作るか・どう測るか）。

関連: global memory `design/agent-harness-feedback`（旧バックログ。移行後は参照のみ）、
`design/verify-harness`（check の置き場所・hermetic な_LIB の考え方）。

## 目的

エージェント環境（プロンプト・skills・tools・plugins・verification・委任）の摩擦を
**発生時に 1 コマンドで記録**し、**効果測定まで閉じる**。

非目的:
- 新しい DB / キュー / state ファイルを作らない（**可変状態は Deck ボードのみ**）
- 新しい資格情報・新しい role 行を作らない
- ストアをシステムプロンプトに注入しない

## 決定事項

| 項目 | 決定 | 理由 |
|---|---|---|
| 正本 | Deck ボード「Agent Harness」（id 10） | 取り回しが良い・スマホ/Web で完結・コメントが履歴 |
| 状態 | スタック = Inbox / Triage / Accepted / Doing / Measure / Done / Rejected / Upstream | スタックが状態機械。DB が要らない |
| 認証（対話） | セッションの role の NC credential（`agent_role.nc_uid/nc_secret`） | 既存。摩擦の帰属が残る |
| 認証（定期） | 既存 role `dotfiles/dotfiles-lead` の credential | 新しい秘密・新しい role 行を作らない |
| 実行 | user unit + timer、毎週月曜 09:00、`Persistent = true` | `opencode.service` と同じ監督ドメイン |
| 割当 | 生成時は未割当。担当者は既存 `take` で自己アサイン | 「誰が担当するか」を別途状態にしない |
| 冪等性 | fingerprint をタイトルに埋め、**ボード上に無いものだけ**作成 | scan はステートレス。何度走っても同じ結果 |
| 却下 | `Rejected` スタックに残す（**アーカイブしない**） | -archive すると dedupe から見えなくなる |

### 却下した案（と理由）

- **ローカル queue / SQLite ストア**: ボードの複製。同期・順序・陳腐化の管理が増える
- **専用サービス ID + sops + `/var/lib` の root credential**: `rebuild-hm` が sudo 不要で、
  syoch に渡した credential は syoch の任意プロセスから読める → 境界にならない。
  さらに `opencode.service` は user unit なので system unit にすると監督領域が分かれる
- **cooldown 用の state file**: ボードにある情報の二重管理（drift の温床）
- **`agents_show` での skill 読み**: OpenCode の `skill` ツールと二重。
  `agents_*` は authoring（add/update/remove/rename/list）専用に寄せる

## カード仕様

タイトル: `[scan] <area>: <要約>`（対話由来は `[manual]`）

description（先頭 300 文字が一覧表示に出るため要点を先に）:

```
area: prompt
friction: skill 一覧が 2 経路で注入される
evidence: agents-bridge 10,553 chars/step / native available_skills と同一 63 件
proposal: catalog 注入を削除し、指示文をツール利用に変更
expected: 毎ステップ約 2.6k tokens 減、SKILL.md 直読みの動機を除去
verify: system prompt サイズ / token-report の catalog 直接アクセス率
fingerprint: prompt-duplicate-skill-catalog
source: scan:duplicate-injection | session:ses_xxx | role:dotfiles-lead
measured: (Measure → Done のときに comment で追記)
```

- fingerprint は `<area>-<slug>` の kebab-case。scan は**ボードを 1 回読み**、既存 fingerprint を集合化
- `measured` を書かずに `Done` へ移動しない（週次レビューで滞留を可視化）

## Deck API の実測（2026-10-21, NC 35 / Deck 1.19）

| 用途 | method | path | パラメータ |
|---|---|---|---|
| ボード一覧 | GET | `/ocs/v2.php/apps/deck/api/v1.0/boards` | - |
| ボード作成 | POST | `/ocs/v2.php/apps/deck/api/v1.0/boards` | title, color |
| スタック一覧 | GET | `/index.php/apps/deck/api/v1.0/boards/{id}/stacks` | -（cards は stack に埋まる） |
| スタック作成 | POST | `/ocs/v2.php/apps/deck/api/v1.0/stacks` | title, boardId, order |
| 完了列にする | PUT | `/ocs/v2.php/apps/deck/api/v1.0/stacks/{id}/done` | stackId, boardId, isDone=true |
| カード作成 | POST | `/ocs/v2.php/apps/deck/api/v1.0/cards` | title, stackId, type=task, description |
| カード更新 | PUT | `/ocs/v2.php/apps/deck/api/v1.0/cards/{id}` | **全フィールド必須**（title, stackId, type, order, description, duedate, deletedAt, boardId） |
| コメント | POST | `/ocs/v2.php/apps/deck/api/v1.0/cards/{id}/comments` | message |
| カード削除 | — | **app password では不可**（OCS に DELETE が無い） | 削除は UI から |

落とし穴:
- `POST /ocs/.../boards/{id}/stacks` は **400**（web API 扱い・CSRF 必須）。正しくは `POST /ocs/.../stacks`
- `GET /ocs/.../cards` 系は **405**。カードは必ず stack 経由で読む
- カード更新の `deletedAt` は service 側で `?int` → **空文字だと TypeError → 500**。`0` を送る
- スタック作成に `type` は無い。完了列は `PUT /stacks/{id}/done` で別に設定する
- 認証は `Authorization: Basic` + `OCS-APIRequest: true`（app password）

## 実装項目

| ID | 内容 | 状態 |
|---|---|---|
| W1 | Deck API probe | **完了**（上表） |
| W2 | `nextcloud_deck` に `comment` / `update` / `create assignee` + stub テスト | 未着手 |
| W3 | ボード「Agent Harness」＋8 スタック | **完了**（board id 10, stack 42–49, Done=完了列） |
| W4 | skill `harness-feedback` | **完了**（catalog `opencode/harness-feedback`） |
| W5 | 旧バックログ A–G と 2026-10-21 の 4 件の移行、memory note の縮約 | **完了**（card 111–121、note は A–G 節を参照に置換） |
| W6 | 検出器 `scripts/feedback`（ステートレス、fingerprint dedupe） | **完了**（bun/TS。カード 122–125 を自動作成、2 回目は 0 枚＝冪等） |
| W7 | 週次 user timer（月曜 09:00） | **完了**（`harness-feedback-scan.timer`、user unit・秘密なし） |
| W8 | 冪等性 check と token-report 前後比較 | check **完了**（`.agents/checks/harness-feedback` green）/ 効果測定は採用 3 件の適用の後（card 110 は Measure スタック） |

## 実装メモ（2026-10-21 完了）

| 場所 | 役割 |
|---|---|
| `modules-hm/apps/opencode/tools/deck-api.ts` | Deck API クライアント（tool と検出器が共有）。board/stack/card/comment/update を含む |
| `modules-hm/apps/opencode/tools/nextcloud-deck.ts` | ツール本体。`comment` / `update` / `create assignee` を追加 |
| `modules-hm/apps/opencode/nextcloud-deck.test.ts` | stub による request shape のテスト（5 件） |
| `scripts/feedback` | 検出器＋ボード操作 CLI（bun/TS）。`scan` / `list` / `ensure-board` / `add-card` / `comment` / `update` / `close` |
| `.agents/checks/nextcloud-deck/` | 上記テストを sandbox で実行 |
| `.agents/checks/harness-feedback/` | 冪等性（1 回目 1 枚 / 2 回目 0 枚）を stub Deck で検証 |
| `modules-hm/apps/opencode.nix` | `harness-feedback-scan.{service,timer}`（user unit、週次月曜 09:00、秘密なし） |
| `config/agents/skills/opencode/harness-feedback/SKILL.md` | 記録・triage・close の規律 |

実測:
- `verify`（既定 hermetic 群）: 7 checks すべて pass
- timer 実走: `findings 4 / 新規 0`（dedupe 実効）、exit 0、約 4 秒
- Deck ボード 10: Done 8 / Inbox 15 / Measure 1

### 運用上の落とし穴（2026-10-21 実測）

- **opencode.service は user unit なので、停止すると cgroup 内のプロセス（HM 切替も）が kill される**
  → 切替は `systemd-run --user --collect --unit=... nix run home-manager/master -- switch --flake .`
  で cgroup 外の transient unit にする（`setsid` だけでは不十分。cgroup は継承される）
- スタック作成は `POST /ocs/.../stacks`（`/boards/{id}/stacks` は 400）
- **card の description 書き換え（`PUT /ocs/.../cards/{id}`）は app password では空 400**
  （create / comment / reorder / assign は動く。web route は 412=CSRF）。
  追記は `comment` を使う。card の削除・archive は OCS に無い（UI からのみ）
- 同じ看好 不能なルートは 404/405/412/400 と空 body で返るため、**ステータスだけでは
  原因が分からない時は installed app の `appinfo/routes.php` と controller を読む**（sv01 は sudo 可）

## board 5 → board 10 移行（2026-10-21）

「dotfiles tasks」board 5 のカード 29 枚を、ハーネス関連 26 枚（board 10 へ）と
dotfiles/ocdesk 固有 3 枚（#73 #75 #76、board 5 に残す）に分けた。

移行は「複製 + コメントで pointer + 元カードを Done へ」:
- 複製先の description: 元 description + `moved-from: dotfiles tasks board 5, card N`
- 元カードには `moved-to: Agent Harness board 10, card N` のコメント
- 元コメントは `[moved from board5 #N by <actor> <date>]` を付けて複製先へ
- board 5 の残存カード: #73（ocdesk issue）、#75（ocdesk flake）、#76（ocdesk deploy）
- テーマカード（#111–#117）は各項目の展開先（#126–#152）をコメントで参照

移行は冪等（タイトル一致で再利用）なので、再実行しても複製は増えない。

### 検出器（scripts/feedback scan）

| ID | 検出器 | データ源 | 条件（初期しきい値） |
|---|---|---|---|
| D1 | plugin が skill カタログを注入している | plugin ソースの静的走査 | `skills` を system prompt に積むコードがある |
| D2 | 探索コスト | `part`（14 日） | 探索系 bash 比率 > 70% / read 反復率 > 15% / p95 chars/call > 20k |
| D3 | 未使用 skill | `part`（60 日） | `skill` ツールのロード 0 回 |
| D4 | 指示と実挙動の矛盾 | AGENTS / SKILL.md の静的走査 | ツールがあるのに直読みを指示（`cat` / `Read ... SKILL.md`） |
| D5 | 陳腐化 CLI | SKILL.md のコードフェンス | whitelist（`opencode *--help`）のみ probe。副作用のあるコマンドは実行しない |

- 既定は dry-run。`--create` でカード作成、1 回最大 5 枚、fingerprint 重複はスキップ
- DB は `mode=ro` + 時間窓（3.6GB でも 3 秒）
- credential は `agent_role` から `--role`（既定 `dotfiles-lead`）で解決

## リスク

| リスク | 対策 |
|---|---|
| カード spam | 1 回 5 枚上限、fingerprint dedupe、D1–D5 以外は作らない |
| Rejected をアーカイブして再提案 | アーカイブしない。scan は archived も読む |
| Deck API 差異 | W1 で確定済み。不可なら `comment` のみで代替 |
| scan が重い | `mode=ro` + 時間窓 + SQL 側集計（実測 3 秒） |
| 定期実行がログイン依存 | `Persistent=true`。週次なら実用上問題なし |
| 誤検知 | 既定 dry-run。2 週間観察してから `--create` を有効化 |

## 成功条件

- 摩擦 → カード作成が 1 コマンド 30 秒以内
- `Measure` に滞留する枚数が減る（= 効果未測定の負債）
- `Done` のカードに `measured` が入っている率 100%
- 3 件適用の前後で `token-report` の D2 指標が改善
