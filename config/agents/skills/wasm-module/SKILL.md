---
name: wasm-module
description: Use when building a Rust crate to wasm32-unknown-emscripten with cargo and emcc (esp. mlua/lua-sys): SIDE_MODULE vs MAIN_MODULE, JS glue/.d.ts emission, vendored C, and link-arg flags.
---

# wasm32-emscripten

Rust → wasm32-unknown-emscripten のビルドで詰まったときの手順。


## 基本のビルド（出力ファイルと EMCC_CFLAGS）

### When to use
Debugging cargo builds targeting `wasm32-unknown-emscripten` (e.g. mlua/lua-sys, any crate that links through emscripten), when the produced `.wasm`/`.js`/`.d.ts` files are missing or in the wrong place, or when emcc flags like MODULARIZE/EXPORT_ES6/SIDE_MODULE seem to have no effect.

### Procedure
1. Ensure emcc is available. In Nix envs it usually is only inside the dev shell: run everything through `direnv exec . bash -lc '<cmd>'`. To check which emscripten packages nixpkgs exposes: `nix-instantiate --eval -E 'let p=import <nixpkgs>{}; in builtins.filter (n: builtins.match "emscripten.*" n != null) (builtins.attrNames p)'`.
2. Capture the exact emcc command cargo generates: `cargo build --target wasm32-unknown-emscripten --release --verbose 2>&1 | grep -A1 'Running `rustc'`. Cargo runs emcc at the final link step; its own `-o target/.../deps/<crate>.wasm` is always appended.
3. To relocate/rename output, do NOT rely on `EMCC_CFLAGS` containing `-o`: emcc uses only the LAST `-o` flag, so cargo's overrides yours (verified with `emcc -s SIDE_MODULE=2 -o a.js t.c -o b.wasm` -> only b.wasm is produced, and reversed only a.js). Instead pass output via RUSTFLAGS link-args: `-C link-arg=-o/path/out.js`.
4. Pass emcc flags through RUSTFLAGS: `RUSTFLAGS="-C link-arg=-sMAIN_MODULE=2 -C link-arg=-sMODULARIZE=1 -C link-arg=-sEXPORT_ES6=1 -C link-arg=-sEXPORTED_RUNTIME_METHODS=ccall -C link-arg=--emit-tsd -C link-arg=/path/out.d.ts" cargo build --target wasm32-unknown-emscripten --release`.
5. Note that a dependency's build script (e.g. mlua-sys `build/main.rs`, `build/find_normal.rs`) may spawn its OWN emcc invocation independent of the crate's link step; that is the one that actually consumes `EMCC_CFLAGS`. Read the dep source under `~/.cargo/registry/src/index.crates.io-*/` to see who drives emcc and what flags it honors.
6. SIDE_MODULE=2 emits a bare .wasm with no JS glue (works only when loaded as a side module). MAIN_MODULE=2 emits a full JS loader; combine with MODULARIZE + EXPORT_ES6 for a modern ESM consumer, and `--emit-tsd` for TypeScript bindings.

### Verification
- `ls -la` the expected outputs: `.wasm`, `.js`, `.d.ts` all present and non-trivial sizes. A missing `.js` when using SIDE_MODULE is expected, not a bug.
- Check `--emit-tsd` is supported by the installed emcc version (older/newer toolchains vary).
- Force a clean re-link before each attempt: `rm -f target/wasm32-unknown-emscripten/release/deps/<crate>.wasm` (cargo may skip relinking if it thinks the wasm is fresh).

### Pitfalls
- Multiple `-o` flags: last one wins.
- `EMCC_CFLAGS` alone is often ignored by the final crate link; prefer RUSTFLAGS `-C link-arg`.
- `EXPORT_ES6` requires `MODULARIZE`.
- grep the verbose build for the literal `"emcc"` command to confirm which flags actually reached it.

## SIDE_MODULE しか出ない → MAIN_MODULE を強制する

### When to use
Use when cross-compiling a Rust crate (e.g. an mlua/lua wrapper) to `wasm32-unknown-emscripten` and the link produces only a bare `*.wasm` (SIDE_MODULE) with **no** `*.js` glue or `*.d.ts`.

### Why this is needed
`rustc` links a `cdylib` as a wasm-only SIDE_MODULE, so emscripten never runs its JS-glue / tsd steps. You must override the output to a JS file and request MAIN_MODULE linking via target-specific `RUSTFLAGS`.

### Procedure
1. Put all env in a `build.sh` and always run through the Nix shell: `direnv exec . bash -lc '...'`.
2. Pin the C compiler for the `cc` crate (Nix devShell exports `CC=gcc` which would otherwise win):
   ```bash
   export TARGET_CC=emcc
   export TARGET_CXX=em++
   export TARGET_CFLAGS="-fPIC -fwasm-exceptions"
   export TARGET_CXXFLAGS="-fPIC -fwasm-exceptions"
   unset EMCC_CFLAGS   # stale flags break emcc
   ```
3. `--emit-tsd` shells out to `tsc`; it is NOT bundled with emscripten. Prepend a `tsc` to PATH, e.g. `export PATH="$PROJECT/node_modules/.bin:$PATH"` (verify: `node_modules/.bin/tsc`).
4. Set target-scoped RUSTFLAGS (host builds unaffected):
   ```bash
   export CARGO_TARGET_WASM32_UNKNOWN_EMSCRIPTEN_RUSTFLAGS="\
   -C link-arg=-sSIDE_MODULE=0 \
   -C link-arg=-o$(pwd)/pkg/lua-rs.js \
   -C link-arg=--emit-tsd \
   -C link-arg=$(pwd)/pkg/lua-rs.d.ts \
   -C link-arg=-sMODULARIZE=1 \
   -C link-arg=-sEXPORT_ES6=1 \
   -C link-arg=-sEXPORTED_RUNTIME_METHODS=ccall \
   -C link-arg=-sMAIN_MODULE=2"
   ```
5. When changing link flags, force a real relink: `rm -rf target/wasm32-unknown-emscripten/release/{build,.fingerprint,deps}` for the crate (`mlua-sys-*`), or `cargo clean`; otherwise stale fingerprints skip the link.
6. Build: `cargo build --target wasm32-unknown-emscripten --release`.

### Verification
- `ls pkg/` shows `lua-rs.js`, `lua-rs.d.ts`.
- Smoke test with Node, importing the MODULARIZE default export and calling a C-ABI symbol via `ccall`:
  ```js
  import lua_mod from "./lua-rs.js";
  const mod = await lua_mod();
  const ptr = mod.___ffi_lufenv_new();
  mod.ccall("__ffi_luaenv_run", null, ["number", "string"], [ptr, "print('hi')"]);
  ```
  Run with `direnv exec . bash -lc 'cd pkg && node test.mjs'`.

### Pitfalls
- `--emit-tsd` fails/skips silently without `tsc` on PATH → no `.d.ts`.
- Forgetting `-sSIDE_MODULE=0` yields wasm-only output, no JS glue.
- If `build.sh` is invoked from another cwd, compute `script_dir=$(cd "$(dirname "$0")" && pwd)` first; `-o` needs an absolute path.
- `-sWASM_LEGACY_EXCEPTIONS` must match between C and Rust (use `-fwasm-exceptions`).
- Debug hangs: re-run with `-v` and grep the `rustc` invocation to confirm link-args are actually passed.

## JS glue と .d.ts を出し、luaopen_ 未定義を解消する

Use when compiling a Rust cdylib to the `wasm32-unknown-emscripten` target and you must control what emcc emits: normally `cargo build` lets rustc append a single `-o foo.wasm` (wasm-only output), which is incompatible with `-sSIDE_MODULE` and produces no JS glue or type declarations. Also use when the resulting Lua module fails to load with undefined `luaopen_*` symbols.

### When to use
- Building mlua / lua-sys (or any cdylib with loadable modules) to wasm32-unknown-emscripten.
- Need `.js` glue + `.wasm` + `.d.ts` for a Node/browser consumer.
- Linker errors like "Wasm only output is not compatible" or missing `luaopen_`/`luaL_openlibs` at runtime.

### Procedure
1. Inspect your emcc install to find the guard: `E=$(dirname $(readlink -f $(which emcc)))/../share/emscripten; rg -n "Wasm only output" $E/emcc.py; sed -n '810,960p' $E/tools/link.py` (nix store path varies). This reveals why `-o file.wasm` alone is rejected with SIDE_MODULE.
2. Confirm the flag-to-emcc plumbing: `rg -n "emit_tsd|oformat" $E/emcc.py`. `--emit-tsd` needs a `.d.ts` output file.
3. Drive emcc through rustc link args. Multiple `-o` flags force js+wasm together; use `-sSIDE_MODULE=0` plus `-sMAIN_MODULE=2` so wasm-only mode is bypassed and JS glue is produced:
```
unset EMCC_CFLAGS
RUSTFLAGS="-C link-arg=-sSIDE_MODULE=0 -C link-arg=-o/path/out/lua.js -C link-arg=--emit-tsd -C link-arg=/path/out/lua.d.ts -C link-arg=-sMODULARIZE=1 -C link-arg=-sEXPORT_ES6=1 -C link-arg=-sEXPORTED_RUNTIME_METHODS=ccall -C link-arg=-sMAIN_MODULE=2" \
  cargo build --target wasm32-unknown-emscripten --release
```
4. If `luaopen_*` is undefined at runtime, inspect the bundled Lua archive: `LB=$(ls -d target/wasm32-unknown-emscripten/release/build/mlua-sys-*/out/lua-build/lib | tail -1)`. Then `llvm-nm --defined-only $LB/liblua5.4.a | rg luaopen_` to confirm symbols exist, and `llvm-nm $LB/linit.o | grep ' U '` to see unresolved refs in linit.

### Verification
- Build exits 0 and `ls` shows all of `lua.js`, `lua.wasm`, `lua.d.ts`.
- `head` the `.d.ts` and confirm it exports the expected module functions.
- `llvm-nm` shows each `luaopen_*` as `T` (defined) and `linit.o`'s `U` refs resolve against the archive.

### Pitfalls
- Ordering of `-o` flags matters because rustc appends its own `-o <out>.wasm`; place the `-o x.js` BEFORE the implicit wasm output so glue is generated.
- `-sSIDE_MODULE` alone forbids wasm-only output; pair with `-sMAIN_MODULE=2` or supply a `.js` target.
- Nix `direnv` may export `EMCC_CFLAGS` that pollute the link; `unset EMCC_CFLAGS` first.
- `llvm-nm` (not `nm`) because wasm objects use LLVM bitcode; `file` on the `.o` confirms format.

## vendored C のリンクエラー

### When to use
Native `cargo build` succeeds, but `cargo build --target wasm32-unknown-emscripten --release` fails at link time with `wasm-ld: error` (undefined symbol `__cxa_find_matching_catch_3`, or relocation/SLEB errors) that trace back to objects compiled by the `cc` crate (vendored C like mlua's bundled Lua, curl, etc.).

### Root cause
rustc's wasm32-emscripten backend compiles Rust with wasm exception handling. The C/C++ sources compiled by emcc/`cc` must use the SAME exception mode. If the C side is not compiled with `-fwasm-exceptions`, the C++ unwinding symbols (`__cxa_find_matching_catch_3`, `__cxa_throw`) are never defined, so wasm-ld fails. `-fPIC` must be REMOVED when linking a MAIN_MODULE (it is only for SIDE_MODULE).

### Procedure
1. Confirm the failing symbol: `cargo build --target wasm32-unknown-emscripten --release 2>&1 | grep -B2 -A6 "wasm-ld: error"`; check `echo "=== exit ${PIPESTATUS[0]} ==="` (grep swallows cargo's exit code).
2. Set the flags in build.sh (do not hardcode in env):
```
export TARGET_CFLAGS="-fwasm-exceptions"
export TARGET_CXXFLAGS="-fwasm-exceptions"
```
3. CRITICAL: cargo does NOT rebuild vendored C after a CFLAGS change — it only tracks the crate fingerprint, not env/CFLAGS. Delete the vendored crate's build artifacts and fingerprints so it truly recompiles:
```
rm -rf target/<triple>/release/build/mlua-sys-* \
       target/<triple>/release/deps/libmlua_sys-* \
       target/<triple>/release/deps/libmlua-* \
       target/<triple>/release/.fingerprint/mlua-sys-* \
       target/<triple>/release/.fingerprint/mlua-*
```
(adjust the crate name, e.g. `curl-sys`).
4. Rebuild and check the link error is gone.
5. Verify at runtime: copy a test script into the wasm output dir (e.g. `pkg/`) and run `node test.mjs`; confirm embedded C (Lua etc.) executes without undefined-symbol traps.

### Pitfalls
- Skipping the `rm -rf` step: stale non-exception / `-fPIC` objects get re-linked and the identical wasm-ld error persists — you will chase the wrong flag.
- `TARGET_CFLAGS` may be injected by devShell/flake; `unset TARGET_CFLAGS TARGET_CXXFLAGS` first to establish a baseline, then export the corrected value.
- Mixing exception modes on the two sides always reproduces `__cxa_find_matching_catch_3` undefined; do not silence it with linker flags.
- Verify output artifacts: `ls -la pkg/` and `file` the .wasm to confirm a MAIN_MODULE, not a SIDE_MODULE.