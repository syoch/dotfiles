> 2026-10-29 注記：Deck／role_send 前提の E2E・配送まわりの記述は歴史的記録
> （`nc-venue` 削除、`role_send` 削除、`agent_role` 削除のため）。verify CLI
> 自体の設計は有効。現行手順は skill `verify-checks` を見ること。

# 検証ハーネス設計（verify） — 2026-10-18（正本）

dotfiles が所有する検証ハーネス（`verify` CLI ＋ `.agents/checks/`）の設計と実装計画。
ocdesk / procon などの repo も同じ CLI を使う（runner は dotfiles が配布）。
関連: global memory `design/verify-harness`（決定の要約・実測）、`design/agent-harness-feedback`（改善バックログ）、
スキル `opencode/verify-checks` / `nix/bun-binary-store-loader`。

## 1. 目的
- 検証を**メッセージの散文ではなくリポジトリの成果物**にする（そのまま回帰テスト・品質担保に使う）。
- 依頼と確認を短くする: `依頼: deploy: ocdesk@<sha> / verify: <check>` → `応答: done / verify: PASS（証跡）`。
- **後始末を構造的に不要にする**（隔離・作業場の一括破棄）。

## 2. 用語（混同しない）
| 語 | 意味 | 強制力 |
|---|---|---|
| **分離** separation | 名前・置き場所を分ける（prefix、専用ボード） | なし（ポリシー） |
| **隔離** isolation | 他に触れないことをカーネル/ランタイムが強制する | あり |
| **回収** reclaim | 作ったものを消す（trap / gc / sweeper） | — |

原則: **隔離を強くするほど、回収は「作業場を丸ごと捨てる」に縮む**。

## 3. 確定した設計

### 3.1 verify CLI
- 実体: `packages/verify.nix`（`writeShellApplication`）＋ `packages/verify/verify.ts`（bun + `bun:sqlite`）。
  HM `hm-module.opencode.verify` → `~/.local/bin/verify`。flake 出力 `packages.x86_64-linux.verify`。
- チェック: `<repo>/.agents/checks/<name>/run`（実行ビット必須・言語自由）
  - `0`=pass / `77`=skip / 他=fail（`exclusive` の flock 競合は skip）
  - 結果 JSON を `$1`（= `$CHECK_RESULT`）へ `{message, evidence}`（**終了コードが正**）
  - env: `CHECK_NAME`/`CHECK_REPO`（論理プロジェクト）/`CHECK_ROOT`/`CHECK_TMP`（必ず削除）/`TMPDIR=$CHECK_TMP`
  - 任意ファイル: `tags`（`slow`=--all 時のみ、`exclusive`=flock）、`timeout`（秒）
- 記録: `$XDG_DATA_HOME/opencode/verify/verify.db`
  - WAL / `busy_timeout=5000` / `foreign_keys=ON` / `journal_size_limit=64MiB` / `auto_vacuum=INCREMENTAL`
  - `runs(...)` ＋ `run_logs(run_id PK → runs.id CASCADE, body, bytes)`（**ログは DB に全量・上限なし**）
  - `gc` = `DELETE` → `wal_checkpoint(TRUNCATE)` → `incremental_vacuum` → `wal_checkpoint(TRUNCATE)`
    （checkpoint を挟まないと縮まない。実測 1920→896 KiB）。`--days`/`--max-mb`。STATE の残骸ファイルも掃除。
- CLI（**検索は verify の責務にしない**）:
  `verify [−C dir][−j N][--all][name...]` / `status [--failed]` / `log <name> [-n]`（cat）/ `show <id>` /
  `history <name>` / `export [--out DIR]` / `stats` / `gc [--days][--max-mb]`
- **repo の作業ツリーに一切書かない**（read-only checkout でも動く）。

### 3.2 チェックの分類（hermetic を既定に）
実サーバ/DB を読むチェックは **ambient**（変更の関数にならない）→ 回帰シグナルにしない。
| 種別 | 目的 | ゲート |
|---|---|---|
| **check（verify 本体）** | 変更が壊していないか（自インスタンス・自データ） | する |
| **health（別コマンド）** | 実マシンが期待状態か（実サーバ/DB を読む） | **しない** |

再分類（現行 5 本）: `nix-parse`→check / `plugin-load`→check（私有インスタンス版）/
`roles`→**bun test**（関数直呼び）/ `ocdesk-catalog`→check（インスタンス起動）/ `nextcloud-auth`→**health**。

### 3.3 隔離の実装（コンテナ 1 機構・alpine ベース）
```
docker run --rm --user "$(id -u):$(id -g)" --read-only --tmpfs /tmp \
  --cap-drop ALL --security-opt no-new-privileges --network <none|venue> \
  -v /nix/store:/nix/store:ro -v $REPO:/repo:ro -v $CHECK_TMP:/work:rw \
  -e HOME=/work -e TMPDIR=/work -e PATH="$(store bins)" -e CHECK_RESULT=/work/result.json \
  --entrypoint /nix/store/…-bash/bin/bash alpine@sha256:… /repo/.agents/checks/<name>/run /work/result.json
```
- **イメージは alpine（digest pin）だけ**。道具は `/nix/store` を ro bind ＋ runner が PATH 注入（`runtimeInputs` 流用）。
- **ローカル専用イメージを依存に持たない**（`docker system prune` 事故防止）。
- 書き込み可能なのは `/work` のみ（`HOME`/`TMPDIR` もそこ）。rootfs は `--read-only`。
- 既定ネットワークでは**ホストに届かない**（実サーバは `127.0.0.1` bind）。
- **能力は資格情報/エンドポイントで絞る**（チェックに実サーバの URL/資格情報を渡さない＝runner が注入）。
- 限界: fs 隔離は **HTTP 経由の副作用を止めない**。止められるのは netns＋自インスタンスのみ。
  外部サービス（NC/Deck/LDAP）は隔離不能 → **分離＋専用テスト面＋prefix 回収**（隔離ではないと明示）。

### 3.4 venue（トポロジは compose / nixosTest）
- **compose**（v5.4.0 導入済み）: **サービス名 DNS**（IP 不要）／`healthcheck` ＋ `depends_on: service_healthy`
  or `service_completed_successfully`（準備完了が宣言になる）／`up --wait` → `run --rm` → `down -v --remove-orphans`。
  **隔離の定型は runner が 1 箇所で持ち合成**（生成は JSON で可）。チェック固有は `.agents/checks/<name>/compose.yaml`。
- **nixosTest**（`pkgs.testers.runNixOSTest`）: 1 VM から複数ノード E2E まで。**sv01 の derivation から導出**。
  `services.nextcloud` が宣言的に install するため venue 側 seed がほぼ不要。
  上書きは最小限: `servers.hosts.*.fqdn` / `settings.datadirectory`（本番 `/srv/NAS/nextcloud`）/
  `settings.trusted_domains` / sops secret の path（平文テスト値）。

### 3.5 リソース管理（隔離の強さに応じて薄く）
- **workspace を第一級**（`$CHECK_TMP`、実行ごとに必ず破棄）／**instance を第一級**（runner が用意し丸ごと破棄）。
- **registry は作らない**。残るのは隔離不能な外部サービスだけ → prefix（`verify-<run-id>`）＋専用テスト面＋明示回収。
- **温かい venue は hermetic ではない** → prefix 規律 ＋ `verify venue reset`。

### 3.6 実測で確定した事実（土台）
| 事実 | 帰結 |
|---|---|
| `systemd-run --user -p ProtectHome/PrivateTmp/…` は全て拒否 | systemd は隔離に使えない |
| `unshare -Ur` 可（`-Urm` ＋ ro bind で EROFS 強制） | 軽い隔離の選択肢（コンテナを採るなら不要） |
| store バイナリは**絶対 store パス**の interpreter | alpine ＋ store bind で動く |
| `.opencode-wrapped`（bun）は `/lib64/ld-linux-x86-64.so.2` を埋め込む | **derivation を修正**（下記）→ shim 不要 |
| patchelf は bun の self-check を壊す（無言で generic CLI に落ちる） | **使わない**。ラッパーで store ローダを明示起動 |
| `docker compose` v5.4.0 / docker 29.8.1 / ユーザーは docker グループ | compose 採用可能 |
| `opencode --standalone` / `opencode api` / `--session` | **opencode の隔離はネイティブ**（temp XDG ＋ 私有サーバ）。コンテナ不要 |
| `/api/plugin?directory=…` は遅延ロードで空を返しうる | チェック側でリトライ |
| モック LLM の前例 `/tmp/opencode/mock_llm.py`、スキル `openai-compatible-provider` | LLM を決定的・オフライン化できる |
| sv01 は `pkgs.nextcloud35` ＋ deck/calendar/tasks/whiteboard、OpenLDAP、Postgres | venue を本番に合わせられる |
| `project-provision` は sv01 の `sudo`＋`occ`＋`ldapctl` 前提 | **client 化しないと隔離テスト不可**（改善項目） |
| ディスク 4.6G 空き（`rebuild-sv01` 済みで sv01 closure は store にあり） | nixosTest VM の追加消費は小さい見込み |

**opencode2 の derivation 修正（実装済み）**: `packages/opencode2.nix` のラッパーを
`exec ${glibc}/lib64/ld-linux-x86-64.so.2 --library-path ${glibc}/lib --argv0 "$0" .opencode-wrapped "$@"` に変更。
`installCheck` はラッパー実行に変更（サンドボックスに `/lib64` が無い＝FHS 非依存の証明）。
`flake.nix` の docker イメージから `/lib64` symlink（`extraCommands`）を削除。
実測: alpine ＋ `-v /nix/store:/nix/store:ro` のみで `--version`/`--help`/`serve` が動作。

## 4. 実装済み（2026-10-17〜18）
- `verify` CLI v2 ＋ HM 配線 ＋ `components/home/syoch/default.nix` で enable。
- dotfiles の checks 5 本。実測 `verify: nextcloud-auth=pass nix-parse=pass ocdesk-catalog=pass plugin-load=pass roles=pass`。
- `packages/opencode2.nix` のローダ修正 ＋ `flake.nix` のイメージ整理。
- 記録: global memory `design/verify-harness` / `knowledge/bun-binary-store-loader`、スキル `opencode/verify-checks` / `nix/bun-binary-store-loader`。
- Deck（board 5）に改善カード 24 枚、P1 の 2 枚を Done、6 枚に実装コメント。

## 5. 実装計画（Phase 0–5）
- **Phase 0 前提整備**: `rebuild-hm`（opencode2 新 derivation `g52yqkj…` と verify v2 を反映）／現行 5 本の再分類を Deck に反映。
- **Phase 1 コンテナ実行**: 3.3 の定型を runner に実装。宣言 `env=hermetic|ambient`、`net=none|venue`。
  合格条件: `nix-parse` が同じ結果／`touch $HOME/x` が EROFS／`curl 127.0.0.1:12000` が失敗。
  落とし穴: `docker run` の exit 125/126/127 は `error` に分類。
- **Phase 2 health 分離と再分類**: `verify health` 追加、`nextcloud-auth` を移す。`plugin-load` を私有インスタンス版へ、`roles` を `bun test` へ。
  合格条件: `verify`（既定）が実サーバ/実 DB を読まない（実サーバを止めても pass）。
- **Phase 3 check SDK ＋ mock LLM**: `.agents/verify/` に `mock_llm`（台本差し替え可）/ `nc_stub` / `oc_run` / `assert_tool_call`。
  合格条件: 1 本のチェックが「意図だけ」で書け、決定的に pass。
- **Phase 4 venue（compose）**: `.agents/verify/compose.yaml` ＋ runner の合成。
  合格条件: サービス名 DNS で到達／`down -v` 後に `docker ps -a` に残骸ゼロ。
- **Phase 5 nixosTest 3 段（sv01 導出）**:
  ① venue 単体（NC/LDAP 起動＋occ。sv01 設定の回帰テストを兼ねる）
  ② agent 単体（opencode2 ＋ モック LLM ＋ NC スタブ。既定で走る）
  ③ **E2E**（venue ＋ agent の 2 ノード、`--all` のみ）: **mock LLM の元で Deck カードでタスクを共有し、
     role_send でメッセージを転送する**。roles は同一サーバ内 in-process 配送なので agent ノードは 1 つ（2 セッション=2 role）。
     検証: venue 側でカード確認（occ/OCS）／agent 側 DB で B のセッションにメッセージ到達を確認。
  合格条件: 3 段すべて `nix flake check` で通る。

## 6. 検証方法（共通）
- チェック追加時は**修正前リビジョンで失敗する**ことを手で 1 回確かめる（FAIL_TO_PASS の簡易確認）。
- 失敗時は runner が該当ログの tail と `verify log <name>` を表示。検索は `verify log <name> | rg` / `verify export --out DIR`。
- 隔離の検証は「**できてはいけないこと**を試す」: `$HOME` への書込（EROFS）／実サーバへの到達（失敗）／実行後の残骸（`docker ps -a`・`verify gc`）。
- メタ機構（manifest による PASS_TO_PASS 保護、`why:` 強制、FAIL_TO_PASS 自動ゲート）は**入れない**（YAGNI）。
  運用ルール 2 つ: ①修正したらチェックを 1 本足す ②既存チェックの変更は著者以外がレビュー。

## 7. 落とし穴（実測済み）
- `verify log -n K` は末尾改行を落としてから split（末尾空要素で 1 行ずれる）。
- `docker run <image> --version` は Cmd を上書きして `exec: "--version"` エラー（`docker run <image>` か `--entrypoint`）。
- patchelf は**無言で壊す**（generic CLI へフォールバック）。
- `/api/plugin` は `?directory=` 必須 ＋ 遅延ロード → リトライ。
- `systemctl --user show <unit> -p Environment` は `--value` 必須。
- Nix は**未追跡ファイルを見ない** → 新規チェック/derivation は `git add` してから build/eval。
- `packages/verify/verify.ts` を変えたら **`rebuild-hm` が要る**（store path 固定）。
- `verify gc` は `wal_checkpoint(TRUNCATE)` を挟まないと縮まない。

## 8. 未決・保留
- HM switch 未実行（opencode2 新 derivation ＋ verify v2）。未コミット変更が複数あるため適用はユーザー判断。
- `verify health` の出力形式（`status` と同型で良いか）。
- compose venue を per-check プロジェクトにするか per-run プロジェクト＋複数サービスにするか。
- `project-provision` の client 化（T3）— venue テストの前提。設計と同時にプロダクト改善。
- `nextcloud-auth` を health に移した後の「資格情報の健全性」の見せ方（Deck カードか status か）。
- nixosTest の VM クロージャ実測サイズ（`rebuild-sv01` 済みのため小さい見込みだが要計測）。

## 付録A: 隔離検証の安全則（R1–R6） — 2026-10-18 追記

「隔離できているか」を確かめる操作自体が、隔離が破れていた場合に**ホストへ実害を与えうる**。以下の 2 つの危険を塞ぐ。

### 危険の正体
- **A: 検証そのものが有害操作になる** — 例: `touch $HOME/x` が本当に HOME に書く／`curl -X DELETE 127.0.0.1:12000/…` が実セッションを消す
- **B: 隔離されないまま実行される経路がある**（最悪） — 例: docker 停止時に「フォールバックでホスト実行」／誰かが `.agents/checks/x/run` を直接実行

### ルール
- **R1 フェイルクローズ（フォールバック禁止）**: サンドボックスを確立できなければ error/skip。**非サンドボックスで実行しない**（B の遮断・最重要）。
- **R2 有害操作をしない検証方法**（A の遮断）: 「書き込んでみる」必要はない。
  - runner: 起動後に `docker inspect` で**適用済みの** `ReadonlyRootfs` / binds / `NetworkMode` / `CapDrop` を assert。
  - サンドボックス内: `/proc/self/mountinfo`（ro bind の有無）と `ip addr`（netns）を**読むだけ**で assert。
  - 書込で確認する場合は**一意名のセンチネル**（`$HOME/.verify-probe-<run-id>`）にし、漏れていたら**削除して FAIL 報告**（残るのは空ファイル 1 個で回収可能）。
  - **ネットワークの負のテストは GET のみ**（`curl -m 2 http://127.0.0.1:12000/`）。**変更系メソッドは使わない**。
- **R3 実サーバの URL/資格情報をチェックに渡さない**: runner が注入するのはテストインスタンスの値だけ。ambient（health）は**読み取り専用操作のみ**。
- **R4 変更系チェックの自己防衛**: `CHECK_SANDBOX=1` が無ければ**実行を拒否**（デバッグ用の明示 override のみ許可）。「直接実行」経路を塞ぐ最後の砦。
- **R5 rootfs 全体で効かせる**: `--read-only` ＋ `/work` のみ rw なので、書込可否は**パス依存でなくルート FS 依存**（プローブ 1 点で一般化でき、symlink 経由の抜けも塞がる）。
- **R6 runner の特権面を小さく**: docker socket は runner だけが持ち、チェックには渡さない。

### 検証の順序
1. スイートの**先頭**に `sandbox-guard`（R2 の構成 assert）を置き、破れていれば**残りを実行せず中断**（fail fast）。
2. 変更系チェックは R4 で自己防衛。
3. 実行後の残骸確認（`docker ps -a` / `verify gc`）も**読み取りだけ**。

### 残るリスク（正直に）
- センチネルが漏れた場合は HOME に**空ファイル 1 個**（一意名なので特定・削除可能）。
- GET プローブでも実サービスのログには残る（無害）。
- 「検証で確認した経路」と「実際のチェックが通る経路」が違えば意味がない → R5（rootfs 全体）で一般化しておくのが対策。
- **現状（Phase 0）はチェックがホストで動いている**ため、変更系チェックを書く前に Phase 1 ＋ R1/R4 を入れるのが前提。

→ **Phase 1 の合格条件に R1–R6 を含める**（`sandbox-guard` の実装と、docker 停止時に skip/error になり**非サンドボックス実行しない**ことを検証する）。

## Phase 1–2 完了（2026-10-18）

### Phase 1: verify のコンテナ実行（実装済み・実測済み）
- `packages/verify/verify.ts` にサンドボックス実行を実装。チェック宣言は `<name>/env`（`ambient`(既定) | `hermetic`）と `<name>/net`（`none`(既定) | `venue`）。
- サンドボックス（`sandboxArgs` に一元化）: `--read-only` / `--tmpfs /tmp` / `--tmpfs /nix/var/nix` /
  `--cap-drop ALL` / `--security-opt no-new-privileges` / `--network none` / `--user $(id -u):$(id -g)` /
  `-v /nix/store:ro` / `-v $REPO:/repo:ro` / `-v $CHECK_TMP:/work:rw` / `HOME=TMPDIR=/work` /
  `PATH` は runner の `/nix/store/*` のみ / `CHECK_SANDBOX=1` / entrypoint は store の bash。
  イメージは **alpine を digest pin**（`VERIFY_IMAGE` で上書き可）。
- **`--tmpfs /nix/var/nix` が鍵**: nix は書込可能な state dir を要求する（`profiles`/`temproots` を作る）が、
  実体を bind すると store DB と **daemon socket** を露出する（daemon 経由で store を壊しうる）。
  空の tmpfs なら `nix-instantiate --parse` は動き、DB も socket も見えない。
- **`sandboxGuard`（R2）**: 実行前に `docker create` → `docker inspect` で
  `ReadonlyRootfs` / `NetworkMode` / `CapDrop=ALL` / `no-new-privileges` / 3 つの bind を**読んで** assert。
  破れていれば**何も実行せず中断**（exit 1）。R1 フェイルクローズはフォールバック経路を作らないことで担保。
- 実測（一時フィクスチャ `sbtest`）: ①rootfs ro・`/work` rw・`CHECK_SANDBOX=1` ②実 HOME は不可視かつ不可書
  （一意名センチネルはホストに漏れず）③`curl 127.0.0.1:12000`（**GET のみ**）が失敗
  ④`nix-parse` が hermetic で pass、**壊れた .nix では fail**（＝空振りでない）
  ⑤不正 digest では guard が落ち、**1 件も実行せず exit 1** ⑥コンテナ残骸ゼロ。
- 落とし穴: `docker run` の exit 125/126/127 は `error` に分類（チェックの fail と混同しない）。
  タイムアウト時は `docker rm -f <name>` でコンテナを殺す。

### Phase 2: health 分離と再分類（実装済み・実測済み）
- `<name>/health` マーカーで **`verify health`（ambient 専用・ゲートにしない）** に分離。既定の `verify` は health を実行しない。
- 再分類の結果:
  - **hermetic（既定の `verify`）**: `nix-parse`、`role-registry`（新規）
  - **health**: `plugin-load` / `roles` / `nextcloud-auth` / `ocdesk-catalog`
- `role-registry` は `modules-hm/apps/opencode/role-registry.test.ts`（bun test、4 tests / 12 assertions）。
  `role-registry.ts` は plugin ランタイム非依存の純モジュールなので、`OPENCODE_DB` を `$CHECK_TMP` に向けて
  **一時 DB** でテストできる（`DB_PATH` は import 時に評価されるため、動的 import の前に env を設定する）。
- 実測: `verify`（既定）→ `nix-parse=pass role-registry=pass`（実サーバ/実 DB に触れない）。
  `verify health` → `nextcloud-auth / ocdesk-catalog / plugin-load / roles` が pass。
- 注: 「実サーバを止めても pass」の実測はできない（自分がそのサーバ上で動いているため）。
  代わりに**既定の実行集合が hermetic のみ**であることを構造で担保している（`--network none` も実測済み）。

## Phase 3（部分完了）と重要な訂正（2026-10-18）

### Phase 3: check SDK ＋ mock LLM（実証済み）
- `.agents/verify/mock_llm.ts`: OpenAI 互換のモック（`POST <base>/chat/completions`、SSE と非 SSE の両対応、
  `MOCK_SCENARIO` で台本＝ assistant ターンの配列、`MOCK_TOOL_CALLS` も書ける形）。
- `.agents/checks/mock-llm-turn/run`（`env=hermetic`）: サンドボックス内で
  ①モックを起動 → ②`opencode run --standalone --model mock/echo` を一時 XDG で実行 → ③台本の応答
  `PONG-FROM-MOCK` が出力に現れることを assert。**実測 pass**（モデルを介した試験が hermetic・決定的・無課金で書ける）。
- 配線: `packages/verify.nix` が `VERIFY_GLIBC` / `VERIFY_OPENCODE` を焼き、runner がコンテナへ転送する。
  プロバイダ設定は `{provider:{mock:{npm:"@ai-sdk/openai-compatible",options:{baseURL,apiKey},models:{echo:{name:"Echo"}}}}}`。

### 重要な訂正: ローダ明示起動は誤りだった
- 以前「ラッパーで store ローダを明示起動すれば `/lib64` 不要」と結論したが**誤り**。
  明示起動すると **`/proc/self/exe` がローダを指し**、bun の**自己再 exec**（`run --standalone` が子に `serve` を起動）が
  `serve: cannot open shared object file` で壊れる。
- 正解は **直接 exec ＋ FHS ローダを環境が用意する**: ホストは NixOS の **nix-ld**（`/lib64/ld-linux-x86-64.so.2` → nix-ld）、
  コンテナは **`-v ${VERIFY_GLIBC}/lib64:/lib64:ro`**（store の glibc を bind）。
- 対応: `packages/opencode2.nix` を `makeWrapper` の直接 exec に戻し（installCheck のみローダ明示起動で `--version`）、
  `flake.nix` の docker イメージの `/lib64` symlink を復活、`verify.ts` のサンドボックスに `/lib64` bind を追加。
- 教訓: **`--version` が通っても自己再 exec は壊れている**。重い経路（`run --standalone`）まで検証する。

### その他の実測知見
- サンドボックスの `--tmpfs /nix/var/nix` は「nix が書込可能な state dir を要求する」ためのもの。
  ただし**複数の nix プロセスを並列に走らせると空 state dir の初期化が競合**し、`nix-parse` が偽の失敗を出した
  → チェック側を直列化（`xargs -P1`）して安定（5/5 pass）。
- 既定の実行集合は hermetic のみ: `mock-llm-turn` / `nix-parse` / `role-registry`。health は 4 本。

## Phase 4 完了: venue（compose） — 2026-10-18

- `verify venue up | down | status` を実装（`docker compose -p verify-<repo> -f .agents/verify/compose.yaml --env-file <生成> up -d --wait`）。
- **store パスを compose ファイルに書かない**: runner が `$XDG_DATA_HOME/opencode/verify/venue/<repo>.env` を生成し、
  `--env-file` で `VERIFY_BASH` / `VERIFY_BUN` / `VERIFY_STORE_PATH` / `VERIFY_LIB64` / `REPO_ROOT` / `VERIFY_NET` を渡す。
- venue のサービスは**チェックと同じ隔離定型**（ro rootfs, store/repo ro bind, `/lib64` bind, PATH 注入, cap drop, no-new-privileges）＋ healthcheck。
- `net=venue` のチェックが選ばれたら **runner が venue を自動で up**（idempotent・忘れ防止）。up できなければ fail closed。
- `.agents/verify/stub.ts`: 決定的なスタブ HTTP（`/health`, `/catalog`）。`.agents/checks/venue-reachable`（hermetic + net=venue）が
  **サービス名 DNS で到達**し、**ホスト（127.0.0.1:12000）には到達しない**ことを assert（GET のみ）。
- 実測: `venue up` → stub が healthy / 既定の `verify` が venue を自動起動して `venue-reachable=pass` /
  `venue down` でコンテナ・ボリューム・ネットワークが**残らない** / hermetic フィクスチャも pass。
- CLI の引数順: `verify venue up -C <dir>`（アクションが先）。
- 残: 既定の実行集合は hermetic 4 本（mock-llm-turn / nix-parse / role-registry / venue-reachable）、health 4 本。

## Phase 5 tier ① 完了: venue を sv01 から導出（2026-10-18）

`checks/nc-venue.nix`（flake 出力 `checks.x86_64-linux.nc-venue`）が **pass**。
実測: VM 起動 → PostgreSQL / OpenLDAP / NextCloud **35.0.1** が立ち上がり、
`nextcloud-occ status` が `installed: true`、`app:list` に `deck`、`curl -H 'Host: venue' http://localhost/status.php` が
`"installed":true` を返す。**venue は sv01 のモジュールそのものから導出**（版・schema・app 構成が本番と一致）。

### 導出に必要だった上書き（再利用できる知見）
1. **モジュール構造**: `options.sops.secrets` を足すときは素の config 属性と混ぜられない → `imports` ＋ `options` ＋ `config = { … }` に分ける。
2. **sops のスタブ**: sops-nix を入れずに `options.sops.secrets` を
   `attrsOf (submodule { freeformType = attrsOf anything; options.path = mkOption str; })` で定義し、
   参照される **7 つの secret**（`nextcloud-admin-password` / `nextcloud-whiteboard` / `nextcloud-env` /
   `ldap-admin-password` / `ldap-nextcloud-password` / `portal-db-password` / `talk-db-password`）の `path` を
   `lib.mkForce` で `/run/verify-secrets/<name>` にし、`systemd.tmpfiles.rules` で平文を置く。
   （`freeformType` が無いと `owner`/`mode` で落ちる）
3. **優先度**: モジュール側が設定済みの項目は **`lib.mkForce`** が必要（`fqdn` / `ssl` / `https` /
   `settings.overwriteprotocol` / `settings.datadirectory` / `appstoreEnable` / `extraApps` /
   `phpExtraExtensions` / `maxUploadSize` / `nextcloud-custom-config.enable` / `nextcloud-whiteboard-server.enable`）。
4. **datadirectory の罠**: nixpkgs モジュールは `settings.datadirectory = mkDefault "<home>/data"`（= `/var/lib/nextcloud/data`）。
   sv01 は `/srv/NAS/nextcloud` を設定しているので、**VM では `/var/lib/nextcloud/data` に force** しないと
   「Your data directory is invalid（`.ncdata` 不在）」で `nextcloud-setup` が失敗する。
5. **sv01 固有で無効化したもの**: `systemd.services.nextcloud-custom-config`（sv01 の `nextcloud-occ` ラッパーと Talk 有効化）、
   `services.nextcloud-whiteboard-server`（:3002 の別サービス）、`ssl = null`（acme dns-01 を止める）、`appstoreEnable = false`。
6. **テストスクリプト**: `nextcloud-setup.service` は **oneshot**（成功後に inactive になる）ので `wait_for_unit` できない。
   `phpfpm-nextcloud.service` / `nginx.service` を待ち、**成果物**（`occ status` / `status.php`）で判定する。
   vhost は `Host: venue` を付ける。OCS の basic 認証は 401 になった（別途調査）ので、venue 単体の判定は `occ` と HTTP で行う。

### コスト（実測）
- VM テスト 1 回 = **約 45〜60 秒**（タイムアウトさせると 10 分）。ビルドは sv01 の closure とほぼ共有（symlink）なので追加は小さい。
- ディスクは 4.1G → 3.0G に減少（VM テストの出力とドライバ）。必要なら `cleanup`（nix GC）で戻せる。

### 残: tier ③（E2E）
venue ノード ＋ agent ノード（opencode2 ＋ プラグイン ＋ mock LLM）の 2 ノードで、
**mock LLM の元で Deck カードでタスクを共有し、role_send でメッセージを転送する**シナリオ。
tier ② 相当（agent 単体）は既にサンドボックス＋`--standalone`＋mock LLM で実現済みなので、E2E の追加要素は
「実 NC/Deck を相手にすること」と「2 セッション間の role_send」。

## 統合試験（統合試験の充実） — 2026-10-18

`checks/nc-venue.nix` を「起動確認」から**統合試験**に拡張し、**pass**（commit `fb3bbe5`）。

### 何を検証しているか
1. **venue**: sv01 のモジュールから導出した NextCloud 35 ＋ LDAP ＋ PostgreSQL が立ち上がり install される。
2. **本物のツールを実 NC に対して実行**: `tools/nextcloud-deck.ts` を **本物の `role-registry.ts`** 経由で
   VM 内から呼び、`boards` / `create` / `mine` を実行。
   - `@opencode-ai/plugin` は **identity スタブ**（`tool({...})` が引数をそのまま返し、`tool.schema` は
     chainable Proxy）で import を通す。実行時は no-op なので意味を変えない。
   - ドライバは `environment.etc."verify-plugin"` として VM に入れ、`bun drive.ts <action> [title]` で呼ぶ。
   - 資格情報は `agent_role` に upsert（`nc_uid`/`nc_secret` = テストユーザのログインパスワードで basic 認証が通る）。
3. **実 NC 側で確認**: 作成したカードが OCS の stacks エンドポイントにも現れることを確認（ツールの出力だけを信じない）。

実測の出力:
```
- board 1: Welcome to Nextcloud Deck! (active, editable)
nextcloud_deck: created card 6 "E2E card" in "To Do", assigned to test-role.
Welcome to Nextcloud Deck!: - [card 6] E2E card | in "To Do" | assigned: test-role
```

### 実装で判明した罠（再発防止）
- **vhost 名**: NextCloud の vhost は導出したホスト名（`venue`）。`Host: localhost` だと**既定 vhost に当たり 404**。
  VM に `networking.extraHosts = "127.0.0.1 venue"` を入れ、`NEXTCLOUD_URL=http://venue` を使う。
- **Deck は既定ボードを持つ**: アプリを有効にすると "Welcome to Nextcloud Deck!"（board 1）が自動作成される。
  ボードを自分で作る必要はない（`POST /boards` は 400 になった）。
- ツールの `create` は `boards[0]` と stack "To Do" を既定に使う（board_id 不要）。

### まだ残っている E2E
opencode **サーバ**を VM で起動し、**プラグインを読ませ**、mock LLM を provider にして
`nextcloud_deck` → `role_send` の台本（`scenarios/deck-role.json`）を走らせ、
2 セッション間の配送と venue のカードを assert する。
→ `tools.v2.ts` / `roles.v2.ts` が import する `@opencode-ai/plugin` の面をスタブで覆う必要がある（次の山場）。

## E2E 完了（mock LLM → 本物のプラグイン → sv01 導出 venue） — 2026-10-18（commit `b17ec2c`）

`checks/nc-venue.nix` が **E2E として pass**（VM テスト 62 秒）。構成は単一 VM:
sv01 導出の venue（NC 35 + LDAP + PG）＋ 本物の opencode サービス（プラグイン: roles / tools / agents-bridge）
＋ mock LLM（台本）＋ 本物の `nextcloud_deck` / `role_send`。

### 実測の流れ
```
⚙ nextcloud_deck {"action":"create","title":"E2E card"}
⚙ role_send {"role":"venue-b","message":"deck card E2E card is ready"}
DECK-SHARED-AND-RELAYED
```
- 検証 1: 作成カードが **実 NC に存在**（独立クライアント curl で `/index.php/apps/deck/api/v1.0/boards/1/stacks` を確認）
- 検証 2: 転送メッセージが **対象セッションのモデル要求に到達**（`grep -c` で 1）
- さらに `tools/nextcloud-deck.ts` を registry 経由で直接叩く統合試験（boards/create/mine）も同テスト内で pass

### 実装で判明した罠（すべて記録・再発防止）
1. **NixOS VM で unpatched (bun) バイナリを動かすには `programs.nix-ld` を enable ＋ `libraries` まで設定**する
   （enable だけだと子プロセスが libc を見つけられず `Standalone server exited before reporting readiness`）。
   ホスト（`components/host/syoch-nix/default.nix`）と同じ libraries を入れる。
2. **新しい DB は opencode のものでなければならない**: 先に `agent_role` を作ると
   `Database is not empty and has no session table` で起動拒否。**サーバを先に起動して schema を作らせ、後から seed** する。
3. **systemd サービスには `HOME` が無い** → role registry が `$HOME/.local/share/...` を見つけられず
   `unable to open database file`。サービスに `HOME=/root` を渡す（実運用の HM も同じ罠に注意）。
4. **Deck の stacks は `/index.php/apps/deck/api/v1.0/...`**（`/ocs/v2.php/...` は 404）。
5. **単一ファイルの Nix パス入力は store で `<hash>-<name>` になる** → `cp` は宛先名を明示する。
6. `--standalone` ではなく**サービス + `--server`** にすると DB/schema と plugin 配置が自然に揃う（実運用と同じ形）。

### コスト
- VM テスト 1 回 = **約 60 秒**。ディスクは 3.0G → 2.4G（反復で徐々に消費。必要なら `cleanup` で GC）。

### これで設計（project memory の Phase 0–5）が一通り実装・検証された
- hermetic なチェック（サンドボックス）: mock-llm-toolcall / mock-llm-turn / nix-parse / role-registry / venue-reachable
- ambient な health: plugin-load / roles / nextcloud-auth / ocdesk-catalog
- 統合/E2E: `nix build .#checks.x86_64-linux.nc-venue`（venue 導出 ＋ 本物のツール ＋ E2E）

## 訂正と簡素化: opencode2 のインタプリタを store の ld.so に patch（2026-10-18, commit `b4cb4dc`）

**「patchelf は bun の self-check を壊すので使えない」という以前の結論は誤りだった**（再現せず）。
正しくは:

- `patchelf --set-interpreter ${pkgs.glibc}/lib/ld-linux-x86-64.so.2 --set-rpath ${pkgs.glibc}/lib <実体バイナリ>`
  で **interpreter が store のローダを指す**（Nix の通例どおり）。実測で:
  - `opencode --version` が `opencode v2.0.32`（bun 版ではない）＝ **self-check は無事**
  - `opencode run --standalone` が `serve` を子起動して完走 ＝ **自己再 exec も無事**
- **nix-ld は「patch できないバイナリをそのまま動かすためのフォールバック」**として位置付ける。
  自分の derivation で直せるものを nix-ld に頼らせない（VM で使うなら `libraries` まで設定が要る）。

### これで消えた回避策（すべて不要になった）
- `packages/verify` のサンドボックスの **`/lib64` bind**（`VERIFY_GLIBC` ごと削除）
- `checks/nc-venue.nix` の **`programs.nix-ld`**（＋ libraries）
- `flake.nix` の dockerTools イメージの **`/lib64` symlink**

### 再検証（全経路 pass）
| 経路 | 結果 |
|---|---|
| `nix build .#opencode2`（installCheck が**ラッパー実行**＝ビルドサンドボックスに `/lib64` 無し） | pass |
| `verify`（`/lib64` bind 無し）の hermetic 4 本 | pass |
| サンドボックス内の `opencode`（`mock-llm-toolcall` / `mock-llm-turn`） | pass |
| venue/E2E VM テスト（`programs.nix-ld` 無し） | pass（`nextcloud_deck` → `role_send` → `DECK-SHARED-AND-RELAYED`） |
| dockerTools イメージ（`/lib64` symlink 無し） | `opencode v2.0.32` |

### 学び
- 「環境側で回避する」（nix-ld / `/lib64` bind / ローダ明示起動）より、**成果物側で直す**（interpreter を store に向ける）方が
  経路ごとの設定が不要になり、保守範囲が縮む。
- 過去の誤診（無言で generic CLI に落ちる）は、**別の操作**（おそらく rpath/interpreter の不整合）だった可能性が高い。
  判定は「`--version` のバナー」と「自己再 exec（`run --standalone`）」の 2 点で行う。
