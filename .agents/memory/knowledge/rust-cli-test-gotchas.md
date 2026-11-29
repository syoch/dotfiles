# Rust CLI 統合テストで踏んだ罠

- テストは `std::process::Command` でバイナリを起動する。パスは
  `env!("CARGO_BIN_EXE_<name>")` で取る（`cargo test` 実行時のみ有効）
- **一時ファイル名に AtomicUsize の連番**を付ける。テストは並列に走るので
  固定名だと衝突して偽の失敗になる
- `--test-threads=1` に逃げる前に、まず名前空間を分ける
- 終了コードと stderr を必ずアサートする（成功だけ見ると「何もしない」テストになる）
