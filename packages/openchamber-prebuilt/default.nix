{
  lib,
  stdenv,
  fetchurl,
  makeWrapper,
  jq,
  bun,
  nodejs,
  git,
  openssh,
  python3,
  cloudflared,
  less,
  bash,
  coreutils,
  gnutar,
  bzip2,
  opencode2,
  # Read-only: nix/versions.json is the single place the bump script edits.
  # Overridable so the bump tooling can build against a scratch copy while it
  # is still determining the dependency hash.
  versionsFile ? ../../nix/versions.json,
  # Same reason: the bump tooling builds the dependency tree from the lockfile
  # it has just generated, before that lockfile is written into the tree.
  bunLockFile ? ./bun.lock,
}:

# OpenChamber web server from the published npm tarball.
#
# Upstream's Nix package builds the whole monorepo with bun2nix (~65 minutes,
# 1.6 GB for the core path alone). @openchamber/web is published with the vite
# output already built (dist/ 69 MB + build/ 53 MB), so this package only
# installs the 35 runtime dependencies and wraps the CLI.
#
# The runtime is nixpkgs-unstable's Bun: OpenChamber 2.9 requires Bun >= 1.4.4
# (nixos-26.05's 1.3.13 starts the server, then dies with "Out of memory:
# BigInt generated from this operation is too big").
#
# Version, URL and hash come from nix/versions.json (the bump workflow's only
# input). The installCheck pins opencode2 to this tarball's @opencode/client
# dependency, so opencode cannot be bumped on its own.
let
  versions = builtins.fromJSON (builtins.readFile versionsFile);
  openchamber = versions.openchamber;
  version = openchamber.version;

  src = fetchurl {
    inherit (openchamber) url hash;
  };

  # bun.lock was generated from this tarball's package.json and is what keeps
  # the dependency tree identical across rebuilds; without it a publish in any
  # "^" range would change node_modules and break the fixed output hash.
  # Both it and outputHash are written by scripts/bump/apply; regenerate with
  # scripts/bump/resolve, which strips devDependencies before generating the
  # lockfile (upstream devDependencies can point at unpublished packages).
  bunDeps = stdenv.mkDerivation {
    pname = "openchamber-web-deps";
    inherit version src;

    nativeBuildInputs = [ bun jq ];

    outputHashMode = "recursive";
    outputHashAlgo = "sha256";
    outputHash = openchamber.depsHash;

    dontConfigure = true;
    dontFixup = true;

    buildPhase = ''
      runHook preBuild
      cp ${bunLockFile} bun.lock
      # Match scripts/bump/resolve: devDependencies are not installed and may
      # reference unpublished packages, so they must not be in package.json.
      jq 'del(.devDependencies)' package.json > package.json.tmp
      mv package.json.tmp package.json
      export HOME="$TMPDIR"
      export BUN_INSTALL_CACHE_DIR="$TMPDIR/bun-cache"
      # --ignore-scripts: native addons (node-pty, @parcel/watcher, sherpa-onnx,
      # piper) ship prebuilt binaries in their npm packages; only
      # @vscode/ripgrep would download one, and Bun blocks it by default.
      bun install --production --frozen-lockfile --ignore-scripts --no-progress
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p "$out"
      cp -a node_modules "$out/node_modules"
      runHook postInstall
    '';
  };

  # Same runtime PATH as upstream's nix/package.nix (Dockerfile parity): the
  # server spawns opencode, git, ssh, python3 and cloudflared.
  runtimePath = lib.makeBinPath [
    bun
    nodejs
    git
    openssh
    python3
    cloudflared
    less
    bash
    coreutils
    gnutar
    bzip2
    opencode2
  ];
in
# A Bun older than the version OpenChamber was built against starts the server
# and then dies on the first request handling path.
assert lib.versionAtLeast bun.version versions.bun.minVersion;
stdenv.mkDerivation {
  pname = "openchamber";
  inherit version src;

  nativeBuildInputs = [
    makeWrapper
    jq
  ];

  unpackPhase = ''
    runHook preUnpack
    tar xzf "$src"
    runHook postUnpack
  '';
  sourceRoot = "package";
  dontConfigure = true;
  dontBuild = true;
  # node_modules must stay exactly as published (upstream does the same):
  # strip/patchShebangs would rewrite the native addons and the bun-pty .so
  # files, and RPATH shrinking has nothing to shrink.
  dontFixup = true;

  # The prebuilt tree is copied as published; node_modules is linked to the
  # fixed-output dependency tree so the store does not hold a second copy.
  installPhase = ''
    runHook preInstall

    mkdir -p "$out/lib/openchamber"
    cp -a . "$out/lib/openchamber"
    # The tarball ships node_modules/ with only its bundleDependencies
    # (bun-pty, zod); replace it with the installed tree so bare imports from
    # build/ resolve.
    rm -rf "$out/lib/openchamber/node_modules"
    ln -s ${bunDeps}/node_modules "$out/lib/openchamber/node_modules"

    mkdir -p "$out/bin"
    makeWrapper ${bun}/bin/bun "$out/bin/openchamber" \
      --run "cd $out/lib/openchamber" \
      --add-flags "build/bin/cli.js" \
      --prefix PATH : "${runtimePath}" \
      --set NODE_ENV production \
      --set LANG C.UTF-8

    runHook postInstall
  '';

  # bunDeps for the bump tooling; bun so scripts/bump resolves locks with the
  # same Bun the package builds with (the lockfile format follows it).
  passthru = { inherit bunDeps bun; };

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    got="$("$out/bin/openchamber" --version)"
    if [ "$got" != "${version}" ]; then
      echo "openchamber --version returned '$got', expected '${version}'" >&2
      exit 1
    fi

    # opencode follows OpenChamber's pin (@opencode/client, the same version the
    # tarball's bundled OpenCode server ships). A bump of one without the other
    # fails here instead of at runtime.
    pinned="$(jq -r '.dependencies["@opencode/client"]' "$out/lib/openchamber/package.json")"
    if [ "$pinned" != "${versions.opencode.version}" ]; then
      echo "openchamber ${version} pins @opencode/client $pinned," >&2
      echo "but nix/versions.json has opencode.version ${versions.opencode.version}" >&2
      echo "bump them together" >&2
      exit 1
    fi
    runHook postInstallCheck
  '';

  meta = {
    description = "Web UI and server for OpenCode sessions (prebuilt npm tarball)";
    homepage = "https://github.com/openchamber/openchamber";
    license = lib.licenses.mit;
    mainProgram = "openchamber";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryBytecode ];
  };
}
