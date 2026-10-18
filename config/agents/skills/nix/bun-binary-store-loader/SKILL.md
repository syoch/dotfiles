---
name: bun-binary-store-loader
description: Use when a Nix-managed binary's ELF interpreter points at an FHS path (/lib64/ld-linux-x86-64.so.2) instead of the nix store — typically a bun-compiled single binary. The fix is to patchelf the interpreter to the store's ld.so (nix-ld is only a fallback for binaries you cannot patch), plus the self-exec check that catches a broken patch. Trigger keywords: interpreter /lib64/ld-linux-x86-64.so.2, file readlink which, patchelf --set-interpreter --set-rpath, nix-ld as fallback, run --standalone self-exec, serve cannot open shared object file, store loader wrapper is wrong, dockerTools lib64 symlink unnecessary.
---

Nix で扱うバイナリの ELF interpreter が FHS パス（`/lib64/ld-linux-x86-64.so.2`）を指していて、コンテナ/VM で動かないときの手順。**bun コンパイル済み単体バイナリ**が典型例。

## いつ使うか
- パッケージしたバイナリが `/lib64/...` を interpreter に持っていて、`/nix/store` しか無い環境で動かない
- 「`--version` は通るのに一部のコマンドだけ shared library エラーで落ちる」とき

## 原則
- **Nix 管理のバイナリは interpreter が store のローダを指すのが通例**（`file $(readlink -f $(which eza))` で確認できる）。
- **自分でパッケージするものは patchelf で store のローダに直す**（本筋）。
- **nix-ld は「patch できないバイナリをそのまま動かすためのフォールバック」**。自分の derivation で直せるものを nix-ld に頼らせない。

## 手順

### 1. interpreter を見る
```bash
file "$(readlink -f "$(command -v <bin>")"
```
- `interpreter /nix/store/…-glibc/lib/ld-linux-x86-64.so.2` → 正常（何もしない）
- `interpreter /lib64/ld-linux-x86-64.so.2` → FHS 依存。次へ

### 2. patchelf で store のローダに直す
```nix
nativeBuildInputs = [ pkgs.makeWrapper pkgs.patchelf ];
installPhase = ''
  mkdir -p $out/bin
  install -m755 bin/<name> $out/bin/.<name>-wrapped
  patchelf --set-interpreter ${pkgs.glibc}/lib/ld-linux-x86-64.so.2 \
           --set-rpath ${pkgs.glibc}/lib $out/bin/.<name>-wrapped
  makeWrapper $out/bin/.<name>-wrapped $out/bin/<name> --inherit-argv0 \
    --prefix PATH : ${lib.makeBinPath [ … ]}
'';
```
- patch するのは**実体バイナリ**。ラッパーは PATH 等のために残す。
- 実測（opencode2 2.0.32 baseline）: **self-check は壊れない**（`--version` が `opencode v…` を返す）、
  **自己再 exec も通る**（`run --standalone` が `serve` を子起動して完走）。

### 3. 検証は「重い経路」まで
```bash
<out>/bin/<name> --version          # 再 exec しないので不十分
<out>/bin/<name> run --standalone … # 自己再 exec する経路（bun ならこれ）
docker run --rm -v /nix/store:/nix/store:ro <image> <bin> --version
```
`installCheck` を **ラッパー実行**にしておくと、`/lib64` の無いビルドサンドボックスで patch の正しさが証明できる。

## やってはいけない
- **ラッパーで store ローダを明示起動**（`ld-linux --library-path … --argv0 "$0" .<bin> "$@"`）:
  `/proc/self/exe` がローダになり、bun の自己再 exec が `serve: cannot open shared object file` で失敗する。
- 無条件に nix-ld を有効化する（自分の derivation を直せるのに環境側の回避策に逃げると、コンテナ/VM ごとに
  同じ設定を繰り返すことになる）。VM で使うなら `programs.nix-ld.libraries` まで設定しないと libc が見つからない。

## 落とし穴
- `--version` が通っても自己再 exec は壊れていることがある → 必ず重い経路も試す
- patchelf 後も makeWrapper は必要（PATH 等）
- 単一ファイルの Nix パス入力は store で `<hash>-<name>` になる → `cp` は宛先名を明示
- `docker run <image> --version` は Cmd を上書きして `exec: "--version"` エラー（`docker run <image>` か `--entrypoint`）
