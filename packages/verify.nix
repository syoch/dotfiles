{
  lib,
  writeShellApplication,
  bash,
  bun,
  glibc,
  opencode2,
  sqlite,
  jq,
  curl,
  git,
  util-linux,
  coreutils,
  gnused,
  gnugrep,
  findutils,
  nix,
  systemd,
}:

# `verify` — the repository check runner (source: packages/verify/verify.ts).
#
# The wrapper is what the derivation buys: every tool a check may need
# (bun/sqlite3/jq/curl/git/flock/nix/systemctl) is on the PATH of the checks the
# runner spawns, so checks stay plain executables with no dependency plumbing of
# their own. Checks live in the checked-out repository at
# `<root>/.agents/checks/<name>/run`; results and logs are written under
# $XDG_DATA_HOME/opencode/verify (never into the repository).
writeShellApplication {
  name = "verify";

  runtimeInputs = [
    bash
    bun
    sqlite
    jq
    curl
    git
    util-linux # flock (exclusive checks)
    coreutils
    gnused
    gnugrep
    findutils
    nix # nix-instantiate (nix-parse check)
    systemd # systemctl (plugin-load check reads the unit environment)
  ];

  text = ''
    # Unpatched (bun) binaries need the FHS loader path. The sandbox binds
    # $VERIFY_GLIBC/lib64 at /lib64 so such binaries run with /proc/self/exe
    # pointing at themselves — which bun's self-exec (e.g. `run --standalone`
    # spawning `serve`) requires. NixOS provides the same path via nix-ld.
    export VERIFY_GLIBC=${glibc}
    # The agent runtime checks drive (opencode) — pinned by Nix, not by PATH.
    export VERIFY_OPENCODE=${lib.getExe opencode2}
    exec ${lib.getExe bun} ${./verify/verify.ts} "$@"
  '';

  meta = {
    description = "Run .agents/checks/<name>/run and record results (SQLite + logs)";
    mainProgram = "verify";
    platforms = [ "x86_64-linux" ];
  };
}
