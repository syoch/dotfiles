---
name: winscp-credential-recovery
description: Use when you must recover or audit credentials, host keys, or cached directory lists from a WinSCP.ini (or PuTTY registry dump) — decrypting stored session passwords, recomputing SSH host-key fingerprints from the stored (e, n) pair, and decoding the CDCache blob. Not for Windows credential-manager or browser password stores.
---

# WinSCP.ini 資格情報の復元・監査

## 目的
WinSCP.ini から「保存パスワード」「SSH ホスト鍵フィンガープリント」「ディレクトリキャッシュ」を
一次情報（winscp 公式ソース）に基づいて復元し、監査レポートにまとめる。

## 判断木
- パスワードだけ欲しい → §1 の復号のみ。付属スクリプト `scripts/decode_winscp.py` で一発。
- 接続して作業したい → §1 で得た値で `ssh`/`sftp`。ただし §4 の未検証事項を必ず確認。
- 監査・報告が目的 → `WinSCP.txt` 形式（§5）で根拠と限界を併記する。
- MasterPassword が有効(`UseMasterPassword=1`) → 復号不可。ユーザーに照会する。

> **注意:** スクリプトの出力（`--json` を含む）には平文のパスワードが含まれる。
> チャット・Issue・ログ・CI の出力に貼らない。復号結果は用が済んだら破棄する。
> この挙動はツールの目的そのもの（code-scanning #1 で指摘、理由付きで dismiss 済み）。

## 手順

### 1. パスワード復号（Simple 暗号）
実装は `scripts/decode_winscp.py`。要点だけ:

- 鍵 = `UserName + HostName`（UTF-8）。セクション名ではない。
- ini 値は 16 進文字列。**2 桁 = 1 バイト**で、復号は
  `v = (~(((hi << 4) + lo) ^ 0xA3)) & 0xFF`
  （`hi`/`lo` はその 16 進 2 桁の上位・下位ニブル。`0xA3` は `PWALG_SIMPLE_MAGIC`）
- 書式: `[0]=0xFF フラグ` `[1]=版` `[2]=平文長` `[3]=shift`
  → shift バイト読み飛ばす → 平文長バイト読む → 残りは乱数パディング
- 平文 = `<鍵><パスワード>`。復号後に**先頭が鍵と一致するか**を必ず検証する。
  一致しなければ鍵違い。WinSCP 本体もこの検証に失敗すると空文字を返す。
- 版 `0x02` は 2 バイト長、`0x01` は「平文 hex」なので別扱い。

自己検証の三種:
1. `key_prefix_ok == True`
2. `平文長 == len(鍵) + len(パスワード)`
3. `全長 == PWALG_SIMPLE_MAXLEN(50) bytes`

3 つ揃えば復号はほぼ確実。

### 2. ホスト鍵 → フィンガープリント
`[SshHostKeys]` の `rsa2@22:host=0x<e>,0x<n>` は PuTTY の `rsastr_fmt`
（= **指数が先、モジュラスが後**）。ssh-keygen 用の公開鍵を作るには:

```
blob = uint32(len("ssh-rsa")) + "ssh-rsa" + mpint(e) + mpint(n)
SHA256 = base64(sha256(blob))  # 末尾 '=' を除く
```
`mpint` は先頭ビットが立っていれば `0x00` を 1 バイト前置する署名形式。
作った blob は `ssh-keygen -lf <(echo "ssh-rsa <b64> x")` で検算できる
（`ssh-keygen -lf` はファイルパスを取るので、`/dev/fd` 経由のプロセス置換は失敗する。
一時ファイルに書いてから渡すこと）。

### 3. CDCache
値は 16 進化された UTF-8 テキストで、**先頭 1 文字 `A` は書式タグ**
（`TRemoteDirectoryChangesCache::Serialize`）。残りは `パス=遷移先` の行リストで、
右辺 `//` は「実在が確認済みのディレクトリ」を意味する。サーバ側の共有構成が読める。

### 4. 未検証事項を必ず切り分ける
- **実機ログインは別問題**。学内網など到達できない環境では TCP が timeout する。
  「復号できた」を「認証成功」と書かない。到達性は
  `timeout 8 bash -c 'cat < /dev/tcp/HOST/22'` などで確認し、結果を明記する。
- ホスト鍵フィンガープリントは ini 内の (e,n) からの**計算値**。サーバ提示鍵との
  照合は別途必要（`ssh-keyscan -t rsa HOST`）。
- ini の値が最新とは限らない（変更後に未保存の可能性）。

### 5. レポート化
出力は「要点 → 復号過程 → ホスト鍵 → 構成 → 運用設定 → 所見 → 検証メモ」の順。
検証メモで「確認できたこと / できていないこと」を分ける。これは必須。

## やってはいけないこと / Gotchas
- **鍵をセクション名やホスト名だけで作る**。必ず `UserName + HostName` の連結。
- **`(a << 4)` を uint8 で切る実装を写す**。Go 版 `winscppasswd` は byte 演算なので
  `(a<<4)+b` が 8bit で溢れるが、C++ 原本は `unsigned char` への cast が最後なので
  値は一致する。移植時は「最後に &0xFF」だけ意識すればよい。ニブルを使う形
  （`(hi<<4)+lo`）が最も安全。
- **`ssh-keygen -lf <(…)`** は `/proc/self/fd` を公開鍵として読めず失敗する。一時ファイル必須。
- **平文パスワードをレポートに書いたまま git 管理ディレクトリへ置く**。親ディレクトリが
  リポジトリ直下だと `git status` に出る。まず `.gitignore` を確認する。
- 端末に `set -x` を入れたまま復号コマンドを流すと資格情報がログに残る。
- CDCache を「パスワードのヒント」として過信しない。`//` は実在フラグであって
  権限の証明ではない。

## 参照
- https://github.com/winscp/winscp — `source/core/Security.cpp`, `source/core/SessionData.cpp`,
  `source/putty/crypto/rsa.c`, `source/putty/windows/storage.c`, `source/core/RemoteFiles.cpp`
- https://winscp.net/eng/docs/faq_password （公式 FAQ: 復号は仕様上可能）
- `scripts/decode_winscp.py` — 本スキルの実装（`--json` で機械可読出力）
