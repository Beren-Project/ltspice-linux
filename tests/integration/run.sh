#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
readonly script_dir
repo_root=$(cd -- "$script_dir/../.." && pwd -P)
readonly repo_root
readonly runner="$repo_root/scripts/ltspice"
readonly rc_deck="$repo_root/examples/rc-transient/rc.cir"
readonly missing_model_deck="$script_dir/missing-model.cir"

work_root=$(mktemp -d "${TMPDIR:-/tmp}/ltspice-linux-integration.XXXXXX")
trap 'rm -rf -- "$work_root"' EXIT
mkdir "$work_root/single" "$work_root/batch"

"$runner" version

cp "$rc_deck" "$work_root/single/rc.cir"
"$runner" run "$work_root/single/rc.cir"
grep -F 'status=success' "$work_root/single/rc.ltspice-run.txt" >/dev/null
[[ $(stat -c %u "$work_root/single/rc.log") -eq $(id -u) ]]
[[ $(stat -c %g "$work_root/single/rc.log") -eq $(id -g) ]]
[[ -s "$work_root/single/rc.db" ]]
[[ $(stat -c %u "$work_root/single/rc.db") -eq $(id -u) ]]
[[ $(stat -c %g "$work_root/single/rc.db") -eq $(id -g) ]]
grep -E '^database_sha256=[0-9a-f]{64}$' "$work_root/single/rc.ltspice-run.txt" >/dev/null

cp "$missing_model_deck" "$work_root/single/missing-model.cir"
if "$runner" run "$work_root/single/missing-model.cir"; then
  echo 'integration: missing model deck unexpectedly succeeded' >&2
  exit 1
fi
grep -F 'status=failure' "$work_root/single/missing-model.ltspice-run.txt" >/dev/null
grep -E 'reason=(container_exit_nonzero|ltspice_log_fatal_error)' \
  "$work_root/single/missing-model.ltspice-run.txt" >/dev/null

cp "$rc_deck" "$work_root/batch/a.cir"
cp "$missing_model_deck" "$work_root/batch/b.cir"
cp "$rc_deck" "$work_root/batch/c.cir"
if "$runner" batch "$work_root/batch"; then
  echo 'integration: mixed batch unexpectedly succeeded' >&2
  exit 1
fi
grep -F 'total=3' "$work_root/batch/ltspice-batch-summary.txt" >/dev/null
grep -F 'passed=2' "$work_root/batch/ltspice-batch-summary.txt" >/dev/null
grep -F 'failed=1' "$work_root/batch/ltspice-batch-summary.txt" >/dev/null

"$repo_root/examples/rc-transient/compare.sh"
printf 'integration=pass\n'
