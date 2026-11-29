# pyright + venv / TYPE_CHECKING の落とし穴 (ツール汎用)

## TL;DR
pyright は `.venv/` 配下をライブラリ扱いしてエラーを出さない（false pass）ので、検証ファイルは `/tmp` 等に置き `--pythonpath <venv>/bin/python` を指定する。`if TYPE_CHECKING:` の特別扱いは `typing` から import した名前に限る。py2-only 文法はハードパースエラーになる。

- **pyright は venvPath 下 (`.venv/` 内) のファイルをライブラリコード扱いしてエラーを報告しない**。
  同一内容のファイルでも `.venv/` 配下に置くと 0 errors になる = false pass。
  検証・実験ファイルはプロジェクト外 (/tmp 等) に置き、`pyright --pythonpath <venv>/bin/python <file>`
  で venv を指定すれば config 無しで stub 解決しつつ正規のチェックが効く。
- **pyright が TYPE_CHECKING を静的 True として特別扱いするのは、typing から import した名前での
  `if TYPE_CHECKING:` のみ。** `if typing.TYPE_CHECKING:` の複合条件
  (`typing is not None and typing.TYPE_CHECKING` 等) は特別扱いされず、
  そのブロック内の star import は宣言扱いされない (使用箇所が reportUnboundVariable)。
  条件付き import が必要な言語 (Jython 2.7 等に typing が無い場合) では
  `try: from typing import TYPE_CHECKING / except ImportError: TYPE_CHECKING = False` パターンを使う。
- py2-only 文法 (`exec x in ns, ns`) は pyright でハードパースエラー (ignore コメント不可)。
  2/3 互換の `exec(compile(...), ns, ns)` (exec タプル形式) が唯一の書き換え先。
