## TL;DR
識別子の一括リネームで `TAG507 → FilterTag.tag` のような**値そのものを含む置換**を生文字列 `str.replace` で行うと、`_TAG507` のような別識別子の部分文字列まで壊れる（`_FilterTag.tag = 507` という不正な代入が残り import 時に NameError）。置換は単語境界付きで行い、後に壊れた識別子の残存を grep で確認する。

## 実測（dw_state の二重命名解消）
- `TAG507` の生文字列置換がテスト内ローカル定数 `_TAG507 = 507` を `_FilterTag.tag = 507` に化けさせた。
- 意味別名 `ModMatrix → ModMatrixTag` の置換が、先に変換済みの `PitchTag..ModMatrixTag` を `..ModMatrixTagTag`（二重 suffix）にした。

## 手順
1. 別名の定義行（代入・import）を先に削除/書換え、**その後に**参照だけを置換する（定義が自己置換されるのを防ぐ）。
2. 置換は `re.sub(r"\bOLD\b(?!Tag)", new, ...)` のように単語境界＋必要なら否定先読みを使う。
3. 完了後に `rg '_\w*(NewName)\.tag'` と `rg '(NewName)Tag\b'` で不自然な識別子が 0 件か確認する。ゲート（pytest/pyright/ruff）だけでは見逃す。
