---
name: pr-review
description: Use when reviewing or repairing GitHub pull requests: posting inline review comments, fixing stacked PRs whose base moved after a squash merge, or reading a repository without cloning. Not for local-only branch work.
---

# pr-review

GitHub PR のレビュー投稿と、スタック PR の修復。

## 判断

```
PR に対して何をする？
├─ 行コメント付きレビューを投稿 → references/gh-pr-inline-review.md
├─ base 変更で差分が膨らんだ / CONFLICTING → references/stacked-pr-rebase.md
└─ clone せずにリポジトリを読む → references/explore-github-repo.md
```

## 参照

| `references/gh-pr-inline-review.md` |
| `references/stacked-pr-rebase.md` |
| `references/explore-github-repo.md` |

## やってはいけない

- **根拠のない指摘をしない**（行コメントには該当行と理由を書く）
- **squash merge 後の base 変更を rebase で直す前に、tree hash で無損失を確認**する
- PR 本文を読まずに差分だけ見て承認しない
