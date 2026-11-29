---
name: git-worktree
description: Use when creating, merging, or repairing git worktrees: the fix-and-merge cycle, the prune hazard inside containers, and recovering when .git/worktrees metadata vanishes. Not for ordinary branch work in a single checkout.
---

# git-worktree

worktree を使った隔離作業と、その破損からの復旧。

## 判断

```
worktree で何をしたい？
├─ 小さな修正を別ブランチで直して戻す → references/worktree-fix-merge-cycle.md
├─ コンテナ/VM からホストの repo を触る → references/worktree-prune-hazard.md（先に読む）
└─ .git/worktrees が消えた/壊れた → references/worktree-admin-dir-loss-forensics.md
```

## 参照

| `references/worktree-fix-merge-cycle.md` |
| `references/worktree-prune-hazard.md` |
| `references/worktree-admin-dir-loss-forensics.md` |

## やってはいけない

- **ホスト repo をコンテナに mount したまま `git worktree prune` を実行しない**（全登録が消える）
- worktree 内で `git worktree add` をネストしない
- 壊れた管理情報を消す前に、working tree の実体が残っているか確認する
