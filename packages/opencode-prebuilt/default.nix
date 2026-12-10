{
  lib,
  stdenv,
  fetchurl,
  makeWrapper,
  patchelf,
  ripgrep,
  wayland,
  writableTmpDirAsHomeHook,
  # Read-only: scripts/bump/resolve rewrites nix/versions.json and the CI bumps
  # land there. Overridable so the bump tooling can point at a scratch copy
  # while it is still determining a hash.
  versionsFile ? ../../nix/versions.json,
}:

# OpenCode 2.x from the upstream release tarball.
#
# Upstream ships a Bun-compiled single-file executable
# (opencode-linux-x64.tar.gz) that is dynamically linked against the system
# glibc loader. Building it from source takes ~15 minutes and a per-release
# node_modules hash; the release artefact is the same program, so the package
# below only re-points the ELF interpreter/RPATH at the store glibc and wraps
# it with the runtime bits the source build adds (ripgrep on PATH, wayland for
# OpenTUI clipboard images, no auto-update).
#
# The version is not chosen here: nix/versions.json holds it together with the
# release tarball's url/hash (scripts/bump/resolve updates all three in one go).
# opencode is subordinate to @openchamber/web's @opencode/client pin: OpenChamber
# accepts any 2.x >= 2.2.4 (MINIMUM_OPENCODE_VERSION in
# build/server/lib/opencode/compatibility.js), and the pin is what the bump
# script follows. packages/openchamber-prebuilt fails its installCheck when the
# two disagree, so opencode cannot be bumped on its own.
let
  versions = builtins.fromJSON (builtins.readFile versionsFile);
in
stdenv.mkDerivation (finalAttrs: {
  pname = "opencode";
  inherit (versions.opencode) version;

  src = fetchurl {
    inherit (versions.opencode) url hash;
  };

  nativeBuildInputs = [
    makeWrapper
    patchelf
  ];

  # The tarball holds a single file: the compiled CLI.
  unpackPhase = ''
    runHook preUnpack
    tar xzf "$src"
    runHook postUnpack
  '';
  sourceRoot = ".";
  dontConfigure = true;
  dontBuild = true;
  # Stripping rewrites the Bun artefact's own bytes; leave it untouched apart
  # from patchelf's ELF header edits.
  dontStrip = true;

  # patchelf on the Bun artefact: only the interpreter/RPATH are rewritten.
  # Verified with 2.4.6 that the binary still runs as opencode (and does not
  # fall back to the generic Bun CLI, which --version would reveal as "1.4.4").
  installPhase = ''
    runHook preInstall

    install -Dm755 opencode "$out/bin/.opencode-unwrapped"
    patchelf "$out/bin/.opencode-unwrapped" \
      --set-interpreter "${stdenv.cc.libc}/lib/ld-linux-x86-64.so.2" \
      --set-rpath "${stdenv.cc.libc}/lib"

    # Parity with the source build (nix/opencode.nix in anomalyco/opencode):
    # ripgrep backs the search tools, wayland backs OpenTUI clipboard images.
    # OPENCODE_DISABLE_AUTOUPDATE: a Nix store binary must never self-update.
    makeWrapper "$out/bin/.opencode-unwrapped" "$out/bin/opencode" \
      --prefix PATH : "${lib.makeBinPath [ ripgrep ]}" \
      --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath [ wayland ]}" \
      --set OPENCODE_DISABLE_AUTOUPDATE 1

    # The standalone CLI is also referenced as "opencode2" throughout the
    # dotfiles (systemd units, the docker image, verify).
    ln -s opencode "$out/bin/opencode2"

    runHook postInstall
  '';

  doInstallCheck = true;
  # --version writes to $HOME/.local/share/opencode/log.
  nativeInstallCheckInputs = [ writableTmpDirAsHomeHook ];
  installCheckPhase = ''
    runHook preInstallCheck
    export TMPDIR="$(mktemp -d)"
    export HOME="$TMPDIR/home"
    mkdir -p "$HOME"
    got="$("$out/bin/opencode" --version)"
    want="opencode v${finalAttrs.version}"
    if [ "$got" != "$want" ]; then
      echo "opencode --version returned '$got', expected '$want'" >&2
      echo "(a generic Bun CLI banner here means the artefact fell back)" >&2
      exit 1
    fi
    runHook postInstallCheck
  '';

  meta = {
    description = "OpenCode CLI (upstream prebuilt release binary)";
    homepage = "https://github.com/anomalyco/opencode";
    license = lib.licenses.mit;
    mainProgram = "opencode";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
})
