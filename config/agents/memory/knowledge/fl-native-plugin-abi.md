# FL Studio ネイティブプラグイン ABI の実測 (flbridge 実験)

FL Studio を**使わずに**レンダリングする試みの副産物として、FL ネイティブ
プラグインの ABI と ホスト⇔プラグイン プロトコルを実測した記録。

## 実験方法 (成功した)

1. **SDK は非公式に入手可能**: `github.com/Barsay/FL-Studio-SDK-CMake-Template` に
   `SDK/fp_plugclass.h` (63KB), `fp_def.h`, `fp_cplug.h` と HTML ドキュメント一式がある。
   公式配布は終了している (フォーラムの配布スレッドが "no longer available")。
2. **自作 DLL を FL に読ませる方法**: FL はネイティブプラグインを
   `%FLPath%\Plugins\Fruity\Effects\<名前>\<名前>_x64.dll` で解決する
   (プラグインDBの `Installed/.Plugins.ini` と `Installed/**/*.nfo` に
   この `%FLPath%` 形式のパスが書かれている。`.fst` にはパスは無い)。
   したがって **prefix 内にインストールの symlink シャドウツリーを作り、
   インストールパスをそこに向けて、1 プラグインフォルダだけ差し替える**と
   FL が自作 DLL をロードする。
3. **依存 DLL の罠**: mingw-w64 gcc 15 は既定で `libmcfgthread-2.dll` に動的リンクする。
   `LoadLibrary` はプラグイン自身のディレクトリを依存解決に使わないため **err=126** で
   失敗する。`-static -L<...>/mcfgthread/lib` で静的リンクすれば
   KERNEL32/msvcrt/ntdll だけになり自己完結する。
4. `CreatePlugInstance` の呼び出し元は **FLEngine_x64.dll** と **Patcher_x64.dll** の両方。
   Patcher は自分の中の子プラグインをホストするため、**Patcher 自身が
   TFruityPlugHost を実装している**。

## 実測できた ABI

- `extern "C" TFruityPlug * _stdcall CreatePlugInstance(TFruityPlugHost *Host, int Tag)`
- `sizeof(TFruityPlugHost) = 256` (SDK ヘッダと一致)。データメンバは
  `HostVersion, Flags, AppHandle, WaveTables[10], TempBuffers[4], Reserved[30]`。
  `WaveTables[]` は 0x10000 バイト間隔の連続バッファ (16384 float) で、
  SDK の記述どおり。**ホストオブジェクトの中身はプラグインから丸見え**。
- **ホスト vtable は 2 種類**:
  - `FLEngine_x64.dll` 実装 … 245 スロット
  - `Patcher_x64.dll` 実装 … 122 スロット (Patcher が子をホストするとき)
- 実プラグイン (Fruity Parametric EQ 2) の vtable: スロット 8〜19 が
  **すべて同一アドレス** (`+0xa190`) を指す → `TCPPFruityPlug` の既定実装。
  スロット 20 以降にも実装があり、**旧 SDK の TFruityPlug (20 メソッド) より
  長い vtable を持つ** (FL 26 でメソッドが追加されている)。
- `HostVersion` フィールドは Patcher のホストでは `0x018cbe6f` で、
  SDK の想定する BCD 形式ではなかった (要再確認)。

## 実測できた プロトコル (FL → プラグイン)

Kick Design (4.37 秒) を 1 回レンダリングしただけで 24,392 行。

呼び出し回数: `Dispatcher` 1466 / `ProcessParam` 576 / `Eff_Render` 369 /
`ProcessEvent` 18 / `SaveRestoreState` 9。`CreatePlugInstance` は 9 回。

Dispatcher の ID (SDK の `FPD_*` に対応付けられた):

| id | 名前 | 回数 |
|---|---|---|
| 47 | FPD_IsInDebugMode | 588 |
| 26 | FPD_GetParamInfo | 288 |
| 13 | FPD_SongPosChanged | 130 |
| 11 | FPD_SetEnabled | 70 |
| 30 | FPD_SetIOLatency | 57 |
| 41 | FPD_ContextInfoChanged | 50 |
| 2 | FPD_Flush | 48 |
| 1 | FPD_ProcessMode | 31 |
| 3 | FPD_SetBlockSize | 28 |
| 12 | FPD_SetPlaying | 27 |
| 32 | FPD_PreferredNumIO | 24 |
| 40 | FPD_PluginLoaded | 9 |
| 20 | FPD_SetSamplesPerTick | 15 |
| 4 | FPD_SetSampleRate | 9 |
| 14 | FPD_SetTimeSig | 9 |
| 17 | FPD_SetNumSends | 9 |
| 50 | FPD_UseIncreasedMIDIResolution | 9 |
| 21 | FPD_SetIdleTime | 9 |
| 27 | FPD_ProjLoaded | 5 |
| 36 | FPD_StealKBFocus | 5 |
| 25 | FPD_RoutingChanged | 4 |
| **31, 55, 62** | **旧 SDK に無い (FL 26 で追加)** | 18/10/9 |

`ProcessParam` は index 0〜15 が各 16 回 (パラメータを一通り設定/取得)。

## 次の一手 (未実施)

- **ホスト側もプロキシする**: プラグインに渡す `TFruityPlugHost*` を自作の
  ラッパにすり替えれば、プラグインが**ホストに何を要求するか**
  (`LoadSample` / `OnParamChanged` / `Dispatcher` など) も記録できる。
- 旧 SDK に無い Dispatcher ID 31/55/62 の意味を、引数パターンから推定する。
- `HostVersion` のデコード方式を確定する。

## 13. 追記: ホスト側プロキシ (プラグイン → ホストの解析) に成功

`TFruityPlugHost*` を自作のプロキシに差し替えて実プラグインに渡すことで、
**プラグインがホストに何を要求するか**を記録できる。

### 実装

- プロキシは `TFruityPlugHost` と**同じ 256 バイトのレイアウト**の構造体。
  vptr を自前のサンクテーブルに差し替える (データメンバは実ホストからコピー)。
- サンクは **512 個をアセンブリで生成** (`hostthunks.S`)。各サンクは
  rcx/rdx/r8/r9 と xmm0-3 を退避 → ログ → **復元** → rcx を実ホストに差し替え →
  `real_vtable[slot]` へ tail jump。呼び出し元のスタック引数には触らない。
- ホスト vtable は `FLEngine_x64.dll` 実装が **245 スロット**、
  `Patcher_x64.dll` 実装が **122 スロット** (旧 SDK は 45 メソッドしか無い)。

### 実装中に踏んだ罠 (重要)

1. **XMM レジスタを復元しないと実プラグインの生成に失敗する。**
   float 引数を取るホストメソッド (`ComputeLRVol` など) が壊れる。
   → サンクは退避した xmm0-3 を tail jump の前に必ず復元すること。
2. **プロキシはインスタンスごとに作る。** グローバルで 1 個共有すると、
   9 個のインスタンスのホスト呼び出しが別インスタンスのホストへ転送され、
   Patcher がクラッシュする ("The Patcher plugin crashed while loading its settings.")。
   サンクは `rcx` (= プロキシポインタ) から実ホストを引く side table を使う。
3. ホスト呼び出しはレンダリング中に大量に来るので、
   スロットごとに「最初の 3 回 + 200 回ごと」に間引く。

### 実測できた プラグイン → ホスト のプロトコル

`Fruity Parametric EQ 2` ×9 インスタンス、Kick Design (4.37 秒) 1 回で:

| スロット | メソッド | 備考 |
|---|---|---|
| 0 | `Dispatcher` | ID は `FHD_*`。実測: 13=`FHD_WantIdle`, 86=`FHD_GetTranslationMoFile`, **71=旧 SDK に無い** |
| 32 / 33 | `LockPlugin` / `UnlockPlugin` | プラグインが自分の処理中にホストをロックする |

- ホストオブジェクトは FLEngine と Patcher の 2 種類が渡される
  (Patcher が子プラグインをホストする場合は Patcher 実装)。
- **注意: ログの引数は `%p` で出力しているため 16 進**。
  10 進に直してから SDK の定数と突き合わせること。
- ホストプロキシを入れると、レンダリング完了後に FL が終了しないことがあった
  (シャットダウン経路の `DestroyObject` 転送まわりと思われる、未解決)。

## 14. 追記: ログ計器の整備と未知 ID の解決 (2026-10-19)

### 計器 (flbridge v2)

- **全行にタイムスタンプ** `[+10347 ms]`
- **ID を 10 進 + 16 進 + 名前で併記** (`ID=71/0x47=FHD_GetPathManager`)。
  `gen_ids.py` が SDK ヘッダから `FPD_*` / `FHD_*` の名前表 (`ids.h`) を生成する。
- **スタック引数 (第 5 引数以降) を取得**。サンクで `subq $0x48,%rsp` 後に
  `0x50(%rsp)` 以降を 4 スロット保存する。`Dispatcher(Sender,ID,Index,Value)` の
  `Value` は第 5 引数なのでこれが無いと取れない。
- **終了時にスロット別 / Dispatcher ID 別の総数ヒストグラム**をダンプ
  (間引きログとは別に全体像が取れる)。`DLL_PROCESS_DETACH` で出力。
- **ポインタ引数の中身を安全にダンプ**。mingw-w64 には MSVC の `__try/__except` が
  無いので `VirtualQuery` で committed/readable を確認してから `memcpy` する。
- **サンクの安全弁**: ホストの解決に失敗したら NULL ジャンプせず `xor eax,eax; ret`。

### 見つけたバグ (いずれも実害あり)

- **XMM レジスタの復元漏れ** … float 引数を取るホストメソッドが壊れ、実プラグインの
  生成に失敗する。
- **プロキシのグローバル共有** … 9 インスタンスが 1 個のプロキシを共有し、別インスタンスの
  ホストへ転送されて Patcher がクラッシュ。`rcx`(プロキシポインタ) から side table で
  実ホストを引く方式に修正。
- **`g_real` の未修正参照** … 一部のメソッドがグローバル `g_real` を参照しており、
  **別インスタンスの実プラグインを呼んでいた**。これが「レンダリング後に FL が終了しない」
  の原因だった可能性が高い (修正後は 10 秒以内に正常終了することを確認)。

### 未知 ID の解決

- **`FHD_GetPathManager = 71`** … プラグインがホストの `IPathManager` を取得する
  (`fp_pathmanager.h` 参照)。「SDK に無い」と判断したのは抽出漏れだった。
- **FL → プラグイン側で本当に未知なのは 31 / 55 / 57 / 62** (旧 SDK の `FPD_*` は最大 52、
  31 は欠番):
  - **31**: `Index=0, Value=0x30122` 固定。Patcher と FLEngine の両方から呼ばれる。
  - **55**: **FLEngine からのみ**。`Value` はポインタで、指す先が
    `"FLEngine_x64"` + バイナリ + `"+0xb4b892"` = **呼び出し元を示すコンテキスト文字列**。
    別の呼び出しでは 8 バイト値 4 つの構造体を指す。→ デバッグ/呼び出し元通知系と推定。
  - **57**: **Patcher からのみ**。`Value=96` 固定 (ポインタではない)。
  - **62**: Patcher と FLEngine の両方。`Value=0`。
- 旧 SDK の `FPD_*` の欠番は **8, 31, 45** (31 以外は今回出現せず)。

### 未解決

- **ブリッジは完全な透過ではない**: 通常レンダリングと比べて max 308 LSB / RMS −52 dB の差。
  原因候補は「旧 SDK の `TFruityPlug` vtable が FL 26 より短い (実プラグインは slot 20+
  にも実装がある)」ため、FL が slot 20+ を呼んだときに転送できていないこと。
  完全な透過には**プラグイン側も vtable インデックス方式のサンクにすること**。

## 15. 追記: 「ブリッジがレンダリング結果を変える」は誤りだった (2026-10-19)

**決定的な測定**: ブリッジを**外した**状態で同じプロジェクトを 2 回レンダリングしても
差が出る。

| 比較 | max |diff| | rms diff |
|---|---|---|
| ブリッジなし vs ブリッジなし | **308 LSB** | −49.7 dBFS |
| ブリッジ経由 vs ブリッジなし | **308 LSB** | −53.0 dBFS |

→ **このプロジェクトのレンダリングは元から非決定的** (max 308 LSB 程度)。
プラグインの自由走行 LFO / ランダム変調が原因と思われる。
したがって「ブリッジで音が変わる」という以前の結論は誤りで、
**ブリッジは基準ノイズの範囲内で透過**している。

教訓: **成果物の A/B を取る前に、必ず「同じ条件で 2 回」レンダリングして
基準ノイズを測ること。** これを測らないと、ノイズをバグと誤認する。

## 16. 追記: プラグイン側 vtable 差し替え (v3) は失敗

「別オブジェクトを返す」方式 (v2) は FL が直接読むデータメンバ
(`HostTag`/`Info`/`EditorHandle`/`Reserved`) を同期する必要があり、
完全な透過には vptr 自体を差し替えるのが綺麗 — ということで v3 を作ったが
**スタックオーバーフローでクラッシュ**する。

- 実プラグインの vtable は **47 スロット** (旧 SDK の文書は 20)。差分は
  おそらくプラグイン自身が追加した仮想メソッドで、FL は 0..19 しか呼ばない。
- vptr を差し替えると**プラグイン自身の内部仮想呼び出しも全部サンクを通る**ため、
  1 MiB のプラグインスタックを食い潰す。戻りアドレスがプラグインモジュール内なら
  ログを省略する対策を入れても解決しなかった (未解決)。
- 結論: **v2 (ホストプロキシ + 20 メソッドのプロキシオブジェクト) で十分**。
  v3 の複雑さに見合う利得は無い。

## 17. 追記: 実装中に踏んだ細かい罠

- mingw-w64 に MSVC の `__try/__except` は無い → `VirtualQuery` で
  コミット済み/読み取り可を確認してから `memcpy` する。
- `char *p = buf; sizeof(p)` は 8 になる。ログ用バッファをポインタ経由にすると
  `_snprintf` が切り詰めで -1 を返し、**ログが空行だけ**になる (踏んだ)。
- ホスト側サンクは float 引数のために **xmm0-3 を必ず復元**すること。
- プロキシは**インスタンスごと**に作ること (グローバル共有は別インスタンスへ転送して
  クラッシュする)。
- `Dispatcher` の `Value` は第 5 引数 (スタック渡し) なので、
  サンクで `subq $0x48,%rsp` 後に `0x50(%rsp)` 以降を保存しないと取れない。

## 18. 追記: 最終形 (v4) と非決定性の正体 (2026-10-19)

### ブリッジ v4 = 完成形

- 実プラグインは**ホストプロキシ**付きで生成し、ホスト呼び出しをサンク (インデックス方式) で記録
- FL には **20 メソッドを実装したプロキシオブジェクト**を返す (v2 方式)
- 全公開データメンバ (`HostTag`/`Info`/`EditorHandle`/`MonoRender`/**`Reserved[32]`**) を
  転送のたびに実プラグインから再同期 (v4 で `Reserved` の同期漏れを修正)
- 計器は v3 のものを全部搭載 (タイムスタンプ / ID 名 / スタック引数 / ヒストグラム /
  ポインタダンプ / 安全弁)
- **結果**: レンダリングは完了し、FL は正常終了し、差分は基準ノイズと同一 (max 308 LSB)

実測サマリ (Kick Design 4.37 s / EQ2 ×9):

```
plugin <- FL : slot 0 DestroyObject 9, 1 Dispatcher 1616, 3 SaveRestoreState 9,
              5 ProcessEvent 18, 6 ProcessParam 576, 7 Eff_Render 15440 (計 17668)
plugin -> host: slot 0 Dispatcher 76, 32 LockPlugin 1958, 33 UnlockPlugin 1958 (計 3992)
```

### 非決定性の正体

- ブリッジ**なし**で 2 回レンダリングしても差が出る (max 308 LSB / rms ≈ 230 LSB)。
  **ブリッジは無関係。**
- ラグ相関: 最良ラグ **0**、相関 **0.999972** → 時間ずれでもレベル差でもない。
- 信号レベル別の平均 |diff| はほぼ一定 (≈180 LSB) → **付加ノイズ**。
- **`Arrangement_2` は 2 回レンダリングして MD5 完全一致**。非決定的なのは
  **`Kick Design` だけ**。両者の違いは **Fruity Reeverb 2** (Kick Design の
  ch19 がそのミックス量をオートメーション) → **変調系リバーブが原因**と推定。
- つまり「FL のレンダリングは常に決定的」ではなく、**使うプラグイン次第**。
  A/B を取る前に必ず同一条件 2 回で基準ノイズを測ること。

### 教訓 (まとめ)

1. 成果物の A/B の前に**基準ノイズ**を測る。測らないとノイズをバグと誤認する。
2. 決定性の確認は**プロジェクト全体でなく、使用プラグイン単位**で考える。
3. 自作 DLL を FL に読ませるには**インストールの symlink シャドウツリー**。
4. mingw は `libmcfgthread-2.dll` に動的リンクするので `-static` が必要
   (`LoadLibrary` はプラグイン自身のディレクトリを依存解決に使わない → err=126)。
5. ホスト側サンクは **xmm0-3 の復元**が必須 (float 引数が壊れる)。
6. プロキシは**インスタンスごと**に。グローバル共有は別インスタンスへ転送してクラッシュ。
7. `char *p = buf; sizeof(p)` の罠 (ログが空行だけになる)。
8. プラグイン側 vptr 差し替え (v3) はスタックオーバーフローで失敗。**v2/v4 方式で十分**。

## 19. 追記: 自作ホスト (flhost) で FL 無しにプラグインを走らせられた (2026-10-19)

`tools/flhost/` に最小ホストを実装し、**Fruity Parametric EQ 2 を自前ホストで
生成 → 初期化 → Eff_Render → 破棄**できることを確認した。

### できたこと

- フラット通過: 3.0 秒のテスト信号を 259 回の `Eff_Render` で通して
  **最大 1 LSB・相関 1.000000000・ラグ 0**（1 LSB は float→int16 の丸め）。
- パラメータ制御: Band 1 level を正規化 0.5→1.0 で 0.00 → +17.07 dB
  （UI の ±18 dB と整合・線形）。WaveShaper も描画・制御できた。
- **ビット完全一致の再現性**（FL 本体は一致しない。§18 の記述は誤りだった → §20）。
- `GetName(FPN_Param, i, 0)` でパラメータ名を列挙できる（EQ2: Band 1-7 ×
  level/freq/width/type/order + Main level の 36 個）。

### 実装に必要な最小要件

- **45 メソッド全部を実装**しないと `TFruityPlugHost` は抽象クラスなので生成できない。
  ただし EQ2 が実際に呼ぶのは 7 種類だけ:
  `46 FHD_GetMainFormHandle` / `71 FHD_GetPathManager`（**有効な IPathManager を返す**。
  12 メソッドのスタブで足りる）/ `29 FHD_GetPath` / `33 FHD_SetThreadSafe` /
  `13 FHD_WantIdle` / `86 FHD_GetTranslationMoFile` / `30 FHD_SetLatency`。
- vtable は **0 = Dispatcher、32/33 = LockPlugin/UnlockPlugin** のみ実装すればよい。
- 初期化は §14 の実測どおりに再生: `ProcessEvent(FPE_MaxPoly)` →
  `FPD_SetSampleRate(4)` → `FPD_SetBlockSize(3)` → `FPD_SetTimeSig(14, &TTimeSigInfo)` →
  `ProcessEvent(FPE_Tempo, float_bits)` → `FPD_SetSamplesPerTick(20, float_bits)` →
  状態ロード (`SaveRestoreState(IStream*, 0)`)。
- プラグイン状態は `CreateStreamOnHGlobal` で作った IStream を渡せばよい
  （空ストリーム = 既定値）。
- バッファは `TWAV32FS = float[2]`（インターリーブ ステレオ）。

### 実装で踏んだ罠 (すべて実害あり)

1. **`ProcessParam` は `RECFlags` に `REC_UpdateValue(1)` が無いと反映されない。**
   FL の実測ログは `REC_FromMIDI(32)` だけだったので 32 を渡していたが、EQ2 は無視する。
   **`1|32 = 33`** で効く。
2. **`ProcessParam` の `Value` は正規化 MIDI 値**（`FromMIDI_Max = 1<<30`）。
   一方 `GetName(FPN_ParamValue, i, Value)` の `Value` は**プラグイン固有単位**
   （EQ2 の level は 1/100 dB: 1200 → `"12.0dB"`）。混同すると校正を誤る。
3. **`_stdcall` は mingw-w64 では定義されない**（SDK は `__APPLE__` のときだけ定義）。
   `#define _stdcall`（空）を SDK ヘッダの前に置く。x64 は呼び出し規約が 1 つなので正しい。
   （`flbridge.cpp` も現行 g++ ではこの理由でコンパイルが通らなくなっている。）
4. **`fread(buf, 1, 4, f) != 1` は誤り**。items 数を返すので `!= 4` と比較する。
5. **プラグインをロードしたまま `main` から return すると wine がハングする。**
   `DestroyObject()` → `fclose` → `ExitProcess(rc)` で明示的に終わる。
6. `TFruityPlugInfo` は **pack(4)**（`LongName` がオフセット 4）。自然アラインメントで
   読むと 4 バイトずれてゴミを読む。
7. プラグイン名は**ファイル名と大文字小文字が違う**ことがある
   （`Fruity parametric EQ 2` / `Bassdrum`）。静的解析の名前アンカーは case variant も探す。

### 副産物: プラグイン種別の静的判定

`tools/plugininfo.py` = DLL を実行せずに `TFruityPlugInfo` を読んで種別を判定する。
全 179 DLL を分類した結果は `tools/flprobe/plugin_catalog.{json,txt}`
（**133 判定 / 46 未判定**。未判定は `engine_x64.dll` 等の内部モジュールで entry point ではない）。
未知フラグビット **28** がほぼ全プラグインに立っており（旧 SDK 1.6 に無い）、
BlueARP は **27**、Edison/Slicer/granulizer/Wave Traveller は **28|29** も立てる。

## 20. 訂正: FL 本体のレンダリングは再現しない (2026-10-19)

§18 に「`Arrangement_2` は 2 回レンダリングして MD5 完全一致」と書いたが、
**その後の測定で否定された**。同じプロジェクト・同じコマンドで 4 回レンダリング:

| レンダー | 長さ | md5 |
|---|---|---|
| 既存の正規レンダー | 26.045 s | `043988…` |
| 1 回目（dismisser あり） | 26.108 s | `267a07…` |
| 2 回目（dismisser あり） | 25.997 s | `4c844e…` |
| 3 回目（dismisser なし） | 26.045 s | `7cb6f6…` |

- **長さも波形も毎回違う**（dismisser の有無は無関係）。
- スペクトルは全帯域で **0.04 dB 以内**で一致（音色は同じ、位相レベルの差）。
- 差分は 320–5120 Hz に集中（低域は −68 dB で一致）。
- 原因は変調系プラグイン（Reverb 等）と FL の並列レンダリングのブロック分割と推定。

**運用ルール**: FL のレンダリングを A/B の基準にしない。md5 で判定しない。
自作ホスト `flhost` は同一条件でビット完全一致するので、そちらを基準にする。
判定は `tools/compare_wav.py`（長さ/シフト/区間分解）と `tools/fft_analyze.py`
（帯域差）で行う。

### §20 補足: 4 本のレンダーの内訳 (追記)

- dismisser **あり**の 2 本は条件が完全に同一なのに長さ（26.108 s / 25.997 s）も
  波形も違う → **長さの非決定性はこれだけで証明できる**。
- dismisser **なし**の 1 本は描画自体は完了して正規と同じ長さ（26.045 s）の WAV を
  書いたが、**FL が終了せず 2400 秒でタイムアウトした**（`exit=124`）。
  → ヘッドレスで FL を走らせるときは**ダイアログ dismisser が必須**。
  タイムアウトしても WAV は書かれているので、終了コードだけでは成否を判断できない。
  **成否は「出力 WAV の存在と長さ」で判定すること。**

## 21. 追記: ジェネレータのノートプロトコルを実測で確定 (2026-10-19)

`tools/flhost` にジェネレータ対応を入れ、**3x Osc を FL 無しで発音させた**。
SDK にはノートオン/オフの API が無く (`TVoiceParams` にキー番号が無い)、
ブリッジ実測も失敗したため、**自作ホストで候補を試して FFT で確認**して確定した。

### プロトコル (実測)

```
TriggerVoice(&TVoiceParams, SetTag) -> TVoiceHandle   # ノート開始
loop { NewTick(); Gen_Render(dst, &len); }            # tick 境界ごとに NewTick
Voice_Release(handle)                                 # 離鍵
# その間プラグインは Host->Voice_ProcessEvent(FPV_*) で声の情報を聞いてくる
```

- **キーは `InitLevels.Pitch` (セント) で伝える。**実測は
  `freq = 261.6256 Hz × 2^(Pitch/1200)`（`Pitch=6000`→8372 Hz、`Pitch=7200`→16744 Hz、
  基準は 2 点とも 261.6256 Hz = C4）。つまりノート K は **`Pitch = (K-60)*100`**。
  検証: note 48/60/69/72 が **130.81 / 261.63 / 440.00 / 523.25 Hz** に完全一致。
- ホストが答えるべき `Voice_ProcessEvent`: `FPV_GetLength`（**ホールドは -1**。96 を返すと
  四分音符で自分をゲートする）、`FPV_GetColor`、`FPV_GetVelocity`（float のビット列）、
  `FPV_GetRelVelocity`/`FPV_GetRelTime`、`FPV_GetInfo`（`TVoiceInfo*` を埋める）。

### 決定的だった原因: `Host->WaveTables[0..5]` を埋めていなかった

3x Osc は `Gen_Render` の中でホスト公開の波形テーブルを読む。未初期化 (NULL) だと
`flds (%rsi,%rbx,4)` で**アドレス 0 を読んで即クラッシュ**（実測
`3x Osc_x64.dll+0x339d02`）。SDK どおり 6 種 (`float[16384]`、順に
sine / triangle / square / saw / analog saw / noise) を埋めたら動いた。
位相は 32bit で `shr 18` → 14bit 添字。`WaveTables[6..9]` は NULL。

### クラッシュ位置の特定手順（汎用）

wine のクラッシュログは RVA を出さない。**ホスト起動時に `EnumProcessModules` の
一覧 (base + モジュール名) をログしておき、クラッシュアドレスから base を引いて RVA を
求めて `objdump -D --start-address=<imagebase+rva>`** で逆アセンブルする。
これで「何を NULL 参照したか」が一発で分かる（今回はこれで `WaveTables` に行き着いた）。

### その他の罠

- **空ストリームの `SaveRestoreState` は 3x Osc でハングする**（読み切らずにループ）。
  必ず FLP の event 213 (`tools/flpstate.py`) を実状態として渡す。`--no-state` は切り分け専用。
- **FLP の `PluginID.Data` (event 213) はそのまま `SaveRestoreState` に渡せる**
  （FL 独自のチャンク包みごと読む）。別プロジェクトの状態を渡すと音が変わることで
  「状態が実際に効いている」ことを確認（523.25 Hz → 1046.49 Hz、peak 5243 → 9268 LSB）。
- ジェネレータが追加で呼ぶホスト: `FHD_SetNewName(23)`、`FHD_GetMixingTime(36)`、
  `FHD_NoteOnOff(56)`（自分からホストへノートを投げる用）。
- **未解決**: `flp-env.sh shadow on "3x Osc"` でブリッジを挿すと FL は
  「Opening: 3x Osc」で停止する（プラグインからのホスト呼び出しが 71/86/13 で止まり、
  `Gen_Render` が一度も呼ばれない）。ブリッジは `WaveTables` も `TempBuffers` も
  実ホストからコピーしており (`flbridge.cpp:251-256`) 原因は未特定。エフェクトでは正常。
  ジェネレータの計測は自作ホスト経路 (`--gen`) で行うこと。

## 22. 追記: ジェネレータの適用範囲と、追加で必要になったホスト応答 (2026-10-19)

`tools/flhost --gen` で **3x Osc / Fruity DX10 / BassDrum** の 3 つが鳴ることを確認
（DX10 は A4=439.99 Hz、BassDrum はドラムなので FFT ではなくレンダリング完走で判定）。
ノートプロトコル (Pitch= C4 からの相対セント) は 3x Osc 固有ではなく共通だった。

### プラグインによっては「答えが 0」だと初期化の途中で黙って止まる

BassDrum は `Host->Dispatcher` に以下を要求した。**どれも 0 を返していると無言でハング**する
（例外も出ないので、`--probe` ログの `ID=` がどこで止まったかを見て特定する）:

| FHD | 名前 | 返し方 |
|---|---|---|
| 26 | `CheckProdCode` | 1（reserved 扱いだが 0 だと進まない） |
| 29 | `GetPath` | `Index` の下位バイト = `GP_*`。`GP_SharedDlls(7)` は実在する `<FL>\Shared`（`DelZip64.dll` 等）で、BassDrum はここから DLL を読む。プラグインの実パスから FL ルートを推定して返す |
| 36 | `GetMixingTime` | `Value` の `TFPTime*`（`{double t, t2}`、pack の影響なしで 16B）を埋める。`Index & 0xFF` が `GT_*`（0=Beats / 1,2,3=ms / 4=Ticks） |

### `SaveRestoreState` を 0 バイトで呼ぶか否か

- DX10: 0 バイトでも `--no-state`（呼ばない）でも結果は同じ（peak 0.2695, 439.99 Hz）。
- 3x Osc: 0 バイトだとハング（実状態が必要）。
- Plucked!: どちらでも `TriggerVoice` 直後に `0x0eedfade`（Delphi の例外）。**未解決・保留**。
  Delphi 製プラグインは `PChar`/例外機構まわりで追加の前提がある可能性がある。

## 23. 追記: 複数インスタンスを同居させるときの必須条件 (2026-10-19)

自作ホスト (`flhost --mix`) で **複数のジェネレータ/エフェクトを 1 プロセスで走らせた**
ときに踏んだ、ホスト側が守るべき条件。どれも「ブロック 0 は正しく、ブロック 1 以降だけ
おかしい」という症状になるので、プラグイン内部の不具合と誤認しやすい。

### (a) `TVoiceParams` は「声 1 つにつき 1 実体」で渡す

プラグインは `TriggerVoice(PVoiceParams, SetTag)` に渡された**ポインタを保持**し、
`Gen_Render` の中でも読む。全チャンネルで同じスタック領域を使い回すと、
**後から鳴らした方のパラメータを前の声が読む**:

- 実測: チャンネル 1 = 3x Osc note 69 (A4=440 Hz)、チャンネル 2 = BassDrum note 60。
  チャンネル 1 の出力が 440 Hz ではなく **261.56 Hz** になった（= note 60 = C4）。
- 同一 DLL の 2 インスタンス (3x Osc + 3x Osc) でも、別 DLL でも起きる。
- 検証結果: 1 チャンネル目の出力はブロック 0 だけ正しく、以降は 2 番目のノート。
  2 番目を `start 0.15` で遅らせると**発音の瞬間から**化ける。同じノートを 2 つなら
  値が同じなので化けない（＝この 3 点で切り分けが確定する）。

### (b) `TFruityPlugHost` オブジェクトも 1 インスタンス 1 個

`TFruityPlugHost` はメソッドだけでなく **データメンバ** を持つ:

- `PWaveT WaveTables[10]` (sine/triangle/square/saw/analog saw/noise の 6 本。float[16384])
- `PWAV32FS TempBuffers[4]` — 「レンダリング中に自由に使ってよいスクラッチ。
  連続領域なので TempBuffer[0] を巨大バッファと見なしてよい」

共有するとインスタンス同士がスクラッチを壊す。FL も 1 プラグイン 1 ホストラッパを渡す
（＝プラグインは `Host->TempBuffers[k]` を自分の作業領域として使ってよい）。

### (c) `NewTick` は `FPF_WantNewTick` のインスタンスにだけ呼ぶ

FL と同じ。3x Osc (`0x11600039`) は呼ぶ、EQ2 / WaveShaper (`0x10400000`) は呼ばない。
tick はそのブロックに属する分をまとめて送る（サンプル単位でブロックを分割しなくても
今回の検証範囲では差が出なかった）。

### (d) `Eff_Render` は in-place で呼ばない

`Eff_Render(src, dst, len)` は必ず src と dist を別バッファにする（ping-pong）。
同一バッファを渡すと壊れる。

### (e) Delphi 製プラグインの終了時例外 → `TerminateProcess`

WaveShaper / Parametric EQ 2 は `DLL_PROCESS_DETACH` で Delphi の例外 `0x0eedfade`
("Runtime error 216") を出し、モーダルダイアログを開いて `ExitProcess` を待たせることが
ある（結果: 終了せず `timeout` の 124）。WAV とログを閉じた後に
`TerminateProcess(GetCurrentProcess(), rc)` で終わらせる（後ろに何も依存しないため安全）。

診断レシピ: `WINEDEBUG=+relay` の出力から `MessageBox` を grep
（`user32.MessageBoxA(..., "Runtime error 216 at ...", "Error")`）→ `flp-env.sh list_windows`
で実際に開いているモーダルを確認。`gdb` は attach 不可 (yama ptrace_scope)、`WineDbg` は
パイプからのコマンドを受け付けない（ハングする）。

### (f) 同一プラグイン DLL のコピーを 2 個ロードすると落ちる

`3x Osc_x64.dll` (+ `engine_x64.dll`) を別ディレクトリへコピーして 2 インスタンス目に
使うと、`SaveRestoreState(load)` で page fault（`0x7b409286`）。モジュール実体が 2 つ
ある状態は想定外らしい。**インスタンス分離のために DLL をコピーするのは不可**。
（＝状態はプラグインのモジュールグローバルではなく、上記 (a)(b) のホスト側の持ち方に
起因していた、と分かる。）

## 24. 追記: 「FL と同じ音」に必要なホスト側の実測値 (2026-10-20)

自作ホストの音を FL に一致させるのに効いた 5 点。どれも「線形/数式どおり」と
仮定すると外れる（実際に全部外れた）。

### (a) `WaveTables[0..5]` は自前生成せず FL から吸い出す
`flbridge` で FL が渡してくる実テーブルをダンプして埋め込む（`FLBRIDGE_DUMP_WT`）。
数式近似だと **triangle は位相が 1/4 ずれ**、**analog saw は台形**（2 次補間あり）、
noise は別乱数系列。sine/square/saw だけは数式とほぼ一致する。
「合っている 3 本に引きずられて残り 3 本の違いを見落とす」のが罠。

### (b) 発音位置は tick から直接計算する
`frame = tick * (samplerate * 60 / (bpm * ppq))`。秒 (`tick*ticksec`) を経由して
`s*rate` すると丸めで **±1 サンプル**ずれる（140 BPM/PPQ96 で 118 ノート中 49 個）。
A/B の「最初の不一致サンプル」が数サンプルになる場合はまずこれを疑う。

### (c) velocity は非線形（実測 19 点）
FL は note velocity を dB 的に圧縮する。実測（第 1 音の rms、vel127=0 dB）:

| vel | 127 | 100 | 96 | 80 | 64 | 48 | 32 | 16 |
|---|---|---|---|---|---|---|---|---|
| dB | 0 | -6.03 | -6.95 | -10.75 | -14.81 | -19.33 | -24.78 | -32.63 |

- **線形実装は vel 100 で偶然ほぼ一致する**（線形 velocity 過大 + チャンネル音量
  欠落が相殺する）。単一 velocity のテストだけで「線形でよい」と結論しないこと。
- 3x Osc では振幅は **`InitLevels.Vol` だけで決まる**（`TriggerVoice` に渡す
  `TVoiceParams` の velocity は振幅に効かない）。`AddVoice` には生 vel を渡してよい。

### (d) チャンネル音量は FLP の u32 を換算する
FLP event 219 の **u32@4** がチャンネル音量。既定 **10000 は等価出力の 1.5598 倍
(+3.86 dB)**（= 10000 を 1.0 としてはいけない）。

| 値 | 10000 比 |
|---|---|
| 5000 | 0.2816 |
| 7500 | 0.5582 |
| 10000 | 1.0 |
| 12500 | 1.7058 |

0 は無音。dB 線形 (`10^((x-10000)*k/20)`) では合わないので実測点で補間する。

### (e) カットグループは新ノートで同グループの声を切る
FLP event 132 の **u16@0** がカットグループ。0 以外なら、そのチャンネルに新しい
ノートが来たとき**同じグループの鳴っている声を切る**（`Voice_Kill`）。
切らないと重複ノートの区間だけ 2〜3 倍の音量になる。
未解決: カット直後の再トリガで FL はオシレータ位相をリセットしないらしく、
フィルの 1 音だけ波形の位相が合わない（音量は一致）。ホストから制御不能。

### 検証の型
実プロジェクト 1 曲のベース 1 チャンネルを FL と A/B し、**定常区間の rms 残差
0.3 LSB (0.011%) / 相関 0.999999994 / ラグ 0** まで詰めて確定させた。
判定は最適ゲイン (`compare_wav.py` 相当) と「最初の不一致サンプル」の 2 つで行う。

## 25. 追記: パラメータ名と表示文字列の正しい引き方 (2026-10-20)

`tools/paramtable.py` で 16 プラグイン分の表 (`tools/paramtables/`) を作って分かったこと。

- **`GetName(FPN_Param, i, 0, buf)` は UI 名そのもの**。3x Osc 114 / EQ2 36 /
  Reeverb 2 15 すべて命名済み。「SDK の生の名前しか返らない」は誤解。
- 名前に FL のマークアップ **`^b` / `^a`** が混ざる (`^b^aGain`)。表示前に除去する。
  (`^b` と `^a` の 2 種のみ、全 153 箇所で出現。)
- **`GetName(FPN_ParamValue, i, Value, buf)` の `Value` はプラグイン固有単位**。
  MIDI 正規化値 (×FromMIDI_Max=2^30) をそのまま渡すと
  `+536870912 semitones` のようなゴミが返る (実測)。正しい手順:

  ```
  ProcessParam(i, midiValue, REC_UpdateValue|REC_FromMIDI)   # 1|32 = 33
  int unit = ProcessParam(i, 0, REC_GetValue)                # 2
  GetName(FPN_ParamValue, i, unit, buf)                      # 例 "-12 semitones"
  ```

- 固有単位の実例: 3x Osc coarse pitch = -24..+24 (semitones),
  Osc2 mix = 0..128 (%), pan = -64..+64, 3x Osc の shape = **0..6 の enum**
  (UI は波形アイコンなので表示文字列は空), Filter type = 0..7。
- 表示文字列が空のままのものは「UI がグラフィック」か「プラグインが未実装」。
  `paramtables/<slug>.overrides` に `index = UI 名` で人手補完できる。
- `Fruity DrumSynth Live` は `--no-state` で `0x0eedfade` (Delphi 例外) → 表が作れない。
  `Plucked!` は `--params` だけなら通る (録音/発音は別)。

手順は `flhost --params --display-values 0,0.5,1` + `FLHOST_PARAMS_TSV=1` で機械可読。

## 追記 (2026-10-20 夜): FL がジェネレータに送る呼び出しの実測（ブリッジ経由）

`tools/flprobe` のブリッジ（`flp-env.sh shadow on "<plugin>"`）で FL の実呼び出しを
観測できた（3x Osc / 力強いやつ のベース）。

**FL → プラグイン（3x Osc）**:

```
通常のノート   : TriggerVoice → (離鍵) Voice_Release → Voice_Kill
カットが起きる : Voice_Kill(古い声) → TriggerVoice(新しい声) → Voice_Release → Voice_Kill
```

- **FL は 1 拍（197 サンプル @140BPM/PPQ96）ごとに `NewTick` + `Gen_Render`** を呼ぶ。
  自前ホストは 512 サンプル単位だが、ブロックサイズを変えても位相は変わらないので
  ブロック粒度は位相の原因ではない。
- **離鍵のたびに `Voice_Kill` も呼ぶ**（ハンドル無効化）。自前ホストにこれ SCS 入れると
  全体の一致がわずかに悪化する（相関 0.9943 → 0.9887）ので入れない。
- **カットグループ**の順序は「古い声を kill してから新ノートを trigger」。自前ホストも
  これに合わせた（`cut` を TriggerVoice の前に実行）。

**ブリッジが固まっていた真因**: ブリッジ自身の `log_frames()`（`CaptureStackBackTrace`）が
Wine + FL の初期化スタックでハングしていた（ログが `Dispatcher(ID=13)` の直前で止まる =
ログ関数の中で止まるので FL 側ではない）。`log_frames` を既定で無効化（`FLBRIDGE_FRAMES=1`
で再有効）→ 3x Osc でも FL が正常にレンダリングできる。

**其它のホスト API の意味（実測）**:

- `GetOutBuffer(0)` = **いま Gen_Render している宛先バッファ**（SDK のコメント
  "Index 0 would be Eff_Render's own buffer"）。NULL のままだと FLEX は無音。
- `FHD_GetSelTime(38)` = 選択なしなら `t=t2=曲全体の長さ` を埋めて 0 を返す。
  未実装だと `TFPTime` が未初期化のまま残る。
- FLEX は `IPathManager::GetPath` に **ID 1020 / 1045** を要求する（意味は未確定）。

## 追記 (2026-10-21): Patcher チャネルの描画経路と「参照レンダ汚染」

- **Patcher チャネルは FL では `Eff_Render`（effect 経路）で描かれる**
  （ブリッジ実測: `PLUG [7] Eff_Render(src, dst, Length=125)`）。自前ホストは
  チャネルなので `Gen_Render` で描く。FL は `FPD_SetBlockSize` に **4096** を
  通知するが、自前ホストが 4096 を通知すると Patcher が 0xc0000005 で落ちる
  （描画経路が違うと内部バッファの取り方が違う）。
- **FL は Patcher にノートイベントを送らない**（TriggerVoice / MIDIIn /
  Dispatcher(56)=FHD_NoteOnOff / ノート系 ProcessEvent を全部確認して無し）。
  それでも Patcher チャンネルは鳴る → ノートの渡し先は未特定。
- 自前ホストは `TriggerVoice` の `InitLevels.Pitch` でしかノートを渡せない。
  Pitch=0 にするとノートキーを変えても出力が完全一致（キーが内側に伝わっていない証拠）。
  `TVoiceInfo` の空き領域 (offset 16/20/24) にノート番号を入れても無効。

### A/B の教訓: **参照レンダは他音源で汚染される**

FL のレンダには**チャンネル音量を 0 にしても消えない音源**が混ざる
（ミキサーインサート内の VST3 ジェネレータは入力と無関係に鳴る）。
したがって比較は必ず**差分**で取る:

```
対象チャンネルだけ鳴らしたレンダ − 全チャンネル無音のレンダ = そのチャンネルの成分
```

これをやらないと「実プロジェクトの音が違う」という結論が全部ずれる
（kick_design の Patcher で実際に遭った）。

## 訂正 (2026-10-21): 「Fruity Wrapper の亜種が差の原因」は**測定ミス**だった

- 当初「FL は Wrapper チャンネルにノートを送らない → FL では鳴らない」と報告したが、
  **比較したのは ch0 (Patcher) であって ch1 (Wrapper)  wasn't** ✗ → 誤った結論 ✗。
- 実際には **FL は ch1 (Wrapper+Vital) の melody を鳴らしている** ✓
  (原音符 key30 = 46.25 Hz が 4.4 s 付近に -24 dB で存在 ✓)。
- FL の melody は**プロジェクトの其它の音 (ミキサーインサート内の VST3 音源) に埋もれる** ✗
  → 波形相関は測れず、レベルとピッチだけが測れる ✓。
- 自前ホストは melody を直接通すので **約 3.6 dB 大きい** ✓
  (FL は melody をインサート 4 経由 → トラックの音量 9570/12800 = -2.5 dB が効く ✓。
  自前ホストはインサート経路をモデルしない ✓)。
- **教訓**: FL の A/B は (1) 対象チャンネルが真正rogenである (2) インサート経路を
  考慮する の両方を満たさないと「違い」に見える。参照レンダは他音源で汚染される
  ことがあるので、**差分**か**無音のチャンネル**を使う ✓。
- 「Fruity Wrapper が Effects 版 / Generators 版 の 2 種類ある」自体は正しい ✓
  (別バイナリ ✓)。どちらを使うかは FLP の event 212 (プラグインのクラス) で決まる ✓
  → `flp2mix` はクラスから解決すべき ✓ (実装は未了)。

## 追記 (2026-10-21 夜): チャンネル音量の 6 dB 差の原因を特定した

**Bridge (flbridge) で FL → Wrapper の呼び出し列を全部記録し、自作ホストの呼び出し列と
突き合わせた** (SDK `fp_plugclass.h` の FPD_/FPE_ 名と照合 ✓)。

### 1. FL は MIDI プラグイン (Wrapper) に `FPE_MIDI_Vol` を送る

`ProcessEvent(EventID=3, EventValue=?, Flags=?)` (SDK: FPE_MIDI_Vol ✓):

- **EventValue = FL のフェーダ値 ÷ 100** (V=5000 → 50 ✓ / V=2500 → 25 ✓)
- **Flags = そのフェーダのゲイン (float のビット表現)**
  (V=5000 → 0.155149 ✓ / V=2500 → 0.059734 ✓ = 音量則 × 0.5511 ✓)
- **Wrapper は Flags のゲインを出力に掛ける** ✓
  (実測: 出力は Flags に**厳密に比例** ✓ / EventValue は出力に無関係 ✓)
  → **Wrapper 経路ではチャンネル音量が 2 段落かる** (ミキサー側 + Wrapper 内の VST3 側 ✓)。
- 自作ホストがこれをsendしていなかったため **6 dB ずれていた** ✓✓。
  → spec に `fader N` (FL のフェーダ値 0..12800) を追加して送らせる ✓。

### 2. FL の init シーケンスで足りなかった呼び出し (全部足す)

`FPD_ProcessMode` (init 0xC00 → **レンダ開始時 0x1013 = PM_IsRendering|HQ** ✓)、
`FPD_Flush` ✓、`FPD_SetNumSends` ✓、`FPD_SetFitTime` ✓、`FPD_RoutingChanged` ✓、
`FPD_ProjLoaded` ✓、`FPD_SetIOLatency` ✓、`FPD_UseIncreasedMIDIResolution` ✓、
`FPE_MIDI_Pan` (EventValue 64 ✓) / `FPE_MIDI_Pitch` ✓。

**ホスト側の応答も FL に合わせる** (さ 否则プラグインが落ちる ✓):
- `FHD_GetNumInOut` (50): FL は **125 out** (0 in) を返す ✓ → 1 だと
  `FPD_RoutingChanged` 後に 3x Osc が落ちる (race) ✗
- `FHD_GetContextInfo` (76) の `CI_TrackColor` (2): FL は **0** ✓ (0x80808080 は不正 ✓)

### 3. 残る 1/√2 (-3.01 dB) = モノラル → ステレオ則

Wrapper の出力はモノラル (L=R ✓) で、FL はステレオへ広げる時に -3 dB する ✓。
自作ホストは L=R=1.0 なので `level` に 0.70711 を掛ける ✓。

**結果**: Wrapper+Vital は FL と **レベル比 1.000 / 波形相関 1.00000** ✓✓
(3x Osc は 1.0004 ✓ / 相関 0.99987 ✓)。

### 教訓

- **「Wr apper 経路だけ 6 dB 違う」という差も、FL の呼び出し列を全部記録すれば特定できる** ✓
  (ProcessEvent 1 回の差が 6 dB だった ✓)。
- プラグインの**出力ゲインを主机側が再現しているとは限らない** ✓ (FL は VST3 に
  チャンネル音量を MIDI で渡して VST3 側に掛けさせる ✓ = 2 段落かり ✓)。
