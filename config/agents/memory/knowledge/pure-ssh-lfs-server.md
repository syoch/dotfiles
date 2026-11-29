## TL;DR

- **純 SSH LFS (git-lfs-transfer) が sv01 で動くようになった**。`ssh://syoch@syoch-sv01/srv/git/FLRev` に対して push/fetch/clone すべて純 SSH pkt-line プロトコルで完結（HTTP サーバ不要・API key 不要）。
- **URL 形式に注意**: リモートは `host:/path`（コロン+空ポート）ではなく **`ssh://user@host/path`**。コロン形式は git-lfs の URL パースを壊して `Endpoint=<unknown>` / `missing protocol` になる。
- **bare リポジトリには `core.sharedrepository` を「数値」で書かない**（`git init --shared` は愚かに `1` を書く）。git-lfs-transfer は `group`/`all` という文字列のみ特別扱いし、数値はパーミッション・マスクとして解釈する。`1` → umask 0776 → **chmod 001**（全オブジェクト読み取り不能）となり、batch は `download` を返すのに get-object が `500 internal error` になる。
- nixpkgs の `git-lfs` は **`git-lfs-transfer` コマンドを持たない** → サーバ側には別途 `nixpkgs#git-lfs-transfer`（charmbracelet 実装）を `nix profile install` で配置した（SSH 非対話 PATH が `~/.nix-profile/bin` を含むためこれで通る）。

## status 500 internal error デバッグの実際

- 症状: `git lfs fetch` が全 OID で `LFS: got status 500 ... internal error`、801 回 retry。batch 応答は正しく `download` action を返す。
- 原因: `setPermissions` (cmd.go) が `core.sharedrepository` の数値（`git init --shared` が書く `1`）を「8 進ファイルモード」と解釈 → `umask = 0777 &^ 1 = 0776` → FixPermissions が chmod 001。
- ローカル再現の罠: テスト用 bare ディレクトリ名を `mini.git` にすると cmd.go の `strings.HasSuffix(path, ".git")` が真になり lfsPath が `<dir>/lfs` に変わる（本物の `/srv/git/FLRev` は接尾辞なし → `<dir>/.git/lfs`）。**再現リポには `.git` を付けない**。
- 恒久対策: `git -C <repo> config core.sharedrepository group` に正規化し、既存オブジェクトは `chmod 0660`。
