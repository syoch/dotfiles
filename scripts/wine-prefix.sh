#!/usr/bin/env bash
# Ephemeral Wine prefixes layered over a golden base with overlayfs.
#
# Usage:
#   wine-prefix.sh provision             # build the golden prefix (idempotent)
#   wine-prefix.sh with <job> -- <cmd>   # run cmd in a throwaway prefix
#   wine-prefix.sh clean <job>           # unmount + discard a job prefix
#   wine-prefix.sh list                  # list live job prefixes
#
# The golden prefix lives under /wine/golden (read-only from the job's point
# of view: it is only ever a lowerdir). Each job gets an upper/work pair, so
# DLL overrides, registry changes and installed-tray icons never leak between
# jobs. This is the Wine equivalent of a dependency lock: the golden prefix
# declares the base, each job only pays for what it changes.
#
# Requires CAP_SYS_ADMIN (nspawn's default) for `mount -t overlay`.
set -euo pipefail

WINE_ROOT="${WINE_ROOT:-/wine}"
WINE_BIN="${WINE_BIN:-/run/current-system/sw/bin/wine}"
WINETRICKS_BIN="${WINETRICKS_BIN:-/run/current-system/sw/bin/winetricks}"
# Setuid helper for overlay mounts (installed via security.wrappers). The
# MCP server runs as uid 1000; only this tiny helper runs as root, and it
# accepts just a strict job id. Inside the container PATH is minimal, so
# absolute paths are used throughout.
PREFIX_MOUNT_BIN="${PREFIX_MOUNT_BIN:-/run/wrappers/bin/wine-prefix-mount}"
FINDMNT_BIN="${FINDMNT_BIN:-findmnt}"
GOLDEN="${WINE_ROOT}/golden"
JOBS="${WINE_ROOT}/jobs"

info() { printf '[wine-prefix] %s\n' "$*"; }
die() { printf '[wine-prefix] ERROR: %s\n' "$*" >&2; exit 1; }

need() { command -v "$1" >/dev/null 2>&1 || die "missing: $1 (check WINE_BIN/WINETRICKS_BIN)"; }

# Verbs are read from /etc/wine-prefix/verbs, one per line. Kept as a file so
# the Nix module can declare them as data (a dependency list) and rebuild the
# golden prefix when the list changes.
verbs_file="${VERBS_FILE:-/etc/wine-prefix/verbs}"

provision() {
  need "${WINE_BIN}"
  need "${WINETRICKS_BIN}"
  mkdir -p -m 0750 "${GOLDEN}"

  info "provisioning golden prefix at ${GOLDEN}"
  export WINEPREFIX="${GOLDEN}"
  # Wine 11 new WoW64: a single prefix runs both 32- and 64-bit code.
  # 32-bit DLLs load from lib/wine/i386-windows, so syswow64 stays empty.
  export WINEARCH="${WINEARCH:-wow64}"

  # Initialise if empty. `wineboot` is non-interactive with these vars.
  if [ ! -f "${GOLDEN}/windows" ]; then
    WINEDEBUG=-all "${WINE_BIN}" wineboot -u
  fi

  if [ -r "${verbs_file}" ]; then
    while IFS= read -r verb || [ -n "${verb}" ]; do
      case "${verb}" in ""|\#*) continue ;; esac
      info "winetricks ${verb}"
      WINEDEBUG=-all "${WINETRICKS_BIN}" -q "${verb}"
    done < "${verbs_file}"
  else
    info "no ${verbs_file}; base prefix only"
  fi
  info "golden prefix ready"
}

job_dirs() {
  local job="$1"
  # Strict allow-list: job ids come from the caller, never used as a path
  # without validation. Reject separators, dot segments and absolute paths.
  case "${job}" in
    *[!a-zA-Z0-9_-]*|""|.*) die "invalid job id: ${job}" ;;
  esac
  printf '%s\n' "${JOBS}/${job}"
}

mounted() { "${FINDMNT_BIN}" -rn -M "$1" >/dev/null 2>&1; }

with_job() {
  local job="$1"; shift
  [ "$#" -ge 1 ] || die "with <job> -- <cmd> needs a command"
  [ "$1" = "--" ] && shift
  need "${WINE_BIN}"

  local base upper work merged
  base="$(job_dirs "${job}")"
  upper="${base}/upper"
  work="${base}/work"
  merged="${base}/merged"
  # overlayfs requires workdir to be EMPTY and on the same fs as upperdir.
  # A previous failed mount can leave garbage in work/ (overlay creates an
  # internal `work/#...` entry), so reset all three dirs before mounting.
  if ! mounted "${merged}"; then
    # Reset via setuid helper too: overlay creates root-owned files in work/.
    "${PREFIX_MOUNT_BIN}" clean "${job}" || true
    mkdir -p -m 0750 "${upper}" "${work}" "${merged}"
    info "mounting overlay for ${job}"
    "${PREFIX_MOUNT_BIN}" mount "${job}" \
      || die "overlay mount failed (setuid helper: ${PREFIX_MOUNT_BIN})"
  fi

  export WINEPREFIX="${merged}"
  info "running in ${WINEPREFIX}"
  local rc=0
  "$@" || rc=$?
  return "${rc}"
}

clean_job() {
  local job="$1"
  local base
  base="$(job_dirs "${job}")"
  info "unmounting and discarding ${job} (setuid helper)"
  "${PREFIX_MOUNT_BIN}" clean "${job}" \
    || die "clean failed (setuid helper: ${PREFIX_MOUNT_BIN})"
}

list_jobs() {
  "${FINDMNT_BIN}" -rn -o TARGET -t overlay 2>/dev/null | grep -F "${JOBS}/" || true
}

main() {
  local cmd="${1:-}"; shift || true
  case "${cmd}" in
    provision) provision ;;
    with) with_job "$@" ;;
    clean) clean_job "$@" ;;
    list) list_jobs ;;
    *) die "usage: $0 {provision|with <job> -- <cmd>|clean <job>|list}" ;;
  esac
}

main "$@"
