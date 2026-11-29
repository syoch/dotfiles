# Windows OpenSSH サーバへの ssh が遅い原因と対策

## TL;DR
Windows VM への `ssh` が 2〜3 秒かかる主因は **SSH ではなくログインシェル起動**。Windows OpenSSH は `HKLM\SOFTWARE\OpenSSH\DefaultShell` を**コマンド実行ごとに起動**するため、そこが `powershell.exe`（起動 0.7〜1.4 秒）だと丸ごと上乗せされる。`cmd.exe`（22〜48ms）に変えるだけで **1.8〜3.3 秒 → 0.6〜0.7 秒**。加えて PowerShell は **.NET のネイティブイメージが未生成**だと +600ms かかるので `ngen install` する。

## 計測で切り分けた内訳（実測値）
`ssh <win-vm> 'echo hi'` が約 2 秒かかっていたときの分解（`ssh -vvv` にミリ秒タイムスタンプを付けて測定）:
- `Connection established` まで **184ms**（LAN、RTT 0.8ms）
- 認証完了 **539ms**
- `exec request accepted` **856ms** ← SSH 自体はここで終わっている
- その後 **+1.0 秒**消費して終了（＝サーバ側でシェルが起動しコマンドを解釈するまで）

VM 内で実測:
| 起動対象 | 所要 |
|---|---|
| `cmd /c exit` | **22〜48 ms** |
| `powershell -NoProfile -Command exit` | **617〜1400 ms** |
| 参考: ローカル Linux への ssh | 81 ms |

## 対策（優先順）
1. **`DefaultShell` を `cmd.exe` に戻す**（最大効果・ほぼ無害）
   ```powershell
   Set-ItemProperty 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -Value 'C:\Windows\System32\cmd.exe' -Force
   ```
   sshd は子プロセス起動時にこの値を読むので**再起動不要**。副作用は「コマンド無しの `ssh` が cmd のプロンプトになる」だけ。PowerShell は明示的に `powershell -NoProfile -File ...` で呼ぶ
2. **PowerShell の .NET ネイティブイメージを生成**（`powershell.exe` 直接利用時に +600ms 改善）
   ```powershell
   C:\Windows\Microsoft.NET\Framework64\v4.0.30319\ngen.exe install "System.Management.Automation, Version=3.0.0.0, Culture=neutral, PublicKeyToken=31bf3856ad364e35" /nologo
   ```
   実行前は `ngen display <asm>` が `Error: The specified assembly is not installed.` を返す（＝未適用）。**実測 1400ms → 617ms**
3. **Defender のプロセス除外**（控えめ）
   - 起動のみの比較では**差は誤差（9ms）**。「300ms」と見えたのは ngen 未適用の JIT コストと混ざっていたため
   - **スクリプト実行＋ファイル I/O をする実務では 43ms の改善**（交互 A/B で確認）
   - `Add-MpPreference -ExclusionProcess 'powershell.exe','pwsh.exe'`。RealTime は ON のままでよい

## 副次的な知見
- **1 回の ssh で複数コマンドをまとめると大幅に得**: 3 コマンドを 1 セッション 723ms vs 3 セッション 2232ms（**約3倍**）。`scp` でスクリプトを送って 1 回の ssh で `-File` 実行する方式は最適形
- **Windows PowerShell 5.1 は Windows 同梱の固定コンポーネント**（別途インストーラは無い）。バージョンは OS ビルドに追随する
- **PowerShell 7 (`pwsh`) は別物**（.NET Core ベース）。5.1 を置き換えず並存する。winget の `Microsoft.PowerShell` で最新安定版が入る

## 落とし穴（実測）
- **A/B 計測は必ず交互に行う**。連続でまとめて測ると JIT/キャッシュの暖まり具合で誤差が支配的になり、存在しない 300ms の差を「発見」してしまう（実際にやらかした）
- 測定用 `.ps1` は **ASCII のみ**で書く。日本語を書くと scp 後の `powershell -File` で ANSI として読まれてパースエラーになる
- VM 停止→起動直後は **Tailscale が数十秒未接続**。`ssh win-vm` は失敗しうるので確認は `192.168.122.2`(virbr0) で行う
