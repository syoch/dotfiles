{
  pkgs,
  lib,
  # opencode 2.x is not (yet) packaged in any nixpkgs channel; we package the
  # official npm release tarball, which ships the bun-compiled single binary.
  #
  # We pin the *baseline* (non-AVX2) variant so the package stays CPU-agnostic;
  # both variants of 2.0.32 work unpatched (verified by hash comparison and dual
  # invocation paths — the earlier "broken AVX2 artifact" symptom was actually
  # caused by patchelf, see below).
  version ? "2.0.32",
  hash ? "sha256-LuLeh14BrhFkhQ8pCeSrt8Q/IfBlywfsnG7qwQQa2vo=",
}:
pkgs.stdenvNoCC.mkDerivation {
  pname = "opencode2";
  inherit version;

  src = pkgs.fetchurl {
    url = "https://registry.npmjs.org/@opencode/cli-linux-x64-baseline/-/cli-linux-x64-baseline-${version}.tgz";
    inherit hash;
  };

  sourceRoot = "package";

  # The bun binary is dynamically linked against glibc only and MUST NOT be
  # auto-patched: bun compiled artifacts embed a self-check of their own bytes,
  # and patchelf (interpreter/rpath rewrite) invalidates it — the executable
  # then silently falls back to the generic bun CLI. Its embedded interpreter is
  # the FHS path /lib64/ld-linux-x86-64.so.2.
  #
  # Do NOT "fix" that by invoking the store loader explicitly
  # (`ld-linux --library-path … .opencode-wrapped`): it makes /proc/self/exe point
  # at the loader, and bun re-execs itself for some commands (`run --standalone`
  # spawns `serve`), which then fails with "serve: cannot open shared object
  # file". Exec the binary directly and let the *environment* provide the FHS
  # loader: NixOS does it with nix-ld, and a container does it by binding the
  # store's glibc lib64 at /lib64 (see packages/verify.nix).
  #
  # Wrap (do not patch): makeWrapper renames the original binary and shells out
  # to it, so the bytes stay untouched and the self-check remains valid, while
  # ripgrep gets on PATH for the agent's search tools.
  nativeBuildInputs = [ pkgs.makeWrapper ];

  installPhase = ''
    runHook preInstall
    mkdir -p $out/bin
    install -m755 bin/opencode $out/bin/.opencode-wrapped
    makeWrapper $out/bin/.opencode-wrapped $out/bin/opencode \
      --inherit-argv0 \
      --prefix PATH : ${
        lib.makeBinPath [
          pkgs.ripgrep
        ]
      }
    runHook postInstall
  '';

  # Smoke test guarding against broken upstream artifacts (the AVX2 variant of
  # 2.0.32 silently fell back to the generic bun CLI, whose `--version` only
  # prints the bun version). Runs the *unpatched* binary via the store loader
  # because /lib64 is not available inside the build sandbox.
  nativeInstallCheckInputs = [
    pkgs.writableTmpDirAsHomeHook
  ];
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    got=$("${pkgs.glibc}/lib64/ld-linux-x86-64.so.2" --library-path "${pkgs.glibc}/lib" "$out/bin/.opencode-wrapped" --version 2>&1 | head -n1)
    echo "installCheck: opencode --version → $got"
    [[ "$got" =~ ^opencode\ v[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
      echo "installCheck FAILED: expected 'opencode v<major.minor.patch>' banner, got: $got" >&2
      echo "(egg a bare bun version or usage text means the upstream artifact is broken)" >&2
      false
    }
  '';

  passthru = {
    pname = "opencode2";
  };

  meta = with lib; {
    description = "OpenCode 2 CLI (opencode 2.x, npm release build) — isolated side-by-side package";
    platforms = [ "x86_64-linux" ];
    mainProgram = "opencode";
  };
}
