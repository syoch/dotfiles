# FL/Wine レンダーの slot 規約

## TL;DR
FL Studio の単一インスタンス制約は **Wine prefix 単位**なので、**prefix ごとに並列レンダーできる**。着手前に「slot N を使います」と宣言し、**同じ slot は同時に 1 本だけ**使う（flock で排他）。

## slot の使い方

```bash
bash bin/render-slot.sh <slot> <project.flp> <arr> <name> 220 --dismiss
```

- slot 0 = `prefix-fl` / `:99`（従来）
- slot N = `prefix-slotN` / `:(99-N)` / scratch `/tmp/opencode/FLRev/slotN` を初回自動作成
- **同じ slot は同時 1 本**（flock、使用中は待機）
- 空いている slot を取る。詳細は `docs/render-slots.md` と `AGENTS.md`

## 実測

2026-10-25: slot0 と slot1 の同時レンダーで両方正常・相互 corr 1.000000。

## 宣言が要る/要らない

- レンダーを使う検証 → **「slot N を使います」と宣言**する（「レンダーを使う」では足りない）
- レンダーを使わない検証（py_compile / `--help` / import / FLP の静的解析）→ 宣言不要
