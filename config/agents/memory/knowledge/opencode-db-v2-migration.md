## TL;DR
opencode V2 移行時に `opencode2.db`（旧スキーマ）が作られ、その後 `opencode.db`（新スキーマ）にマイグレーションされた。残骸の `opencode2.db` は削除してよい。

## 詳細
実機確認（opencode v2.2.5）:
- 現役: `~/.local/share/opencode/opencode.db` — プロセスが `opencode.db` + `-wal` + `-shm` を開いている（`/proc/<pid>/fd` で確認）。新スキーマ 31 テーブル（`blob`, `instruction_*`, `job`, `schedule`, `session_v2`, `session_inbox`, `worktree` 等）、session 96。
- 残骸: `opencode2.db` — mtime/ctime が V2 移行コミット（79c8b73）直後で停止。旧スキーマ 23 テーブル（`data_migration`, `session_input`, `session_part`, `talk_bind` 等）、session 114。
- `OPENCODE_DB` 環境変数は opencode.service ではなく `harness-feedback-scan`（oneshot）に設定されている。opencode 本体の DB パスはバージョンのデフォルトに依存。

なぜバイト数が完全に同じだったか:
両方とも page_size=4096, page_count=920,223 = 3,769,233,408 bytes。SQLite は削除/マイグレーションでページをファイルに返さず freelist に残すため、ページ数（＝ファイルサイズ）は増えても減らない。`freelist_count` は opencode.db=189,070 / opencode2.db=138,046 で中身は別。同じサイズは「コピー」ではなく「同じ起点からマイグレーションした」証拠。

対処: `opencode2.db` + `-wal` + `-shm` を削除して 3.5GiB 回収（/home 98%→91%）。削除前に `/proc/<pid>/fd` で現役 DB を確認すること。
