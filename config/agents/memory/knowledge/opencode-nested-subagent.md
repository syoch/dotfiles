# OpenCode V2 で subagent を入れ子にする（nested subagent）

## TL;DR
**できる**。ただし2つの条件を両方満たす必要がある。(1) `experimental.subagent_depth` を 2 以上にする（既定 1 では子から spawn 不可）、(2) 子に使うエージェントの `subagent` 権限を `allow` にする（組み込みの `general`/`explore` は **`subagent * deny`** が既定）。片方だけでは「子に `subagent` ツール自体が現れない」という分かりにくい失敗になる。実測で 3 世代（親 → 子 → 孫）が動作した。

## 仕組み（ソースで確認）
- ツール名は **`subagent`**（内部/旧名は `task`。`rl()` が `task`→`subagent` に写像する）。V1 系の記事にある `task` は V2 では `subagent`。
- 深さ判定は spawn 実行時のみ：
  ```js
  let O=D, R=0; while(O.parentID) R++, O=parent(O.parentID);   // 祖先の数
  let F = subagent_depth ?? 1;
  if (R >= F) throw "Subagent depth limit reached (F). Increase experimental.subagent_depth ..."
  if (agent.mode === "primary") throw "Agent X cannot run as a subagent"
  ```
  → `subagent_depth` は「**祖先の数**の上限」。トップレベル(R=0)は `0>=F` が偽なので spawn 可、子(R=1)は `F=1` だと `1>=1` で拒否。
- **ツールの公開自体はこのガードとは別**。`subagent` ツールは `tool.transform` で無条件に登録されるが、**権限で deny されていると一覧に出ない**（子が「ツールが無い」と報告するのはこれ）。

## 設定（プロジェクト `opencode.json` で動いた実例）
```json
{
  "$schema": "https://opencode.ai/config.json",
  "experimental": { "subagent_depth": 3 },
  "agents": {
    "general": {
      "permissions": [
        { "action": "subagent", "resource": "*", "effect": "allow" }
      ]
    }
  }
}
```
- キーは **`agents`**（`agent` ではない）。`opencode debug agents` で反映を確認できる
- `permissions` は**追記**される（既存の `subagent * deny` の後ろに allow が入り、後勝ちで通る）
- グローバル設定（`~/.config/opencode/opencode.json`）は home-manager 管理で read-only のことがある。その場合は**プロジェクト側の `opencode.json`** に置く（`opencode debug config` に `document <cwd>/opencode.json` として出れば読まれている）

## 実測結果（3世代の証明）
`opencode run --standalone --auto` で親に「子を spawn させ、その子に孫を spawn させる」と指示し、返ってきたセッションIDの連鎖で確認：
```
親（このセッション）
 ├─ ses_e08abb058ffe0lIGw39AHpgVbN  (general)   ← 子
 │   └─ ses_e08aba543ffe397Uc1a4refym0 (explore) ← 孫 → "LEAF_42 42"
```
- `subagent_depth: 2` では**子が spawn できない**（孫なし）ことも実測
- `subagent_depth: 3` + `subagent allow` で**孫まで到達**

## 落とし穴
- **子の自己申告を鵜呑みにしない**。「私は spawn できる」と言っても、実際に孫が走った証拠（孫のセッションIDと本文）を取る。逆に「ツールが無い」も、権限 deny の結果であって機能欠如ではない
- `mode: primary` のエージェントは **subagent として spawn できない**（`Agent X cannot run as a subagent`）。`mode` は `primary`/`subagent`/`all` の3種
- `opencode debug agents` の `permissions` を読むと、組み込みの `general`/`explore` に `subagent * deny` が見える。ここが「なぜ孫が作れないか」の一次情報
- `opencode run` は非対話なので、深い入れ子の確認は `--format json` で tool 呼び出しを拾うと確実
- 既定の deny を外すのは**セキュリティ的に緩める**行為（子が勝手に増殖しうる）。depth は必要最小限にする
