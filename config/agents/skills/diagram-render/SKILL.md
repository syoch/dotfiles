---
name: diagram-render
description: Use when a mermaid diagram must be verified visually, not just written: render it with mermaid-cli, inspect the PNG for crossings and clipping, and iterate on the layout. Not for diagrams that are never rendered.
---

# diagram-render

mermaid を描いたら、必ずレンダリングして目視する。崩れは目視でしか分からない。

## 判断

```
mermaid を書いた？
├─ まだ → 書く（subgraph は見た目の区分けにだけ使う）
└─ 書いた → mmdc で PNG 化 → 画像を読む
     ├─ 交差・見切れ・間延び → レイアウトの原則で直して再描画（2〜3 回）
     └─ 問題なし → 完了（PNG を成果物に同梱）
```

## 手順

1. Markdown から抽出する（`re.search(r"```mermaid\n(.*?)```", text, re.S)`）。
2. 描く：`nix shell nixpkgs#mermaid-cli -c mmdc -i fig.mmd -o fig.png -w 2000 -b white`
3. **PNG を読んで評価する**：交差 / 見出しの見切れ / 意図した順序 / 間延び / 同層の散らばり。
4. 直して再描画する。1 回で決めない。

## レイアウトの原則

- **subgraph は区分けとしてだけ使う**。辺はノード同士で張る（subgraph を端点にしない）
- **層をまたぐ辺を絞る**（目安 10 本以下）。詳細はノードのラベルに畳む
- **全体の向きと層の中の向きを分ける**（`flowchart LR` ＋ 層の中 `direction TB`）
- **subgraph の見出しは 1 行**。長いと折り返して見切れる
- **隣り合う層だけを繋ぐ**。飛ばすと弧を描いて遠回りする
- 同層で辺を持たないノードは `~~~` で整列させる

## やってはいけない

- **レンダリングせずに「図ができた」と言わない**
- subgraph を論理構造の表現に使わない（レイアウトの都合で使う）
- 辺を減らさずにノードの位置だけ調整しない（交差は減らない）

## 落とし穴

- **接続された subgraph の `direction` は無視される**（外と繋がっていると親の向きになる）
- **同名ノードを 2 回定義すると片方が消える**（エラーにならない）
- `mmdc` の `-o` の拡張子で形式が決まる（`.svg` / `.png`）
- 自動配置で交差が解けないときは HTML/SVG 手書きに切り替える（詳細は memory
  `knowledge/diagram-layout-notes`）

## 検証

- doc から再抽出して描き、**同じ画像が出る**ことを確認する
- 採用したら PNG を同梱し、再レンダリング手順を doc に書く
