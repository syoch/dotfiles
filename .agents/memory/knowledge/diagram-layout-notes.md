# 図レイアウトの詳細メモ（diagram-render skill の退避先）

## 実測例（2026-10-19 WideNavi 構成図）

- 旧図：層をまたぐ辺が 60 本以上。描いたら交差で読めなかった
- 新図：辺を 9 本に絞り、`flowchart LR` + 層内 `direction TB`、見出し 1 行
- 3 回反復して採用。doc から再描画して**バイト単位で同一の PNG**を確認した

## mermaid の追加の罠

- subgraph の入れ子は読みにくくなる（使うなら 1 段まで）
- `flowchart LR` の中の `direction TB` は効く（逆も同様）
- 色は `classDef` + `class` で役割ごとに付ける（凡例の代わり）

## HTML / SVG 手書きに切り替える条件

層をまたぐ辺が多く、mermaid の自動配置で交差が解けないとき。

- 箱は `position:absolute` で座標を決める（層ごとに座標表を持つ）
- 矢印は 1 枚の `<svg>` にまとめる（`marker-end`）
- ラベルは白フチ（`paint-order:stroke; stroke:#fff; stroke-width:4`）
- 層の間は 50〜110px 空け、ラベルをその隙間に置く
- 描画は chromium headless：
  `chromium --headless --disable-gpu --no-sandbox --hide-scrollbars --window-size=1680,1120 --screenshot=out.png file://.../fig.html`
- mermaid 版も残すと GitHub で表示でき差分も追いやすい

## mmdc の前提

- `nixpkgs#mermaid-cli`（実測 11.10.1）。初回は 57 MiB のダウンロード
- mmdc は自前で chromium を起動する（`chromium-cdp` は不要）
- `-w` は出力幅、`-b white` で背景を白くする（既定は透明）
