---
name: code-navigation
description: Use when orienting in an unfamiliar file or repository, or before reading large files, to cut token spend: get a symbol outline (3-9% of file size) first, then read only the needed line ranges
---

## いつ使うか

- 初見のファイル/リポジトリで「まず全体像が欲しい」とき（全文 read の前に）
- 同じファイルを 2 回以上読み直していると気づいたとき
- 大きなファイル（>~10KB）の一部だけを直したいとき
- リポジトリの地図（どのディレクトリに何があるか）を低トークンで得たいとき

## 手順

1. **アウトラインを引く**（全文 read の代わり）:

   ```bash
   S=~/ghq/github.com/syoch/dotfiles/config/agents/skills/global/code-navigation/scripts/outline
   $S path/to/file.ts            # 記号 + 行番号
   $S -n 60 path/to/file.ts      # 1 ファイルあたりの上限行
   $S -b 300 src/                # ディレクトリのダイジェスト（全体予算つき）
   ```

   対応拡張子: nix / ts,tsx,js,jsx,mts,cts,svelte / py / lua / md / sh / json / yaml。
   出力は全文の **3–9%** 程度（実測: verify.ts 33.6KB → 2.3KB）。

2. **行範囲を狙って読む**: アウトラインで当たりを付けたら `read` を `offset`/`limit` 付きで呼ぶ。
   「ファイル全体を読んでから探す」をやらない。

3. **検索は grep ツール優先**: `bash rg` ではなく `grep` ツール（出力が構造化・上限つき）。
   シェルで使うなら `rg -n --max-columns 200 -m 20 'pat' path` のように必ず上限を付ける。

4. **言語的に厳密に知りたいとき**: Nix は動的属性が多く正規表現が弱い。`nixd`（導入済み）の
   definition/references が効くが、常用せず「アウトラインで特定できない」ときだけ使う。
   TS は型解決が要る場面（interface の実装探索）でのみ LSP を使う。

5. **リポジトリ地図が欲しいとき**: `$S -b 400 src/ config/` を 1 回だけ実行し、
   結果をセッション内のメモとして保持する（同じディレクトリを何度も走査しない）。

## 検証方法

- 出力行数が予算内に収まっていること: `$S -b 300 DIR | wc -l`
- アウトラインの記号が実際の定義と一致するか、代表 2–3 件を `rg -n 'name' file` で照合
- 削減効果は `token-usage-report` スキルの `scripts/token-report` で、
  `read` の chars/call と「2 回以上読まれたファイル数」の前後比較で確認

## 落とし穴

- **ヒューリスティックである**: 正規表現ベースなので、多行定義・無名関数・マクロは拾わない。
  「アウトラインに無い = 存在しない」と判断しない（無ければ `rg` にフォールバック）。
- **Nix は入れ子属性で行が溢れる**: `-n` を小さくし、必要ならパスを絞る。
- **md は見出しのみ**: 本文の要約はしない。要約が要るなら該当節だけ read。
- **アウトライン自体を読み返さない**: 出力は 1 回で判断できる粒度に `-b` で調整する。
- **過剰な索引を作らない**: 常時ロードされる索引（巨大な repo map の常時注入）は
  システムプロンプトを圧迫する。必要時に生成し、結果はセッション内に留める。
