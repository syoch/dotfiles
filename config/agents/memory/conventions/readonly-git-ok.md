# 規律: read-only コマンドは承認不要

## TL;DR
git status/diff/log 等 read-only コマンドはユーザー承認なしで実行してよい。commit/push 等の状態変更操作は明示指示が必要。

git status/diff/log 等 read-only コマンドはユーザー承認なしで実行してよい（ユーザー明言 2026-07-21）。
commit/push 等の状態変更操作は従来どおり明示指示が必要。

source: sessions-archive jIe11su9（07-21「read-only コマンドについては許可なく実行してよいです」）
