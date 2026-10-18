# bun バイナリの interpreter と FHS ローダ（訂正版 2026-10-18）

## 事実（実測）
- Nix 管理のバイナリは ELF interpreter が**絶対 store パス**（`bash`/`jq`/`curl`/`eza`/`nix` → `/nix/store/…-glibc/lib/ld-linux-x86-64.so.2`）。
  `file "$(readlink -f "$(command -v eza)")"` で確認できる。
- **bun コンパイル済み単体バイナリは FHS パス `/lib64/ld-linux-x86-64.so.2` を埋め込む**（`.opencode-wrapped`）。store を指す ld-linux 文字列は無い。
- NixOS のホストは **`/lib64/ld-linux-x86-64.so.2` → nix-ld** の symlink を用意している（`ls -la /lib64/` で確認）。だからホストでは**そのまま動く**。

## patchelf は使えない（変わらず）
`patchelf --set-interpreter` は bun の self-check を壊し、**無言で generic bun CLI にフォールバック**する。

## 訂正: ラッパーで store ローダを明示起動してはいけない
以前この方法（`ld-linux --library-path … --argv0 "$0" .opencode-wrapped`）を推奨したが**誤り**。
明示起動すると **`/proc/self/exe` がローダを指す**。bun は一部のコマンドで自分自身を再 exec する
（`opencode run --standalone` は子プロセスとして `serve --stdio` を起動する）ため、
その再 exec が `serve: error while loading shared libraries: serve: cannot open shared object file` で失敗する。

**正解: バイナリを直接 exec し、FHS ローダを「環境が」用意する。**
- ホスト（NixOS）: nix-ld が `/lib64/ld-linux-x86-64.so.2` を提供済み → 何もしなくてよい
- コンテナ（alpine 等）: **store の glibc を bind** する
  `-v ${glibc}/lib64:/lib64:ro`（Nix が pin したパスなのでシステム状態に依存しない）
- 検証: `--version` だけでなく **`run --standalone` のような再 exec 経路**まで通すこと（`--version` は再 exec しないので見逃す）

## 実装（dotfiles）
- `packages/opencode2.nix`: `makeWrapper` で**直接 exec**（元の形）。`installCheck` だけはビルドサンドボックスに `/lib64` が無いため**ローダ明示起動**で `--version` を確認する（再 exec しないので問題ない）。
- `packages/verify.nix`: `VERIFY_GLIBC=${glibc}` / `VERIFY_OPENCODE=${lib.getExe opencode2}` を焼く。
- `packages/verify/verify.ts`: サンドボックスに `-v ${VERIFY_GLIBC}/lib64:/lib64:ro` を追加し、`VERIFY_*` をコンテナへ転送。
- `flake.nix` の docker イメージ: `/lib64` symlink（`extraCommands`）は**必要**（イメージは nix-ld も bind も無いため）。
- 実測: ホストで `opencode run --standalone --model mock/echo` が mock LLM 相手に成功。コンテナ（alpine ＋ store bind ＋ `/lib64` bind）でも `--version` と自己再 exec が成功。

## 落とし穴
- `--version` が通っても自己再 exec は壊れていることがある → 重い経路まで検証する。
- サンドボックスで `--tmpfs /nix/var/nix` を使うと、**複数の nix プロセスを並列に走らせると空の state dir の初期化が競合**して偽の失敗が出る（`nix-parse` が flaky になった実例）→ 直列化するか state dir を分ける。
- `docker run <image> --version` は Cmd を上書きして `exec: "--version"` エラー（`docker run <image>` か `--entrypoint`）。
