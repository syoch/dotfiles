# session-map

`/tmp/opencode` のような作業ディレクトリについて、「どのセッション／どのプロジェクトが
どのファイルに紐づくか」を可視化する単一 HTML のビューア。依存なし（バニラ JS、CDN なし）。

入力は `tmp-map.py`（dotfiles の `/tmp` 作業で使った帰属スクリプト）が出力する JSON:

```json
{
  "generated_at": "...", "prefix": "/tmp/opencode",
  "counts": { "entries": 188, "sessions": 96, ... },
  "sessions": { "ses_...": { "title": "...", "directory": "...", "project": "dotfiles" } },
  "entries": [
    { "name": "procon", "kind": "dir", "bytes": 986000000, "mtime": "...",
      "created_by": ["ses_..."], "referenced_by": ["ses_..."],
      "observed_in_listing": ["ses_..."], "projects": ["dotfiles", "procon"] }
  ]
}
```

## 使い方

- **そのまま開く**: `index.html` をブラウザで開き、JSON をウィンドウにドラッグ&ドロップ
  （`file://` では `fetch` が使えないため、自動読込は効かない）。
- **ローカルで配信**: このディレクトリに `data.json` を置いて
  ```bash
  python3 -m http.server 8788 --directory tools/session-map
  ```
  `http://127.0.0.1:8788/` が `data.json` を自動で読む。

## 見方

- **Projects / Sessions**: ファイル数・バイト数で並ぶ。バーの色は関係の強さ
  （`created` = write/edit・リダイレクト / `referenced` = パス参照 / `observed` = 一覧出力などの裸名の言及）。
  行をクリックすると、その project / session で Entries を絞り込む。
- **Entries**: 名前・バイト数・mtime・project・関係で絞り込み／並べ替え。関係タグにホバーすると
  セッション ID とタイトルが出る。
- `observed` は弱い証拠（同名の別ファイルを取り違える可能性がある）。`created` > `referenced` > `observed` の順で信頼する。

## 注意

- `data.json` はセッション ID・タイトル・パスを含む実行時データなので **git 管理外**
  （`.gitignore` 済み）。配布する場合は各自の JSON を用意する。
- 集計は「1 エントリ 1 プロジェクト」ではなく、**そのエントリに触れた全プロジェクトに計上**する。
  そのため大きな共有ディレクトリ（例: `procon/`）は複数プロジェクトのバイト数に重複して乗る。
