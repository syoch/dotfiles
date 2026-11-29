#!/usr/bin/env python3
"""pyGhidra headless smoke test.

  python3 selftest.py <binary> [<project-dir>]

Prints one JSON object so a gateway can consume the result without parsing
Ghidra's log noise. Errors are reported as {"ok": false, "error": ...}.

Deliberate shape:
  * One JVM start per invocation (~5 s). Callers should batch their questions
    into one script instead of calling per function.
  * The project lives on the persistent ghidra-cache, so the second run reuses
    it (analysis is the expensive part, not loading).
  * Only aggregate data goes to stdout: 18k functions would otherwise flood
    the caller's context.
"""
import json
import sys
import traceback
from pathlib import Path


def main() -> None:
    if len(sys.argv) < 2:
        print(json.dumps({"ok": False, "error": "usage: selftest.py <binary> [<project-dir>]"}))
        sys.exit(2)

    binary = Path(sys.argv[1]).resolve()
    project_dir = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else Path("/ghidra-cache")
    project_name = binary.stem + "_pyghidra"
    project_path = "/" + binary.name

    result = {
        "ok": False,
        "binary": str(binary),
        "projectDir": str(project_dir),
        "projectName": project_name,
    }

    try:
        import pyghidra

        pyghidra.start()
        result["pyghidra"] = getattr(pyghidra, "__version__", "?")

        project_dir.mkdir(parents=True, exist_ok=True)
        with pyghidra.open_project(str(project_dir), project_name, create=True) as project:
            # Reuse the imported program when the project already holds it;
            # re-importing would re-run analysis on every invocation.
            if project.getProjectData().getFile(project_path) is None:
                loader = pyghidra.program_loader().project(project).source(str(binary))
                with loader.load() as load_results:
                    load_results.save(pyghidra.task_monitor(900))
                result["imported"] = True
            else:
                result["imported"] = False

            with pyghidra.program_context(project, project_path) as program:
                result["program"] = str(program.getName())
                result["language"] = str(program.getLanguageID())
                result["imageBase"] = str(program.getImageBase())
                result["pointerSize"] = int(program.getDefaultPointerSize())

                fm = program.getFunctionManager()
                funcs = list(fm.getFunctions(True))
                result["functionCount"] = len(funcs)
                result["entryPoints"] = [
                    str(a) for a in program.getSymbolTable().getExternalEntryPointIterator()
                ][:5]

                # Proof the decompiler is reachable, without dumping text back.
                if funcs:
                    from ghidra.app.decompiler import DecompInterface

                    decomp = DecompInterface()
                    try:
                        decomp.openProgram(program)
                        sample = funcs[0]
                        res = decomp.decompileFunction(sample, 30, pyghidra.task_monitor(30))
                        if res and res.decompileCompleted():
                            c = res.getDecompiledFunction().getC()
                            result["decompiledSample"] = {
                                "function": str(sample.getName()),
                                "lines": c.count("\n") + 1,
                                "chars": len(c),
                                "head": c.split("\n")[0][:120],
                            }
                        else:
                            result["decompiledSample"] = {"error": "decompile did not complete"}
                    finally:
                        decomp.dispose()

        result["ok"] = True
    except Exception as exc:  # noqa: BLE001 - report everything to the caller
        result["error"] = f"{type(exc).__name__}: {exc}"
        result["traceback"] = traceback.format_exc()[-1500:]
    finally:
        print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
