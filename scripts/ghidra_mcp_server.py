#!/usr/bin/env python3
"""pyGhidra MCP server (streamable-http).

Stateless: every tool takes `binary` and opens that program per call, then
releases it. No open program is kept in MCP state. Caching is entirely Ghidra's
job: the .gpr/.rep project lives in GHIDRA_WORKER_CACHE, so the first call
imports + auto-analyzes and every later call just reopens the analyzed project.

Env:
  GHIDRA_INSTALL_DIR   required, e.g. /nix/store/...-ghidra-12.0.4/lib/ghidra
  GHIDRA_WORKER_CACHE  default /ghidra-cache
  GHIDRA_MCP_TRANSPORT default stdio; "streamable-http" to listen on the bridge
  GHIDRA_MCP_HOST      default 127.0.0.1
  GHIDRA_MCP_PORT      default 8931
"""
from __future__ import annotations

import json
import os
import sys
import threading
import traceback
from contextlib import contextmanager
from pathlib import Path
from typing import Any, Iterator

from mcp.server.fastmcp import FastMCP

CACHE = Path(os.environ.get("GHIDRA_WORKER_CACHE", "/ghidra-cache"))

mcp = FastMCP(
    "pyghidra",
    host=os.environ.get("GHIDRA_MCP_HOST", "127.0.0.1"),
    port=int(os.environ.get("GHIDRA_MCP_PORT", "8931")),
)

# Only the JVM lifecycle is stateful — starting it is expensive. Programs and
# projects are opened and released per call; Ghidra's project cache persists on
# disk in /ghidra-cache.
_started = False

# Ghidra's AutoAnalysisManager is a process-wide singleton: analyzing two
# binaries concurrently deadlocks it (observed: 3 parallel list_functions on
# distinct, un-analyzed DLLs hung with py-spy showing analyze() in all calls).
# Serialize only the import/analyze/open section; program use and release run
# outside the lock so parallel reads of already-cached programs stay fast.
_analysis_lock = threading.Lock()


def _ensure_started() -> None:
    global _started
    if _started:
        return
    import pyghidra

    pyghidra.start()
    _started = True


def _resolve(binary: str) -> Path:
    """Map an agent-supplied path to a path visible inside this container."""
    path = Path(binary).resolve()
    if not path.exists():
        raise FileNotFoundError(
            f"not visible inside the ghidra-worker container: {path}\n"
            f"Place the file on the host at /var/lib/ghidra-lab/artifacts/<name> "
            f"(bind-mounted here read-only as /artifacts/<name>), then pass "
            f'binary="/artifacts/<name>". /workspaces/<name> is also shared '
            f"read-write. Host paths outside these mounts are not visible."
        )
    return path


NOT_FOUND_HINT = (
    "Place the script on the host at /var/lib/ghidra-lab/workspaces/<name> "
    '(mounted here as /workspaces/<name>) and pass script_path="/workspaces/<name>".'
)


@contextmanager
def _program(binary: str) -> Iterator[Any]:
    """Open (import + analyze once) and yield a program, then release it.

    The Ghidra project at CACHE/<stem>_pyghidra is the only cache. On first use
    the binary is imported and auto-analyzed; later calls reopen the analyzed
    project. Nothing is retained in MCP memory between calls.
    """
    import pyghidra

    _ensure_started()  # registers Java packages (incl. `ghidra`) with JPype
    from ghidra.program.util import GhidraProgramUtilities

    path = _resolve(binary)
    CACHE.mkdir(parents=True, exist_ok=True)
    project_name = path.stem + "_pyghidra"
    project_path = "/" + path.name

    # Hold the lock across open/analyze/yield/release: Ghidra's
    # AutoAnalysisManager cannot run for two programs at once. Reads of cached
    # programs are ~0.2s, so serialization is cheap and removes the deadlock.
    with _analysis_lock:
        with pyghidra.open_project(str(CACHE), project_name, create=True) as project:
            imported = False
            if project.getProjectData().getFile(project_path) is None:
                loader = pyghidra.program_loader().project(project).source(str(path))
                with loader.load() as load_results:
                    load_results.save(pyghidra.task_monitor(1800))
                imported = True

            program, consumer = pyghidra.consume_program(project, project_path)
            try:
                # Front End import applies no analysis; without it the Listing
                # has functions but zero instructions. Analyze once, mark, and
                # save so later calls skip this expensive step.
                if imported or not GhidraProgramUtilities.isAnalyzed(program):
                    # Use Ghidra's standard analyzer enablement (same as the
                    # GUI's "Standard Defaults"). Large binaries (e.g. a 22 MB
                    # FL Studio engine) take several minutes to analyze on the
                    # first call; the .gpr/.rep project cache makes later calls
                    # fast. No analyzer is disabled and no MCP-side cache is
                    # kept — the Ghidra project is the only cache.
                    pyghidra.analyze(program, pyghidra.task_monitor(1800))
                    GhidraProgramUtilities.markProgramAnalyzed(program)
                    program.save("PyGhidra auto-analysis", pyghidra.task_monitor(1800))
                yield program
            finally:
                program.release(consumer)


def _err(exc: Exception) -> dict[str, Any]:
    return {
        "ok": False,
        "error": f"{type(exc).__name__}: {exc}",
        "traceback": traceback.format_exc()[-1200:],
    }


@mcp.tool()
def open_program(binary: str) -> dict[str, Any]:
    """Import and analyze a binary, returning aggregate facts (no state kept).

    Every tool takes `binary` and opens it per call; this one just reports what
    is in the cached Ghidra project. Use it to warm the cache or inspect a
    program's basics. Ghidra's project cache lives in GHIDRA_WORKER_CACHE.

    `binary` must be visible in this container: on the host, place the file at
    /var/lib/ghidra-lab/artifacts/<name> and pass "/artifacts/<name>".
    """
    try:
        with _program(binary) as program:
            fm = program.getFunctionManager()
            functions = list(fm.getFunctions(True))
            return {
                "ok": True,
                "program": str(program.getName()),
                "language": str(program.getLanguageID()),
                "imageBase": str(program.getImageBase()),
                "pointerSize": int(program.getDefaultPointerSize()),
                "functionCount": len(functions),
                "analyzed": True,  # _program() always analyzes before yielding
                "entryPoints": [
                    str(a) for a in program.getSymbolTable().getExternalEntryPointIterator()
                ][:10],
            }
    except Exception as exc:  # noqa: BLE001
        return _err(exc)


@mcp.tool()
def list_functions(
    binary: str, offset: int = 0, limit: int = 50, name_filter: str = ""
) -> dict[str, Any]:
    """Page through functions of `binary`. `limit` is capped at 200.

    Pass a container-visible path (e.g. "/artifacts/<name>"); the Ghidra
    project cache makes repeated calls cheap. Use name_filter to narrow.
    """
    try:
        limit = max(1, min(int(limit), 200))
        needle = name_filter.lower()
        with _program(binary) as program:
            out: list[dict[str, Any]] = []
            total = 0
            for f in program.getFunctionManager().getFunctions(True):
                name = str(f.getName())
                if needle and needle not in name.lower():
                    continue
                total += 1
                if len(out) < limit and total > offset:
                    out.append({"name": name, "address": str(f.getEntryPoint())})
        return {
            "ok": True,
            "total": total,
            "offset": offset,
            "returned": len(out),
            "functions": out,
        }
    except Exception as exc:  # noqa: BLE001
        return _err(exc)


@mcp.tool()
def decompile(binary: str, name: str) -> dict[str, Any]:
    """Decompile one function of `binary`. Pass a name from list_functions.

    If you do not know the name, call list_functions(binary, name_filter='...')
    first and use one of the returned `name` values here.
    """
    try:
        with _program(binary) as program:
            from ghidra.app.decompiler import DecompInterface
            import pyghidra

            target = None
            for f in program.getFunctionManager().getFunctions(True):
                if str(f.getName()) == name or str(f.getEntryPoint()) == name:
                    target = f
                    break
            if target is None:
                return {
                    "ok": False,
                    "error": (
                        f"function not found: {name}. "
                        f"Call list_functions(binary=..., name_filter='...') to "
                        f"discover names, then pass one of its `name` values here."
                    ),
                }

            decomp = DecompInterface()
            try:
                decomp.openProgram(program)
                res = decomp.decompileFunction(target, 60, pyghidra.task_monitor(60))
                if not (res and res.decompileCompleted()):
                    return {"ok": False, "error": "decompile did not complete"}
                return {
                    "ok": True,
                    "function": str(target.getName()),
                    "address": str(target.getEntryPoint()),
                    "c": res.getDecompiledFunction().getC(),
                }
            finally:
                decomp.dispose()
    except Exception as exc:  # noqa: BLE001
        return _err(exc)


@mcp.tool()
def run_script(
    binary: str, script_path: str, args_json: str = "{}"
) -> dict[str, Any]:
    """Run a Python script against `binary` with the program available.

    `script_path` must be visible in this container: on the host, place the
    file at /var/lib/ghidra-lab/workspaces/<name> and pass
    "/workspaces/<name>". The script must define
    `run(program, args) -> JSON-serialisable`. Use it to batch many questions
    in one call; the Ghidra project cache makes later calls cheap.
    """
    try:
        path = Path(script_path).resolve()
        if not path.exists():
            return {
                "ok": False,
                "error": f"script not visible inside the container: {path}. {NOT_FOUND_HINT}",
            }
        ns: dict[str, Any] = {"__name__": "ghidra_user_script"}
        code = compile(path.read_text(encoding="utf-8"), str(path), "exec")
        exec(code, ns)  # noqa: S102 - the worker runs caller-supplied analysis scripts by design
        if "run" not in ns:
            return {"ok": False, "error": "script must define run(program, args)"}

        with _program(binary) as program:
            result = ns["run"](program, json.loads(args_json or "{}"))
        return {"ok": True, "result": result}
    except Exception as exc:  # noqa: BLE001
        return _err(exc)


def main() -> None:
    if not os.environ.get("GHIDRA_INSTALL_DIR"):
        print("GHIDRA_INSTALL_DIR is not set", file=sys.stderr)
        sys.exit(2)
    transport = os.environ.get("GHIDRA_MCP_TRANSPORT", "stdio")
    if transport not in ("stdio", "streamable-http"):
        print(f"unknown GHIDRA_MCP_TRANSPORT: {transport}", file=sys.stderr)
        sys.exit(2)
    mcp.run(transport=transport)


if __name__ == "__main__":
    main()
