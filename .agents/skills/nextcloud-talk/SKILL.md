---
name: nextcloud-talk
description: Use when operating or integrating NextCloud Talk: occ bot/room commands and the spreed 25 webhook contract (signatures, payload, timeouts, bot-to-bot limits).
---

# nextcloud-talk

This skill bundles 2 related procedures. Read only the reference that matches the situation.

## いつ使うか

- calling talk:* occ commands or debugging occ argument/permission errors
- building or debugging a bot webhook bridge

## 手順

| 読むファイル | いつ |
|---|---|
| `references/nextcloud-talk-occ.md` | calling talk:* occ commands or debugging occ argument/permission errors |
| `references/nextcloud-talk-webhook.md` | building or debugging a bot webhook bridge |

Read the matching file with the `read` tool, then follow its steps. The references
are the original, verified procedures (kept verbatim).

## 落とし穴

- 迷ったら最も近い reference を 1 つだけ読む（全部読むと context を無駄に食う）
- 状況が複数にまたがる場合は、症状が出ている段階の reference から入る
