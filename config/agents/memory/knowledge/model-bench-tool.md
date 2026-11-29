# model-bench ツール（per-model bench/cost 多 source 集約）

## TL;DR
`bin/model-bench.py`（658 行・0080 完了）が SWE-bench / LiveBench / Aider polyglot / Artificial Analysis / LM Arena / openrouter / ops(live) を 1 コマンドで集約する。model 選びは `bin/opencode-status.py`（live）＋ `model-bench --source aider/swe/aa` の三本立て。lmarena は HF parquet 直取得に移行済み。

**自前 micro-bench は作らない**（user 判断）。サンプル 1〜2 個・タスク依存・再現性が低く信頼に欠ける。代わりにオンラインの既存ベンチ（`model-bench.py`）とユーザーの継続的実測を正本にする。

**GLM-5.3 の運用**: **Logfare 優先**。どうしても GLM-5.3 を使いたいときだけ OpenCode Go にする（user 判断・Go は有償枠で 5h 上限があるため）。

## 取得 source と取得実績

| source | mode flag | 取得内容 | rows |
|---|---|---|---|
| SWE-bench Verified | `--source swe` | github raw `leaderboards.json`（resolved%, instance_cost） | 180 |
| LiveBench | `--source livebench` | livebench.ai/data/<release>/（auto detect） | 33 |
| **Aider polyglot** | `--source aider` | **HTML parse**・225 課題 per-model 回収率（cost/task = cost/225） | 69 |
| Artificial Analysis | `--source aa` | HTML parse・Intelligence Index / Cost per Task USD / TTFT | 285 |
| LM Arena | `--source lmarena` | HF parquet 直取得（overall / coding） | 421/416 |
| openrouter | `--source openrouter` | $/1M in/out | 464 |
| **ops**（live） | `--source ops` | opencode status（ttps/TTFT 吸収）+ logfare status（成功率/turn tariff）を統合 | 8-30 |

## CLI

- `--source swe|livebench|aider|aa|lmarena|openrouter|ops|all`（既定 all）
- `--sort bench|cost|turn`・`--model <id>`・MODEL_ALIASES で source 独自 model 名を名寄せ（hand-curate）
- `--json`・破綻した source は 1 つでも失敗したら「その source を除く aggregate」を出す（isolated）
- 代数: **aider cost/task = cost/225**（polyglot）・livebench は token×単価の概算
- cost/task と ops turn tariff は同列掲出

## source 別の補足

- **Aider polyglot は HTML テーブル parse**（全 225 case 構造）。cost/225 は polyglot の Cost column から分割して計算。代表値: aider top（gpt-5 high）= $0.129/task。
- **LM Arena データは availability 依存**（夕方 HF server 全体 500 のことがある）。outage 中は fail した source と扱うのが正しい。fallback は HF parquet 直取得で対応済み。
- **AA の `ttft_s` は生 TTFT ではない**（reasoning / 回答完了時間を含む可能性）。セッション内の実測 TTFT（例: Hy4 < 0.1s）と矛盾しても、**実利用の実測を正本にする**。

## OpenCode Free モデルのオンラインベンチ

`bin/model-bench.py --model <name>` で取得:

| モデル | AA Intelligence | LiveBench (coding) | LM Arena overall | LM Arena coding | 備考 |
|---|---|---|---|---|---|
| **Hy4** | **35.0** | — | — | — | Intelligence 最高。日本語が崩れない（user 実測）。AA ttft 113.95s は計測条件違い。 |
| deepseek-v4.1-flash | — | **73.3 (coding 80.4)** | 1463.6 (rank 40) | — | 総合力 best クラス。 |
| **GLM-5.3-Flash** | 28.0 | 64.7 (coding 70.9) | 1471.7 (rank 30) | **1509.4 (rank 16)** | **コーディングはトップクラス**。ただし日本語に「変なのが入る」（user 実測）→ Logfare 優先。 |
| GLM-5.3 (Max) | 32.0 | — | 1474.9 (rank 26) | 1498.5 (rank 28) | overall は deepseek より上。日本語実測で避ける。どうしても使うなら Go。 |
| Beam 1.0 | 18.0 | — | 1424.5 (rank 109) | — | 速いが品質低め。 |
| big-pickle | — | — | — | — | **OpenCode の stealth model**（実名非公開・live status tps 190 のみ）。オンライン裏付けなし。 |
| LongCat | — | — | 1426.3 (rank 103) | — | 中位。 |

### 選定の実務（ベンチ＋user 実測）

- **GLM-5.3**: Logfare 優先。1h 窓が degraded なら待ち、どうしても必要なら OpenCode Go（有償・5h 枠）。
- **コード難易度のみ**: GLM-5.3-Flash（arena coding rank 16）> deepseek-v4.1-flash（LiveBench 80.4）。ただし GLM は日本語実測で避ける。
- **日本語重要（docs・コメント・本プロジェクトの主戦場）**: `Hy4`（崩れない・TTFT < 0.1s・~159 tok/s は user 実測）。shell 呼び出しにたまにミスがあるので worker の実装より lead の検収・調査向き。
- **軽い作業**: `beam-free`（速い・品質時々心配・検収丁寧に）/ `big-pickle`（stealth・0278/0277 実績あり・オンライン裏付け無し→検収厚く）。
- **避ける**: GLM（日本語の崩れ）/ longcat・beam（低ベンチ・速さが取り柄なら可）。
- **「deepseek は空振り」の先入観は捨てる**: Logfare 不安定が原因だった可能性が高く、ベンチを見ると避ける根拠は薄かった。

## 選定運用（model 選びの三本 cover）

1. `bin/opencode-status.py` / `bin/logfare-status.py`（live ttft/tps・status 状態）。provider の知識は `knowledge/opencode-provider` と `knowledge/logfare-provider`。
2. `model-bench.py --source aider --sort cost|bench`（**per-task cost と edit 成功率**）
3. `model-bench.py --source swe`（coding PR resolve）
4. `model-bench.py --source aa`（intelligence index）
5. 最後に model family に応じて bench 表から読む（status で回収した model 名は Model AA に照合）。

## lmarena availability

- **datasets-server 依存を撤去済み**。`--source lmarena` は HF parquet 直取得（`huggingface.co/datasets/lmarena-ai/leaderboard-dataset/resolve/main/text/latest-00000-of-00001.parquet`・626,995 B）を `lib/python3/hfparquet`（stdlib のみ・pandas/pyarrow 不使用）で復号する。
- 実測: `--category both` で **overall 421 / coding 416 rows**（publish 2026-11-09）。既定経路は HTTP 1 回 1.25 s、`/tmp/model-bench-cache` 有効なら HTTP 0 回。
- 旧 rows API（`datasets-server.huggingface.co/filter`）は実測で **502/429/接続断**。`MODEL_BENCH_LMARENA_PRIMARY=rows` を明示した時だけ先に試し、失敗で parquet 直 URL へ fallback する（stderr に `-> fallback to HF parquet direct`）。
- 不達 + 期限切れ cache → `via=stale-cache` で継続、cache 無し → errors[] に隔離。
