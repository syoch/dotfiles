# Windows 11 VM から MS コンポーネントを削るときの判断基準

## TL;DR
Windows 11 の「無効化できる MS コンポーネント」は 4 系統（scheduled task / Appx / Feature-on-Demand ケーパビリティ / サービス）。実測で効くのは **タスク無効化（246 個有効 → 28 個削除）と Appx（数百 MB）** で、**FOD ケーパビリティは危険**。特に **`Microsoft.Windows.Ethernet.Client.*` / `Microsoft.Windows.Wifi.Client.*` は NIC ドライバそのもの**で、消すとネットワークが落ちて再起動後も復帰しない（実測: e1000e の VM で `Ethernet.Client.Intel.E1i68x64` を削除 → `No route to host` の永久断）。

## やってよいもの（実測で安全）
- **診断/テレメトリ系 scheduled task**: Feedback Siuf / CEIP (Consolidator, UsbCeip) / Application Experience (MareBackup, PcaPatchDbTask, ProgramDataUpdater, SdbinstMergeDbTask, StartupAppTask) / DiskFootprint (Diagnostics, StorageSense) / MemoryDiagnostic / Power Efficiency Diagnostics / Diagnosis (Scheduled, RecommendedTroubleshootingScanner) / Maintenance (WinSAT) / Sysmain 残骸 / Maps / XblGameSave / FamilySafety / RemoteAssistance / Work Folders / WER QueueReporting / CloudExperienceHost。可逆（`Enabled=$true` で戻る）
- **ポリシー**（レジストリ、可逆）: `AllowTelemetry=0`, `DisablePCA=1`, `DisableInventory=1`, `AITEnable=0`, `DisableUAR=1`, `DisableWindowsConsumerFeatures=1`, `DisableCloudOptimizedContent=1`, `AllowCortana=0`, `DisableWebSearch=1`, `DisabledByGroupPolicy`（広告 ID）
- **デスクトップ専用 Appx**: Photos / ScreenSketch / WinDbg / Paint / WebExperience(Widgets) / CrossDevice(Phone Link) / Camera。共有フレームワーク（`WindowsAppRuntime.*`, `UI.Xaml.*`, `WindowsStore`）は残す（他アプリが依存）
- **テキスト処理系 FOD**: `Media.WindowsMediaPlayer`, `MathRecognizer`, `WordPad`, `PowerShell.ISE`, `Notepad`, `Wallpapers.Extended`, `StepsRecorder`, `Hello.Face`（いずれも再インストール可）
- **`WerSvc` は無効化しない**（Atlas-OS も「WER はクラッシュ/ハング/カーネルフォールトの基盤」として非推奨）。Manual のまま維持。テレメトリ目的なら `Windows Error Reporting\QueueReporting` タスクだけ止める

## やってはいけないもの
- **`Microsoft.Windows.Ethernet.Client.*` / `Microsoft.Windows.Wifi.Client.*` の FOD 削除**（最重要）。NIC のドライバ本体。削除すると `UninstallPending` → 再起動 → ネットワーク恒久断（`No route to host`）。e1000e なら `Ethernet.Client.Intel.E1i68x64` が該当。復旧はスナップショット revert しかない
- `OpenSSH.Server/Client`（SSH 接続が死ぬ）、`WMIC`、`OneCoreUAP.OneSync`（小さい）
- `Defrag\ScheduledDefrag` / `WindowsUpdate\Scheduled Start` / `Windows Defender\*` / `TPM\Tpm-Maintenance`（正規タスク）
- 言語パック・フォント（UI が崩れる）

## 落とし穴（実測）
- **`Get-ScheduledTask` が一時的に 0 件を返す**（WMI/CIM 側の不調。`schtasks /query` は 419 件、COM も読める）。**タスク操作は `Schedule.Service` COM を使う**と安定:
  ```powershell
  $svc = New-Object -ComObject Schedule.Service; $svc.Connect()
  $svc.GetFolder('\Microsoft\Windows\Feedback\Siuf').GetTask('DmClient').Enabled = $false
  ```
- **`Remove-WindowsCapability` は即時に `NotPresent` にならず `UninstallPending`** になる。反映には**再起動が必須**
- **PowerShell スクリプトに非 ASCII を書かない**。`$_:` や日本語コメントが scp + `-File` で文字化けしてパースエラー（`UnexpectedToken ')'`）になる。`${i}` のようにブレースで囲む
- Appx のサイズは**共有フレームワーク経由で水増し**される（InstallLocation が重複/ハードリンク）。単一ディレクトリを測っても他の共有分は残る

## 復旧手順
- 外部ディスクオンリーのスナップショットがあれば `virsh snapshot-revert <vm> <name>` で戻せる（VM 停止中に実行）
- ネットワークを消した場合、リモートからは直せない。**必ず変更前にスナップショットを取る**
