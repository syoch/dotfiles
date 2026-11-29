---
name: access-network-congestion-diagnosis
description: Use when a broadband line is slow only at certain times (often evenings), when download and upload differ wildly, or when speed-test data must become a defensible diagnosis or an ISP/carrier escalation. Covers multi-tool agreement, aggregate vs single-stream throughput, loaded-latency direction asymmetry, and packet-loss signatures. Not for Wi-Fi-only problems.
---

# access-network-congestion-diagnosis

回線が「夜だけ遅い」「下りだけ異常に細い」とき、**測定値を“言い訳のきかない証拠”に変換**する。目的は「どの層で詰まっているか」を確定し、ISP/キャリアへの申告に使える数値を作ること。

## TL;DR

- **1回の測定では何も言えない**。同じ時間帯に**独立した3ツール**で測る（例: Cloudflare / fast.com / speedtest.net）。
- **単一ストリームの速度は当てにならない**。並列度を復元し、**集約スループット**で評価する。
- **loaded latency の“方向”を見る**。下りだけ +100ms 級に跳ねるなら、**下り経路のどこかにキュー**がある。
- **多秒（>1秒）の停止**はバッファ溢れ→パケロス→TCP再送の署名。出現時刻を輻輳の進行と照合する。
- 結論は「宅内か上流か」「どの方向か」「帯域かロスか」の3軸で言い切る。

## 判断木

```
「夜だけ遅い」と言われた
├─ 有線でも再現する？
│   ├─ No（Wi-Fiだけ） → このスキルの対象外（宅内・無線を先に）
│   └─ Yes
│       └─ 独立した複数ツールで同時刻に測った？
│           ├─ No  → まず測る（3ツール・同時間帯・有線）
│           └─ Yes → ツール間で一致する？
│               ├─ No（1つだけ遅い） → そのツール固有/経路の問題
│               └─ Yes → 回線の問題として以下へ
│                   ├─ 下りと上りが大きく非対称？
│                   │   └─ Yes → 下り輻輳を疑う（本スキルの主経路）
│                   └─ 帯域そのものか、TCP律速か？
│                       ├─ 並列で集約すると伸びる → 単一ストリーム律速（ロス疑い）
│                       └─ 並列でも伸びない     → 帯域そのものが細い（輻輳確定）
```

## 使えるスクリプト（同梱）

`speedtest` 由来の CSV（列: `time,direction,bytes,latency,bps,duration,serverTime,responseSize,loadedLatencies`）を渡すと、集約スループット・方向別 idle/loaded レイテンシ・多秒停止を算出する。

```sh
S=<このスキルのディレクトリ>/scripts
python3 $S/analyze.py *.csv                 # 数値＋判定（標準ライブラリのみ）
python3 $S/analyze.py *.csv --json out.json # 機械可読
nix-shell -p 'python3.withPackages(ps:[ps.matplotlib])' --run \
  "python3 $S/plot.py out.png *.csv --labels 19:28 20:51 22:03 --title '...'"
```

判定の閾値は `--stall-ms`（既定 1000ms）で調整する。詳細は `scripts/README.md`。

## 手順

### 1. 測定条件を揃える（これが最も重要）

| 項目 | 揃えること |
|---|---|
| 時刻 | 症状が出る時間帯（例: 20〜22時）に**複数回** |
| 回線 | **有線**で（Wi-Fi は別問題を混ぜる） |
| ツール | **独立した3社**（CDN が違うもの）を同時間帯に |
| 経路 | 可能なら PPPoE / IPoE など**別経路でも**測る |

**有線・複数ツール・複数時刻**が揃って初めて「宅内ではない」と言える。

### 2. 集約スループットを計算する（単一ストリームに騙されない）

`time` と `duration` から同時実行数を復元し、並行転送の合計 bps を区間ごとに合算する。

```python
# 各リクエストを (開始, 終了, Mbps) の区間とみなし、重なる区間の合計の最大を取る
pts = sorted({e[0] for e in ev} | {e[1] for e in ev})
agg_peak = max(sum(e[2] for e in ev if e[0] <= p < e[1]) for p in pts)
```

- **集約で伸びる** → 帯域はある。単一 TCP がロス/遅延で縮退している（→ ロスを疑う）
- **集約でも伸びない** → 帯域そのものが細い（→ 輻輳確定）

### 3. loaded latency の**方向**を見る

`idle`（無負荷）と `loaded`（転送中）を方向別に比較する。

```
idle 21ms → 下り転送中 131ms（+110ms）→ 上り転送中 21ms（±0）
```
**片方向だけ増える**のが輻輳の decisive なシグナル。両方向増なら別要因（宅内・端末）を疑う。

### 4. ロスの署名を探す

`loadedLatencies` から**1秒超**の値を抽出し、**出現した時刻**を見る。

- 症状が悪化する時間帯にだけ出る → 輻輳の進行と同期（バッファ溢れ）
- 値が RTO バックオフ鎖（200, 600, 1400, 3000, 6200…ms）付近 → TCP再送待ち
- **殴られたリクエストだけ速度が落ちている**か確認（ロス→速度直撃の証拠）

### 5. 結論を3軸で言い切る

```
① 宅内か上流か   → 有線再現 + 複数ツール一致 + 別経路でも再現 = 上流
② どちらの方向か → loaded latency の非対称 = 下り（or 上り）
③ 帯域かロスか   → 集約で伸びない=帯域 / 多秒停止あり=ロス
```

### 6. 申告用の数値セットを作る

キャリア/ISP の定型対応（再起動案内）を抜けるには、**宅内で説明できない証拠**を束ねる。

```
・下り X Mbps / 上り Y Mbps（非対称 Z 倍）        ← 方向
・下り転送中の同時RTT: 通常 a ms → 最大 b ms      ← キュー
・1秒超の停止 N 件（最大 b ms）                   ← ロス
・発生時間帯（毎日・平日休日問わず）              ← 再現性
・有線でも同一 / 独立3ツールで再現                ← 宅内除外
・PPPoE・IPoE など別経路でも同一                  ← 上流確定
```

**「上下非対称」「多秒停止」「複数経路で再現」**の3点が効く。

## バッファモデル（なぜ非対称が起きるか）

PON アクセス網では下りと上りは**別波長・別方式**で、キューも独立している。

| | 下り (OLT→ONU) | 上り (ONU→OLT) |
|---|---|---|
| 波長 | 1.49µm | 1.31µm |
| 多重 | TDM（1対多で同報） | TDMA（DBAで時間枠割当） |
| キューを持つ場所 | **OLT の下り出力キュー** | **ONU の送信キュー** |
| 共有範囲 | **同一PONの全加入者で共有** | **自分専用** |
| 隣人の影響 | **受ける** | 受けにくい |

**下りが共有・上りが専用**なので、需要の多い下りが先に飽和し、**ISP を変えても同じ OLT の共有キューは変わらない** → PON/収容が同じ限り乗り換えでは直らない。

輻輳は2段階:
1. キューが伸びる → **遅延増**（loaded RTT↑、サービスはまだ動く）
2. 満杯 → **溢れてパケット廃棄** → TCP再送 → **速度崩壊**

## やってはいけないこと

- **1回の測定で結論を出す**（時間帯・ツール・経路が揃っていない）
- **単一ストリームの bps を「回線速度」と読む**（ロスがあれば自動的に縮退する）
- **short transfer（数十KB）で帯域を語る**（RTT 律速。100KB は毎回ほぼ同じ値になる）
- **Wi-Fi の測定を混ぜる**（宅内問題を上流問題と誤認する）
- **「バッファがあること」を悪と決めつける**（遅延の原因。ロスは満杯時のみ）
- **乗り換えで直ると即断する**（PON/収容が同じなら共有キューは変わらない）

## 落とし穴

- 速度測定ツールの多くは**単一ストリーム**。並列度は出力の `time`/`duration` から**自分で復元**する。
- `bps` の定義はツール依存（例: `responseSize×8÷duration`）。**まず1サンプルで検算式を確認**してから集計する。
- measured な `loaded latency` は**間接指標**。真のパケロス率は `mtr`/`ping -f` で直接測るのが確実。
- 多秒停止の値は**送受信の同時 RTT**であり、そのまま「停止時間」とは限らない。RTO 鎖との一致は「矛盾しない」レベルで断定しない。

## 参照

- RFC 3449: TCP Performance Implications of Network Path Asymmetry
- NTT技術ジャーナル「GE-PON技術」（下り=TDM）
- OKI「GE-PON開発物語」（DBA=上り方向の帯域制御）
- Cisco QoS FAQ（出力キューの廃棄 / 入力キュー廃棄は別原因）
