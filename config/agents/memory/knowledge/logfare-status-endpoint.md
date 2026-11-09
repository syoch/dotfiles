# logfare プロバイダの状態取得 API と実測スナップショット

## 状態取得コマンド（ユーザー提供 2026-11-07）

```sh
curl https://logfare.ai/v1/status | jq -r '.data[] | {id: .model_id, name: .display_name, tps: .avg_tps, ttft: .avg_ttft_ms, success_rate: .real_traffic_success_rate} | select(.tps != null) | "\(.name): \(.tps) tok/s +\(.ttft)ms | \(.success_rate)"'
```

## 2026-11-07 実測スナップショット

| モデル | tok/s | TTFT | 成功率 |
|---|---|---|---|
| DeepSeek V4.1 Flash 1017 | 230.45 | +3510ms | **0.989** |
| Qwen 3.8 27b | 189.17 | +2566ms | **0.999** |
| GLM 5.2 | 185.26 | +1619ms | 0.978 |
| GLM 5.3 | 164.97 | +3558ms | **0.768** |
| GLM 5.3 Flash | 115.89 | +3254ms | 0.96 |
| Kimi K2.6 | 124.92 | +1094ms | 0.959 |
| Kimi K2.7 Code | 38.01 | +2628ms | 0.982 |
| Gemma 4 31b IT | 53.65 | +2287ms | 0.99 |
| Logfare Auto | 75.46 | +15464ms | 1.0 |

## 運用（worker spawn 時のモデル選定）

- **GLM 5.3 は成功率 0.768**＝実トラフィックの約 1/4 が失敗。spawn 直死・「テキスト応答なし」
  「Compaction summary did not match the required template」等の異常終了と整合。
  glm-5.3 worker が reason なしで死んだら**まずこの status を見て、失敗率が高ければ
  モデルを変えて再 spawn**（DS V4.1 Flash か Qwen 3.8 27b）。
- 安定重視: **Qwen 3.8 27b (0.999)** / DS V4.1 Flash (0.989)。速度重視: DS V4.1 Flash。
- 並列・レート制限の実測知見は `knowledge/logfare-concurrency-limit` を参照
  （6 並列まで可・RPM/TPM 制限あり・死亡したら新規 spawn）。

## 2026-11-08 18:2x スナップショット
| モデル | tok/s | TTFT | 成功率 |
|---|---|---|---|
| DeepSeek V4.1 Flash 1017 | 204.61 | +4835ms | 0.927 |
| Qwen 3.8 27b | 164.32 | +2816ms | **1.0** |
| GLM 5.2 | 194.17 | +1491ms | 0.904 |
| GLM 5.3 | 155.09 | +3982ms | 0.757 |
| Kimi K2.6 | 138.33 | +981ms | 0.79 |
| GLM 5.3 Flash | 69.19 | +6737ms | 0.987 |
| Gemma 4 31b IT | 58.61 | +2150ms | 0.98 |
| Gemma 4 26B | 80.35 | +5149ms | 0.746 |
| Kimi K2.7 Code | 41.75 | +2513ms | **0.865**（11-07 の 0.982 から劣化・最遅） |
| Logfare Auto | 76.65 | +21129ms | 1.0 |
選定: 次回 spawn 以降は **Qwen 3.8 27b**（成功率 1.0・kimi の約 4 倍速）。
Kimi K2.7 Code は成功率 0.865 に低下しており第一選択から外す（進行中は完走させる）。
DeepSeek Flash は最速だが 0.927＝capacity 死の実績と整合、重タスク不可。

## モデル選定の基準（2026-11-09 追加・ユーザー指示）

Logfare のモデルは **tps / TTFT / avg_latency / 成功率** を併せて見て選ぶ。
（`/v1/status` の `avg_tps` / `avg_ttft_ms` / `avg_latency_ms` / `real_traffic_success_rate`）

### 実測スナップショット（2026-11-09）

| model_id | tps | TTFT | avg_latency | 成功率 |
|---|---|---|---|---|
| deepseek-v4.1-flash-1017 | 267 | 3.0 s | 8.9 s | 0.989 |
| glm-5.2 | 162 | 2.3 s | 13.0 s | 0.993 |
| glm-5.3 | 165 | 4.1 s | 13.6 s | 0.980 |
| glm-5.3-flash | 132 | 3.5 s | 11.9 s | 0.993 |
| kimi-k2.6 | 123 | 1.3 s | 32.1 s | 0.987 |
| qwen-3.8-27b | 96 | 3.8 s | 17.9 s | 0.999 |
| kimi-k2.7-code | 42 | 2.9 s | 15.7 s | 0.971 |
| gemma-4-31b-it | 58 | 1.8 s | 11.9 s | 0.984 |
| gemma-4-26b | 90 | 4.8 s | 23.7 s | 0.733 |

### 選定ルール

1. **既定（実装・解析の長いタスク）**: `deepseek-v4.1-flash-1017`
   （tps 267・latency 8.9 s で最速。成功率 0.989 は十分）。
2. **壊せない作業（byte 一致・移行の最終段）**: `qwen-3.8-27b`（成功率 0.999。遅いので短いタスク向け）。
3. **低 TTFT 優先（短い調査・単発）**: `kimi-k2.6`（TTFT 1.3 s）— ただし総 latency 32 s なので長文には不向き。
4. **fallback**: `glm-5.2` / `glm-5.3-flash`（tps 130–160・成功率 0.993）。
5. **避ける**: `gemma-4-26b`（0.733）/ `kimi-k2.7-code`（42 tps）/ `logfare/auto`（TTFT 11.5 s）。
6. 数値は変動するので **spawn 時に再取得**して判断する。失敗（500 / slots / Invalid JSON）が続く場合は
   別モデルへ切り替える（同一モデルの連続再試行はしない）。

## 多ターンタスクの選定基準（2026-11-09 追加・ユーザー指示）

`latency` と `TTFT` が大きいモデルは**ターン数が多いタスクで致命的に遅い**（各ターンで固定コストを払う）。
多ターン（ツール呼びが多い実装・解析）では tps だけでなく **TTFT + 1 ターンあたりの生成時間** で選ぶ。

見積り: `1 ターン ≈ TTFT + 出力トークン / tps`（300 tok と 1000 tok で評価）。

| model_id | tps | TTFT | latency | 300tok/ターン | 1000tok/ターン |
|---|---|---|---|---|---|
| deepseek-v4.1-flash-1017 | 267 | 3.0 s | **8.8 s** | **4.1 s** | **6.7 s** |
| glm-5.2 | 162 | 2.3 s | 13.0 s | 4.2 s | 8.5 s |
| kimi-k2.6 | 123 | **1.3 s** | 32.1 s | 3.7 s | 9.5 s |
| glm-5.3-flash | 132 | 3.5 s | 11.9 s | 5.8 s | 11.1 s |
| glm-5.3 | 165 | 4.1 s | 13.5 s | 5.9 s | 10.1 s |
| qwen-3.8-27b | 96 | 3.8 s | 18.0 s | 6.9 s | 14.2 s |
| logfare/auto | 216 | 12.3 s | 13.5 s | 13.7 s | 17.0 s |

### 改訂ルール

1. **多ターンの既定**: `deepseek-v4.1-flash-1017`（latency 最小 8.8 s・tps 最大。300/1000 tok とも最速級）。
2. `kimi-k2.6` は TTFT 最小だが **avg_latency 32 s**（長文で膨らむ）ので多ターンには使わない
   （1 往復だけの単発調査向け）。
3. `qwen-3.8-27b` は成功率 0.999 だが **1000 tok/ターン 14.2 s** で多ターンに不利。
   byte 一致など「壊せない・ターン数が少ない」作業に限定。
4. **避ける**: `logfare/auto`（TTFT 12.3 s）・`gemma-4-26b`（0.733）・`kimi-k2.7-code`（42 tps）。
5. 数値は変動するので spawn 時に再取得。同一モデルで連続失敗したら別モデルへ切り替える。

## Logfare Pro の上限と挙動（2026-11-09 ユーザーが Pro 登録・docs.md より）

- リクエスト上限（Regular account）: **80 req/min・2,000 req/hour・10,000 req/day・同時 6**。
  - New account（最初の 24h）: 10/min・200/hour・500/day・同時 2。
  - Shared network/IP: 60/min・3,000/hour・25,000/day。
- **Pro ティア**: 標準モデル **4x** / プレミアム 2x（per-account と per-user route の上限のみ。新規アカウント上限と
  共有プロバイダ容量は不変）。Premium は training opt-in、Pro は training + data sale opt-in が必要。
- 日次予算は **00:00 UTC** にリセット。上限超過は `429`（`Retry-After` に従う。即再試行しない）。
- `5xx` はプロバイダ障害/混雑 → バックオフまたは別モデル。
- エラー文言の対応: 「Your account has reached its request budget」= アカウント日次予算、
  「This network has reached its inference request budget」= 共有ネットワーク予算。
- モデル一覧は `GET /v1/models`（キー不要）。`tier`/`access_tier`/`premium_unlocked`/`chat_capabilities`
  （tools 対応）/`context_length`/`max_output_tokens` が取れる。
- `logfare/auto` は失敗時に次のモデルへフォールバックする（`logfare/random` は別名）。
- 同時 6 なので **subagent は最大 6 本**まで並列可（lead は OpenCode 側で別枠）。
