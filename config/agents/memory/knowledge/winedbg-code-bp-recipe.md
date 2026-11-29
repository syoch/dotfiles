# winedbg: wine 上の自前 exe でコード BP を使うレシピ

## TL;DR
wine-11.0 の winedbg は主 exe（PE）のコード BP を完全にサポートする。「動かない」と見えるのは (1) 初回停止時の Deferred 拒否、(2) thunk アドレスの誤認、(3) 無ヒット BP の teardown ノイズ、の混同。ntdll アンカー BP 手法で任意モジュールの任意アドレスに BP を置ける。

## レシピ（ntdll アンカー BP 手法）

1. 初回停止は wine-loader 段階（`ntdll+0x10d61`）。この時点で BP を設置できるのは **ロード済み（`COFF`）の ntdll のみ**（他モジュールは `Deferred` で拒否/不活性化）。
2. **ntdll base + LdrLoadDll RVA** に BP（LdrLoadDll RVA は prefix の `windows/system32/ntdll.dll` の export テーブルから導出。peparse 的に AddressOfNameOrdinals を使うこと — `functions 配列 + 2*i` はバグ）。
   - 実測: ntdll base = 0x6ffffff30000（wine-11.0、3 run 安定）、LdrLoadDll RVA = 0x15bc0 → `break *0x6ffffff45bc0`
3. `continue` → LdrLoadDll ヒット。この時点で依存 exe は `Dwarf-5`（フルロード＋シンボル認識）状態 → **任意モジュールの任意アドレスに BP 設置・ヒット可能**。
4. 以後は通常のデバッグ（`info share` で base 確認 → `break *<base+rva>` → `continue`）。

## 既知の罠

- `break main` は **wine-loader の main（host ELF）** に解決する。自前 exe の関数は生アドレス指定が確実。
- MinGW ビルドの exe は import 呼び出しを **.idata thunk 経由でない**（直接 `call [rip+IAT]`）ことがある → thunk アドレスに BP を置いても永遠に無ヒット。実行保証済みアドレス（`bt` の戻りアドレス等）で検証する。
- **無ヒット BP はプロセス終了時に "Invalid address (0x...) for breakpoint N, disabling it" と表示される（teardown ノイズ）**。これを「設置失敗」と誤読しないこと。設置失敗（Deferred への即時拒否）は別メッセージ（"can't set breakpoint" + defer ヒント）。
- wine 系 DLL にシンボルなし（`break kernel32!LoadLibraryA` → "No symbols found"）。RVA は PE export から導出。
- gdb 経路（`winedbg --gdb`）は solib event SIGTRAP で inferior 即死で使用不可。
- 非対話実行は `winedbg "Z:\...exe" <args> < cmds.txt > out.log 2>&1`（1 行 1 コマンド）。

## 実証ログ

/home/syoch/work/FLRev の .agents/worklog の write-path 記録、
/tmp/opencode/FLRev/lead/dbg2/report.md（probes A-D）。
