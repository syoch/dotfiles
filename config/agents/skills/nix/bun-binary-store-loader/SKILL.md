---
name: bun-binary-store-loader
description: Use when a Nix-managed binary's ELF interpreter points at an FHS path (/lib64/ld-linux-x86-64.so.2) instead of the nix store, so it fails in a plain container — typically a bun-compiled single binary. Covers why patchelf must not be used, why invoking the store loader explicitly breaks self-exec (/proc/self/exe), and how to provide the FHS loader from the store instead. Trigger keywords: interpreter /lib64/ld-linux-x86-64.so.2, file readlink which, patchelf breaks bun, bun self-check, nix-ld, /proc/self/exe loader, serve cannot open shared object file, run --standalone, alpine /nix/store bind, dockerTools extraCommands lib64 symlink.
---

Nix で扱うバイナリの ELF interpreter が FHS パス（`/lib64/ld-linux-x86-64.so.2`）を指していて、コンテナや別環境で動かないときの手順。**bun コンパイル済み単体バイナリ**が典型例。

## いつ使うか
- パッケージしたバイナリが `/lib64/...` を interpreter に持っていて、`/nix/store` しか無い環境（alpine コンテナ等）で動かない
- 「`--version` は通るのに、一部のコマンドだけ shared library エラーで落ちる」とき

## 手順

### 1. まず interpreter を見る
```bash
file "$(readlink -f "$(command -v <bin>")"
```
- `interpreter /nix/store/…-glibc/lib/ld-linux-x86-64.so.2` → **正常**（何もしない）
- `interpreter /lib64/ld-linux-x86-64.so.2` → FHS 依存。次へ
- ホストが NixOS なら `ls -la /lib64/ld-linux-x86-64.so.2` を見る（**nix-ld** への symlink があり、ホストでは動く）

### 2. patchelf は使わない
`patchelf --set-interpreter` は **bun の self-check を壊し、無言で generic bun CLI にフォールバック**する（エラーにならないので誤診しやすい）。**バイト列を触らない**方針にする。

### 3. ローダを「環境が」用意する（明示起動してはいけない）
**やってはいけない**: ラッパーで store ローダを明示起動する
```sh
# NG: /proc/self/exe がローダを指し、bun の自己再 exec が壊れる
exec ${glibc}/lib64/ld-linux-x86-64.so.2 --library-path ${glibc}/lib --argv0 "$0" .<bin> "$@"
```
`opencode run --standalone` は子として `serve` を起動（自己再 exec）するため、
`serve: error while loading shared libraries: serve: cannot open shared object file` で失敗する。

**正解**: バイナリを**直接 exec** し、FHS ローダを環境側で提供する。
- ホスト（NixOS）: nix-ld が既に `/lib64/ld-linux-x86-64.so.2` を提供 → 何もしない
- コンテナ: **store の glibc を bind**
  ```sh
  docker run -v /nix/store:/nix/store:ro -v ${glibc}/lib64:/lib64:ro <image> <bin> …
  ```
  （Nix が pin したパスなのでシステム状態に依存しない）

Nix 側（`installPhase`）は `makeWrapper <out>/bin/.<bin> <out>/bin/<name> --inherit-argv0` のように
**直接 exec するラッパー**にし、`LD_LIBRARY_PATH` 等は触らない。

### 4. 検証は「重い経路」まで
```bash
<out>/bin/<name> --version                 # 再 exec しないので不十分
<out>/bin/<name> run --standalone …        # 自己再 exec する経路まで通す
docker run --rm -v /nix/store:/nix/store:ro -v ${glibc}/lib64:/lib64:ro <image> <bin> --version
```
ビルドサンドボックスには `/lib64` が無いので、`installCheck` だけはローダ明示起動で `--version` を確認してよい
（`--version` は再 exec しないため）。

## 落とし穴
- **`--version` が通っても自己再 exec は壊れていることがある** → 必ず重い経路も試す
- patchelf は無言で壊す（generic CLI へのフォールバックに気づきにくい）
- docker イメージ（`dockerTools`）は nix-ld も bind も無いので、`extraCommands` で `/lib64` symlink を張る必要がある
- `docker run <image> --version` は Cmd を上書きして `exec: "--version"` エラー（`docker run <image>` か `--entrypoint` を使う）
