---
name: token-usage-report
description: Use when measuring where tokens go in opencode sessions (real token counts, tool output volume, bash vs read usage, repeated file reads) and when verifying the effect of a token-reduction change
---

## いつ使うか

- 「トークンが多い / 性能が低い」と感じたとき、まず原因を実測したいとき
- 探索手順（索引・スキル・規約）を変えた前後で効果を比較したいとき
- bash 出力が膨らんでいる、同じファイルを何度も読んでいる気がするとき

## 手順

**API 版を先に使う**（動いているサーバを読むので直近も入る）。

```bash
D=~/ghq/github.com/syoch/dotfiles
$D/config/agents/skills/opencode/token-usage-report/scripts/token-report-api            # 直近 14 日
$D/config/agents/skills/opencode/token-usage-report/scripts/token-report-api --days 3
$D/config/agents/skills/opencode/token-usage-report/scripts/token-report-api --top 20
$D/config/agents/skills/opencode/token-usage-report/scripts/token-report-api --json
```

DB 版は **2026-10-17 以前の履歴**を見るときだけ使う（V2 は `part` に書かない）。

```bash
$D/config/agents/skills/opencode/token-usage-report/scripts/token-report --days 30
```

### Code Mode から使う場合

`execute` の中で完結させると、生 JSON を context に載せずに集計できる
（実測: 50 セッション / 56MB を取得して返却 1KB 未満、3 秒）。

```js
const base = "http://127.0.0.1:12002";
const auth = await fetch(base + "/auth/session", {
  method: "POST",
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify({ password: OPENCHAMBER_UI_PASSWORD }),
});
const cookie = auth.headers.get("set-cookie")?.split(";")[0];
const get = async (p) => (await fetch(base + p, { headers: { Cookie: cookie } })).json();

const list = (await get("/api/session")).data;
const tools = {};
for (const s of list) {
  for (const m of (await get(`/api/session/${s.id}/message?limit=200`)).data)
    for (const c of m.content || [])
      if (c.type === "tool") tools[c.name] = (tools[c.name] || 0) + 1;
}
return tools;   // 集計だけ返す（生データは返さない）
```

パスワードは `components/vm/agent-vm.nix` の `serverPassword`
（`OPENCHAMBER_UI_PASSWORD` として同じ固定値）。skill 本文には書かない。

## 出力の読み方

- `実測トークン: input / output / reasoning / cache-read` — API 版だけが出す実数
- `tool 出力` — `metadata.output` を持つ呼び出しのみ。**過小評価**なので傾向用
- `bash: N 回, うち探索系: X%` — 84% のように高いなら bash で探索している
- `bash 構造: heredoc / cd 前置き / env 設定` — 削減候補の当たり判定
  - heredoc が多い → インラインスクリプトを CLI 化
  - cd 前置き が多い → `workdir` を使う／規約で抑制
  - env 設定 が多い → direnv / devshell 化
- `再読込の多いファイル` — 2 回以上はアウトライン不在のサイン

## 検証方法

- 同じ `--days` 幅で前後を比較する（期間がずれると比較にならない）
- 見る指標は 4 つ: **実測 output トークン**、**探索系 bash の比率**、**bash 構造の 3 比率**、**2 回以上読まれたファイル数**
- 行動変容の確認は「同じ種類のタスク」で比較する（重い生成作業が混ざると平均が壊れる）

## 落とし穴

- API の `/api/session/<id>/message` は **1 セッション 200 件まで**。`offset` は無視される
  （200/199/50 のどれでも同じ先頭ページが返る）。長いセッションの古い部分は取れない
- API は **OpenChamber UI 認証必須**（`POST /auth/session` のセッション Cookie）。Basic auth は受け付けずローカルでも 401 になる
- `metadata.output` が無い呼び出しが多い（`status,truncated,exit` のみ）。出力量は過小評価
- DB 版は `part` を読むので **10-17 以降は 0 件**になる。数字が急に減ったらまずこれを疑う
- DB は 3.6GB 級。必ず読み取り専用（`mode=ro`）で開く
- `json_extract` はインデックスが効かない。DB 版は期間を絞る（既定 14 日）
