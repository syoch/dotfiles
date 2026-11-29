# opencode DB による生成物の帰属調査

## いつ使うか

- あるプロジェクトの作業で作られた `/tmp` などのファイルを特定したい。
- どのセッションがどのファイルを作ったかを**証拠で**示したい。
- 後片付けで「削除してよい / 要判断 / 触らない」を分類したい。
- 名前や mtime の推測ではなく、記録に基づいて絞りたい。

## 前提

- DB は `~/.local/share/opencode/opencode.db`。**読み取り専用で開く**（`file:...?mode=ro`）。
- `opencode2.db` は複製。書き込み先は `opencode.db`。
- `opencode db` サブコマンドは現行 CLI に無い。sqlite3 を直接使う。
- DB が 3.7 GB でも `part` の走査は速い（`data like '%<prefix>%'` の全走査が実測 1.7 秒）。

## スキーマ

- `session(id, title, directory, time_created, time_updated)`
- `part(id, message_id, session_id, time_created, time_updated, data)`
- **`part` に `type` 列は無い。** 種別は `data`（JSON）の中にある。
- ツール呼び出しは `data` の `"tool"` と `state.input` に入る。

## 手順

### 1. 対象セッションを決める

```sql
select id, title, directory from session
where directory like '%<project>%' or title like '%<project>%';
```

### 2. 「作成/更新した」ファイルを取り出す

`data` から次の 2 つを正規表現で拾う。

- write / edit ツール: `"filePath": "<path>"`
- bash の出力リダイレクト: `> <path>` / `>> <path>`

```python
import re, sqlite3
con = sqlite3.connect("file:/home/<user>/.local/share/opencode/opencode.db?mode=ro", uri=True)
fp = re.compile(r'"filePath"\s*:\s*"([^"]+)"')
redir = re.compile(r">>?\s*([^\s;|&'\")]+)")
created = {}
for sid in target_sessions:
    q = "select data from part where session_id=? and data like ?"
    for (data,) in con.execute(q, (sid, f"%{PREFIX}%")):
        for p in fp.findall(data) + redir.findall(data):
            created.setdefault(p, set()).add(sid)
```

### 3. 「参照した」ファイルも拾う（作成漏れを補う）

`data` 全体からパスを拾う。読み取り参照も含むので、作成物より広い集合になる。

```python
anyref = re.compile(r"/tmp/opencode/[A-Za-z0-9._@%+/=-]+")
```

### 4. プロジェクトへ帰属する

`session.title + session.directory` を小文字にしてプロジェクトを判定する。

- そのプロジェクトだけが参照 → **専有**（移動・削除の候補）
- 複数プロジェクトが参照 → **共有**（触らない。別プロジェクトが壊れる）
- 参照が無い → 対象外

`directory` を優先して見る。タイトルにプロジェクト名が無いセッションがある。

### 5. 分類して出力

| 分類 | 意味 | 扱い |
|---|---|---|
| 作成物 | write/edit かリダイレクトで書かれた | 削除候補 |
| 参照のみ | 読まれただけ | 要判断 |
| 共有 | 他プロジェクトも参照 | 触らない |

## 同梱スクリプト

- `scripts/attribute.py <path-prefix> [project-substring]`
- 上の 1〜5 をまとめて実行し、**専有 / 共有 / 参照のみ** を出力する。
- 例: `python3 scripts/attribute.py /tmp/opencode procon`

## 検証

- 削除の前に、リポジトリや `.private/` に同一ファイルがあるかを **md5** で確認する。
- `basename` 一致 + md5 一致で「コピー済み」と判定できる。
- 移動の衝突は、md5 一致なら統合、不一致なら `<name>.from-tmp` に改名する。

## 落とし穴

- **`curl -o` / `wget` のダウンロードは拾えない。** リダイレクト抽出は `>` のみ。件数は下限になる（例: `japan-latest.osm.pbf`）。
- **`bunx` / `npx` の内部キャッシュも拾えない**（`/tmp/bunx-*`, `/tmp/bun-node-*`）。キャッシュ先のパスは**セッション本文に一度も現れない**（ツールが内部で決める）ので、DB では帰属不能。内容（例: `bunx @openchamber/web@latest` なら `web@latest/`）と mtime で判断する。
- **現行セッション ID を API で取れない。** 自分自身を消さないよう KEEP リストを明示する。
- **`opencode export --pure` は現行 CLI に無い。** 正しくは `opencode session export`。export は要約・compaction・孤立メッセージを省く。
- **壊れたシンボリックリンク**で `getsize` / `getmtime` が例外になる。握って続行する。
- **`du` は同一実行内でハードリンクを重複排除する。** 親と子を同時に測ると子が過小に見える。分けて測る。
- **`pgrep -f <name>` は自分のコマンドラインに一致する。** `ps -ef | grep` で確認する。
- 移動は `shutil.move` を使う。`os.replace` はファイルシステムをまたぐと失敗する。
- `procon` のような親ディレクトリ自身を移動対象に含めない（自分の中へ移動しようとして落ちる）。

## 実測例（2026-10-18 procon）

- procon の 23 セッションで `/tmp/opencode` 直下の作成物 **240 件 / 1.99 GB** を特定した。
- 全セッション横断で **2121 名**を参照、うち「procon のみ」**139 件**を分離できた。
- 「作成物」だけでは足りない。参照だけのファイルが大量に残る（画像、OSM セル、計測 JSON など）。

## 全プロジェクト横断の帰属（2026-10-19 追加）

1 プロジェクトに絞る前に全体像を見る。他プロジェクトのセッションも同じ `/tmp` を触る。

### プロジェクト名の決め方

1. `session.directory` から決める。
2. **`ghq/github.com/<org>/<repo>` は index 6 が repo。** index 5 は org で、複数プロジェクトが 1 つに潰れる。
3. セッションの title に目的の名前が入っていれば、そのプロジェクトへ寄せる。subagent は親の directory を引き継ぐため、title を見ないと取りこぼす。

### 帰属なしのファイルは内容で判定する

DB 帰属は「本文にパスが現れた」ものだけ拾う。次は拾えない。

- `curl -o` / `wget` のダウンロード
- スクリプトが内部で決めるパス
- リダイレクトを伴わない生成

そこで**内容署名**で拾う。procon の例を示す。

| 署名 | 意味 |
|---|---|
| `mode_profiles` `MODE_PROFILES` | モード定義 |
| `trimOSMData` `CrossConvert` `fold2Degree` `transientSplit` | グラフ構築 |
| `CalculateCost` `cost_calculator` `混在スコア` | コスト計算 |
| `幅員` `GSI` | 国土地理院 |
| `z-procon-main` `path-find` `OSM_CACHE_DIR` | 実行痕跡 |

### 短い署名は誤マッチする

`e14` `gsi` `osm` `tile` `perf` `srv` `boots` はバイナリや無関係な文書にも当たる。

- バイナリは読まない（先頭 8 KB に NUL があれば除外する）。
- 署名に重みを付け、合計がしきい値（実測 6）を超えたものだけ拾う。
- 拾ったら**先頭 200 文字を目視**して確認する。

### 実例（2026-10-19 procon）

- `/tmp/opencode` 直下 293 エントリのうち procon は **79 件 / 14.6 MB** だけだった。
- DB 帰属だけでは 1.1 MB しか出ず、内容署名で 14.6 MB まで回復した。
- `tree.json`（2.9 MB ×2）は `anomalyco/opencode` の tree、`.79def*.so`（399 MB）は miniaudio だった。**名前で判断すると誤る。**

### 相対パスの参照を拾う（重要）

`cd /tmp/opencode` したセッションは `head -40 taka.txt` のように**相対名で参照する**。
フルパス `/tmp/opencode/<name>` の検索では**丸ごと漏れる**（実測で 20 件）。

- 名前トークン（4 文字以上）を `re.findall` で拾い、ディスク上の名前と交差させる。
- `session_id` を先にプロジェクトで絞ってから走査する（全 `part` × 全名前は遅すぎる）。
- 短い一般語（`poster` `patches` `build.log` `diag.mjs`）は誤マッチする。**文脈を目視**する。
- 同名の別ファイルに注意する（`diag.mjs` の参照が `/tmp/opencode/pf-repro/diag.mjs` を指していた例）。

## 落とし穴（追記）

- **`opencode-stable.db` は空。** 本物は `opencode.db`。空の DB を読むと「帰属セッションなし」と誤答する。
- **`opencode2.db` は壊れている**（`database disk image is malformed`）。
- `du -sh A B` で親子を同時に測ると、片方が過小に見える（同一実行内の重複排除）。
- 壊れたシンボリックリンクがあると `os.stat` が落ちる。握って続行する。
