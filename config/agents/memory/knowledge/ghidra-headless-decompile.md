# Ghidra headless デコンパイル（この環境の動作レシピ）

## TL;DR
Ghidra のデコンパイルは ghidra-mcp バックエンド（8080）に依存せず、**pyghidra headless CLI** を使う。プロジェクトは初回だけ解析し、以降は `--skip-analysis` で再インポートを高速化する。

## 状況
- ghidra-mcp プロキシ（127.0.0.1:8932）は動いていても **Ghidra バックエンド（8080）が
  down になっていることが多い**。そこに待たない。
- 動く経路 = **pyghidra headless CLI**（プロジェクトを最初に 1 回だけ解析、以降は
  `--skip-analysis` で再インポート高速化）。

## レシピ
```bash
_JAVA_OPTIONS="-Xmx4g -Xss8m" \
/nix/store/<hash>-ghidra-pyghidra-12.0.4/bin/pyghidra \
  --skip-analysis \
  --project-path /tmp/opencode/<project>/ghpy \
  --project-name <Name> \
  <target.dll> <script.py>
```
- 初回（プロジェクト作成・解析）のみ `--skip-analysis` を外す。
- `_JAVA_OPTIONS` が heap の効く env（`-Xmx` を直接 arg に渡すと拒否される場合がある）。

## スクリプト書き方の gotcha（実測）
- `af.getAddress(va)` の int 版は使えない → **文字列オーバーロード**:
  `af.getAddress("%x" % va)`。
- スクリプトの **traceback は stdout に出ない**。`~/.config/ghidra/ghidra_12.0.4_NIX/application.log`
  しか見ない（スクリプトが「無音で死ぬ」）。
- `analyzeHeadless` の `.py` スクリプト実行は PyGhidra がないので失敗 → pyghidra CLI を使う。
- `with open(...) as f: f.write(a); f.write(b)` の 2 回目書き込みは閉じている状態では
  動かない → `fh = open(...)` で明示 `fh.close()`。

## アドレス規則（Patcher_x64.dll）
- docs/AGENTS のアドレスは **VA**（image base 0x400000）。
- 生 DLL の file offset ↔ VA: **VA = file offset + 0x400C00**。
- immediate 走査（例: tag 0x44C の `mov edx, 0x44C`）で writer 関数を特定する手口が有効。

## 出典
FLRev task patcher-open-1100（2026-11-07）: Patcher_x64.dll の tag 1100 writer/loader
特定。ワーク `/tmp/opencode/FLRev/open1100/`（ghpy プロジェクト + ghout/ デコンパイル群）。
