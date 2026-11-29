# clangd --query-driver が gcc の locale 出力で黙殺される（nix クロス環境）

## TL;DR
- nixpkgs クロス（mingwW64 等）で clangd を使うとき、**第一選択は `--query-driver` をどこにも書かず、必ず devShell env 内（nix develop / direnv）で使うこと**。devShell の `pkgsCross.<triple>.clang-tools` wrapper が引数なし起動で cross include を CPATH 系に注入する（locale 無関係）。
- `--query-driver` を指定すると wrapper の注入が止まり、gcc の `-E -v` 出力パースに依存する。この出力は locale 依存で、`LANG=ja_JP.UTF-8` では include 探索マーカーが翻訳され clangd が黙殺する（exit 0・エラーなし）。
- devShell 外で叩く必要がある場合の予備手段は **`LC_ALL=C` + `--query-driver=<glob>`**。
- 原因は「パッケージ差」ではない。`pkgs.clang` と `clang-tools` は同一の LLVM clangd バイナリで、違うのは wrapper だけ。

## 現象
nixpkgs クロスコンパイル（例: mingwW64, gcc-wrapper）の `compile_commands.json` で clangd を使うと、
`--query-driver` を正しく指定しても system ヘッダが全滅する（27 unresolved-header errors）。
native 側は nixpkgs `clang-tools` の clangd wrapper（CPATH/CPLUS_INCLUDE_PATH 注入）で動くが、
**cross は nixpkgs に仕組みがない**（NixOS/nixpkgs#345704 が open のまま）。

## 原因
gcc の `-E -v` 出力は locale 依存。`LANG=ja_JP.UTF-8` の環境では
`#include <...> search starts here:` が `#include <...> の探索はここから始まります:` に翻訳され、
clangd（英語リテラルでマーカーを探す）は include 探索リストを 1 つも取得できず、
triple（--target）だけ取得して終わる（exit は 0、エラーメッセージなし）。

## なぜ VSCode の clangd は動き、CLI は壊れたか
詰む条件は「**ja locale × `--query-driver` 指定**」の積。VSCode の clangd 拡張は
`--query-driver` を渡さないので後者に該当しない:
- `--query-driver` なし → nixpkgs clang-tools の clangd wrapper が extendcpath=true
  分岐で `C_INCLUDE_PATH`/`CPLUS_INCLUDE_PATH` に cross include を直接注入
  （devShell の NIX_CFLAGS_COMPILE の -isystem と clang-wrapper の libc/libcxx cflags を合成）。
  clangd は GCC driver を spawn せず env を読むだけ → gcc 出力の locale 依存と無縁。
  target triple は compile db の driver 名 (x86_64-w64-mingw32-g++) から推論。
- `--query-driver` あり → wrapper の設計で注入がオフになり（"don't want to infect
  user-specified toolchain"）、driver の -E -v 出力パースが必須 → ja locale で黙殺。
  js 実測（FLRev, LANG=ja_JP.UTF-8）: なし=0 errors / あり=27 errors。
  つまり「教科書どおりの cross 対応をすると壊れ、何もしないと動く」という逆説構造。

## 推奨（cross nixpkgs devShell）
1. **`--query-driver` をどこにも書かない**（args / CLANGD_FLAGS / エディタ設定の全て。
   替わりに注入が止まり、ja locale で黙殺される）
2. **必ず devShell env 内**（nix develop / direnv）で使う（注入が env 依存）

検証: ja locale・引数なしで main.cpp 0 errors / param-probe.cpp ソース診断 0。
FLRev: `bin/clangd` wrapper 削除・AGENTS.md に上記 2 条を明記（mainline a675bdf）。

## 予備手段: devShell 外で叩く場合
clangd を **`LC_ALL=C` 付きで起動**する（driver への query も C locale になる）。
`--query-driver` は store hash 変化に強い glob（`/nix/store/**/x86_64-w64-mingw32-g++`）で。
nixpkgs clang-tools の clangd wrapper は `--query-driver` 検出時に native CPATH 注入を
止める仕様なので、native ヘッダ混入も自動的に防げる。

## Gotcha: flake 側で wrap しようとすると eval が落ちる
`pkgs.runCommand` + `makeWrapper` で clangd を wrap し shellHook から `${drv}` を参照すると、
`while evaluating attribute 'shellHook'` → `Refusing to evaluate package
'binutils-wrapper-2.46' ... not available on the requested hostPlatform
(x86_64-windows)` で devShell 全体が壊れる（mingwW64 mkShell 実測）。
repo 側の `bin/clangd` wrapper（devShell の `$PWD/bin` PATH 先頭で差し替える）なら
nix eval に一切関与しない。ただし上記推奨（wrapper 無し + devShell）が第一選択。

## --check の読み方
`clangd --check=<file>` の「All checks completed, N errors」は tweak 系 FAIL
（ExpandDeducedType / ExtractFunction / SwapBinaryOperands 等 "Testing features at
each token" 由来）を含む。実害の有無は file:line:col 形式の source diagnostic で判定する。

## pkgs.clang と clang-tools の違いはパッケージではない
両方とも**同一の LLVM clangd バイナリ**を提供する。異なるのは wrapper のみ:
`clang-tools` は native 用 wrapper（CPATH / CPLUS_INCLUDE_PATH 注入）付き、
`pkgs.clang` 側は素の clangd。したがって:
- native ビルド: clang-tools なら compile db 無しでも include が解決できる
  （素の clangd では苦戦する = 「clang と clang-tools どちらの clangd か」問題の正体）。
- cross ビルド: どちらも世話しない（nixpkgs#345704）。「clang の clangd に替えても直らない」。
  効く処方箋はパッケージ変更ではなく `LC_ALL=C` + `--query-driver=<glob>`（devShell 外の場合）。

## 適用先メモ
- FLRev: 引数なし起動 + devShell env を AGENTS.md に明記（mainline a675bdf）
- 別プロジェクトで pkgs.clang / clang-tools の両方で苦戦したとき:
  先に locale と query-driver が効いていないかを確認する方が早い
