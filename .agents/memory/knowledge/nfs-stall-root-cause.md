# sv01 NFS 書き込み stall の切り分け

## TL;DR

NFS 転送中に応答が止まるのはネットワークではなく、/srv/NAS の btrfs トランザクションコミットが export の sync 書き込み完了を待たせているため。切り分けは nfsiostat の write avg exe と btrfs commit_stats の max_commit_ms を突き合わせる。

## 判断基準

- nfsiostat の write avg exe が数秒〜18 秒ならサーバ側ストレージ待ち。RTT は 3〜30ms なので経路は犯人ではない。
- /sys/fs/btrfs/<uuid>/commit_stats の max_commit_ms が同じオーダーなら btrfs commit が直接の原因。
- nfsd threads が 8 のままだと書き込みキューが積み上がる。/proc/fs/nfsd/threads と pool_stats で確認する。
- Tailscale 経由でも direct で RTT 3ms ならリンクは健全。NFSv4 client の detach/attach は副作用として現れる。

## 対処のトレードオフ

- services.nfs.server.nproc を 8→32 にすると同時処理は改善するが commit 待ち自体は残る。
- export を sync→async にすると速くなるが、サーバクラッシュ時に未コミットデータが失われる。
- btrfs の commit= 延長はコミット頻度を下げるが、クラッシュ時の損失窓が広がる。
- 採用した方針: nproc=32 とマウントオプション timeo=100/retrans=2 を維持する。systemd の reload 時に remount エラーが出ることがあるが、初期マウントと手動 remount では受け付けられるため実害はない。
