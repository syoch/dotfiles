# DW ゾーンのゲインと FL サンプラの正規化

## TL;DR
- tag 504（Zone Tab → Main）は 8 バイト `[f32 pitch_tune][u8 gain][u8 panning][u8 post_gain][u8 ?]`。全チャンネル同一なので **DW 段にチャンネル毎のゲイン差は無い**（post gain = 100% = 1.0）。
- FL サンプラの**正規化はファイル全体の maxch ピーク基準**（ゲイン = 1/peak。trim 区間外のスパイクでも決まる）。正本は FLRev `docs/fl-sampler/laws/normalization-pan.md`「正規化（peak → 1.0）とパン則」節。
- pan 則は中央 1.0 / ハード √2。DW 直 unity 1.0 / プラグイン（Patcher）経路 unity 1.5598。

## tag 504（Zone Tab → Main）= 8 B
```
[f32 pitch_tune][u8 gain][u8 panning][u8 post_gain][u8 ?]
  0.5            0        0            100 (=0x64)   0
```

- 全チャンネル同一 → DW 段にチャンネル毎のゲイン差は無い（post gain = 100% = 1.0）。
- program tag 100 の `+8` は 0.0（隠れたマスターボリュームは無し）。

## FL 側のチャンネル設定（Kick Design.flp）
- **`ev215` +136 の f64 = trim_frames / sample_frames**（サンプラの「Length」）。
- **`ev70` = 0x04 は ch0 (MidTok) のみ**（bit2 = preamp/clip 有効フラグ。正本は FLRev `docs/fl-sampler/laws/preamp.md`「PRE-FX preamp（`ev74` / `ev70` bit2）」節）。

## 正規化
- **正規化 = ファイル全体の maxch ピーク**（ゲイン = 1/peak。trim 区間外のスパイクでも決まる。
  ch7: 全体 peak 0.714966 が trim 外、trim-peak 則は 3.5 % ずれる ✗）。
  正本: FLRev `docs/fl-sampler/laws/normalization-pan.md`「正規化（peak → 1.0）とパン則」節（solo ピークで 0.01 % 一致）。
  「trim 区間」則は**誤り**で、比率 1.588/1.358/1.035 は**全体 peak / trim peak** であり、
  むしろ全体 peak 正規化を支える（出力 = trim 振幅 / 全体 peak）。
- **例外観測（FL 側の逸脱）**: ch6 SideTailL は FL が maxch（R peak 0.495605）でなく
  L peak（0.490417）相当で正規化 — rms 逆算の実効 peak 0.490083（maxch 比 +0.091 dB）、
  法則逸脱 +0.098 dB。単一 ch の狭いスパイクが peak 検出から漏れ得る（FL 挙動・一般注意）。
- pan 則: 中央 1.0 / ハード √2（同節）。DW 直 unity 1.0 / プラグイン（Patcher）経路
  unity 1.5598（= √2 × 1.102945。1.102952 = FinalLevels.Vol(vel 127)、flhost §8 D1）。
