# skill の整理方針（policy）

> 将来 `skill-organizer` という skill にするためのメモ。SKILL.md はまだ作らない。
> 判断に迷ったらこのファイルを更新してから動く。

## 1. skill とは何か

**汎用エージェントを、その分野の専門家として振る舞わせるための文脈パッケージ。**
ただし 2 種類あり、**作るときにどちらかを宣言する**（Anthropic の分類）。

| 種類 | 内容 | 例 |
|---|---|---|
| **capability uplift** | モデルが苦手なことを補う（技術・判断・禁止） | `docx` / `pptx` / `frontend-design` |
| **encoded preference** | モデルはできるが、チームの手順に固定する | `internal-comms` / `pr-review` |

「手順書だから skill」ではない。`frontend-design` は手順を 1 つも持たない正常な skill。

参照実装: `anthropics/skills`（19 本）。SKILL.md 中央値 129 行、description 中央値 288 字、
`scripts/` を持つのは 8/19、`license:` は 17/19。

## 2. 作る条件（4 つすべて）

1. **繰り返し遭遇する**（四半期に複数回）
2. **モデルが知らない、または間違えやすい**（一般論は書かない）
3. **発火するタスク種別がある**（description で引ける）
4. **評価できる**（eval を先に書ける。書けないなら作らない）

> 根拠：skill は害になりうる。実証研究では機能不全の **68.8%** が
> 「トピックが一致した skill を過信し、既定値・例・テンプレをタスク要件と誤認」する型。
> SWE-Skills-Bench では pass-rate が上がらない skill が多数、token overhead は最大 451%。

## 3. 作らない条件と行き先

| 状況 | 行き先 |
|---|---|
| 1 回の事故・測定値・決定 | memory |
| 例外なく毎回守る規範 | AGENTS.md（発火を待たない） |
| モデルが既に知っている一般論 | 書かない |
| 環境固有の設定・パス | memory |

```
その知識は…
├─ 毎回守るべき？ → AGENTS.md
├─ うちの環境で起きたこと？ → memory
└─ その分野の仕事で効く専門性？
    ├─ 四半期に複数回遭遇する？ → skill（eval を先に書く）
    └─ ほぼ 1 回 → memory
```

## 4. 書き方

```
目的 1 行
判断（判断木・分岐）
やってはいけない（明示的な禁止）
必要なときだけ読む参照 / スクリプト
```

- **手順は判断の後ろ**に置く（手順から書き始めない）
- description は「**いつ使うか・いつ使わないか**」を三人称で書く。
  除外条件がトリガー精度を作る（例: `docx` の "Do NOT use for PDFs, spreadsheets…"）
- **発火しないときの処方**（実務報告で 40%→90% の例）:
  - トリガー動詞を列挙する（evaluate / review / audit / diagnose …）
  - "Use this skill whenever …" と条件節で書く
  - **最初に読む reference を名指しする**
- **gotcha は本文に置く**。reference に逃がすと、エージェントはトリガーに気づかない
- **選択肢を並べない**。既定を 1 つ示し、例外だけ書く
- スクリプトは **black box**：「`--help` を先に実行する。ソースは読むな（context を汚す）」
- SKILL.md は薄く保つ（目安 100 行）。詳細は `references/` と `scripts/` へ
- **専門性の補強をしすぎない**。冗長な一般論はノイズになる

## 5. スコープ

- 切り方は **成果物・能力・役割・メタ**（言語やツールでは切らない）
  - 悪い例: `nix` / `rust-cli` / `python-coverage`（「Nix の作業」というタスクは無い）
  - 良い例: `pptx` / `pr-review` / `subagent-delegation`
- **personal と project の区別は「他の repo で使うか」だけ**
- **カテゴリのフォルダ分けはしない**（横割りは発見性を上げない）
- ディレクトリ名と frontmatter の `name` は必ず一致（id はディレクトリ名から作られる）

## 6. 数量の上限（実務的な制約）

- 一覧は**常時 context を食う**。Codex は skill 一覧を context の **2%**（不明時 8,000 文字）
  に制限し、超えると description を短縮 → さらに超えると一覧から落とす
- カタログが剪定より速く増えると**ルーティング精度が落ちる**（agent sprawl）
- 目安として **personal は 20〜25 本**を上限にし、増やすときは統合か削除を伴う

## 7. 保守

- **発火しなければ削除**。実測: 60 日で skill ロード 12 回 / 38 本
- **四半期に棚卸し**：未発火・重複 description・owner 不明を洗う
- **owner を frontmatter に持つ**（`owner: <name>`）と孤児が監査で浮く
- 削除した内容は memory に 1 画面で退避する
- 発火の実測は `/api/session/<id>/message` から `skill` ツール呼び出しを数える

## 8. アンチパターン（実際に踏んだもの＋研究で裏付けられたもの）

| アンチパターン | 何が悪いか |
|---|---|
| 事故メモを skill 化 | 発火しない。memory の領分 |
| 言語スコープ（`nix` / `rust-cli`） | 発火するタスク種別が無い |
| 4 節テンプレ（いつ使うか/手順/検証/落とし穴） | 判断より手順が先に来る。専門性が出ない |
| `! global rule` / `! specific pj` の置き場 | 判断を先送りしただけ。skill として中途半端 |
| ルーティング表だけの器 | 中身が無く、読む手間だけ増える |
| `references/` を「読ませる」前提で多用 | 読まれない。まず本文で完結させる |
| **トピック一致で過信させる** | 実証 68.8%。既定値・例をタスク要件と誤認し、機能不全に至る |
| 選択肢の羅列 | モデルが根拠なく選ぶ。既定＋例外に絞る |

## 9. 移行メモ（2026-10-29 時点）

- personal 23 本（うち 2 本は FLRev / iwara-rev へ移動予定）
- 事故メモ 3 本を memory へ退避して削除済み
  （`nix-package` / `cli-integration-test` / `storyboard-extraction`）
- `! global rule/digest.md` に AGENTS.md へ統合する 4 つの主張を分離済み
- AGENTS.md の更新は**キャッシュ効率のため 1 回にまとめる**

## 10. 参考

- Anthropic: skill authoring best practices / skill-creator 改善ブログ（capability uplift と encoded preference）
- agentskills.io: best practices（知らないことだけ書く・gotcha は本文・control の較正）
- arXiv 2608.11888: Agent Skills Can Be Harmful（機能不全の分類と実測）
- agentpatterns.ai: Agent Sprawl（owner・索引・四半期監査）
- OpenAI Codex: skill 一覧は context の 2% 上限
