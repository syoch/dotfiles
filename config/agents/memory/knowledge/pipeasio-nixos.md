# NixOS で PipeASIO（Wine 向け ASIO→PipeWire ドライバ）を導入する

## TL;DR
NixOS では Wine が `/nix/store`（読み取り専用）にあり `/usr/lib/wine` が存在しないため、README の system-wide インストール（`cmake --install --prefix /usr`）は使えない。独自 derivation でビルドし、実行時に `WINEDLLPATH=<driver>/lib/wine` を渡すのが基本。ただし **`pipeasio-manage`/`pipeasio-settings` が GitHub から入れる公式 prebuilt (Arch 向け) の unixlib は RPATH 無しで `libpipewire-0.3.so.0` を要求するため、NixOS では `LD_LIBRARY_PATH` を足さないと dlopen に失敗する**（エラー文言は誤って WINEDLLPATH を指す）。ツール本体をラップして `LD_LIBRARY_PATH` を注入するのが最も効く。

## 真因の切り分け（実測）
- 公式 prebuilt `lib/wine/x86_64-unix/pipeasio64.so` は `NEEDED libpipewire-0.3.so.0` かつ **RPATH なし**。NixOS にはグローバルライブラリパスが無いので Wine の dlopen が失敗し、`PipeASIO Init failed: cannot load pipeasio64.so: set WINEDLLPATH ...` になる（WINEDLLPATH は既に正しいのに、という誤誘導）。
- 切り分け実測:
  - prebuilt + WINEDLLPATH のみ → `unixlib:false`（症状）
  - prebuilt + WINEDLLPATH + `LD_LIBRARY_PATH=<pipewire>/lib` → `unixlib:true, pipewire:true`
  - 自前ビルド（このリポジトリの derivation）→ RPATH が焼かれ LD_LIBRARY_PATH 不要で `unixlib:true`

## ツールごとに効く環境変数が違う（実測）
- **`pipeasio-register`**: `PIPEASIO_PREFIX` を最優先の探索ルートにする。候補リストは distro 向け（`/usr/lib/wine`, `/opt/wine-*/lib/wine` …）で NixOS ではどれも無いため、未設定だと必ず "install not found"。`wrapProgram ... --set-default PIPEASIO_PREFIX "$out"` で裸のコマンドが通る（`--set-default` は `${VAR-default}` なのでユーザー設定が常に優先）。WINEDLLPATH は register 自身が導出する。
- **`pipeasio-manage` / `pipeasio-settings`**: `PIPEASIO_PREFIX` は参照しない。子プロセス起動時に `cleanEnvironment()` で `WINEDLLPATH`/`WINEPREFIX`/`WINEARCH`/`WINEDLLOVERRIDES`/`PROTONPATH`/`STEAM_COMPAT_*`/`UMU_*` 等を除去し、ターゲット設定から注入し直す。**`LD_LIBRARY_PATH` は残る**（AppImage の APPDIR 下でのみ除去）。`HOME`/`XDG_DATA_HOME`/`XDG_CONFIG_HOME` は素通し。

## install は通っても DAW 起動が別問題（重要）
- `pipeasio-manage install` が成功しても、manager が生成する plain-Wine 用 launch wrapper は
  `exec env WINEPREFIX=… WINEDLLPATH=<cached>/lib/wine <runner> "$@"` の形で、**`LD_LIBRARY_PATH` を運ばない**。よって DAW 本体を起動すると prebuilt unixlib がロードできず音が出ない（実測 `unixlib:false`）。
- 解決（実測で確認）: **runner に「LD_LIBRARY_PATH を足す wine ラッパー」を指定する**。launch wrapper は runner を exec するだけなので、hook はそこに置く:
  ```sh
  #!/bin/sh
  export LD_LIBRARY_PATH="<pipewire>/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
  exec <wine> "$@"      # カスタム Wine でも良い
  ```
  これを `pipeasio-manage add --wine <wrapper>` の runner にすると、launch wrapper 経由（外部 env なし）で `unixlib:true, pipewire:true` になる。

## やってはいけないこと
- **wine ラッパーをドライバ package と同じ `$out` に置かない。** manager の `checkRunnerShadow` が runner の隣接 `lib/wine` を検査し、別ハッシュの PipeASIO があれば install を拒否する（実測: `A different PipeASIO copy in <runner>/../lib/wine would shadow this release.`）。ラッパーは別 derivation / 別ディレクトリに。
- README の system-wide 手順や distro 固有パス（`/usr/lib/wine` 等）は NixOS では無意味。
- winegcc は mingw の `x86_64-w64-mingw32-gcc` を見つけられる必要がある（`pkgsCross.mingwW64` を nativeBuildInputs に入れる。素の `gcc` では `winegcc: Could not find gcc`）。
- 登録が成功しても動作保証にはならない。probe で `unixlib`/`pipewire` を確認する。probe は `PIPEASIO_CHECK_ISOLATED=1` が無いと「manager must launch this check」で早期リターンする。
- register は `WINE` 未設定時、prefix に `tracked_files`（Proton）/`bottle.yml`（Bottles）があると拒否する（ホスト wine が prefix を移行するため）。

## ビルド依存
- `cmake` `ninja` `pkg-config` `makeWrapper`
- `wineWow64Packages.stable`（winegcc / winebuild / SDK ヘッダ / `lib/wine/<arch>-windows` 同梱）
- `pkgsCross.mingwW64.stdenv.cc`（PE half のクロスコンパイラ）
- `pipewire`（`libpipewire-0.3`）
- パネル/manager 込みなら `qt6.qtbase` `qt6.wrapQtAppsHook` `yaml-cpp` `libarchive` `zlib`
- driver のみ: `-DBUILD_SETTINGS_PANEL=OFF -DBUILD_MANAGER=OFF -DBUILD_TESTS=OFF`
- PipeWire は 1.4.2+ が要件（nixos-26.05 は 1.6.6 で満たす）
