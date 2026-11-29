# 検証ハーネス（verify）設計

## TL;DR
`verify` ツール（plugin tool）は作らず、CLI `verify` ＋ repo-scope チェックの規約で検証を定型化する。runner は自作（exit 0=pass / 1=fail / 77=skip）、結果は SQLite（`$XDG_DATA_HOME/opencode/verify/verify.db`）にログ全量保存し `verify gc` で FS に返す。設計・実装計画の正本は dotfiles の project scope memory `design/verify-harness`。

## 決定
- **`verify` ツール（plugin tool）は作らない**。CLI `verify` ＋ チェック本体の規約で足りる。
- **チェックは repo-scope のみ**。`<repo>/.agents/checks/<name>/run`（実行ファイル）。
  - user-scope チェックは作らない。**dotfiles の checks がマシン全体の checks を兼ねる**。
  - 他 repo のチェックを借りる時のみ `verify -C <dir> <name>`。
- **runner は自作**（フレームワーク不採用）。ただし規約は前例から借用:
  - exit `0`=pass / `1`=fail / **`77`=skip**（GNU Automake の慣習）
  - `tags` ファイル（`slow` / `exclusive`）＝ Robot/pytest markers 相当
  - 前例: Ansible **Molecule**（`molecule/<scenario>/` と `verify` フェーズ）、**Goss/InSpec**（check＋JSON レポート）、TAP/`prove`、flake `checks`＋`nix flake check`（hermetic 向け）。採用時は「ライブ依存チェックを各モデルへ押し込む糊」が本体になるため自作が安い。
- **結果は SQLite**（`$XDG_DATA_HOME/opencode/verify/verify.db`）。JSONL＋flock＋repo 別ファイル＋`jq -s` の機構は SQLite が標準で持つため。
  - `PRAGMA journal_mode=WAL; PRAGMA busy_timeout=5000` で**並列書き込み安全**（追記の flock 不要）。
  - `opencode.db` と**同居させるが別ファイル**（opencode の migration と衝突させない。join は `ATTACH`）。
  - `exclusive` チェックの相互排他だけは **flock**（カーネルがクラッシュ時に自動解放するため DB ロック行より頑健）。
- **ログは DB に全量保存**（上限なし、`run_logs`）。FS に置くのと容量はほぼ同じなので切らない。代わりに `PRAGMA auto_vacuum=INCREMENTAL` で作成し、`verify gc` が `wal_checkpoint(TRUNCATE)` → `incremental_vacuum` → `wal_checkpoint(TRUNCATE)` を走らせて**削除分を FS に返す**（WAL は checkpoint まで本体に反映されないため両方必要。実測 1920→896 KiB）。
- **メタ機構は入れない**（「テストのテスト」回避）: manifest による PASS_TO_PASS 保護 / `why:` 強制 / FAIL_TO_PASS 自動ゲートは**今は作らない**（YAGNI）。運用ルールは 2 つだけ: ①修正したらチェックを 1 本足す ②既存チェックの変更は著者以外がレビュー。

## 並列安全性
| 危険 | 対策 |
|---|---|
| 履歴の追記衝突 | SQLite WAL（busy_timeout） |
| ログの取り違え | `<ts>-<pid>.log` は上書きしない |
| 一時状態の衝突 | チェックは `mktemp -d` ＋ `trap`。チェック dir は読み取り専用 |
| 共有状態を触るチェック | `exclusive` タグ＋`flock`。被試験系を書き換えるチェックは一意名＋後始末必須 |
| runner | repo の作業ツリーに一切書かない（read-only checkout でも動く） |

## CLI 面（利用側の負担を最小化・検索は verify の責務にしない）
```
verify                      # 全チェック実行（既定・逐次）。失敗時は該当ログの tail と `verify log <name>` を表示
verify <name>...            # 選択実行
verify -C <dir>             # 他 repo のチェック
verify -j N / --all         # 並列 / slow 込み
verify status [--repo R] [--failed]   # DB から直近 status
verify log <name> [--run ID] [-n K]   # cat（DB から。既定は全量、-n で末尾のみ）
verify show <id>            # 1 run の evidence＋message＋ログ
verify history <name>       # 直近の run 一覧
verify export [--repo R] [--name N] [--days D] [--limit K] [--out DIR]
                            # ログ＋レコードをファイルへ書き出す（検索は rg/less の領分）
verify stats [--repo R]     # 件数とログ容量（太ったチェックを見える化）
verify gc [--days N] [--max-mb M]     # 保持期間＋総量上限。削除分は FS に返る
```
- **`verify` は検索しない**（`--grep` は作らない）: `verify log <name> | rg …` / `verify export --out DIR && rg … DIR`
- カード/メッセージの参照は `verify: <name>`（送信者が実行して証跡を貼る／受信者は同じ 1 行を再実行）。

## schema
```sql
CREATE TABLE runs(
  id INTEGER PRIMARY KEY, ts TEXT NOT NULL, repo TEXT NOT NULL, name TEXT NOT NULL,
  status TEXT NOT NULL CHECK(status IN ('pass','fail','skip','error')),
  duration_ms INTEGER, rev TEXT, message TEXT, evidence TEXT,
  log_bytes INTEGER, log_path TEXT /* v1 互換 */, runner TEXT);
CREATE TABLE run_logs(           -- ログは別テーブル（一覧クエリがログを引かない）
  run_id INTEGER PRIMARY KEY REFERENCES runs(id) ON DELETE CASCADE,
  body TEXT NOT NULL, bytes INTEGER NOT NULL);
CREATE INDEX runs_repo_name_ts ON runs(repo, name, ts DESC);
```
- `repo` は role レジストリの**論理プロジェクト名**に合わせる（将来 session/message と突き合わせ可能）。

## 未決
- runner の配布: dotfiles `config/agents/bin/verify` を HM で `~/.local/bin/verify` に配布（他 repo は呼ぶだけ）か、各 repo にコピーか。
- runner の実装言語: bun（`bun:sqlite`、ハーネスと同じ TS 系）か shell＋`sqlite3` CLI か（どちらも Nix にあり PATH には無い → HM で導入）。

## 実装
- `packages/verify.nix`（`writeShellApplication`）＋ `packages/verify/verify.ts`（bun＋`bun:sqlite`）。flake overlay `verify` ＋ `packages.x86_64-linux.verify`。
- HM: `modules-hm/apps/opencode.nix` に `hm-module.opencode.verify.{enable,package}`、`components/home/syoch/default.nix` で enable → `home.packages` 経由で `~/.local/bin/verify`。**Makefile ターゲットは作らない**（CLI が PATH にあり、`make verify ARGS=…` は `verify …` より不便な薄い別名にすぎないため）。
- runner がチェックへ渡す PATH ＝ wrapper の `runtimeInputs`（bash/bun/sqlite/jq/curl/git/flock/coreutils/sed/grep/findutils/nix/systemd）。**チェック側は依存を持たない**（追加は `packages/verify.nix` の runtimeInputs に足す）。
- dotfiles の checks 5 本: `plugin-load` / `roles` / `nextcloud-auth` / `ocdesk-catalog` / `nix-parse`。実測 `verify: nextcloud-auth=pass nix-parse=pass ocdesk-catalog=pass plugin-load=pass roles=pass`（0.85s, .nix 73 ファイル）。
- 検証: 一時フィクスチャで pass/fail/skip(77)/`slow`(--all)/`exclusive`(flock 競合→skip)/`-j`/`status`/`status --failed`/`log`/`history`/`show` を確認。

## 実測で判明した前提（チェックを書くとき必須）
- **`/api/plugin` は `?directory=<repo root>` が必須**（無指定だと `data: []`）。local plugin の id は `agents-bridge` / `dotfiles-tools` / `roles` / `ocdesk.model-policy`（＝ ocdesk の free-fallback）。`source.type == "local"` で絞る。
- opencode サーバのパスワード: `systemctl --user show opencode.service -p Environment --value`（**`--value` 必須**。付けないと `Environment=` が前置され parse を誤る）。未取得はサービス停止とみなし skip(77)。
- ocdesk catalog: `{models:[{model_id,name,provider_id,variants}], default:{provider→model}, synced_at:<ms epoch>}`。
- `agent_role`: 16 行 / 6 論理プロジェクト（dotfiles 3, procon 9, kumo, iwara-rev, circuitmaker2, esp32-wifi-oss）。
- Nix は **git 追跡ファイルしか見ない**ため、新規チェック/derivation は `git add` してから build/eval する。

## 未了
- HM switch（`nix run home-manager/master -- switch --flake .`）は未実行（作業ツリーに Talk 撤去等の未コミット変更が多数あるため、適用はユーザー判断）。
- P1 の残り: skill 側の `verified_with`＋probe 規約、検証式の包含判定、`--ephemeral`/`--session-tag`（upstream）。

## runner v2
- **ログは DB に全量保存**（`run_logs`、上限なし）＝ファイルを一切残さない。チェックの結果 JSON も runner が作る `mktemp -d`（`$CHECK_TMP`）内に置き、読み終えたら削除（＝状態ディレクトリは DB と `locks/` だけ）。
- `PRAGMA auto_vacuum=INCREMENTAL`（初回 open 時に未設定なら `VACUUM` で切替）＋ `journal_size_limit=64MiB`。`verify gc` は `DELETE` → `wal_checkpoint(TRUNCATE)` → `incremental_vacuum` → `wal_checkpoint(TRUNCATE)`（**checkpoint を挟まないと縮まない**）。実測 1920→896 KiB。
- CLI: `verify log <name>` は **cat**（`-n` で末尾のみ）、`verify export [--out DIR]` がログ＋レコードをファイル出力、`verify stats` が件数とログ容量、`verify gc --days/--max-mb`。
- **`verify` は検索しない**（`--grep` は作らない）。検索は `verify log <name> | rg` / `verify export --out DIR && rg … DIR` の領分（収集と解析の分離）。
- 上限を設けない理由: ファイルでも DB でも容量はほぼ同じで、上限は「見たい巨大ログを失う」だけ。ディスクを守るのは**保持（gc）**であって上限ではない。可視化は `verify stats` で担保。

## 落とし穴（実測）
- **`/api/plugin?directory=<dir>` はそのディレクトリの遅延ロードを誘発し、ロード完了前に空の local 一覧を返すことがある**（同一リクエスト内で `msg="loading plugin"` が出る）。cold ディレクトリで plugin-load が誤って fail した → チェックに**リトライ（0.5s × 12）**を入れて解決。
- `verify log -n K` は末尾の改行を落としてから split する（`"a\nb\n".split("\n")` の末尾空要素で 1 行ずれる）。
- 旧 runner（v1）は `logs/<name>/<ts>-<pid>.log` を書いていた。`verify gc` が STATE 配下の残骸ファイルも掃除する（`verify.db*` と `locks/` は除外）。
- HM 導入済みの `verify` は store path 固定なので、`packages/verify/verify.ts` を変えたら **`rebuild-hm` が要る**（変更中は `nix shell nixpkgs#bun -c bun packages/verify/verify.ts` で直接テスト）。

## 計画文書（正本）
- **`~/.opencode/plan/verify-harness.md`** に設計の正本を書き出した（その後 project scope へ移動）。
  構成: 目的 / 用語（分離・隔離・回収）/ 確定設計（verify CLI・チェック分類・隔離実装・venue・リソース管理・実測事実）/ 実装済み / **Phase 0–5 の実装計画** / 検証方法 / 落とし穴 / 未決・保留。
- 実装の順序と合格条件はこの文書を参照する（memory は決定の要約、文書は手順と合格条件）。

## 正本の移動
- 設計・実装計画の**正本は dotfiles の project scope memory `design/verify-harness`** に移した（`~/.opencode/plan` は使わない方針になったため）。この global topic は**決定の要約と実測の記録**として残す。
- 実装の順序・合格条件は project scope の topic を参照する。

## 隔離検証の安全則
- 隔離の**検証操作自体**が実害を与えうる: **A** 検証が有害操作になる（書込/変更系メソッド）／**B** 非サンドボックスで実行される経路（フォールバック・直接実行）。
- 規則: **R1 フェイルクローズ（フォールバック禁止）** / **R2 適用済み構成を読んで assert**（`docker inspect`・`/proc/self/mountinfo`。書込確認は一意名センチネル、ネットは **GET のみ**）/ **R3 実サーバの URL・資格情報をチェックに渡さない** / **R4 変更系チェックは `CHECK_SANDBOX` で自己防衛** / **R5 rootfs 全体で効かせる**（`--read-only`＋`/work` のみ rw）/ **R6 docker socket は runner のみ**。
- 詳細は dotfiles の project scope `design/verify-harness` 付録A。
