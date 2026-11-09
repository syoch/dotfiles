# このホストのメモリ上限と、OOM がデスクトップを巻き込む件（実測）

ホスト: 14 GB RAM / 23 GB swap。GUI（VSCode `code`・firefox・containerd）が常時 8–9 GB 使用。

## 実測（2026-10-30, FLRev の probe 実行中に 2 回）

| 時刻 | 何が起きたか |
|---|---|
| 07:53:43 | `flhost.exe` 1 個が **anon-rss 9.69 GB**（total-vm 33.8 GB）→ `global_oom` で `opencode.service` の cgroup ごと kill。エージェントサーバ全停止 |
| 08:14:34 | `systemd-oomd` が OOM killer を起動 → **最初の犠牲者は `code`**（`wayland-wm@hyprland.desktop.service` 内、oom_score_adj=300）＝ **デスクトップ環境が落ちた**。続いて `flhost.exe`（2.4 GB, oom_score_adj=200）が kill |

## 教訓（次に同じことをしない）

- **`systemd-run --scope -p MemoryMax=6G` は無意味**。14 GB のうち 9 GB が GUI で埋まっている状況では、
  scope が 6 GB に達する前にカーネルが **`constraint=NONE` の global OOM** を発動し、無関係な
  プロセス（デスクトップの `code`）から殺す。**MemoryMax は「空きメモリより十分小さい値」**
  （このホストなら **1.5 GB 以下**）にし、`MemorySwapMax=0` を付けて scope 自身を先に OOM させる。
- 重い wine 作業（多数のプラグインインスタンス・大量の子プロセス）は **GUI が動いている間は走らせない**。
  走らせるなら `systemd-run --user --scope` で cgroup を切り、RSS を 1 秒間隔で監視して上限で落とす。
- 1 プロセスが GB 級に膨らむ原因の候補は「同一プロセスでの `LoadState` の繰り返し」（プラグイン側の
  解放漏れ）。**chunk を小さくする**のが第一の対策（400 → 32 で max RSS 114 MB を実測）。
- 復帰手順: `systemctl --user restart opencode.service`。デスクトップは hyprland セッションの再ログイン。
