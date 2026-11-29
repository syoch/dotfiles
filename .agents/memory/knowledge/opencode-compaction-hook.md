# opencode コンパクションへの指示注入（Memory Candidates）

- フック `experimental.session.compacting` の `output.context` に**追記**する
  （`output.prompt` を置換すると内蔵の要約構造が失われる）
- **コンパクションエージェントはツールを実行できない**。権限が allow でも
  ツールコールをテキストとして出力するだけで実行されない（1.18.13 で実証）。
  よって「圧縮前に memory_save せよ」は機能しない
- 正しい流れ：要約に候補セクションを出させ、**圧縮後の通常ターン**で
  メインエージェントが `memory_find` で重複確認してから保存する
