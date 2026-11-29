# Logfare provider の API・モデル選定・上限

## TL;DR
- モデル健全性は **`GET https://logfare.ai/v1/status?hours=1`**（キー不要・**1h 窓を明示する**）。選定は tps / TTFT / 成功率を併せて見る。
- **24h 既定値に騙されるな**。同じモデルが 24h では `operational 0.88` でも 1h では `degraded 0.60` ということがある。
- 直近の成否は **`GET /v1/status/history?hours=1`** の `data[].buckets[]`（1〜2 分刻みの status/uptime）で、激しく上下しているかを見る。
- `real_traffic_success_rate` は **API 層の成功率**でありタスク品質ではない。**再試行 / fallback の判断**にのみ使う。
- Pro の同時接続は **24**、リクエストレートは **160/min**。concurrency 超過は自動でキューイング（最大 30 秒）。リクエストレートは別枠で、一斉起動すると 429。
- エンドポイントの実体は **netcup (AS214996) の単一 VPS・米東 (Manassas, VA)**。日本から RTT 175ms。**TCP 層は健全**（再送 0.20%・rtt_var 0.05〜1.8ms・IPDV p95 5ms）。ICMP 2.67% ロスは大半がポリシング。
- **「不安定」の主因は ① logfare 上流のモデルフラップ ② 自宅回線の夜間下り輻輳**（`knowledge/pon-buffer-direction-asymmetry`）。**いずれもプロキシでは直らない**。プロキシが効くのは fresh-connection turn の TTFT 0.5〜1.7s 削減のみ（能動 keepalive 付き東京 VPS）。主対策はモデル選定と 1h 窓チェック。

## 物理ロケーションとトランスポート（日本から見た場合）
- `logfare.ai` = `159.195.18.84`（IPv6 `2a0a:4cc0:101:18df:…`）、**AS214996 netcup GmbH**、逆引き `v2202607379862481832.hotsrv.de`。geo DB 2 系統とも **Manassas, Virginia (US East)**・`Netcup KVM`。**単一 VPS・anycast/CDN なし**（`chat.logfare.ai` も同 IP）→ 転送遅延を下げる手立ては無い。フロントは **nginx・HTTP/1.1 keep-alive**（54s idle でも破棄されず — nginx 既定 75s と整合）。
- **経路品質（2026-11-20 昼・150pkt 実測）**: RTT 175ms（p50 175 / p99 194）。IPDV p50=0・p95=5ms・max=20ms。**TCP 層（opencode の live conn、2.8MB 送信中）: rtt 175.3ms / rtt_var 0.05ms・再送 0.20%（5792B/2847519B）・cwnd 211・13.9Mbps**。ICMP ロス 2.67% は netcup.de も 2% → **netcup 系の ICMP ポリシングが主で TCP 実害は軽微**。アクセス区間（CF 東京）は 8.0ms・0% ロス・mdev 0.4ms と清浄 → ロス/ジッタは国際トランジット区間由来。
- **プロキシで直るもの**: fresh connection の TCP+TLS（3 RTT ≈ 520ms）と slow-start（MSS 1448・300KB≈5RTT≈0.9s、1MB≈6RTT≈1.1s）。ただし opencode はコネクションをプールして **≥54s idle でも再利用**するため、**turn 間隔が鯖側 keep-alive（〜75s）を超えたときのみ**コストが発生する。受動的なプロキシは上流も 75s で切れるため再支払い — 効かすには **60s 毎の能動 keepalive probe を持つ VPS nginx/haproxy** が必要。
- **プロキシで直らないもの**: ① **logfare 上流のモデルフラップ**（buckets の unstable↔operational 上下。不安定の主因）、② **自宅回線の夜間下り輻輳**（10-19 実測: 夕方に下り 160→19Mbps・7.8s stall・下り loaded p99 1485ms。プロキシ経由でも同一アクセス回線を通る。opencode-go にも等しく効く）。RTT フロアも不変（CF 東京→VA ≈ 同 175ms）。
- **CF Worker プロキシのリスク**: logfare の shared-IP 予算 240/min に対し、Workers の egress IP は他利用者と共有 → 429 衝突の可能性。自有 VPS なら回避。
- **計測の方法論**: 短期 ping（5pkt）では判断不可。`ping -D` 300pkt + IPDV 集計、そして **`ss -ti dst <ip>` の再送・rtt_var が正本**（ICMP はポリシングで偽陽性）。夜間の再測定で国際区間の劣化有無を確定する（`evening-probe.sh` を access-network-congestion-diagnosis skill scripts に昇格予定）。

## モデル健全性（1h 窓が正本）

出力が長いのでファイルへ落として jq で構造を見る:

```sh
curl -sS 'https://logfare.ai/v1/status?hours=1' -o /tmp/logfare-status1h.json
curl -sS 'https://logfare.ai/v1/status/history?hours=24' -o /tmp/logfare-history.json
jq '{window_hours, overall_status, overall_uptime_percent}' /tmp/logfare-status1h.json
jq -r '.data[] | select((.endpoints//[])|index("chat/completions")) | select(.avg_ttft_ms!=null) | "\(.model_id) \(.status) ok=\(.real_traffic_success_rate) p95=\(.p95_latency_ms)"' /tmp/logfare-status1h.json
# 直近バケット（36 分刻み・UTC）:
jq -r '.data[] | select(.model_id=="deepseek-v4.1-flash-1017") | .buckets[-6:][] | "\(.t) \(.status) \(.uptime)"' /tmp/logfare-history.json
```

### 選定ルール（1h 窓＋history で判断）

1. **1h で `degraded` / `unstable` のモデルは使わない**（24h が良くても）。
2. **bucket uptime < ~80% の時間帯は長待ちを予測**——hy4-flash-free 等の安定モデルへ
   切替えるか、operational バケットへの復帰を待つ。
3. **`stealth/autistic-parrot` は単発の軽い調査・短い自然言語タスク専用**。
   - compaction 時の output 枯渇は user により解消済みだが、**全体レビューのような
     compaction 複数回のタスクでは再発**し、さらに「LOG FILE COPY」「書記の印」
     「架空の法的通知」等、**元のタスクに無い独自の世界観を補完して出力する**ドリフトが起きる（実測）。
   - 単発（compaction 0-1 回）なら事実の正確性は高い: ファイル列挙・行数、
     意味 read（`_finite` の拒否対象等）、ライブラリ 1 つ丸ごと（binstruct 4,413 行）はすべて正確。
   - 出力の規律は緩い（先頭の空行 2 つ・挨拶に「待機中です」と返す・「それ以外は何もしないで」を無視して脚色）。
   - **レビュー / マルチターン / 長時間作業には使わない**（hy4-flash-free 等を使う）。
4. 数値は変動するので **spawn 時に毎回再取得**する。

### 多ターンの見積り

`latency` / `TTFT` が大きいモデルはターン数が多いタスクで致命的に遅い（各ターンで固定費）。
`1 ターン ≈ TTFT + 出力トークン / tps`（300 tok と 1000 tok で評価）。

### success rate の意味（重要）

`real_traffic_success_rate` は **API/輸送層のリクエスト成功率**であり、タスク品質（コード理解・命名・編集の正確さ）ではない。
- **モデル選定の根拠に使わない。** 品質は Aider polyglot / SWE-bench / LiveBench / LM Arena、または同一タスクのローカル micro-bench で見る（`knowledge/model-bench-tool`）。
- success rate は**再試行 / fallback の判断**にのみ使う。

## レート上限

`https://logfare.ai/docs.md` §Request limits（自動更新表）:

| ティア | req/min | req/hour | req/day | 同時 |
|---|---|---|---|---|
| Regular | 40 | 1,000 | 5,000 | 6 |
| Premium | 80 | 2,000 | 10,000 | 12 |
| **Pro** | **160** | **4,000** | **20,000** | **24** |
| New (24h) | 10 | 200 | 500 | 2 |
| Shared network / IP | 240 | 8,000 | 40,000 | —（account/service 制限が適用） |

- Discord boost は request allowance +50%/boost（最大 4 counted）に加え、**boost ごとに concurrent が +12**。
- 各ティアの allowance は全モデル・全 API 形式・全 app で**共有**。
- 日次予算は **00:00 UTC** にリセット。
- `/v1/auth/me` で effective limits（tier / windows / concurrency / boost / usage）を取得できる。

### 並列の実務

- **concurrency は自動キューイング**（最大 30 秒待って空きが出たら開始）。手動の間引きは不要。
- **リクエストレートは別枠**。同時接続に余裕があっても 1 分 160 を超えると 429。多数の worker を起動する時は時間差起動する。
- **lead が `opencode-go/*` 等の通常 OpenCode モデルなら Logfare 枠を消費しない** → worker は 24 本まで。

### エラーと上限超過

- `429`: `error.limits` に window と実効値、`retry_after` も返る。`Retry-After` に従う。
- `429`/`503` を連続で再試行し続けると**キーが自動 pause**される（30 秒）。`Retry-After` を守れば pause されない。
- `5xx` はプロバイダ障害/混雑 → バックオフまたは別モデル。
- エラー文言: 「Your account has reached its request budget」= アカウント日次予算、「This network has reached its inference request budget」= 共有ネットワーク予算。

## モデル一覧

`GET /v1/models`（キー不要）で `tier` / `access_tier` / `premium_unlocked` / `chat_capabilities`（tools 対応）/ `context_length` / `max_output_tokens` / `rate_limit_exempt` が取れる。
`logfare/auto` は失敗時に次のモデルへフォールバックする（`logfare/random` は別名）。
