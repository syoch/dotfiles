# Rust: debug は overflow で panic、release は wrap する

- debug（`cargo run`/`cargo test`）は `attempt to shift left with overflow` 等で panic、
  release は黙って wrap する。**片方だけ通っても正しさの証明にならない**
- 切り分け：最小の probe crate を作り、**値を必ず実行時引数から取る**
  （定数だとコンパイル時エラーになり runtime に届かない）
- 検証は debug と release の両方で（`cargo test` と `cargo test --release`）
