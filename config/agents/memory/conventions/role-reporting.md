# 報告の規約（subagent 時代）

## 報告

- subagent の結果は**完了通知（`synthetic`）で自動的に親へ届く**。改めて送り直さない
- 子の最終報告は N 行以内（結果＋証拠パスのみ）。詳細はファイルに書く
- リード間の直接連絡が必要な場合のみ、相手セッションへ直接 prompt で送る。
  先頭行は `From: <自分の識別子> (via direct)` とする

## レンダー（FL/Wine）

- FL の単一インスタンス制約は **prefix 単位**（2026-10-25 実測: slot0 と slot1 の同時レンダーで
  両方正常・相互 corr 1.000000）。**並列レンダー可**
- 使い方: `bash bin/render-slot.sh <slot> <project.flp> <arr> <name> 220 --dismiss`
  slot 0 = `prefix-fl` / `:99`（従来）、slot N = `prefix-slotN` / `:(99-N)` / scratch
  `/tmp/opencode/FLRev/slotN` を初回自動作成。**同じ slot は同時 1 本**（flock、使用中は待機）
- 着手前に **「slot N を使います」と宣言**する（「レンダーを使う」では足りない）。
  空いている slot を取る。詳細は `docs/render-slots.md` と `AGENTS.md`。
- レンダーを使わない検証（py_compile / --help / import / FLP の静的解析）は宣言不要。
