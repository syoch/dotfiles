# Nix: indented string 内の bash 変数展開

- `''...''` / `writeShellScript` / `writeText` の中では `${...}` は **Nix の補間**になる。
  素の `${var}` は `error: undefined variable 'var'` で評価が落ちる
- bash の展開を書きたいときは `''${var}`（シングルクォート 2 つ）にする
