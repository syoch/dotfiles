---
name: harness-feedback
description: Use when you hit harness friction (a missing tool, an instruction that contradicts reality, a repeated manual step): record it as a finding with a fingerprint, then close it with a measured result. Not for product bugs outside the harness.
---

# harness-feedback

摩擦をその場で記録し、測定付きで閉じる。

## 判断

```
摩擦に遭遇した？
├─ 初出 → `bun scripts/feedback add-card --title ... --fingerprint <kebab>` で記録
├─ 既出 → 状況の差分だけメモに残す（行を増やさない）
└─ 直した → `close --fingerprint <fp> --measured "<before/after>"`
```

## いつ使うか

- ハーネスの摩擦（いちばん近い武器が足りない／指示と実際の挙動が食い違う／同じ手順を繰り返す）を**観測した瞬間**
- それを直した直後（`measured` を書く時）
- `Measure` に滞留している finding を片付ける時

正本は **SQLite の `findings` テーブル**
（`$XDG_DATA_HOME/opencode/harness/harness.db`、上書きは `HARNESS_DB`）。
`status` が状態機械: `open`（Inbox/Triage/Accepted/Doing/Measure は `stack` 列で区別）→
`closed`（`Done` 相当）。`Rejected` 相当は行を作らない。

## 手順

### 1. 摩擦を finding にする（1 コマンド）

```bash
bun scripts/feedback add-card --title "[manual] prompt: skill 一覧が 2 経路で注入される" \
  --fingerprint prompt-duplicate-injection --description "<テンプレート>"
```

description テンプレート:

```
area: prompt            # prompt|skills|tools|plugins|verification|delegation|cost|db|process
friction: 実際に起きたこと（観測事実）
evidence: コマンド・数値・出典セッション
proposal: 何を変えるか
expected: 何が減るか
verify: どう測るか
source: session:<id> role:<role>
```

- `fingerprint` は**必須**（PRIMARY KEY。kebab-case）。検出器の dedupe 鍵
- `friction` は**観測した事実**だけ。推測は `proposal` へ
- 同じ fingerprint が既にあれば作らず、状況が変わった点だけメモに残す

### 2. Triage する

```bash
bun scripts/feedback list    # stack 別の一覧
```

- 重複は統合（古い方の detail に `merged: <fingerprint>` を残す方針で。行の削除はしない）
- 優先度: **再利用頻度 × 還原来的手数** で決める
- 着手時に `stack` を進める（`Inbox` → `Triage` → …）。stack の更新は
  `close --to-stack` か SQL で行う

### 3. 直す → 測る → close

```bash
bun scripts/feedback close --fingerprint <fp> --measured "<before/after の実数>"
```

- **`measured` を書かずに close しない**（測定できないなら `stack` に理由を残す）
- 効果の測定は `token-report-api` など既存の指標を使う。
  指標が無いなら「観測できない」を `measured` に書く（無理な数値は書かない）

### 4. 自動化（検出器が拾うもの）

```bash
bun scripts/feedback scan            # dry-run（既定）
bun scripts/feedback scan --create    # 登録（1 回最大 5 件、fingerprint 重複はスキップ）
```

検出器（`D1` 二重注入 / `D2` 探索コスト / `D3` 未使用 skill / `D4` 指示と実挙動の矛盾 /
`D5` 陳腐化 CLI）は**同じ形式**の finding を作る。手書きと混ざってよい。
週次 user timer（`harness-feedback-scan.timer`、月曜 09:00）が `--create` で自動実行する。

## 検証方法

- 登録後: `feedback list` に `[manual]` / `[scan]` のタイトルと fingerprint が出ること
- close 時: `measurement` 列に値があること
- 冪等性: `scan --create` を 2 回走らせ、2 回目が 0 件であること
  （check `.agents/checks/harness-feedback` が同じことを検証する）

## 落とし穴

- `fingerprint` は PRIMARY KEY。重複登録は無言でスキップされる（`INSERT OR IGNORE`）
  ので、作ったつもりで作られていないことがある。`list` で確認する
- `close` は `--fingerprint` 指定（`--card-id` は Deck 時代の名残で使えない）
- Detection の誤検知 — `scan` は既定 dry-run
- DB ファイルを消すと履歴が消える。バックアップは `harness.db` のコピーで十分

## やってはいけない

- **`fingerprint` なしで記録しない**（dedupe が効かない）
- **`measured` なしで close しない**（測れないなら「観測できない」と書く）
- 推測を `friction` に書かない（事実は `friction`、推測は `proposal`）
