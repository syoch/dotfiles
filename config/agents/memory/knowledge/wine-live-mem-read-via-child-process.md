# wine プロセスのライブメモリをリードする確実経路（yama ptrace_scope=1 環境）

## TL;DR
wine プロセスのライブメモリは、対象を**自分の子として起動する子プロセス方式**で読む（yama ptrace_scope=1 でも非祖先からは `/proc/pid/mem` が EPERM のため）。`SIGSTOP` 後に `/proc/<pid>/mem` を `os.pread` でスキャンする。参照実装は FLRev `/tmp/opencode/FLRev/dump/host_scan6.py`。

## 目的（1行）
デバッガ不要で wine 上プロセス（FL64.exe 等）のライブメモリを読み、オブジェクトの実測値を取る。

## 判断木
- 対象プロセスを**自分の子として起動できる** → 子プロセス方式（下記。推奨・確実）
- sudo 不可・ptrace_scope=1 → 非祖先からの /proc/pid/mem は EPERM。gdb/winedbg の attach も不可。
  winedbg launch モードの初期 stop は不安定（FL が auto-run してコマンドを処理しないセッションがある）。
- sudo 可 → `echo 0 > /proc/sys/kernel/yama/ptrace_scope` でも可だが、子プロセス方式の方が環境を汚さない。

## 推奨手順（実測済み・FLRev dump/host_scan6.py が雛形）
1. Python ホストスクリプトが `subprocess.Popen(["bash","-c", ...])` で wine アプリを起動
   （`exec wine app.exe` で pid 維持 → python → bash/wine-loader → start.exe → 対象、の祖先鎖が保たれる）
2. 対象 pid を pgrep + /proc/*/status の PPid 鎖で特定（祖先であることを確認）
3. ロード完了待ち（ウィンドウタイトルを xdotool で poll、+15s settle）
4. `os.kill(pid, SIGSTOP)` → `os.open(f"/proc/{pid}/mem", O_RDONLY)`（祖先なら成功）
5. maps の rw 領域を 4MB チャンクで `os.pread` → `bytes.find(struct.pack("<Q", KEY))` で
   8B LE パターン（vtable/classref ポインタ）を検索 → ヒット=オブジェクト実体
6. 解析後は必ず `SIGCONT`（放置すると wine がフリーズしたまま残る）

## やってはいけないこと / Gotchas
- **PE の VA→runtime 変換は `base + (VA - ImageBase)`**。`base + VA` と書くと 0x400000 ずれて
  スキャン 0 hit になる（FLRev で実害発生。winedbg 時代の BP 計算は正しかったのに、スキャンキーで
  ミスした例あり）。runtime→VA は逆に `addr - base + ImageBase`。
- Delphi クラス名は PE を直接読めば取れる（Ghidra 不要）: VMT-0x88 の qword = className
  ShortString へのポインタ。`pefile` か手書きセクションパーサで VA→file offset。
  Ghidra VA 表記と RVA の混同（VA=RVA+0x400000）にも注意。
- `pkill -f` / `pgrep -f` は自 shell の cmdline にマッチして自爆する。`pgrep -x` で個別 kill。
- winedbg を使う場合の実測知識: `break *<addr>`（`*` 必須）、continue は `cont`（`C` は不可）、
  stop 時に fifo の全 pending 行を一括処理する（「1 stop=1 行」の錯覚に注意）、cmdline は分離引数。
- スキャン対象は rw 領域のみでよい（FL64 で ~440MB、数秒）。

## 参照
- 適用例: FLRev `/tmp/opencode/FLRev/dump/host_scan6.py`（TTestPlug/TModularPlugin オブジェクト列挙）
- yama: `kernel.yama.ptrace_scope=1` は「祖先のみ ptrace 可」
