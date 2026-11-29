# provider のコスト・quota 分析手法

## TL;DR
- **quota の権威値はサーバー API**（`GET /zen/go/v1/usage` の rolling / weekly / monthly）。ローカル DB 推定は使わない。
- **現行の鍵は `~/.local/share/opencode/opencode-readonly-key.txt`**（2026-11-26 user 記録。read-only・`oc_` 前綴）。auth.json の sk- 鍵は期限切れで、**再ログインでは更新されない**（「Signing in again will not renew this key」）。auth.json を直接書き換えると推論が壊れる恐れがあるので、quota 確認はこの鍵を読む。
- **使用量の約 97% はキャッシュ読み取り**。コストは input 単価ではなく **cache-read 単価**で決まる。
- **表示単価（input/output）の倍率は実コストの倍率ではない**。OpenCode Go はモデルごとに重みが異なるため、単価表だけでのモデル比較は禁止。
- **委任のモデル選定は「枠の消費速度」が第一基準**（user 方針 2026-11-26）。枠（月 $60・週 $30・5h $12）はモデル共通で、モデルの重み × cache-read が消費速度を決める。軽い重みのモデル（例 GLM-5.3-Flash）は「枠を実質 $60 分使える」、重いモデルほど実効枠が小さくなる。重いモデルは「別視点・根本的な指摘」など要件が先にある場合に限定する。
- quota 枯渇の主因は**価格ではなくキャパシティ**（5h / 7d の短窓で集中作業日に打ち抜く）。判定は **weekly / rolling を主指標**にし、monthly は使わない。
- Go は OpenRouter の約 **3.8 倍コスパ良好**（同量実測 $30 vs $112.55）。
- **free モデルは `-free` / `:free` 后缀が必須**。似た名前の有償モデル（例 `opencode/deepseek-v4.1-flash` cost 1.2）を誤指定すると `Insufficient balance` で即落ちる。OpenRouter も credit $0 で有償モデルは不可。

## quota の取得

```bash
curl -H "Authorization: Bearer $(jq -r '.["opencode-go"].key' ~/.local/share/opencode/auth.json)" \
     -H "User-Agent: Mozilla/5.0" \
     https://opencode.ai/zen/go/v1/usage
```

返るのは 3 スライディングウィンドウ:

```json
{ "rolling": {"status":"ok",          "percent":0,   "resetsAt":"..."},
  "weekly":  {"status":"rate-limited","percent":100, "resetsAt":"..."},
  "monthly": {"status":"ok",          "percent":60,  "resetsAt":"..."} }
```

「rolling 0% なのに切れている」のような矛盾が出る。DB のトークン集計はキャッシュ読み取りを正確に捕捉しないため、判定には API を使う。

## 使用量の測り方（ローカル DB）

```bash
opencode db "SELECT id, title, datetime(time_created/1000,'unixepoch','localtime')
              FROM session WHERE directory='<cwd>'"
opencode db "SELECT session_id, COUNT(*) AS msgs, SUM(LENGTH(data)) AS bytes
              FROM message WHERE session_id IN (...) GROUP BY session_id"
```

## 最重要知見: 使用量の約 97% はキャッシュ読み取り

input トークン数が 100 倍あっても cost は 10 倍程度にしかならない。よって:

- **コスト比較は input 単価ではなく cache-read 単価で決まる**
- キャッシュヒット率が高いワークロードほど定額制が有利
- 「トークン数が多い = 費用が高い」という直感は外す

### 表示単価の倍率を実コストの倍率と誤らない（実測の反省）

`tools.opencode.models` の `cost` は表示単価であり、**OpenCode Go はモデルごとに重みが違う**ため倍率の単純比較はできない。

実例（USD / 1M token・表示値）:

| モデル | input | output | cache-read |
|---|---|---|---|
| qwen4-max | 1.50 | 4.50 | 0.075 |
| glm-5.3-flash | 0.15 | 0.50 | 0.03 |

input/output だけ見ると「qwen4-max は 10 倍」だが、使用量の 97% を占める cache-read では **2.5 倍**に縮む。さらにモデル重み付けが乗じられるため、実請求はこの表からも算出できない。

- 高価なモデルを「過剰」と判断する前に、cache-read 単価・モデル重み・quota の短窓（rolling/weekly）を見る。
- Go は $10/月固定（5h $12 / 週 $30 / 月 $60 の枠）なので、実質的な制約は「枠の消費速度」。単価の大小より短窓の残量で判断する。
- **モデル選択の目的が「別視点・根本的な指摘」なら、高価なモデルを意図的に割り当てるのは妥当**（単なるコスト最小化が目的ではない）。要件を先に決めてからコストを見る。

### free モデルの誤指定（実測の反省）

`opencode/deepseek-v4.1-flash`（cost 1.2・有償）を free と思って指定し、
`Insufficient balance. This request is pay-as-you-go, billed to OpenCode Models credits` で落ちた。
**OpenCode Models の credit は $0**（Go 枠とは別）。free を使うなら必ず
`opencode/deepseek-v4.1-flash-free` / `opencode/beam-free` / `opencode/hy4-flash-free` 等、
**`-free` 后缀を確認**してから `model:` に渡す。OpenRouter も `:free` 后缀が必須。

## quota 枯渇の真因は「キャパシティ」

月額上限には達していない。枯渇するのは**短時間窓**:

```
MAX 5h: $34.6(オフピーク) / $69.2(ピーク)   ← 上限 $12 の 3〜6 倍
MAX 7d: $42.4 / $84.8                        ← 上限 $30 を超過
```

集中作業日（1 日に数十セッション）に 5h / 7d キャップを一度に打ち抜くと即停止する。
月額ベースの予算判断では停止日を予測できない → **weekly / rolling を主指標にする**。

## Go vs OpenRouter（同量実測）

| 月 | OpenRouter（+5.5% 手数料） | Go（$10/月固定） |
|---|---|---|
| 2026-06 | $42.79 | $10 |
| 2026-07 | $58.34 | $10 |
| 2026-08 | $11.42 | $10 |
| **計** | **$112.55** | **$30.00** |

- OpenRouter: 5.5% 手数料（Stripe、最低 $0.80）+ プロバイダ価格パススルー
- Go: 初月 $5 / 以降 $10。5h $12 / 週 $30 / 月 $60 の枠
- cache-read 単価も Go（$0.007/M）が OpenRouter（$0.015/M）の半額

| 状況 | 勝者 |
|---|---|
| オープンモデルを月 $60 相当まで | **Go** |
| Claude / Gemini 等のフロンティア | OpenRouter（Go に非掲載） |
| 月 $60 超のヘビーユース | OpenRouter（Go に上限あり） |
| 無料で試す | OpenRouter（25+ 無料モデル、50 req/日） |

## 実務的な対処方針

問題は価格ではなく**停止**。したがって:

1. Go をメインに据える
2. キャップ到達時は **Zen 残高トップアップ**（`Use balance`）で続行
3. それでも高負荷なら、突発的な集中作業を OpenRouter の安価モデルへオーバーフロー

完全移行は同量で月 $42〜58 かかり 4 倍近い出費になるので割に合わない。
