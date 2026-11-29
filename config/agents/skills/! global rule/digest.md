# digest — AGENTS.md へ統合する「主張」だけの一覧

ここは **skill 本文の要約ではない**。AGENTS.md に 1 行ずつ足す価値のある「主張」だけを置く。
AGENTS.md の更新はキャッシュ効率のため**まとめて 1 回**行う（頻繁に書き換えない）。

---

## 1. 探索はアウトラインから（code-navigation）

- 大きなファイル（>~10KB）や初見のリポジトリでは、**全文 read の前にアウトラインを引く**
- アウトラインで当たりを付け、`read` は `offset`/`limit` で範囲指定する
- 検索は `grep` ツール（上限つき）。シェルなら `rg -n --max-columns 200 -m 20`
- 同じファイルを 2 回読み直したら、それは索引が足りないサイン
- 実測：`verify.ts` 33.6KB → アウトライン 2.3KB（全文の 7%）

道具：`config/agents/skills/.../code-navigation/scripts/outline`（`-n` 行上限、`-b` ディレクトリ予算）

## 2. ディレクトリ移動は全参照の更新とセット（project-dir-restructure）

- 移動したら **スクリプト・ヘッダコメント・README・tree 図** の全参照を同じ変更で直す
- `ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"` は深さが変わると意味が変わる → 移動後は `ROOT_DIR="$SCRIPT_DIR"`
- 修正後は**同じパターンで再 grep**し、**クリーンビルドで検証**（`ls` では不十分）

## 3. 外部 API は実機で契約を確認してから実装（verify-external-api）

- バージョンを実機で確定してから読む（stable 系ドキュメントは別物）
- **実 inputs を集める**：webhook は実 event ログ、HTTP は生 body（再シリアライズ禁止）
- **1 つずつ dry-run** し、観測できた事実だけを書く。**未確認は「未確認」と明示**
- テストは 3 点セット：stub の実行 counter／**反転テストで FAIL を確認**／falsy を「未生成」と誤判定しない

## 4. 摩擦はその場で記録する（harness-feedback）

- 摩擦（武器が足りない／指示と挙動が食い違う／同じ手順の繰り返し）を**観測した瞬間**に記録する
- 記録先は SQLite `findings`（`$XDG_DATA_HOME/opencode/harness/harness.db`）。
  `bun scripts/feedback add-card --title ... --fingerprint <kebab-case> --description ...`
- **`fingerprint` は必須**（dedupe 鍵）。`friction` は観測事実のみ、推測は `proposal` へ
- 直したら **`measured` を書いて close** する（測れないなら「観測できない」と書く）
- 週次 timer（月曜 09:00）が `scan --create` を自動実行する

> この 4 は「フィードバックする側が仕組みを知らないと記録できない」ため、skill ではなくルール。

---

## 統合時のメモ

- AGENTS.global.md の現状は約 10KB。上記 4 節は**各 3〜5 行**に圧縮して追記する
- 追記は 1 回にまとめる（毎回書き換えるとプロンプトキャッシュが壊れる）
- 統合後、対応する skill は削除し、本文が要るなら `references/` に退避する

---

## 結果（2026-10-30 統合済み）

AGENTS.global.md に 4 規範を追記した（各 2〜4 行）。役割で切り分けた結果：

| 主張 | グローバル規範 | skill の扱い |
|---|---|---|
| 1 探索はアウトラインから | 2 行 | `code-navigation` **残す**（`scripts/outline` という道具を持つ） |
| 2 移動は全参照更新 | 3 行 | `project-dir-restructure` **削除**（本文の pitfall も 3 行に吸収済み） |
| 3 外部 API は実機検証 | 4 行 | `verify-external-api` **残す**（7 個の落とし穴は規範 4 行に収まらない） |
| 4 摩擦はその場で記録 | 3 行 | `harness-feedback` **残す**（CLI 手順は規範に書かない） |

原則：**規範（いつも効く）はグローバル、手順と落とし穴（必要時だけ）は skill**。
規範を skill に置くと発火しない。手順をグローバルに置くと固定費とノイズになる。
