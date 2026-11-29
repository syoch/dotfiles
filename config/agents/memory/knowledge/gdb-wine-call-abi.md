## TL;DR
wine 上の FL64.exe を gdb から `call` するとき、gdb は **SysV ABI**（引数を RDI/RSI/RDX/RCX…）で渡す。Windows x64 の FLEngine 関数は RCX/RDX/R8/R9 を読むため、引数付きの call は gdb に引数を渡さず、**呼ぶ前にレジスタを設定して引数 0 個で call** する。引数なし関数はそのまま call して動く。

## 根拠
- `FUN_00d56510` を gdb `call(ptr)` して関数入口で止めると `RDI = ptr`、`RCX = 元の RIP` だった（ABI 実測）。Windows x64 なら逆（RCX が第 1 引数）。
- 引数 0 個の `call ((void(*)())addr)()` は RCX/RDX/R8/R9 を書き換えない。事前設定した RCX がそのまま callee に届く（実測で setter 呼び出しがクラッシュせず完了）。

## 注意
- 停止点が wine の SIGINT ハンドラだと、ファイル I/O を伴う呼び出しが SIGSEGV / ハングする。FL 自身のコード（例 `FUN_012e1a60` の BP）で止めてから呼ぶ。
- FLEngine の文字列は refcounted オブジェクト（データ pointer の -8 が refcount、-4 が wide 長）。生の wchar バッファを渡すと保存系が失敗してエラーコードを返す。
- API setter `FUN_00d56510` は先頭の仮想メソッド検査が 0 を返すと書き込まない。デバッガ停止点ではこの前提が満たされないことがある。
