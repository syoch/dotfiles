# このホストのメモリ上限と、OOM がデスクトップを巻き込む件

ホスト: 14 GB RAM / 23 GB swap。GUI（VSCode `code`・firefox・containerd）が常時 8–9 GB 使用。

## TL;DR
- GUI が動いている間は重い wine 作業を走らせない。走らせるなら cgroup を切り、RSS を監視して上限で落とす。
- `systemd-run --scope -p MemoryMax=...` は**空きメモリより十分小さい値**（このホストなら 1.5 GB 以下）にし、`MemorySwapMax=0` を付ける。そうしないとカーネルが `constraint=NONE` の global OOM を発動し、無関係なプロセス（デスクトップの `code`）から殺す。
- 1 プロセスが GB 級に膨らむ主因は同一プロセスでの `LoadState` の繰り返し（プラグイン側の解放漏れ）。**chunk を小さくする**のが第一の対策。

## 運用基準
- **`MemoryMax` は「空きメモリより十分小さい値」**（このホストなら 1.5 GB 以下）＋ `MemorySwapMax=0` で
  scope 自身を先に OOM させる。9 GB が GUI で埋まっている状況では、scope が上限に達する前に
  カーネルが `constraint=NONE` の global OOM を発動し、無関係なプロセス（デスクトップの `code`、
  oom_score_adj=300）から殺す。
- 重い wine 作業（多数のプラグインインスタンス・大量の子プロセス）は **GUI が動いている間は走らせない**。
  走らせるなら `systemd-run --user --scope` で cgroup を切り、RSS を 1 秒間隔で監視して上限で落とす。
- 1 プロセスが GB 級に膨らむ原因の候補は「同一プロセスでの `LoadState` の繰り返し」（プラグイン側の
  解放漏れ）。**chunk を小さくする**のが第一の対策（400 → 32 で max RSS 114 MB を実測）。
- 復帰手順: `systemctl --user restart opencode.service`。デスクトップは hyprland セッションの再ログイン。
