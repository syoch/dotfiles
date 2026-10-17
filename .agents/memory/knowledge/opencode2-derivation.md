# OpenCode 2.x の nixpkgs 未収録環境での derivation 化

## 要点な事実

- どの nixpkgs channel（unstable / 25.11 / 25.05）にも opencode 2.x は未収録。unstable は 1.19.0 どまり
- opencode 2 は GitHub `anomalyco/opencode` の tag v2.0.x（gh api releases には無いがタグはある）。
  配布は npm `@opencode/cli` + platform package（`@opencode/cli-linux-x64[-baseline][-musl]`）
- **AVX2 版 (2.0.32) は壊れていない**（hash 比較 + ld.so / direct 両方の実行で正常動作を確認した）
- baseline 版 (`@opencode/cli-linux-x64-baseline`) も正常。本リポジトリでは CPU 非依存の観点で baseline を pin

## bun compiled artifact の落とし穴（最重要）

- **patchelf で壊れる**: bun `build --compile` 产物は自分自身のバイト列への self-check（hash 検証）を
  埋め込んでいる。autoPatchelfHook で interpreter/rpath を書き換えると検証が失敗し、
  **サイレント**に generic bun CLI へ fallback する（`--version` は bun のバージョン "1.4.2" を返すだけで、
  エラーは出ない）。bun ランタイム本体（nixpkgs の bun package）は patchelf 可能だが、
  **compile 产物（opencode の artifact）は必須で禁物**
- NixOS ホストでは `/lib64/ld-linux-x86-64.so.2` が解決できるので、patch なしの素の artifact がそのまま動く
- それを尊重する型で wrap する（makeWrapper は rename のみ）+ ld.so 直呼び smoke test の両方を
  packages/opencode2.nix に実装済み

## 作ったもの（dotfiles リポジトリ、未コミット）

- `packages/opencode2.nix` — npm baseline tarball から 2.0.32 を install、makeWrapper（ripgrep PATH 追加）+ installCheck（`opencode v<major.minor.patch>` バナー assertion、generic bun fallback を検出）
- `flake.nix` outputs `packages.x86_64-linux.opencode2` / `opencode2-docker`（dockerTools.buildLayeredImage、`extraCommands` で `/lib64` loader symlink、XDG は /tmp）

## Docker 内検証手順（成功済み 2026-10-17）

```bash
nix build .#opencode2-docker --print-out-paths   # pwd=~/dotfiles 必須
docker load < <result path>
docker run --rm opencode2:2.0.32                  # → "opencode v2.0.32"
docker run -d --name oc2-smoke -p 127.0.0.1:19998:19998 \
  --entrypoint /bin/sh opencode2:2.0.32 \
  -c '/bin/opencode serve --hostname 0.0.0.0 --port 19998' &
curl http://127.0.0.1:19998/config               # → 200
```

- --hostname 0.0.0.0 が必須（デフォルトの 127.0.0.1 は docker port publish から届かない）
- serve は無言で起動する（ログに "server listening ..." と自動生成 password が流れる）

## 未解決

- バージョン更新（2.0.33+ の追従）は version+hash の手動更新
- nixpkgs が 2.x を収録したら source build に差し替えるのが望ましい
