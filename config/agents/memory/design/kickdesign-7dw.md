# Kick Design 7dw の FLP 解析メモ

## TL;DR
FLP v11 のイベント名は一次ソース PDF（"FL Studio FLP file format (version 11.x)" ~40KB, archive.org/download/flp-format-v11）で確定した。ev70 を「FXFlags」と呼ぶのは誤名で、正しくは FLP_FadeStereo（CutOff は 71 の可能性）。ev215(ChanParams) のレイアウト、FadeStereo / SampleFlags のビット、per-clip の確定事項は下記。renderq の運用は `bin/renderq run/status/log`。

## FLP v11 イベント名（一次ソース: "FL Studio FLP file format (version 11.x)" ~40KB PDF, archive.org/download/flp-format-v11）

Word イベント（64..127）: 64=NewChan, 65=NewPat, 66=Tempo, 67=CurrentPatNum, 68=PatData,
69=FX, **70=FadeStereo（NOT FXFlags）**, 71=CutOff, 77=Preamp, 76=Attack, 143 は Int 側…
→ 正確には: 70=FLP_FadeStereo, 71=FLP_CutOff, 72=DotVol, 73=DotPan, **74=FLP_FXPreamp**,
96=DotWord..., Int（128..191）: 143=**FLP_SampleFlags**, 144=LayerFlags,
Var（192..）: 196=Text+4=**Text_SampleFileName**, 209=Text+17=FLP_Delay, 215=Text+23=**FLP_ChanParams**,
219=Text+27=**FLP_ChanLevels**（pan/vol/pitch/filter）。ev70 を「FXFlags」と呼んでいたのは誤名（71=CutOff の可能性）。

## ビットと ChanParams

- FadeStereo のビット（Monad.FLParser 実装）: bit0x02=SampleReversed, bit0x100=SwapStereo。bit0x0004 は未登録＝要実験で確定。
- WordPreAmp(74) は FLParser では **SampleAmp（そのままの整数値）**。0=欠落（既定）。202=202%（×2.02 仮説・要測定）。
- SampleFlags(143) のビット: kd 全 ch=2、ab_same_midi Kick7/snares=10（8|2）、automation ch=3。bit1(2) は正規化候補、bit3(8) は multi-sample 系の可能性。**Normalize フラグ位置はレンダー実験で確定する**（FLP v11 PDF にはビット表なし）。
- ev215(ChanParams, 168B) のレイアウト（kd ch5 実測）: +0 u32=140(長さ? 常に0x8c), +8=1, +12=0xffffffff, +16 f32=60(root note), +20..36 f32=1.0×5, +44 u32=3, +52=0x0400(1024), +60=0x010000(65536), +64=0x0507(1447), +72=0x010000(256), +80 u32=0x01010001（ch0 は 0x01010000）, +92=1, +112=2, +116=-2, +120=-1, **+136 double=再生長の割合（既知）**, +152=0xffffffff, +156=0x0101(257), +164 f32=1.75。
- renderq: 運用は `bin/renderq run/status/log`（slot の宣言/解放は不要）。
