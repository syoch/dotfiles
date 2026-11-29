---
name: test-coverage
description: Use when filling Python test-coverage gaps or removing dead code: iterate coverage report --show-missing, write targeted tests, and cross-check unused branches.
---

# python-coverage

カバレッジ計測を起点に、テストを足すかコードを消すかを決める。


## 未カバー行を狙ってテストを足す

### Coverage Gap Test Fill

Systematic procedure to identify and write tests for uncovered lines in a Python project.

#### When to use
- Coverage report shows <100% on key modules
- You need to methodically close coverage gaps
- You're adding tests for a recently refactored module

#### Procedure

1. **Measure baseline** — Run coverage with source filter:
   ```bash
   python3 -m coverage run --source=src/my_pkg -m pytest tests/ -x -q
   python3 -m coverage report --show-missing | grep "src/my_pkg/(module)"
   ```

2. **Identify gaps** — Note the specific missing line numbers.

3. **Read source** — Read the uncovered lines in context to understand what logic path isn't tested:
   - Error branches (early returns, validation failures)
   - Edge cases (empty inputs, boundary values)
   - Optional features (debug flags, alternative strategies)

4. **Write targeted test** — Add to the appropriate test file:
   - Use the module's convention (unittest class or standalone functions)
   - Each test exercises exactly one uncovered path
   - Include type annotations matching project style

5. **Verify** — Rerun coverage and confirm lines are now hit:
   ```bash
   rm -f .coverage && python3 -m coverage run --source=src/my_pkg -m pytest tests/ -x -q
   python3 -m coverage report --show-missing
   ```

6. **Iterate** — Repeat steps 2-5 until target module reaches desired coverage.

#### Pitfalls
- `rm -f .coverage` before each run — stale data doubles line counts
- Worktree/tmp dirs: ensure you're running from the correct directory
- Nix shell: `coverage` may not be in the environment; install with pip or use `nix develop -c python3 -m coverage ...`
- Pytest collection warnings on AST classes are harmless; ignore
- Filter coverage report with `grep` to focus on one module at a time
- For `assert` with `in`, write test expectations that match actual format (e.g., `",10?"` not `",10;"`) — inspect the actual output first with a debug print

## カバレッジで死んだコードを消す

### When to use
A source file has coverage gaps (reported by `coverage report --show-missing`), and you need to determine whether each uncovered block is **dead** (safe to delete) or merely **untested** (must keep). This skill gives you the systematic procedure.

### Procedure

#### 1. Baseline coverage scan
```bash
python3 -m coverage run --source=src/cm2gen -m pytest tests/ -x -q
```
Key flags:
- `--source=<package>` — scope to your package (avoids stdlib/third-party noise)
- `-x` — stop on first failure (avoid cascading noise)
- `-q` — quiet output

#### 2. Identify candidates
```bash
python3 -m coverage report --show-missing
```
Look at the **Missing** column. Lines not exercised by any test are candidates.

#### 3. Classify each candidate block
Read the source file around each missing line. Ask:
- Is this a **debug helper**, **deprecated path**, **safety guard** that can never fire in practice? → dead, delete.
- Is this a **core logic branch** with no test coverage? → untested, **keep**, add test.
- Is this an **`if __name__ == "__main__"`** or **REPL-only** block? → usually safe to delete from library code.

Delete dead blocks. Do NOT delete untested-but-important logic — that breaks functionality.

#### 4. Verify tests still pass
```bash
python3 -m coverage run --source=src/cm2gen -m pytest tests/ -x -q
```
No test should fail. If a test fails, the deleted code was not dead — revert.

#### 5. Re-run coverage report to confirm progress
```bash
python3 -m coverage report --show-missing
```
Compare before/after. Expect the Miss count to drop.

### Verification
- `pytest tests/ -x -q` passes with zero failures.
- `coverage report --show-missing` shows fewer missing lines than before (no regressions in other files).
- The diff contains no deletions of called functions, exported symbols, or API surface.

### Pitfalls
- **False sense of safety**: 100% line coverage does not mean all paths are covered. Dead code can exist in covered lines (e.g. untaken branches). Use branch coverage (`--branch`) for deeper analysis.
- **Untested ≠ dead**: A module's public API may have zero tests but is called from other modules. Grep for `import` / function references before deleting.
- **Coverage data stale**: After edits, re-run coverage. Don't rely on pre-edit report.
- **Files deleted during worktree**: If `read` errors with file-not-found, the file was deleted earlier in the workflow — check worktree state with `git status`.

### Related
- `cm2gen-code-review` — systematic code review across all source files.
- `cm2gen-multi-phase-refactoring` — large-scale coordinated changes.