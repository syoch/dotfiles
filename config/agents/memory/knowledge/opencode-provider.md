# OpenCode provider の status API・可用状況

## TL;DR
`bin/opencode-status.py` が `https://status.opencode.ai/api/status` を読んで free/payg/go の per-model ttft/tps/turn 見積りを出す（UA 必須、無いと 403）。opencode provider は**ハングする**ことがある（エラーを返さず turn が完了しない）。判定は `message.data.time.completed` の有無で行う。モデル選びは live 値（status）→ docs privacy → micro-bench の順。

**Free モデルの無限枠はモデルによって別々（user 訂正 2026-11-18）**:
- **実質無限（IP ベース）**: `hy4-flash-free`・`longcat-2.5-free` 等「そのへん」の
  free モデル。並列 worker の主役にしてよい。
- **上限あり**: `beam-free` は無限枠の対象外（Go docs に "Free for a limited time"
  とある通り期限/上限付き。実測 2026-11-18: Review043 のレビュアーが
  **「Free usage limit reached」**で死亡）。
- 運用: free レーンは **hy4-flash-free を主役**にし、当たったら Logfare へ
  `model:` 切替（subagent の resume で切り替わる・background 必須）。
  beam-free は軽い 1 回限りの作業だけに使う。

## status API

`https://status.opencode.ai/api/status`（timeout に注意・json）:

- top keys: `updatedAt, since, stale, status, components, incidents, notes, history`
- `components[].service ∈ {console, logs, inference, go, payg, free}`、各 entry: `{status, reason, since, models, breakdown, speed}`
- `components[].breakdown[]`: `{id, status, reason, speed:{ttft(ms), tps(tok/s)}}`
  **単一 measurement window に traffic のあった model のみ載る**（載らない model は「測定無し」表示が正しい）
- service-level `speed`（全モデル集約）も components 毎にある

## モデル一覧の正本（2 つの URL・user 教示）

**両方 UA 必須・キー不要。** free 判定は **ID の `-free` 后缀ではなく
`cost.text.output.price == 0`**（user 訂正 2026-11-18）。`big-pickle` は后缀が無いが
cost 0 の無料モデル。私が以前「big-pickle 是有償」と訂正したのは誤り。

| provider | URL | 全モデル | cost==0 の free |
|---|---|---|---|
| **OpenCode Go** | `https://opencode.ai/inference/go/v1/models` | 32 | **4 個** |
| **OpenCode（非 Go）** | `https://opencode.ai/inference/v1/models` | 86 | **12 個** |

**Go の free（4 個）**: `beam-free` / `iceman-contributor-free` / `longcat-2.5-free` / `hy4-flash-free`
→ 残り 28（deepseek-v4.1-flash / glm-5.3 / qwen4-max / mimo-v2.6-pro / hy4 等）は有償・Go 枠消費。

**OpenCode の free（12 個・こちらの方が多い）**:
```
big-pickle  ← 后缀なしだが cost 0（0277/0278 で使用・問題なし）
mimo-v2.6-flash-free / deepseek-v4.1-flash-free / glm-5.3-flash-free /
longcat-2.5-free / iceman-free / inkling-2-small-free / beam-free /
flint-40b-free / nemotron-3.5-super-vl-free / nemotron-3.5-lightning-free /
hy4-flash-free
```

判定スクリプト: `/tmp/opencode/FLRev/lead/opencode_cost0.py`（cost 構造を読んで price==0 を抽出）。
provider を混同しないこと（Logfare はさらに別・`/v1/status?hours=1` で健全性を見る）。

## ツール

`bin/opencode-status.py`（logfare-status.py と同一 impl 構造）:

- `--service free|payg|go|all`（既定 free）・`--sort tps|ttft|turn300|turn1000`・`--json`・`--recommend`
- breakdown 不載 model は「測定無し」行・`--recommend` から除外
- 1 行 summary（stale / open incidents 込み・fetch 異常時 rc=1）
- UA 必須（無いと 403）・urllib のみで deps 追加ゼロ

## free モデルの観測値（参考・変動する）

| model | ttft | tps | turn300 |
|---|---|---|---|
| beam-free | 883 ms | 178 | 2.6 s |
| nemotron-3.5-super-vl-free | 2264 | 170 | 4.0 |
| deepseek-v4.1-flash-free | 2362 | 136 | 4.6 |
| big-pickle | 2164 | 151 | 4.0 |
| glm-5.3-flash-free | 1748 | 74 | 5.8 |
| mimo-v2.6-flash-free | 4157 | 43 | 11.0 |

**beam-free の特性（user 実測）**: 非常に速いが**時々品質が心配になる**。使うなら検収を丁寧に行う（特に数値・型・境界の変更）。軽い作業（ファイル移動・テスト整形）では実績あり（Tasks039 の 0280/0281 が完走）。難しい作業は `big-pickle`（tps 最高）等を選ぶ。

**docs privacy（opencode.ai/docs/zen）**: `beam-free` = training 無し・30 day safety retention。`glm-5.3-flash-free` / `deepseek-v4.1-flash-free` / `minimax-m3.1-flash-free` / `longcat-2.5-free`（hosted in China・100 req/day）は zero-retention。`mimo-v2.6-flash-free` / `big-pickle` / `iceman-free` / `inkling-2-small-free` / `flint-40b-free` は training 用途明記。

## 選定の根拠の順番

1. **`bin/opencode-status.py`（live data）**: breakdown の tps/TTFT で turn 見積り順に選ぶ
2. **docs privacy**（training / retention）
3. micro-bench（自前 spawn）は informal 参考
4. **品質 Conservative**: `beam-free` は速いが品質心配 → 軽い作業向け。難しい作業は tps の高い `big-pickle` 等。

## 失敗モード（重要）

体系的に**モデル側の能力ではなくプロバイダ側の処理**（トランスポート／ストリーミング／
キューイング／レート枠・プロバイダの不安定）で起きる。観測した 3 形態:

1. **ハング**: HTTP エラーを返さず prompt が永久に返らない。DB 上は assistant message が
   `cost=0` / `tokens=全0` / `time.completed` 欠落。
2. **空出力**: アシスタントが content 空で turn が終わる。タスクを読んで終わったように見えるが
   実装・レポートが無い。
3. **出力中断（truncation）**: `Response still truncated after two output token limit continuations`
   等。長い出力を書かせると途中で切れる。短い report を文件路径へ書かせる回避策が効く。

- **「DeepSeek は読んで終わる」と思っていたのは誤判断の可能性**（user 指摘）:
  当時 DeepSeek を使っていた Logfare が 1h 窓で不安定（24h 集計では正常に見えた）で、
  空出力はその不安定が原因だった節がある。信頼できるログが少ないため断定は避ける。
  **「このモデルは読んで終わる素质だ」とモデル側の能力に帰結しない**。
- **サービス一時停止**: `Service temporarily unavailable` / `AiError: rate limiting` /
  `OpenCode Go usage limit reached (5-hour)`。同一プロバイダへ 4 本同時投入すると per-minute 枠に達した。
- 診断は「turn が完了したか」を `message.data.time.completed` の有無で判定する。
- **同一プロバイダの連続再試行はしない**。空出力・中断・5xx が続いたら
  (a) 別プロバイダ／別モデルへ切り替える、(b) 並列本数を間引く、(c) 出力を短くして
  ファイルへ書かせる。

## 既存セッションの再利用（効率的）

- 失敗した subagent は `subagent(sessionID=<id>)` で **resume** すると、これまでの文脈を
  保持したまま再開でき、brief を最初から読み直させなくて済む。
- **resume 時に別プロバイダ／別モデルの `model:` を指定して切り替えられる**（実測:
  Go 枠枯渇で failed したセッションを `opencode/beam-free` で resume して完走）。
  `background: true` も resume 時に必ず付ける（付け忘れると前景化して直列化する）。

## quota 確認

```
GET https://opencode.ai/zen/go/v1/usage
Authorization: Bearer <~/.local/share/opencode/auth.json の opencode-go.key>
```

返るのは rolling / weekly / monthly の 3 スライディングウィンドウ（`status` / `percent` / `resetsAt`）。
**判定は API を正とする**（ローカル DB のトークン集計はキャッシュ読み取りを捕捉しない）。詳細な分析方法は `knowledge/provider-cost-method`。
