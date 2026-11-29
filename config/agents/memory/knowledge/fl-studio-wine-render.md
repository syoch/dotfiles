# FL Studio を Linux/Wine で動かしてコマンドラインレンダリングする

## TL;DR
FL Studio 26.1.4 以降は素の Wine では起動しない（Wine crypt32 の PKCS#7 バグ）。WineHQ MR !11824 を当てた Wine で動く。レンダリングは `FL64.exe /R /Ewav /O<出力先> <project.flp>`。ヘッドレスではモーダルダイアログ除去・プラグインDB/参照パスの整備・**音声ドライバ無効化**が必須で、失敗時は前回出力 WAV を「成功」と誤読しないよう MD5 とタイムスタンプを確認する。

## 1. FL Studio 26.1.4 以降は素の Wine では起動しない (Wine 側のバグ)

起動時に "The validity of the program could not be verified. Please reinstall it and try again."
で停止する。原因は WineHQ Bug 60231 / 60273:

- Wine の `crypt32` は PKCS#7 の authenticatedAttributes を **検証時にも DER 順にソートし直してから
  ハッシュ**する (`CRYPT_DEREncodeItemsAsSet` の qsort)。
- Image-Line は 26.1.4 でコード署名証明書を更新し、属性の並びが DER 順でなくなったため、
  正しい署名が `TRUST_E_CERT_SIGNATURE (0x80096004)` で拒否される。
- 26.1.3.5570 以前は属性が DER 順だったので動く。

**回避策 (推奨): WineHQ MR !11824 を当てた Wine をビルドする**
`https://gitlab.winehq.org/wine/wine/-/merge_requests/11824.diff` を nixpkgs の wine に当てるだけ:

```nix
pkgs.wine64Packages.stable.overrideAttrs (old: {
  patches = (old.patches or []) ++ [ ./mr11824.diff ];
})
```
パッチは `dlls/crypt32/{crypt32_private.h,encode.c,msg.c}` の 3 ファイルのみ。
検証をスキップせず、保存順のままハッシュする正しい修正。
wine-11.0 のソースにそのまま当たる (確認済み)。ビルドは 12 コアで 30 分程度。

**効かなかった回避策 (実測)**
- スタブ `wintrust.dll` (WinVerifyTrust が 0 を返す) を system32 に置き
  `WINEDLLOVERRIDES="wintrust=n"` → **効かない**。FL64.exe は WinVerifyTrust だけでなく
  crypt32 の `CryptQueryObject`/`CryptMsgGetParam`/`CertFindCertificateInStore` を
  自前で使って署名を検証しているため。
- Windows の `crypt32.dll` / `wintrust.dll` をコピー → 効かない (既知)。

## 2. コマンドラインでのレンダリング

```
FL64.exe /R /Ewav /O<出力先> <project.flp>
```
- `/R` は「**プロジェクト内で現在選択されているプレイリスト (アレンジメント)**」を書き出す。
- 書き出し設定 (bit 深度 / HQ for all plugins など) はレジストリの
  `HKCU\Software\Image-Line\FL Studio 26\General\Render (master)` と `WAVRenderForm` から読む。
  Windows 側の値を移植するとユーザー設定どおりの品質で書き出せる。
- 所要時間は 1 曲 40 秒程度 (197 MB プロジェクトの読込 ~30 s が支配的)。
  長いタイムアウトは不要。タイムアウトしたら**モーダルダイアログで止まっている**のを疑う。

## 3. 全プレイリストを書き出す

`/R` は現在のプレイリストしか書き出さないので、プレイリストごとに
**`ArrangementsID.Current` (イベント ID 100, u16) を書き換えたコピー**を作って `/R` に渡す。

FLP のイベントは `22` バイト目から始まる単純なストリーム:
```
id = u8
if id < 64: 1 byte / < 128: 2 bytes / < 192: 4 bytes / else: varint長 + データ
```

## 4. ヘッドレス実行の落とし穴

- **モーダルダイアログがレンダリングを完全に止める。** Patcher 警告・MIDI デバイス
  エラー・"Problems loading the project" など。`xdotool` で OK を押し続けるヘルパを
  常駐させること。
- Xvfb には WM がいないので `xdotool windowactivate` (要 `_NET_ACTIVE_WINDOW`) は失敗する。
  `windowfocus` (XSetInputFocus) か、単に `key Return` (ダイアログはフォーカスを持つ) を使う。
- MIDI デバイスが無いと "MIDI input device is already allocated" が繰り返し出る。
  `HKCU\...\FL Studio 26\Devices\MIDI input` と `MIDI output` のキーを**削除**すれば止まる
  (`Enable MIDI input=0` を REG_SZ で入れるだけでは効かなかった)。
- FL Studio の **ユーザーデータフォルダ**は `HKCU\Software\Image-Line\Shared\Paths` の
  **"Shared data"** の値。NTFS が root 所有で書けない場合は、prefix 内の書き込み可能な
  パス (例 `C:\FLUserData`) に変更し、`Projects` だけ実データへシンボリックリンクする。
- FL は起動時にユーザーデータフォルダ内の `Presets/Plugin database` を参照する。
  実データをコピーしておくとプラグイン認識が改善する。

## 5. FLP フォーマット (FL 26)

- プレイリスト要素 (`ArrangementID.Playlist`, id 233) は **FL 26 では 1 要素 88 バイト**
  (FL 25 までは 32 か 60)。先頭 32 バイトは FL 21 までと同じ配置:
  `position u32 / pattern_base u16(20480) / item_index u16 / length u32 /
   track_rvidx u16(499-track) / group u16 / u1 u16 / item_flags u16 / u2 4B /
   start_offset f32 / end_offset f32`。
- `item_index >= pattern_base` ならパターンクリップ (パターン番号 = item_index - 20480)、
  そうでなければチャンネル (オーディオ) クリップ (チャンネル IID = item_index)。
- プレイリスト要素の `length` を 0 にしても**クリップは止まらない**。
  無効化したい場合は `item_index` を存在しないチャンネル番号にする
  (ただし FL が "Invalid data / invalid playlist clips" の確認ダイアログを出す)。
- パターンのノート (id 224) は 1 ノート 24 バイト:
  `position u32 / flags u16 / rack_channel u16 / length u32 / key u16 / group u16 / ...`。
  どのパターンがどのチャンネルを鳴らすかはここから分かる。

## 6. 検証のコツ

- FL の「Problems loading the project」ダイアログのプラグイン一覧は **Wine 上では空に描画され**、
  読めない。FL の Debug タブも空。→ 個別に検証する。
- 特定チャンネルが鳴っているか確認するには、そのパターンだけを残したコピーを
  レンダリングして RMS を見る。ミックスとの相関 (`corr`) も有効。

## 7. `%FLStudioUserData%` の正体とプラグインDB

FL の `%FLStudioUserData%` は、レジストリ `Shared\Paths` の **"Shared data" の値そのものではない**。

```
%FLStudioUserData%  ==  <Shared data>\FL Studio
```

実例: `Shared data = D:\DTM\FL Studio\` のとき
`%FLStudioUserData% = D:\DTM\FL Studio\FL Studio`。
FL が起動時に作ろうとする「ユーザーデータフォルダ」は `Shared data` の側だが、
プラグインDB・プリセット・言語ファイルは `<Shared data>\FL Studio\...` を見る。

```
<Shared data>\FL Studio\
    Presets\Plugin database\...     ← プラグイン認識に必須
    Presets\...
    Projects\...
    Settings\...
```

これを 1 階層浅い `<Shared data>\Presets\Plugin database` に置くと
**FL がプラグインを認識できず、レンダリング結果 (特に末尾の長さ) が変わる**。
実測: 誤配置だと 13.24 s、正配置だと 14.48 s (小節末まで正しく描画される)。
FL は起動時に自分で空の `Presets/Plugin database` を作るので、
そこへユーザー環境の実データをマージすること。

## 8. エラー/警告の読み方 (WINEDEBUG)

`WINEDEBUG=-all` は `err:` も消してしまうので、検証時は
`WINEDEBUG=err+all,warn+all` を使う。ログ行は `0024:warn:channel:...` の形なので
`grep -c ':err:'` のように**先頭のスレッド ID を考慮して**検索する
(`^err:` では 0 件に見えてしまう)。

FL Studio 26.1.7 + Wine 11 の実測 (正常にレンダリングできた状態):

- `err:` 2 件
  - `err:seh:user_callback_handler ignoring exception c0000005`
    … ch7 の 194 MB Patcher のアクセス違反。FL が SEH で捕捉して続行し、
    「The Patcher plugin crashed while loading its settings.」のダイアログになる。
    **捕捉済みでレンダリングは正常完了する。**
  - `err:sync:RtlpWaitForCriticalSection … retrying (60 sec)` … MIDI スレッドの待ち。
- `warn:` は約 8500 件あるがほぼ無害:
  - `dwmapi:get_display_frequency` (Xvfb に実ディスプレイが無い)
  - `font:unix_face_create unable to parse font` / `Arial.ttf not found`
    … **Wine にフォントが無い**。ダイアログが豆腐 (□) になる原因。
    `/mnt/windows/Windows/Fonts` から prefix の `drive_c/windows/Fonts` に
    コピーすれば解消。
  - `file:... not found (c0000034/c000003a)` … FL が複数パスを順に探す正常動作
  - `module:LdrGetProcedureAddress ... not found` … WebView2 等の任意 API

## 9. レンダリング長の非決定性と MD5 安定確認

プラグインDBを直す前後でレンダリング長が変わった (13.24 s → 14.48 s)。
直後は 14.409 s / 14.477 s と 2 回で微妙に違い、その後は安定して
MD5 一致するようになった (FL が初回にプラグインDBを更新するためと思われる)。
**プラグインDBを整えた後、同じ条件で 2 回レンダリングして MD5 が一致することを
確認してから成果物にすること。**

## 10. プロジェクトが参照する VST3 の配置

`.flp` はプラグインを**フルパスで**記憶している。VST3/CLAP はほぼ必ず
`C:\Program Files\Common Files\VST3\...` / `C:\Program Files\Common Files\CLAP\...`
なので、実体が `D:\...` にあってもこのパスにシンボリックリンクを張らないと
FL は「Missing」と判定する。

```
ln -sfn <実体> "$WINEPREFIX/drive_c/Program Files/Common Files/VST3/<名前>.vst3"
```

**欠落プラグインは Patcher のクラッシュ原因にもなる。**
実例: ch7 の Patcher 内に OTT (Xfer) があり、これが無いと
`The Patcher plugin crashed while loading its settings.` が出て
Wine ログに `err:seh:... exception c0000005` (アクセス違反) が記録された。
リンク後はクラッシュもアクセス違反も消えた。
**Patcher のクラッシュが出たら、まず中に入っているプラグインの欠落を疑う。**

プラグインが参照しているパスの一覧は、FLP の plugin-data イベント (id 213) を
正規表現 `[A-Za-z]:\\[^\x00]{2,180}?\.(vst3|dll|clap)` で走査すれば取れる。
`D:\` を `/mnt/usbssd` に読み替えて `os.path.exists` すれば実在チェックできる。

## 11. Kilohearts は HeartCore が必要

kHs 系プラグインは共通モジュールを要求する:

> Could not load HeartCore, which is required by all Kilohearts plugins.

Windows 側の `C:\ProgramData\Kilohearts\` (HeartCore.core_64, licenses/, presets/ など)
を prefix の `drive_c/ProgramData/Kilohearts/` にリンクすれば解決する。
このダイアログのタイトルは **"Load Error"** なので、自動 OK のパターンに
入れておかないとレンダリングが止まる。

## 12. 参照パスを直すとレンダリング結果が変わる

プラグインを揃えた結果:

| | 揃える前 | 揃えた後 |
|---|---|---|
| FL の警告 | 7 plugin(s) missing + Patcher クラッシュ | なし |
| Wine のアクセス違反 | 1 件 | 0 件 |
| レンダリング長 | 14.48 s | 26.05 s (Raum のリバーブテールを含む) |

**「プラグインが読めていない」状態のレンダリングは短く/薄くなる。**
警告ダイアログが出ていないか必ず確認すること。

## 13. 音声ドライバ初期化でハングする

**症状**: `/R` レンダーが 302 s でタイムアウトし、WAV が出ない。FL の起動ログ
(`<prefix>/drive_c/FLUserData/FL Studio/Support/Logs/Startup/Startup *.log`) が
`Initialize audio outputs` で **30 秒以上止まる**。Wine 側は
`err:dsound:DSOUND_ReopenDevice Initialize failed: 8889000f` を出し続ける。

**原因**: Wine の音声ドライバ (winealsa.drv) がホストの ALSA/PipeWire デバイスを
初期化できず、FL の音声出力初期化がブロックする。画面には Welcome / Settings /
Tests ダイアログが出たままで、dismisser では解決しない。

**回避 (headless レンダーでは必須)**: 音声ドライバを無効化する。

```bash
source bin/flp-env.sh
"$WINE_BIN/wine" reg add 'HKCU\Software\Wine\Drivers' /v Audio /t REG_SZ /d '' /f
```

これで起動ログの `Initialize audio outputs` が即通過し、同じ FLP が 302 s タイムアウト
→ 11〜26 s で正常レンダーになる (実測)。レンダーはオフラインなので音声デバイス不要。

**検証の落とし穴 (同時に実測)**: レンダーが失敗しても**前回の出力 WAV が残っている**と、
呼び出し側のハーネスがそれを読んで「成功」に見えることがある。実際に 4 つの別名 WAV が
同一 md5 だった事例あり。**出力の md5 とタイムスタンプを必ず確認**し、レンダー前に
出力ファイルを消すこと。`renderq` のログ (`exit=`/`dur=`) も併読する。
