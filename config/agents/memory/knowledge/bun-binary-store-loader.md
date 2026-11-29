# bun バイナリの interpreter: store の ld.so に patch する

## TL;DR
自分でパッケージするバイナリが FHS パス（`/lib64/ld-linux-x86-64.so.2`）を埋め込んでいる場合は、patchelf で store の glibc ローダに直すのが本筋。patch 後も `--version` だけでなく `run --standalone` のような自己再 exec 経路まで検証する。nix-ld は patch できないバイナリのフォールバックに留める。

## 原則

- **Nix 管理のバイナリは ELF interpreter が store のローダを指すのが通例**（`bash`/`jq`/`eza` → `/nix/store/…-glibc/lib/ld-linux-x86-64.so.2`。`file $(readlink -f $(which eza))` で確認できる）。
- **自分でパッケージするバイナリが FHS パス（`/lib64/ld-linux-x86-64.so.2`）を埋め込んでいる場合は、patchelf で store のローダに直す**（これが本筋）:
  ```nix
  patchelf --set-interpreter ${pkgs.glibc}/lib/ld-linux-x86-64.so.2 \
           --set-rpath ${pkgs.glibc}/lib $out/bin/.<real-binary>
  ```
- **nix-ld は「patch できないバイナリをそのまま動かすためのフォールバック」**として位置付ける（自分の derivation で直せるものを nix-ld に頼らせない）。VM/コンテナで nix-ld を有効にする場合も `libraries` まで設定しないと libc が見つからず失敗する。

## 実測（opencode2 2.0.32 baseline）

- patchelf 後: `file` が `interpreter /nix/store/…-glibc/lib/ld-linux-x86-64.so.2` を示す。
- **self-check は壊れない**: `opencode --version` が `opencode v2.0.32`（bun 版ではない）を返す。
- **自己再 exec も通る**: `opencode run --standalone` が `serve` を子起動して mock provider 相手に 1 ターン完走（`PONG-FROM-MOCK`）。
- 副次効果: **`/lib64` の shim も nix-ld も不要**になる
  - ビルドサンドボックス（`/lib64` 無し）の installCheck が wrapper 実行で pass
  - alpine コンテナ（`-v /nix/store:/nix/store:ro` のみ、`/lib64` bind 無し）で `run --standalone` まで pass
  - NixOS VM（`programs.nix-ld` 無し）で E2E が pass
  - dockerTools イメージ（`/lib64` symlink 無し）で `opencode v2.0.32`
- 「patchelf は bun を壊す（無言で generic bun CLI に落ちる）」という過去の記述は**再現しない**（`--set-interpreter` ＋ `--set-rpath` を正しい glibc に対して行う限り問題ない。過去の誤診は別の操作だった可能性が高い）。

## やってはいけない対処

- **ラッパーで store ローダを明示起動**（`ld-linux --library-path … --argv0 "$0" .<bin> "$@"`）: `/proc/self/exe` がローダになり、bun の自己再 exec が `serve: cannot open shared object file` で失敗する（`run --standalone` が壊れる）。

## 落とし穴

- `--version` が通っても自己再 exec は壊れていることがある → **`run --standalone` のような重い経路まで検証**する。
- patchelf 後も**ラッパー（makeWrapper）は必要**（ripgrep を PATH に載せる等）。patch するのは実体バイナリの方。
- 単一ファイルの Nix パス入力は store で `<hash>-<name>` になる → `cp` は宛先名を明示。
- `docker run <image> --version` は Cmd を上書きして `exec: "--version"` エラー（`docker run <image>` か `--entrypoint`）。
