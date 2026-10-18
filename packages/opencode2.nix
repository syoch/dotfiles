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

  # The bun binary is a compiled artifact whose embedded interpreter is the FHS
  # path /lib64/ld-linux-x86-64.so.2. Point it at the store's loader (and set the
  # rpath) — i.e. what Nix binaries normally do — so no /lib64 shim and no nix-ld
  # are needed anywhere (host, container, VM).
  #
  # Verified on 2.0.32 (baseline): after patchelf the self-check still passes
  # (`opencode --version` prints the opencode banner, not a bare bun version) and
  # bun's self-exec still works (`run --standalone` spawns `serve` and completes a
  # turn). An earlier report that patchelf "breaks bun" did not reproduce with
  # --set-interpreter/--set-rpath against this glibc.
  #
  # Note: do NOT instead invoke the store loader explicitly from a wrapper
  # (`ld-linux --library-path … .opencode-wrapped`): that makes /proc/self/exe
  # point at the loader and bun's self-exec then fails with
  # "serve: cannot open shared object file".
  nativeBuildInputs = [
    pkgs.makeWrapper
    pkgs.patchelf
  ];

  installPhase = ''
    runHook preInstall
    mkdir -p $out/bin
    install -m755 bin/opencode $out/bin/.opencode-wrapped
    patchelf \
      --set-interpreter ${pkgs.glibc}/lib/ld-linux-x86-64.so.2 \
      --set-rpath ${pkgs.glibc}/lib \
      $out/bin/.opencode-wrapped
    # Wrap (do not patch away) the original: makeWrapper shells out to it, so the
    # self-check stays valid, while ripgrep gets on PATH for the agent's search
    # tools.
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
  # prints the bun version) and against a bad interpreter patch.
  nativeInstallCheckInputs = [
    pkgs.writableTmpDirAsHomeHook
  ];
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    got=$("$out/bin/opencode" --version 2>&1 | head -n1)
    echo "installCheck: opencode --version → $got"
    [[ "$got" =~ ^opencode\ v[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
      echo "installCheck FAILED: expected 'opencode v<major.minor.patch>' banner, got: $got" >&2
      echo "(egg a bare bun version or usage text means the artifact is broken)" >&2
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
