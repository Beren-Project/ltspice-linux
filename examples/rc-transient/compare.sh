#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
readonly script_dir
repo_root=$(cd -- "$script_dir/../.." && pwd -P)
readonly repo_root
readonly runner="$repo_root/scripts/ltspice"
readonly deck="$script_dir/rc.cir"
readonly analytic_t63=0.001
readonly relative_tolerance=0.005

command -v ngspice >/dev/null 2>&1 || { echo 'compare: ngspice is required' >&2; exit 2; }

work_root=$(mktemp -d "${TMPDIR:-/tmp}/ltspice-rc-compare.XXXXXX")
trap 'rm -rf -- "$work_root"' EXIT
mkdir "$work_root/ltspice" "$work_root/ngspice"
cp "$deck" "$work_root/ltspice/rc.cir"
cp "$deck" "$work_root/ngspice/rc.cir"

"$runner" run "$work_root/ltspice/rc.cir"
ngspice -b -o "$work_root/ngspice/rc.log" "$work_root/ngspice/rc.cir" >/dev/null

extract_t63() {
  local log_file=$1
  awk '
    tolower($1) ~ /^t63:?$/ {
      for (field = 2; field <= NF; field += 1) {
        if (toupper($field) == "AT" && field < NF) {
          print $(field + 1)
          exit
        }
        if ($field == "=" && field < NF) {
          print $(field + 1)
          exit
        }
      }
    }
  ' "$log_file"
}

ltspice_t63=$(extract_t63 "$work_root/ltspice/rc.log")
ngspice_t63=$(extract_t63 "$work_root/ngspice/rc.log")
[[ -n "$ltspice_t63" ]] || { echo 'compare: LTspice t63 measurement missing' >&2; exit 1; }
[[ -n "$ngspice_t63" ]] || { echo 'compare: ngspice t63 measurement missing' >&2; exit 1; }

awk -v lt="$ltspice_t63" -v ng="$ngspice_t63" -v expected="$analytic_t63" -v tol="$relative_tolerance" '
  function abs(value) { return value < 0 ? -value : value }
  BEGIN {
    lt_error = abs(lt - expected) / expected
    ng_error = abs(ng - expected) / expected
    cross_error = abs(lt - ng) / expected
    printf "analytic_t63_s=%.12g\n", expected
    printf "ltspice_t63_s=%.12g\n", lt
    printf "ngspice_t63_s=%.12g\n", ng
    printf "ltspice_relative_error=%.6g\n", lt_error
    printf "ngspice_relative_error=%.6g\n", ng_error
    printf "cross_relative_difference=%.6g\n", cross_error
    if (lt_error > tol || ng_error > tol || cross_error > tol) exit 1
  }
'

printf 'comparison=pass\n'
