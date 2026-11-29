# 委任は worktree 分離 + バックグラウンド + 検収後削除

## TL;DR
- worker への委任は **worktree を分離**し、brief に「作業ディレクトリ = worktree パス」を明示して**バックグラウンド**投入する。委譲の規約本体は `conventions/delegation`。
- 検収は **worktree の diff のみ**を見る（成果物を lead の context に戻さない）。accept なら本線へ cherry-pick / merge し、**検収直後に worktree を削除**する。
- これで本線の context と `git status` が常に「意図した差分のみ」に保たれる。
- git 追跡外の重要資産（例: FLRev の `USER/`、`build/`）は worktree に存在しない → brief で本線の絶対パスから読ませる。

## ワークフロー
1. **spawn 時**: worktree（例: opencode の `worktree_create`）を作成し、brief に
   「作業ディレクトリ = worktree パス」を明示して worker を**バックグラウンド**投入。
2. **完了通知後**: 検収は **worktree の diff のみ**を見る（成果物を lead の context に
   戻さない）。accept なら本線へ cherry-pick / merge。
3. **検収直後に worktree を削除**する（途中経過・一時ファイルごと捨てる）→
   本線の context と `git status` が常に「意図した差分のみ」に保たれる。

## 利点（worktree 未使用で実際に起きた問題）
- 複数 worker の未コミット差分が本線で混ざり、lead がコミット分割を強いられる。
- 稼働中 worker の半編集ファイルをコミットに巻き込むリスク（docs 共有ファイル）。
- `--frames` のような迷子ファイルが本線に落ちる。
- 並列 worker のビルド (`build/`) が衝突する。

## 運用上の注意
- **git で追跡されない重要資産は worktree に存在しない**（例: FLRev の `USER/`、`build/`）。
  brief で本線の絶対パスから読ませるか、worktree 内に独自に作らせる。
- **共有資源は worktree の外**（renderq / Wine prefix / tmp 証拠領域など）— 従来どおり
  宣言制・キュー制を維持。
- worktree 操作の既知ハザード（コンテナ内 prune、`.git/worktrees` メタデータ消失・復旧）は
  `git-worktree` skill の手順に従う。
- 完了・検収・削除は冪等に行う。失敗 worker の worktree も回収後に削除（失敗 context は継承しない）。
