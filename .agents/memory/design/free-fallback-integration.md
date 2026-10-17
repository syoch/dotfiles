# opencode free-tier fallback 統合依頼 (ocdesk → dotfiles, 2026-10-16)

依頼パッケージ: `~/ghq/github.com/syoch/ocdesk/integrations/opencode-free-fallback/`
(README.md / DESIGN.md / plugin.ts / plugin.test.ts / policy.example.json)

## 目的
無料/stealth な opencode.ai モデル (`opencode/<*-free>`) を優先して使い、
free tier 枯渇時は ocdesk が提供する有料モデルへ同一ターンを継続する。

## ハード制約 (実測済み・設計の根拠)
`*-free` は **opencode アプリ本体しか通らない** (curl / bun / @opencode/sdk /
ocdesk proxy いずれも `403 FreeTierError`)。よって切替は ocdesk 側では実装できず、
**opencode の plugin (in-process) が唯一の実装場所**。ocdesk は policy/registry と
有料 leg の provider を担う。

## plugin が ocdesk に要求する contract (未実装)
- `GET  /api/free-fallback/policy?directory=<dir>[&project_id=...]`
  -> `{enabled, freeProvider:"opencode", free:[...], paid:{providerID,modelID}}`
- `POST /api/free-fallback/events` (枯渇 audit; 204)
- 優先順位: inline JSON (`options.policy`/`$OCDESK_FREE_FALLBACK`) → GET policy → built-in default

## 検出と failover (1.x)
- 検出: `session.error` (ProviderAuthError / ApiError.statusCode 403/429 + "free") と
  `session.status` retry の message テキスト。※ v2 では `reason==="free_tier_limit"` が出る予定。
- 動作: 最後の user message を取得 → `session.abort` → `session.prompt(model=paid)` で再生。
- guard: `(sessionID,userMessageID)` 単位で単発。

## 既知の制限 (prototype)
- **paid を sticky にできない** (1.x に model override hook なし)。次の user turn で
  再び free を選ぶと再度 failover する。ログで警告するのみ。
- replay で user メッセージが重複する (revert するか許容)。
- 検出は reactive (quota は非公開、1 回失敗して初めて分かる)。

## dotfiles 側ハンドオフ checklist (DESIGN §10)
1. `plugin.ts` を `~/.config/opencode/plugins/free-fallback.ts` へ配置 (or config.plugin)
2. ocdesk provider 追加 (`baseURL` に `/v1` 必須, apiKey=token) — skill `opencode/openai-compatible-provider`
3. ocdesk 側の 2 endpoint (policy GET / events POST) + DB table
4. 既定 policy (free list + paid model) と per-project override の決定
5. FreeTierError を強制する E2E テスト

## 状態
読み込みのみ完了 (2026-10-16)。dotfiles 側の実装/判断は未着手。

## フォールバック順序の確定 (2026-10-16 ユーザー決定)

正しい順序: **free モデルをすべて使う → ocdesk のルーティング (paid) に載せる**。
その段階で ocdesk が利用不可なら**許容**（しょうがない）。それ以上の追加
フォールバックは設計しない（過剰化を避ける）。

含意:
- prototype の「paid が sticky でない」制限は実害なしと判断。次ターンで free に
  戻る挙動は「free 優先」の意図と一致するため許容する。
- 「free をすべて使う」= free list を順に消費する（`free: [...]` の順序が意味を持つ）。
  per-model quota 枯渇なら次の free、全 free 枯渇で paid(ocdesk) へ。
- ocdesk 側 endpoint (policy GET / events POST) と有料 leg provider は引き続き必要。
- E2E 検証の合格条件もこれに合わせる: 全 free 枯渇 → paid replay が成功すること。
  paid 側障害時のリトライループは作らない（ログのみ）。

## dotfiles への vendoring 完了 (2026-10-16)

方針: **一旦 vendoring**（後日 Nix Flake / packaging へ）。
- plugin を `modules-hm/apps/opencode/free-fallback.ts` に配置（ocdesk の
  `integrations/opencode-free-fallback/plugin.ts` と同一）。
- nix 配線: `modules-hm/apps/opencode.nix` に option `free-fallback` を追加。
  `enable` で `~/.config/opencode/plugins/free-fallback.ts` を
  `mkOutOfStoreSymlink`、`ocdeskUrl`(default `http://127.0.0.1:12001`) を
  opencode systemd service の `OCDESK_URL` として注入。
- `components/home/syoch/default.nix` で `free-fallback.enable = true`。
- provider `ocdesk` はユーザーが追加済み（`provider.ocdesk`, baseURL `/v1`,
  model `generic-worker`）。
- policy は ocdesk 側で決める（plugin 側は built-in default にフォールバック）。
- 検証: `bun build --no-bundle` 型チェック OK、ocdesk 側 `bun test` 3 pass、
  `nix-instantiate --parse` OK、`nix eval` で
  `free-fallback={enable=true,ocdeskUrl=...}` / `Service.Environment=["OCDESK_URL=..."]`
  を確認。
- 反映は `make rebuild-hm`（opencode.service が再起動する点に注意）。未コミット。
- test (`plugin.test.ts`) は ocdesk 側に残置（dotfiles には未 vendoring）。

## パッケージ更新に追随して再 vendoring (2026-10-17)

ocdesk 側で大幅更新 (prototype → sticky switch 対応)。dotfiles へ再 vendoring 済み。

### 変更点 (旧 prototype との差)
- `plugin.ts` が helper を `./internal.ts` に分離（V1 loader は**ファイルの全 named
  export を plugin とみなす**ため、plugin.ts は `FreeTierFallback` のみ export）。
- **sticky switch** 実装: `POST {serverUrl}/api/session/{id}/model`（opencode 1.19.0、
  `serverUrl` は V1 plugin input から）。到達不能なら abort+replay に fallback。
- 状態機械: free→paid (枯渇: `session.error`/`session.status` retry) /
  paid→free (recovery: backoff 後の次 user turn)。
- `session.created` / 初回 turn で free-first にルーティング (無効時は target model)。
- ocdesk contract 変更: policy は `GET {ocdeskUrl}/api/resolve?session_id=`、
  catalog は `POST /api/catalog/sync`、events は `POST /api/free-fallback/events`。
- backoff: `OCDESK_FREE_FALLBACK_BACKOFF_MS` / `_BACKOFF_MAX_MS`。
- 1.x では config tuple の plugin options が local plugin file に届かない（env を使う）。

### dotfiles 側の配置
- `modules-hm/apps/opencode/free-fallback/plugin.ts` + `internal.ts`（byte-identical）。
- nix: `free-fallback.enable` で `free-fallback/plugin.ts` を
  `~/.config/opencode/plugins/free-fallback.ts` へ mkOutOfStoreSymlink。
  `ocdeskUrl`(default `http://127.0.0.1:12001`) を opencode service の `OCDESK_URL` へ。
- 検証: `bun build --no-bundle` OK / symlink 2 段チェーンで `./internal.ts` が
  realpath 解決することを bun import で確認 / `nix eval` で source を確認。
- `test/` harness は ocdesk の `src/server.ts` に依存するため dotfiles には vendor 不可。
  `plugin.v2.ts` は opencode v2 用（`@opencode/plugin`）なので未 vendoring。
- 反映は `make rebuild-hm`（opencode.service 再起動）。未コミット。

### 未反映の注意
installed opencode は **1.19.0**（`pkgs.unstable.opencode`）。sticky switch endpoint は
1.19.0 で動作確認済み（ocdesk 側の TUI 検証）。

## Nix Flake として取り込み (2026-10-17)

ocdesk が flake 対応したので、vendoring をやめて flake input で消費する形に変更。

- `flake.nix`: `inputs.ocdesk.url = "github:syoch/ocdesk"` を追加（flake.lock 更新済）。
- `components/home/syoch/default.nix`: `inputs.ocdesk.homeManagerModules.ocdesk` を
  import し `services.ocdesk = { enable = true; opencodeDb = ~/.local/share/opencode/opencode.db;
  plugin.enable = false; }`。ocdesk サーバを systemd --user で常駐 (port 12001)。
- `modules-hm/apps/opencode.nix`: plugin を ocdesk flake の
  `packages.<system>.free-fallback`（単一バンドルファイル）から配置。
  `OCDESK_URL` を opencode service に env 注入。
- vendored `modules-hm/apps/opencode/free-fallback/` は削除。

### ocdesk HM モジュールのバグ（要修正）
`nix/hm.nix` の `home.file.<plugin.path>.source = cfg.plugin.package` だが、
`packages.free-fallback` は **ディレクトリ**（中に `free-fallback.ts`）。
そのままだと `~/.config/opencode/plugins/free-fallback.ts` がディレクトリへの
symlink になり壊れる。dotfiles 側は `services.ocdesk.plugin.enable = false` にして
`"${pkg}/free-fallback.ts"` を明示配置して回避。
修正案: package を単一ファイル出力にする（`--outfile=$out` にして mkdir しない）か、
module 側で `"${cfg.plugin.package}/free-fallback.ts"` を指す。

### 検証
`nix flake lock` OK / `nix eval` で services.ocdesk・plugin file source・OCDESK_URL を確認 /
store の bundle を bun import して `FreeTierFallback` のみ export を確認 / parse OK。
反映は `make rebuild-hm`（ocdesk.service 追加 + opencode.service 再起動）。未コミット。

## ocdesk 修正に追随して回避策を撤去 (2026-10-17)

ocdesk `fa5d84a` で `packages.free-fallback` を**単一ファイル出力**に修正
(`runCommand "free-fallback.ts"` + `--outfile=$out`、`mkdir` なし)。これにより
`home.file.<path>.source = cfg.plugin.package` がファイル symlink になり正しく動く。

dotfiles 側の変更:
- `flake.lock` を ocdesk `fa5d84a` に更新。
- `modules-hm/apps/opencode.nix`: plugin の明示配置を撤去。`hm-module.opencode.free-fallback`
  は **OCDESK_URL を opencode service に注入するだけ**に縮小（plugin 配置は ocdesk モジュール）。
  未使用になった `inputs` arg も削除。
- `components/home/syoch/default.nix`: `services.ocdesk.plugin.enable = false` を削除
  （ocdesk モジュールの既定配置をそのまま使う）。
- README 更新。

検証: `nix eval` で plugin source =
`/nix/store/npbp9jlrbia7h87sjdjhpn3mnbp254l3-free-fallback.ts`（ファイル）、
`services.ocdesk.plugin.enable = true`、OCDESK_URL env を確認。
build したファイルを bun import して `FreeTierFallback` のみ export を確認。parse OK。
反映は `make rebuild-hm`。未コミット。
