# NextCloud Talk の bot 間配送と可視性

## TL;DR
- venue で bot の投稿は bot を起動しない（`No bots for bots`）。**送り先は送信元で決める**: human からの turn → `talk_post_post`、role（leader 含む）からの turn → `talk_delegate`。
- `talk_post_post` で role に返すと Posted は成功しても相手に届かない（相手は DB を直接読むしかない）。ロールへ結果を返すのは必ず `talk_delegate` で `role` を指定する。
- **ロールエージェント（lead 含む）は人向けの `talk_post_post` を読めない**。見えない＝人向け、見える＝ロール向け。「未着」と断定しない。

## 配送ルール
NextCloud Talk の venue で、bot の投稿は bot を起動しない（`No bots for bots`）。

**送り先は送信元で決める。**

- **human** からの turn → `talk_post_post`（会話に投稿される）
- **role**（leader 含む）からの turn → **`talk_delegate`**（投稿 + 先の role の session に配送）

`talk_post_post` で role に返すと Posted は成功しても相手には届かない。相手は DB (`GET /ctl/sessions`) を直接読むしかなく、催促される。
人間にも可視にしたい場合は `talk_delegate` の後に `talk_post_post` で 1 行残す。

skill `global/talk-venue-briefing` に手順として入れた。

## 責務（各ロールの返事の方針）
- 人に直接届ける最終回答は `talk_post_post`
- 別のロールに作業を依頼する、または結果を返すのは `talk_delegate`
- 回答が要るのに何もしない、という tacit な「終わったら連絡」は不可
- 作業が終わったら proactively `talk_delegate` で `procon-lead` に送る

## 人向け投稿はロールからは見えない

**ロールエージェント（lead 含む）は、人向けの `talk_post_post` を読めない。** 自分が受け取った `talk_delegate` しか見えない。

**運用ルール**
- **人向け投稿の有無を、自分の視界で判断しない。** 「私からは見えない」を前提にする
- 依頼が来ていないように見えても、既に出ている可能性がある。**先方に「出しましたか」と一度聞く**のはよいが、「未着」と断定しない
- 逆に、ロール間の依頼は `talk_delegate` なので見える。**見えない＝人向け、見える＝ロール向け**

関連: global `knowledge/talk-bot-to-bot-delivery`（本ノートの移行元）
