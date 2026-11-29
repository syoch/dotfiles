# ネイティブ Windows VM (ssh win-vm, 192.168.122.2) の使いどころ

## TL;DR
ライセンス済み FL Studio 26.1.7 と自前ホスト (flhost.exe) の実行は VM で動く（Wine 版と同じ結果・相関 0.99998）。一方 FL の `/R` レンダラはセッション 0（非対話）ではタイムアウトして無音のまま動かない。対話セッション（schtasks /IT や RDP）が必要。

## 使えるもの

- **ライセンス済み FL Studio 26.1.7**: レジストリ `HKCU\SOFTWARE\Image-Line\Registrations` に license plate / webpass がある（登録済み）。ローカルの Wine 版 FL は**トライアル**だが、VM のは登録済み（Vital のライセンスとは別問題）。
- **自前ホスト (flhost.exe) の実行**: Wine 版と同じ結果（実測: 同じ MIDI・同じゲインで**相関 0.99998** / レベル比 1.0012）。

## 使えないもの

- **FL の /R レンダラはセッション 0 では動かない**: `FL64.exe /R /Ewav /O<dir> <flp>` は**タイムアウトして無音のまま**（ローカルで正常に描画できる p3.flp でも同じ → ファイルの問題ではない）。原因: 対話セッション（デスクトップ）が無いため FL の GUI/ダイアログが止まる。回避策: 対話セッションで起動するタスク（`schtasks /IT`）か、リモートデスクトップ経由。

## 手順メモ

- 転送は `scp`（ローカル 245 KB の FLP でも 3 秒）。
- PowerShell は引用符が問題になるので、スクリプトファイルを scp して `powershell -ExecutionPolicy Bypass -File ...` で実行する（引数に空白を含むパスを渡すなら `-EncodedCommand`）。
- 既存ファイル: `C:\flrev\flhost.exe`（古いビルド → 最新をコピーし直す）、`C:\flrev\ch1.bin`（Wrapper の状態）、`C:\flrev\v*.log` / `*.wav`（過去の自前ホスト実行ログ）。
