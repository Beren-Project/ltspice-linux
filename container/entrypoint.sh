#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

windows_path() {
  local path
  path=$(realpath "$1")
  printf 'Z:%s' "${path//\//\\}"
}

run_ltspice() {
  # The single-quoted program is intentionally expanded by the inner Bash.
  # shellcheck disable=SC2016
  xvfb-run -a bash -c '
    wine "$@"
    status=$?
    wineserver -k >/dev/null 2>&1 || true
    exit "$status"
  ' bash /opt/ltspice/LTspice.exe "$@"
}

case "${1:-}" in
  --version)
    [[ $# -eq 1 ]] || { echo 'usage: --version' >&2; exit 2; }
    printf 'ltspice_version=%s\n' "$LTSPICE_VERSION"
    printf 'ltspice_exe_sha256=%s\n' "$(sha256sum /opt/ltspice/LTspice.exe | awk '{print $1}')"
    printf 'installer_sha256=%s\n' "$LTSPICE_INSTALLER_SHA256"
    printf 'wine_version=%s\n' "$(wine --version)"
    printf 'base_image_digest=%s\n' "$LTSPICE_BASE_IMAGE_DIGEST"
    ;;
  --run)
    [[ $# -eq 2 ]] || { echo 'usage: --run DECK' >&2; exit 2; }
    run_ltspice -ascii -b "$(windows_path "$2")"
    ;;
  *)
    run_ltspice "$@"
    ;;
esac
