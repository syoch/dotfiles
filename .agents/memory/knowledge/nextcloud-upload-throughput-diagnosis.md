# NextCloud アップロード速度の切り分け

## TL;DR

見かけのアップロード速度は実ネットワーク速度ではない。NextCloud のブラウザ/クライアントはチャンクを PUT した後に MOVE で最終ファイルへ結合するため、同じデータをストレージに 2 回通す。実効速度は転送速度の約半分になりやすい。原因を決めつける前に「ネットワーク/TLS PUT」「ストレージ書込み」「MOVE 結合」を別々に測る。

## 測定の判断基準

- 単一PUT（例: 128 MiB を /index.php/login に POST）でネットワーク+TLS の上限を測る。ここが遅ければ経路や暗号化が原因。
- ストレージには bs=8K と bs=1M で fdatasync 付き書込みを試し、小ブロックで極端に落ちなければ FS リトライは犯人ではない。
- 同一 FS 内の read+write（チャンク结合相当）を測り、MOVE の時間と比較する。
- チャンク PUT → MKCOL → MOVE を一連で再現すると、転送と结合の合計時間から実効速度が説明できる。
- クライアント IP と ip route get を必ず見る。LAN 名解決でも Tailscale の table 52 が main より先に引かれると WireGuard 経由になる（desktop には priority 105 の main 优先ルールが無い）。ただしこれは 20 MB/s 前後で出るため、7 MB/s 級の主因とは限らない。
- h1 と h2 を比較する時は ipv6 経由（Cloudflare）へ落ちないよう -4 と --resolve で接続先を固定し、curl -T - の chunked + Content-Length 併用による 400 を避けるため実ファイルを -T に渡す。

## HTTP/2 フロー制御とスコープ

- nginx 1.25 以降は SNI で ALPN を選ぶため、同じ IP:port でも vhost ごとに http2 on/off を変えられる。全 vhost で揃える必要はない。
- http2_body_preread_size は srv_conf で SETTINGS_INITIAL_WINDOW_SIZE を決めるため、同一 listen の接続全体に波及する。避けるなら client_body_buffer_size（http/server/location の汎用コア設定）を対象 vhost だけに置く。
- fastcgi_request_buffering off の経路では ngx_http_v2_read_request_body() が client_body_buffer_size 分の WINDOW_UPDATE を即座に送るため、vhost 単位で 64 KiB ウィンドウの天井を緩められる。
- h2 の 64 KiB 天井が隠れるほどストレージが遅い（btrfs commit が数十秒）場合は、h1/h2 の差だけではボトルネックを語れない。必ず commit_stats と併せて見る。
