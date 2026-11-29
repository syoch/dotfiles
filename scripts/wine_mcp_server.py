#!/usr/bin/env python3
"""Wine prefix MCP server (streamable-http).

Exposes the ephemeral-prefix lifecycle from wine-prefix.sh as MCP tools, so
opencode can provision the golden prefix and run commands in throwaway prefixes
per job. Each job gets its own overlay upper/work — state never leaks.

Env:
  WINE_PREFIX_SCRIPT  default /etc/wine-prefix/script (store path in NixOS)
  GHIDRA_MCP_HOST     host to bind (default 0.0.0.0 in the container)
  WINE_MCP_PORT       default 8932
"""
from __future__ import annotations

import os
import subprocess
import sys
from typing import Any

from mcp.server.fastmcp import FastMCP

SCRIPT = os.environ.get("WINE_PREFIX_SCRIPT", "/etc/wine-prefix/script")
BASH = os.environ.get("WINE_BASH", "bash")
HOST = os.environ.get("WINE_MCP_HOST", "127.0.0.1")
PORT = int(os.environ.get("WINE_MCP_PORT", "8932"))

mcp = FastMCP("wine-prefix", host=HOST, port=PORT)


def _run(*args: str, timeout: int = 300) -> dict[str, Any]:
    """Run wine-prefix.sh with the given subcommand."""
    try:
        proc = subprocess.run(
            [BASH, SCRIPT, *args],
            capture_output=True,
            text=True,
            timeout=timeout,
        )
        return {
            "ok": proc.returncode == 0,
            "exitCode": proc.returncode,
            "stdout": proc.stdout[-4000:],
            "stderr": proc.stderr[-2000:],
        }
    except subprocess.TimeoutExpired:
        return {"ok": False, "error": f"timed out after {timeout}s"}
    except Exception as exc:  # noqa: BLE001
        return {"ok": False, "error": f"{type(exc).__name__}: {exc}"}


@mcp.tool()
def provision() -> dict[str, Any]:
    """Provision the golden Wine prefix (idempotent).

    Applies the declared winetricks verbs under /etc/wine-prefix/verbs. Safe to
    call repeatedly; already-installed verbs are skipped by winetricks.
    """
    return _run("provision")


@mcp.tool()
def run_in_job(job: str, command: str) -> dict[str, Any]:
    """Run a shell command in a throwaway overlay prefix for `job`.

    The golden prefix is the read-only lower layer; all writes go to this
    job's upper layer and are discarded by `clean_job`. Use distinct job ids
    for concurrent work. `job` must be [a-zA-Z0-9_-]+.
    """
    return _run("with", job, "--", BASH, "-c", command)


@mcp.tool()
def clean_job(job: str) -> dict[str, Any]:
    """Unmount and discard a job's overlay prefix (upper/work/merged)."""
    return _run("clean", job)


@mcp.tool()
def list_jobs() -> dict[str, Any]:
    """List live job overlay mounts."""
    return _run("list")


def main() -> None:
    if not os.path.exists(SCRIPT):
        print(f"wine prefix script not found: {SCRIPT}", file=sys.stderr)
        sys.exit(2)
    transport = os.environ.get("WINE_MCP_TRANSPORT", "stdio")
    if transport not in ("stdio", "streamable-http"):
        print(f"unknown WINE_MCP_TRANSPORT: {transport}", file=sys.stderr)
        sys.exit(2)
    mcp.run(transport=transport)


if __name__ == "__main__":
    main()
