# clangd --query-driver が gcc の locale 出力で黙殺される（nix クロス環境）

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

## 回避
clangd を **`LC_ALL=C` 付きで起動**するだけで解決（driver への query も C locale になる）。
`--query-driver` は store hash 変化に強い glob（`/nix/store/**/x86_64-w64-mingw32-g++`）で。
nixpkgs clang-tools の clangd wrapper は `--query-driver` 検出時に native CPATH 注入を
止める仕様なので、native ヘッダ混入も自動的に防げる。

## Gotcha: flake 側で wrap しようとすると eval が落ちる
`pkgs.runCommand` + `makeWrapper` で clangd を wrap し shellHook から `${drv}` を参照すると、
`while evaluating attribute 'shellHook'` → `Refusing to evaluate package
'binutils-wrapper-2.46' ... not available on the requested hostPlatform
(x86_64-windows)` で devShell 全体が壊れる（2026-11-08 実測、mingwW64 mkShell）。
repo 側の `bin/clangd` wrapper（devShell の `$PWD/bin` PATH 先頭で差し替える）なら
nix eval に一切関与しない。FLRev の実装は `bin/clangd` + `bin/clangd-check`（mainline f389891）。

## --check の読み方
`clangd --check=<file>` の「All checks completed, N errors」は tweak 系 FAIL
（ExpandDeducedType / ExtractFunction / SwapBinaryOperands 等 "Testing features at
each token" 由来）を含む。実害の有無は file:line:col 形式の source diagnostic で判定する。

## pkgs.clang と clang-tools の違いはパッケージではない（2026-11-08 追記）
両方とも**同一の LLVM clangd バイナリ**を提供する。異なるのは wrapper のみ:
`clang-tools` は native 用 wrapper（CPATH / CPLUS_INCLUDE_PATH 注入）付き、
`pkgs.clang` 側は素の clangd。したがって:
- native ビルド: clang-tools なら compile db 無しでも include が解決できる
  （素の clangd では苦戦する = 「clang と clang-tools どちらの clangd か」問題の正体）。
- cross ビルド: どちらも世話しない（nixpkgs#345704）。「clang の clangd に替えても直らない」。
  効く処方箋はパッケージ変更ではなく `LC_ALL=C` + `--query-driver=<glob>`。

## 適用先メモ
- FLRev: bin/clangd wrapper (f389891)
- 別プロジェクトで pkgs.clang / clang-tools の両方で苦戦したとき:
  先に locale と query-driver が効いていないかを確認する方が早い

## なぜ VSCode の clangd は動き、CLI は壊れたか（2026-11-08 実機検証）
詰む条件は「**ja locale × `--query-driver` 指定**」の積。VSCode の clangd 拡張は
`--query-driver` を渡さないので後者に該当しない:
- `--query-driver` なし → nixpkgs clang-tools の clangd wrapper が extendcpath=true
  分岐で `C_INCLUDE_PATH`/`CPLUS_INCLUDE_PATH` に cross include を直接注入
  （devShell の NIX_CFLAGS_COMPILE の -isystem と clang-wrapper の libc/libcxx cflags を合成）。
  clangd は GCC driver を spawn せず env を読むだけ → gcc 出力の locale 依存と無縁。
  target triple は compile db の driver 名 (x86_64-w64-mingw32-g++) から推論。
- `--query-driver` あり → wrapper の設計で注入がオフになり（"don't want to infect
  user-specified toolchain"）、driver の -E -v 出力パースが必須 → ja locale で黙殺。
再現（FLRev, LANG=ja_JP.UTF-8）: なし=0 errors / あり=27 errors。
つまり「教科書どおりの cross 対応をすると壊れ、何もしないと動く」という逆説構造。
CLI 検査で LC_ALL=C 付き wrapper を使うのはこの積を切るため。

## 2026-11-08 夕の訂正: FLRev は wrapper を撤去（上記「回避」の推奨より優先）
元セッション記録の再調査で、当時の「query-driver なしでも失敗」の真因は
`nix shell nixpkgs#clang-tools` で入れた **native** clangd（mingw ヘッダを解決不能）
だったと判明。「devShell 内 × query-driver なし」は一度も試されていなかった。
devShell の clangd（pkgsCross.<triple>.clang-tools wrapper）は引数なし起動で
CPATH 系に cross include を注入して解決する（locale 無関係。LC_ALL=C も不要）。
よって cross nixpkgs devShell での第一選択は:
1. **`--query-driver` をどこにも書かない**（args / CLANGD_FLAGS / エディタ設定の全て。
   替わりに注入が止まり、ja locale で黙殺される）
2. **必ず devShell env 内**（nix develop / direnv）で使う（注入が env 依存）
検証: ja locale・引数なしで main.cpp 0 errors / param-probe.cpp ソース診断 0。
FLRev: bin/clangd 削除・AGENTS.md に上記 2 条を明記（mainline a675bdf）。
「LC_ALL=C + --query-driver」路線は devShell 外で叩く必要がある場合の予備知見として残る。
