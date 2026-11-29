# Nix の store / GC / コンテナで踏んだ事故（この環境）

## 1. ELF interpreter が /lib64 を指す（bun コンパイル済みバイナリ等）

- 症状：`/nix/store` しか無い環境で動かない。`--version` は通るのに一部コマンドが
  shared library エラーで落ちる
- 確認：`file $(readlink -f $(which <bin>))` → `interpreter /lib64/...` なら FHS 依存
- 対処：**実体バイナリを patchelf**（`--set-interpreter ${pkgs.glibc}/lib/ld-linux-x86-64.so.2`
  `--set-rpath ${pkgs.glibc}/lib`）、ラッパーは `makeWrapper` で残す
- **nix-ld は patch できないバイナリ用のフォールバック**。自分の derivation で直せるなら使わない
- 検証は自己再 exec する経路まで（opencode2 2.0.32 で `run --standalone` が通ることを確認済み）

## 2. GC で store path が消える

- `nix store gc` は **gc root が無いものだけ**消す。`nix build` は `./result` を作る＝gc root
- `--no-link` / `--print-out-paths` は path を教えるだけで**anchor しない**（次の GC で消える）
- 長時間処理が使うパッケージは `./result` を作って保護し、以降は絶対パスでなく `./result` を参照する

## 3. コンテナ内の nix が store を空と誤判定する

- `/nix/store` を bind しただけでは動かない。**「何が在るか」は DB にある**
- 必要：`/nix/store` ro、**`/nix/var/nix/db` ro**、`daemon-socket`、profiles/gcroots rw
- `NIX_REMOTE=daemon` は書き込み権限の委譲であって DB ではない
- `--user $(id -u)` では passwd エントリが無く `cannot determine user's home directory` →
  `XDG_*` と `HOME` を明示する
