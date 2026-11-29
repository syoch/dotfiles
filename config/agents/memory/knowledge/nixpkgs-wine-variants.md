## TL;DR
nixpkgs で Wine 11 を使うなら `wineWow64Packages.stable` を選ぶ。旧 `wineWowPackages.stable` は 32+64bit を別コンパイルする重い wine-wow で、Hydra のキャッシュが無く自前ビルドになる。`wine` / `wine64` は軽いが片方の arch しか動かない。

## 各バリアントの実測（2026-11, nixpkgs 26.05, wine 11.0）

| attr | 32bit | 64bit | キャッシュ | 備考 |
|---|---|---|---|---|
| `wine` | ✅ | ❌ | あり | i386 のみ |
| `wine64` | ❌ | ✅ | あり | `--enable-win64`。syswow64 が無く 32bit 不可 |
| `wineWowPackages.stable` | ✅ | ✅ | **なし** | 旧 WoW。builder-wow.sh で 32+64 を別ビルド → 重い |
| `wineWow64Packages.stable` | ✅ | ✅ | **あり** | 新 WoW64。`--enable-archs=x86_64,i386` |

## 判断基準
- 1 つの prefix で 32bit と 64bit を両方動かす（例: 32bit VST を 64bit ホストで）→ `wineWow64Packages.stable` 一択
- 32bit のみ → `wine`、64bit のみ → `wine64`
- `wineWowPackages.*` は Wine 11 では避ける。同名だが旧方式で、自前ビルド負荷が大きい

## 新 WoW64 の落とし穴（実測）
- `WINEARCH=wow64`（`win64` ではない）で prefix を作る
- prefix の `drive_c/windows/syswow64/` は**空のまま**が正常。32bit DLL は `$WINE/lib/wine/i386-windows/`（1065 個）から直接ロードされる。syswow64 が空なのは欠落ではない
- 32bit コードの動作確認は `wine rundll32 <path>/i386-windows/version.dll` が exit=0 なら OK

## Hydra / キャッシュの教訓
- `wine-wow` は `nixos:release-26.05` / `nixos:unstable` / `nixpkgs:unstable` のどの jobset も完了ビルド 0 件（`/job/<js>/wine-wow.x86_64-linux/all` が `out of 0`）
- Hydra は古い rev の store path を「直近しか残さない」わけではない（一次情報なし）。キャッシュミスは rev の新旧ではなく drv ハッシュ不一致
- パッケージ名の選択を誤ると、キャッシュミスの原因調査に時間を浪費する。まず `nix build <pkg> --dry-run` で自前ビルドになるか確認する
