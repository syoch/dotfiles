# Rust: HashMap 反復順の非決定性

- 症状：同じパイプラインを 2 回走らせると checksum が変わる（layout/emit/optimize が HashMap を反復）
- 検出：`for run in $(seq 1 3); do cmd > out_$run; done && md5sum out_* | sort -u` が 1 行になること
- 修正：キーを collect して `sort()` してから反復する
