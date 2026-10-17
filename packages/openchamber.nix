{
  lib,
  stdenv,
  fetchurl,
  buildNpmPackage,
  nodejs_24,
  makeWrapper,
  autoPatchelfHook,
}:

buildNpmPackage rec {
  pname = "openchamber";
  version = "2.4.0";

  # Published tarball of @openchamber/web. It already contains the built server
  # (server/, dist/, public/), so there is no build step — only the dependency
  # tree has to be materialized.
  src = fetchurl {
    url = "https://registry.npmjs.org/@openchamber/web/-/web-${version}.tgz";
    hash = "sha256-nFI0hvsgv0rmmUuQDy9tVW8nfR2NyemAA/xG9FrmPss=";
  };

  # The tarball ships a bun.lock, not a package-lock.json. The committed
  # lockfile was generated once from the published package
  # (`npm install --package-lock-only --ignore-scripts --include=optional`)
  # so the dependency tree is reproducible instead of resolving ranges at
  # build time. postPatch is part of the npmDeps derivation too, so the deps
  # hash and the build see the same lockfile.
  postPatch = ''
    cp ${./openchamber/package-lock.json} package-lock.json
  '';

  npmDepsHash = "sha256-PBjAmmU3KgRwCznY9x/wQSgxfuJofOhs0a5CCr/3Sjw=";

  dontNpmBuild = true;

  # @vscode/ripgrep resolves its binary from the platform optional dependency
  # (@vscode/ripgrep-linux-x64), so optional deps must be installed.
  npmInstallFlags = [ "--include=optional" ];

  nativeBuildInputs = [
    makeWrapper
    autoPatchelfHook
  ];

  # sherpa-onnx (local dictation) ships a prebuilt libonnxruntime.so that links
  # against libstdc++/libgcc; node-pty ships prebuilt pty.node.
  buildInputs = [ stdenv.cc.cc.lib ];

  # node-pty is the PTY backend under Node (bun-pty is only used by the Bun
  # runtime and is not built here), so run with nodejs_24 (engines >= 24.14.0).
  installPhase = ''
    runHook preInstall
    mkdir -p $out/lib/openchamber
    cp -r . $out/lib/openchamber
    mkdir -p $out/bin
    makeWrapper ${nodejs_24}/bin/node $out/bin/openchamber \
      --add-flags "$out/lib/openchamber/bin/cli.js"
    runHook postInstall
  '';

  meta = {
    description = "Web UI for OpenCode (published @openchamber/web bundle)";
    mainProgram = "openchamber";
    platforms = [ "x86_64-linux" ];
  };
}
