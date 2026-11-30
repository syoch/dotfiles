## TL;DR

作業用ディスク（特に `/`）を 100% にしない。ユーザーの Ghidra が残容量不足でエラーを吐くため、**使い捨て prefix / probe ディレクトリはタスク完了時に削除する**のが標準手順。

## ユーザー原文（このノートだけが持つ一次情報）

```
ストレージは大事に使ってください
100% だとこっちで使ってる Ghidra がエラー吐いたりするので
```

## 手順

- 重い probe の前後で `df -h /` を確認する。100% に近づいたら、完了済みタスクの `/tmp/opencode/<project>/TasksNNNN/` を片付け、当面使うもの（実行中タスクとその参照元）だけ残す。
- Wine prefix のフルコピー（1個 400〜500 MB）を溜めない。可能なら reflink / overlay job を使う。probe は完了報告後に削除してよい（レポートは repo の `workspace/*/build/reports/` に残す）。
- ユーザーが使う Ghidra のプロジェクト領域（`/var/lib/ghidra-lab/workspaces/` 等）は勝手に消さない。削除対象は自分が作った一時ディレクトリだけ。
- `nix develop` が "No space left on device" で失敗したら、原因は大抵ディスク残量。リトライを繰り返さず、容量を空けてから再実行する。
