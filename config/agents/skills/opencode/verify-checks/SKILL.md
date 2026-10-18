---
name: verify-checks
description: Use when adding, running, or debugging a repository check for the `verify` CLI (`.agents/checks/<name>/run`), including the hermetic sandbox (`env`/`net`/`health` declarations), the mock-LLM provider for model-in-the-loop tests, and log inspection. Trigger keywords: verify CLI, .agents/checks, env hermetic ambient, health marker, sandbox alpine /nix/store bind, CHECK_SANDBOX, sandbox guard, mock_llm, verify log, verify export, verify stats, verify gc.
---

`verify` は HM 配布のチェック実行 CLI（dotfiles `packages/verify.nix` → `packages/verify/verify.ts` → `~/.local/bin/verify`）。実行・結果・ログはすべて `$XDG_DATA_HOME/opencode/verify/verify.db` に入る。

## いつ使うか
- リポジトリに検証チェックを足すとき（回帰テスト・契約チェック）
- `verify` の結果や失敗ログを見たいとき
- 実マシンの状態を観測したいとき（`verify health`）

## チェックの分類（既定は hermetic）
| 種別 | 目的 | 実行 |
|---|---|---|
| **check**（既定） | 変更が壊していないか。**自インスタンス・自データ** | `verify`（サンドボックス内） |
| **health** | 実マシンが期待状態か（実サーバ/DB を読む） | `verify health`（**ゲートにしない**） |

実サーバを読むチェックは変更の関数にならないので、既定の `verify` には入れない。

## 手順

### 1. チェックを書く
`<repo>/.agents/checks/<name>/run`（実行ビット必須・言語自由）。

```bash
#!/usr/bin/env bash
set -euo pipefail
result="${1:-}"                       # = $CHECK_RESULT
root="${CHECK_ROOT:-$PWD}"            # サンドボックス内では /repo
tmp="${CHECK_TMP:-$(mktemp -d)}"      # 作業場（runner が必ず削除）

# …検証…

if [ -n "$result" ]; then
  jq -n '{message:"…", evidence:{k:v}}' > "$result"   # 任意（exit code が正）
fi
```

- **終了コードが合否**: `0`=pass / `77`=skip / 他=fail（`exclusive` の flock 競合は skip）
- env: `CHECK_NAME` / `CHECK_REPO`（論理プロジェクト）/ `CHECK_ROOT` / `CHECK_TMP` / `TMPDIR` / `CHECK_SANDBOX=1`
- 宣言ファイル（`run` の隣）:
  | ファイル | 意味 |
  |---|---|
  | `env` | `ambient`（既定・ホスト実行） / `hermetic`（**サンドボックス実行**） |
  | `net` | `none`（既定） / `venue`（repo の venue ネットワーク） |
  | `health` | 存在すれば `verify health` 側（既定の実行から外れる） |
  | `tags` | `slow`（`--all` 時のみ） / `exclusive`（flock） |
  | `timeout` | 秒（既定 120） |

### 2. サンドボックス（`env=hermetic`）
runner が以下を**一箇所で**組み立てる（チェックは何もしなくてよい）:
`--read-only` / `--tmpfs /tmp` / `--tmpfs /nix/var/nix` / `--cap-drop ALL` /
`--security-opt no-new-privileges` / `--network none`（既定）/ `--user $(id -u):$(id -g)` /
`-v /nix/store:ro` / `-v $REPO:/repo:ro` / `-v $CHECK_TMP:/work:rw` / `-v $VERIFY_GLIBC/lib64:/lib64:ro` /
`HOME=TMPDIR=/work` / `PATH` は runner の `/nix/store/*` のみ / entrypoint は store の bash。
イメージは **alpine を digest pin**（`VERIFY_IMAGE` で上書き可）。

- **道具は `/nix/store` bind ＋ PATH 注入**で供給。増やすなら `packages/verify.nix` の `runtimeInputs`
- 書けるのは `/work` だけ。実 HOME は**見えない**（書けないだけでなく存在しない）
- `nix` は state dir が要るので `/nix/var/nix` は**空の tmpfs**（store DB も daemon socket も見せない）
- 隔離は**実行前に検証**され（`docker inspect` で適用済み構成を読む）、破れていれば**1 件も実行せず中断**（フェイルクローズ。非サンドボックス実行のフォールバックは無い）

### 3. 実行
```bash
verify                       # 既定（hermetic の check のみ）
verify <name>                # 選択
verify health                # 実マシンの観測（ambient）
verify -C <dir>              # 他 repo のチェック
verify --all / -j N          # slow 込み / 並列
```

### 4. 結果とログ（verify は検索しない）
```bash
verify status [--failed]     # 直近 status
verify log <name>            # cat（-n K で末尾のみ）
verify show <id>             # 1 run の evidence ＋ ログ
verify history <name>        # 直近の run 一覧
verify export --out DIR      # ログ＋レコードをファイルへ → rg/less で解析
verify stats                 # 件数とログ容量
verify gc --days 30 [--max-mb 200]
```

### 5. モデルを介する試験（mock LLM）
`.agents/verify/mock_llm.ts` が OpenAI 互換のモック（`POST <base>/chat/completions`、SSE/非 SSE、`MOCK_SCENARIO` で台本）。
`opencode run --standalone --model mock/echo` を一時 XDG（`XDG_DATA_HOME=$CHECK_TMP/…`）で走らせれば、
**決定的・オフライン・無課金**でモデル経由の試験が書ける（実例: `.agents/checks/mock-llm-turn/run`）。
プロバイダ設定は `{provider:{mock:{npm:"@ai-sdk/openai-compatible",options:{baseURL,apiKey},models:{echo:{name:"Echo"}}}}}`。

## 検証方法
- チェック追加時は**修正前リビジョンで失敗する**ことを手で 1 回確かめる（FAIL_TO_PASS の簡易確認）
- 隔離は「**できてはいけないこと**」で確かめる: `$HOME` への書込 / 実サーバへの到達（**GET のみ**）/ 実行後の残骸
- 失敗時は runner が該当ログの tail と `verify log <name>` を表示する

## 落とし穴（実測済み）
- **`--version` が通っても自己再 exec は壊れていることがある**（bun のローダ問題）。重い経路まで検証する
- サンドボックスの空 nix state dir を**並列**で初期化すると競合して偽の失敗が出る → nix を走らせるチェックは直列化
- `/api/plugin` は `?directory=` 必須 ＋ 遅延ロード → リトライ
- `systemctl --user show <unit> -p Environment` は `--value` 必須
- `verify log -n K` は末尾改行を落としてから split（末尾空要素で 1 行ずれる）
- Nix は**未追跡ファイルを見ない** → 新規チェック/derivation は `git add` してから build/eval
- `packages/verify/verify.ts` を変えたら **`rebuild-hm` が要る**（store path 固定）。変更中は `nix build .#verify` で得た store path を使ってよい
