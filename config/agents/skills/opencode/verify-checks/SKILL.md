---
name: verify-checks
description: Use when adding, running, or debugging a repository check for the `verify` CLI (`.agents/checks/<name>/run`), or when a check's evidence/log must be inspected. Trigger keywords: verify CLI, .agents/checks, run exit 77 skip, verify log, verify status, exclusive flock, slow tag, XDG_DATA_HOME/opencode/verify.
---

`verify` は HM 配布のチェック実行 CLI（dotfiles `packages/verify.nix` → `packages/verify/verify.ts` → `~/.local/bin/verify`）。

## いつ使うか
- リポジトリに検証チェックを足すとき（回帰テスト・契約チェック）
- `verify` の結果や失敗ログを見たいとき

## 手順

### 1. チェックを書く
`<repo>/.agents/checks/<name>/run`（実行ビット必須。言語自由）。

```bash
#!/usr/bin/env bash
set -euo pipefail
result="${1:-}"                       # = $CHECK_RESULT（結果 JSON の出力先）
root="${CHECK_ROOT:-$PWD}"            # repo root

# …検証…

if [ -n "$result" ]; then
  jq -n '{message:"…", evidence:{k:v}}' > "$result"   # 任意（exit code が正）
fi
```

- **終了コードが合否**: `0`=pass / `77`=skip（前提未達・オフライン等）/ それ以外=fail
- 環境変数: `CHECK_NAME` / `CHECK_REPO`（論理プロジェクト名）/ `CHECK_ROOT`
- 任意ファイル: `tags`（`slow` = `--all` 時のみ実行、`exclusive` = flock で直列化）、`timeout`（秒、既定 120）
- 依存は wrapper の PATH に既にある: `bash bun sqlite3 jq curl git flock nix nix-instantiate systemctl sed grep find xargs`。増やすなら `packages/verify.nix` の `runtimeInputs`

### 2. 実行
```bash
verify                       # 全チェック（slow 除外）
verify <name>                # 選択
verify -C <dir>              # 他 repo のチェック
verify --all / -j N          # slow 込み / 並列
```

### 3. 結果とログ
```bash
verify status [--failed]     # 直近 status（SQLite から）
verify log <name>            # 最新ログ（DB の log_path を解決。パス不要）
verify show <id>             # 1 run の evidence ＋ ログ tail
verify history <name>        # 直近の run 一覧
verify gc --days 30
```
失敗時は runner が該当ログの tail と `verify log <name>` を表示する。

## 検証方法
- `verify <name>` が pass すること、`verify log <name>` に期待した証跡が出ることを確認
- 回帰チェックは**修正前のリビジョンで失敗する**ことを手で 1 回確かめる（FAIL_TO_PASS の簡易確認）

## 落とし穴
- **repo の作業ツリーに書かない**。結果/ログは `$XDG_DATA_HOME/opencode/verify/`（`<repo>/verify.db` 相当＋`<repo>/logs/<name>/<ts>-<pid>.log`）。read-only checkout でも動く。
- 一時状態は `mktemp -d` ＋ `trap` で後始末。fixture は読み取り専用に。共有状態を触るチェックは `exclusive` タグ（競合は **skip** になり fail にしない）。
- `/api/plugin` は **`?directory=<repo root>` が必須**（無指定は `data: []`）。
- `systemctl --user show <unit> -p Environment` は **`--value` を付ける**（付けないと `Environment=` が前置され parse を誤る）。
- 名前は repo 内で一意。他 repo のチェックは `verify -C <dir> <name>`。
- 新規チェックは **`git add` してから** build/eval（Nix は未追跡ファイルを見ない）。
