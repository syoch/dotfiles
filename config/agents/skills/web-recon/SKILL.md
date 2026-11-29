---
name: web-recon
description: Use when doing web pentest reconnaissance or OSINT on a domain: subdomains (CT logs, brute force, public infra repos), DNS/WHOIS, port and HTTP fingerprinting, origin discovery, and Cloudflare Access coverage checks (302 protected vs 530 origin-direct). Not for a single whois or curl lookup.
---

# web-recon

ドメインの外部面を棚卸しし、守られている経路と漏れている経路を機械的に切り分ける。

## 判断

```
何を知りたい？
├─ ホストの全体像 → 手順 1〜3（DNS / WHOIS / サブドメイン 3 経路）
├─ どのポートで何が動くか → 手順 4〜5（ポート → HTTP 指紋）
├─ オリジンの場所 → 手順 6（逆引き・Host ヘッダ・SNI）
└─ Access で守られているか → 「CF Access の判定」
```

## 手順

1. **DNS の基準**：A/AAAA/MX/NS/TXT/CNAME/SOA を取得。DNSSEC・SPF/DMARC/CAA を見る。
   `dig AXFR` は 1 回だけ試す（通常は拒否）。
2. **WHOIS**：登録日・プライバシー状態を記録（`nix-shell -p whois` が必要な場合あり）。
3. **サブドメインは 3 経路を突き合わせる**（どれか 1 つでは必ず漏れる）
   - CT ログ：crt.sh / certspotter（**ワイルドカード証明書はホスト名を隠す**ので記録する）
   - 総当たり：`host -t A $s.$domain` を回す
   - **公開インフラ repo**：dotfiles / infrastructure / cloudflared 設定を grep し、
     **commit 履歴も辿る**（廃止済み vhost・DDNS 名が残る）
4. **ポート**：`timeout 2 bash -c "echo > /dev/tcp/IP/PORT"` を厳選リストで。
5. **HTTP 指紋**：`curl -k --max-time 12 -A 'Mozilla/5.0' -o /dev/null -w '%{http_code} %{redirect_url}'`。
   `<title>` と `/status.php`・`/healthz`・`/api/v1/version` などの識別パスも見る。
6. **オリジン探索**：全 IP の逆引き、生 IP への `-H "Host: ..."`、`openssl s_client -servername` の SNI 検査。
7. **GitHub OSINT**：`api.github.com/users/<u>/repos`、gist、org、homepage、コード検索。

## CF Access の判定

**状態コードの差分が判定器**（オリジンが落ちていても効く）。

| 応答 | 意味 |
|---|---|
| **302** → `/cdn-cgi/access/login` | Access で保護されている |
| **530** | **Access の対象外＝オリジン直通**（トンネル停止中でもこの差が出る） |
| 200/401/403/404 | オリジンが生きている。アプリ層の認証を別途確認 |

1. 候補パスを `curl -s -k -A "Mozilla/5.0" -o /dev/null -w "%{http_code}"` で一括比較する。
   `/api/*` の**プレフィックス単位**で切れ目が出る（例：`/api/control/*` だけ 530）。
2. 機密ファイル：`.git/HEAD`、`.env`、`config.json`、`backup.tar.gz`、`server-status`、`_app/immutable`。
   `-w "%{http_code} %{size_download}"` で大きさも記録する。
3. ソースが公開なら、ルート登録と認証依存（Bearer/admin）を grep して裏付ける。
4. レポート直前に**同じ差分を再実行**する（オリジンの状態は変わる）。

## やってはいけない

- **1 経路の結果だけでサブドメインを確定しない**（CT・総当たり・repo の 3 つを突き合わせる）
- **530 を「無認証で侵害可能」と即断しない**。アプリ層の認証があれば深刻度は下がる
- `-k` とブラウザ UA を省かない（CF は空 UA を 403 する）
- CDN の IP だけでオリジンのポートを語らない（エッジは 80/443/8443 しか開かない）
- 単発の `whois` や `curl` 1 回でこの skill を使わない

## 検証

- サブドメインは HTTP 応答（status と redirect 先）で再確認してから記録する
- ポートは開閉ではなく**応答内容**でサービスを同定する
- 主要な発見は 2 つ以上の情報源で裏を取り、レポート直前に再現する
