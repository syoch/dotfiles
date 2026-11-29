# Windows を日本語から英語環境にする（文字化けの切り分け付き）

## TL;DR
「文字化けするか」は**何を変えるかで決まる**。UI 表示言語を en-US にするだけなら文字化けしない。**システムロケール（ACP）を 932→1252 に変えると CP932 で書かれたテキストだけが化ける**。レジストリ REG_SZ・NTFS ファイル名・FL の `.flp`/`.fst` は UTF-16 保存なので ACP 変更の影響を受けない。日本語 IME / 手書き / OCR / 音声 / TTS / JP フォントはケーパビリティとして削除でき、`Language.Basic~~~ja-JP` だけは「OS の基底言語」なので削除不可。

## 文字化けの分岐（実測）
| 対象 | 保存形式 | ACP 932→1252 の影響 |
|---|---|---|
| レジストリ REG_SZ/EXPAND_SZ | UTF-16（ハイブ内） | 無し |
| NTFS ファイル名 | UTF-16 | 無し |
| `.flp` / `.fst`（FL のプロジェクト・プリセット） | **UTF-16LE** | 無し |
| CP932 で書かれたテキスト（自前ツールのログ等） | CP932 | **化ける** |

- 実測: `ACP=932` 時に書かれた `flhost.log` 等は 1252 環境で化ける。ただし flrev のログは**再生成可能なトレース**で、実データ（FLP）は UTF-16 なので無傷
- **ACP を変える前に CP932 テキストを UTF-8 に変換して退避**する（`Encoding.GetEncoding(932)` で読んで `UTF8Encoding(false)` で書く）

## 手順（実測済み・Windows 11 Pro 22631）
1. **en-US 言語パックを入れる**: `Install-Language -Language en-US`（ネット必須、232MB、数分。`TiWorker` が動く）
2. **UI 言語**: `Set-WinUserLanguageList (New-WinUserLanguageList en-US) -Force`、`Set-WinUILanguageOverride -Language en-US`
3. **システムロケール（ACP）**: `Set-WinSystemLocale -SystemLocale en-US` → **再起動で ACP 1252 / OEMCP 437 / Default UI 0409**
4. **日本語ペイロード削除**: `Language.Handwriting/OCR/Speech/TextToSpeech~~~ja-JP`、`Language.Fonts.Jpan`、`LanguageExperiencePackja-JP`(appx) を削除 → すべて NotPresent になる
5. **タッチ/ペン**: `TabletInputService` は SKU によって**存在しない**（この VM には無かった）。`HKCU\...\Explorer\Advanced` + `HKCU\SOFTWARE\Microsoft\TabletTip\1.7` のポリシーでタッチキーボード自動起動を止める。`HKCU\SOFTWARE\Microsoft\Input\TIPC\Enabled=0` でテキスト予測 off

## 削除できないもの / 注意
- **`Language.Basic~~~ja-JP` は削除不可**（`Remove-WindowsCapability` が `Permanent package cannot be uninstalled`）。`HKLM\SYSTEM\...\Nls\Language\InstallLanguage` が `0411` のため。`Default` は 0409 に変わるので UI は英語になる
- **ディスクは増える方向に動く**: en-US パック追加で WinSxS が膨らむ。日本語ペイロード削除より追加分が大きい（実測 52.9 → 48.2 GB）
- `C:\Windows\System32\IME\IMEJP` 等は**組み込みコンポーネント**で DISM ケーパビリティでは消せない（13MB）
- JP フォント（msgothic/yugoth 等 62MB）は WinSxS 所有。消すと CJK のフォールバック描画が壊れるので残した

## 落とし穴（実測）
- **`ssh win-vm` は起動直後に Tailscale が未接続で数十秒タイムアウトする**。英語化とは無関係。待てば Tailscale IP（<tailscale-ip>）が復帰する。急ぐなら `192.168.122.2`（virbr0）を使う
- **BOM なし UTF-8 の `.ps1` を scp して `powershell -File` で動かすと、PS 5.1 が ANSI として読んで日本語が化けてパースエラー**になる。英語化しても直らない（CP1252 として読まれるだけ）。**スクリプトは ASCII のみで書く**か、UTF-8 BOM を付ける
- サービス名も SKU で異なる（`TabletInputService` が無い等）。`Get-Service` で存在確認してから触る

## 判断基準
- GUI を使う VM → UI 英語化 + 入力削除。ACP はそのままでもよい
- 完全英語環境が要る → ACP も 1252。ただし CP932 を書くレガシーアプリ/自作ツールのログが化けるので、事前に UTF-8 退避
- 変更前にスナップショット（`knowledge/win-vm-config` の外部ディスクオンリー方式）
