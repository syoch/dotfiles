# Windows 11 の Start メニュー検索を軽くする

## TL;DR
Start メニュー検索の実体は **`SearchHost.exe`（`MicrosoftWindows.Client.CBS` 内）**で、WebView2 を使って Web/Bing/ハイライトを描画するため **150〜160MB 常駐**する。`WSearch`（索引サービス）を止めても消えない別物。正規の無効化手段は **ADMX ポリシー `Search\DisableSearch`（Machine クラス）** で、これを 1 にすると Search UI ごと無効化され **`SearchHost.exe` が起動しなくなる**（実測 158MB → 0MB、再起動後も持続）。トレードオフは「Start メニューの検索ボックスと Win+S が使えなくなる」こと（Start メニュー本体とアプリ一覧は無事）。

## 2 段階の選択肢
- **軽め（Web だけ消す）**: `DisableSearchBoxSuggestions=1`（HKCU\Software\Policies\Microsoft\Windows\Explorer）、`AllowCortana=0` / `ConnectedSearchUseWeb=0` / `DisableWebSearch=1`（HKLM\SOFTWARE\Policies\Microsoft\Windows\Windows Search）、`Microsoft.BingSearch` を削除。ローカルのアプリ/ファイル検索は残る
- **強め（検索ごと消す）**: 上に加えて `DisableSearch=1`（同 Windows Search キー、Machine クラス）。`SearchHost.exe` が起動しなくなる。ヘッドレスのテスト VM はこれでよい
- `DisableSearch` の正体は ADMX `C:\Windows\PolicyDefinitions\Search.admx` に定義があり、`SOFTWARE\Policies\Microsoft\Windows\Windows Search` の `DisableSearch`（class=Machine）。PolicyManager は `Search\DisableSearch` として同じ値を指す

## 実測（Windows 11 Pro 22631）
| 項目 | 前 | 後 |
|---|---|---|
| `SearchHost.exe` | 158 MB | **0 MB（起動しない）** |
| `StartMenuExperienceHost.exe` | 100 MB | 100 MB（Start 本体は残る） |
| `TextInputHost` / `ctfmon` | 73 / 42 MB | 変わらず |
| search stack 合計 | 374 MB | 203 MB（＝SearchHost 分が消えた） |

- `msedgewebview2.exe` は SearchHost 経由でしか出ていなかったので、Search を切れば道連れで消える
- `C:\Program Files (x86)\Microsoft\EdgeWebView\Application` は 878MB あるが、**Search 以外（WinDbg 等）も使うので消さない**
- 索引サービス `WSearch` を止めても `SearchHost` は消えない（別レイヤー）

## 落とし穴（実測）
- **`Get-ScheduledTask` が一時的に 0 件を返す**のと同じく、測定タイミングに注意。再起動直後は**対話セッションが無い**ので `LogonUI` だけになり、Search 系プロセスは定義上すべて 0MB になる（「消えた」と誤読しない）。比較は同一セッションで行う
- 検索を完全に無効化すると **Win+S と電卓の代替（検索で計算）も使えなくなる**
- Win11Debloat のドキュメントは「デブロート後の検索破損が最も多い報告」と述べている。これは Appx 削除系の tweak の話で、**`DisableSearch` ポリシー自体は Microsoft の正規ポリシー**なので原因になりにくい
- 元に戻すのは簡単: `DisableSearch` の値を削除（または 0）にして `explorer.exe` を再起動

## 判断基準
- GUI を使う VM → 軽め（Web だけ消す）
- ヘッドレス/検証用 VM → 強め（`DisableSearch=1`）。Start メニューでアプリを探す操作は失うが、SSH/自動化には無関係
- 変更前にスナップショット（`knowledge/win-vm-config` の外部ディスクオンリー方式）
