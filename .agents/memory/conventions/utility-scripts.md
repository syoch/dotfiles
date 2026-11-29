# dotfiles の単機能スクリプト（skill ではなく資料）

`scripts/` 配下の「1 コマンドで完結する」ツール。手順を持つ skill にはしない
（モデルが自分で選ぶ余地がなく、呼ぶだけなので）。リポジトリルートで実行する。

| コマンド | 用途 |
|---|---|
| `scripts/batt` | BAT0 の状態（Charging/Discharging）と残量 % |
| `scripts/follow-link <link>` | シンボリックリンクの連鎖を `* link` → `--> target` で表示 |
| `scripts/follow-ppid <pid>` | `/proc/<pid>/stat` の第 4 フィールドを辿り親チェーンを表示 |
| `scripts/cleanup` | 壊れた `/nix/var/nix/gcroots/auto` を削除 → `nix store gc` / `nix-collect-garbage -d` / `nix store optimise` |
| `scripts/check-cjk` / `scripts/check-pptx-cjk` | 生成物の CJK 文字化け検査 |
| `scripts/nc-resolve-file` / `nc-list-dir` / `nc-fetch-file` | sv01 の NextCloud 上のファイル調査 |
| `scripts/ocdb [-j] "SQL"` | opencode DB への **読み取り専用** SQL（`-readonly`、`OPENCODE_DB` で切替） |
| `scripts/db-maintenance` | DB の checkpoint + `VACUUM INTO` + 差し替え（opencode 停止必須） |

注意:
- `scripts/cleanup` は `sudo rm` を含む。壊れたリンクの実体が無いことを確認してから。
  実行中に `./result` が消えると次回の cleanup が壊れる（`nix/nix-gc-keep-result-link` 参照）。
- skill として残しているのは「判断・落とし穴・複数ステップ」を持つものだけ
  （例: `db-maintenance`, `update-nix-on-droid`）。
- `scripts/ocdb` はサーバーが DB を掴んだままでも安全なように常に read-only。
  `sqlite3` は HM の `home.packages`（`pkgs.sqlite`）で入る。
