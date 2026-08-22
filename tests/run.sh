#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
readonly script_dir
repo_root=$(cd -- "$script_dir/.." && pwd -P)
readonly repo_root
readonly runner="$repo_root/scripts/ltspice"
readonly expected_sha=485dabd2d7d8293de733a399719f6538efda4a54b48b181a14e07271186984d3

test_root=$(mktemp -d "${TMPDIR:-/tmp}/ltspice-linux-tests.XXXXXX")
trap 'rm -rf -- "$test_root"' EXIT
mkdir -p "$test_root/bin" "$test_root/graph-root" "$test_root/tmp" \
  "$test_root/xdg data" "$test_root/xdg runtime" "$test_root/xdg config/containers"

printf 'sentinel: runner must not modify this file\n' \
  >"$test_root/xdg config/containers/storage.conf"
config_sha_before=$(/usr/bin/sha256sum "$test_root/xdg config/containers/storage.conf" | awk '{print $1}')

cat >"$test_root/bin/podman-fake" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

: "${FAKE_PODMAN_LOG:?}"
: "${FAKE_NORMAL_IMAGE_STATE:?}"
: "${FAKE_DEDICATED_IMAGE_STATE:?}"
[[ -z ${CONTAINER_HOST:-} && -z ${CONTAINER_CONNECTION:-} ]] || exit 95
printf '%q ' "$@" >>"$FAKE_PODMAN_LOG"
printf '\n' >>"$FAKE_PODMAN_LOG"

dedicated=0
fake_root=""
fake_runroot=""
mount_program=""
while [[ ${1:-} == --* ]]; do
  case "$1" in
    --root)
      dedicated=1
      fake_root=$2
      shift 2
      ;;
    --runroot)
      fake_runroot=$2
      shift 2
      ;;
    --storage-driver)
      [[ $2 == overlay ]] || exit 98
      shift 2
      ;;
    --storage-opt)
      mount_program=${2#overlay.mount_program=}
      shift 2
      ;;
    *) exit 97 ;;
  esac
done

image_available() {
  if (( dedicated )); then
    [[ ${FAKE_DEDICATED_IMAGE_PRESENT:-0} == 1 || -e "$FAKE_DEDICATED_IMAGE_STATE" ]]
  else
    [[ ${FAKE_NORMAL_IMAGE_PRESENT:-1} == 1 || -e "$FAKE_NORMAL_IMAGE_STATE" ]]
  fi
}

case "${1:-} ${2:-}" in
  'image inspect')
    if (( dedicated )) && [[ ${FAKE_DEDICATED_USABLE:-1} != 1 ]]; then
      exit 125
    fi
    image_available || exit 1
    if (( dedicated )); then
      printf 'sha256:fake-dedicated-image|2300000000\n'
    else
      printf 'sha256:fake-normal-image|4500000000\n'
    fi
    ;;
  'system df')
    printf 'TYPE TOTAL ACTIVE SIZE RECLAIMABLE\nImages 1 0 2.3GB 0B\n'
    ;;
  *)
    case "${1:-}" in
      info)
        if (( dedicated )); then
          [[ ${FAKE_DEDICATED_USABLE:-1} == 1 ]] || exit 125
          [[ -n $fake_root && -n $fake_runroot && -x $mount_program ]] || exit 96
          printf 'true|%s|%s|%s|overlay|true|false\n' \
            "${FAKE_SELINUX_ENABLED:-false}" "$fake_root" "$fake_runroot"
        elif [[ " $* " == *' {{.Store.GraphRoot}} '* ]]; then
          printf '%s\n' "${FAKE_GRAPH_ROOT:?}"
        else
          printf 'true|%s|%s|%s|overlay|false|true\n' \
            "${FAKE_SELINUX_ENABLED:-false}" "${FAKE_GRAPH_ROOT:?}" "${FAKE_NORMAL_RUNROOT:?}"
        fi
        ;;
      build)
        if (( dedicated )); then
          touch "$FAKE_DEDICATED_IMAGE_STATE"
        else
          touch "$FAKE_NORMAL_IMAGE_STATE"
        fi
        ;;
      ps)
        printf 'CONTAINER ID IMAGE STATUS\n'
        ;;
      run)
        image_available || exit 125
        mount_spec=""
        deck_path=""
        previous=""
        for argument in "$@"; do
          if [[ $previous == --volume ]]; then
            mount_spec=$argument
          elif [[ $previous == --run ]]; then
            deck_path=$argument
          fi
          previous=$argument
        done
        if [[ " $* " == *' --version '* ]]; then
          printf 'ltspice_version=26.0.2\n'
          printf 'ltspice_exe_sha256=fake-executable-sha\n'
          printf 'installer_sha256=485dabd2d7d8293de733a399719f6538efda4a54b48b181a14e07271186984d3\n'
          printf 'wine_version=wine-fake\n'
          printf 'base_image_digest=sha256:fake-base\n'
          exit 0
        fi
        [[ -n "$mount_spec" && -n "$deck_path" ]] || exit 2
        host_directory=${mount_spec%:/work:Z}
        deck_name=${deck_path##*/}
        stem=${deck_name%.cir}
        deck="$host_directory/$deck_name"
        if grep -F 'CONTAINER_FAIL' "$deck" >/dev/null; then
          exit 42
        elif grep -F 'NO_LOG' "$deck" >/dev/null; then
          exit 0
        elif grep -F 'MISSING_MODEL' "$deck" >/dev/null; then
          printf "Fatal Error: Can't find definition of model\n" >"$host_directory/$stem.log"
        else
          printf 't63=0.0010000005\n' >"$host_directory/$stem.log"
          printf 'fake raw\n' >"$host_directory/$stem.raw"
          printf 'fake measurement database\n' >"$host_directory/$stem.db"
        fi
        ;;
      *)
        echo "unexpected fake Podman command: $*" >&2
        exit 99
        ;;
    esac
    ;;
esac
EOF
chmod 0755 "$test_root/bin/podman-fake"

cat >"$test_root/bin/fuse-overlayfs-fake" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod 0755 "$test_root/bin/fuse-overlayfs-fake"

cat >"$test_root/bin/sha256sum" <<EOF
#!/usr/bin/env bash
set -euo pipefail
if [[ \${1:-} == *valid-installer.msi ]]; then
  printf '%s  %s\n' '$expected_sha' "\$1"
else
  exec /usr/bin/sha256sum "\$@"
fi
EOF
chmod 0755 "$test_root/bin/sha256sum"

export FAKE_PODMAN_LOG="$test_root/podman.log"
export FAKE_NORMAL_IMAGE_STATE="$test_root/normal-image-state"
export FAKE_DEDICATED_IMAGE_STATE="$test_root/dedicated-image-state"
export FAKE_GRAPH_ROOT="$test_root/graph-root"
export FAKE_NORMAL_RUNROOT="$test_root/normal-runroot"
export PODMAN_BIN="$test_root/bin/podman-fake"
export LTSPICE_FUSE_OVERLAYFS="$test_root/bin/fuse-overlayfs-fake"
export XDG_DATA_HOME="$test_root/xdg data"
export XDG_RUNTIME_DIR="$test_root/xdg runtime"
export XDG_CONFIG_HOME="$test_root/xdg config"
export TMPDIR="$test_root/tmp"
export CONTAINER_HOST='ssh://must-not-be-used.invalid/run/podman.sock'
export CONTAINER_CONNECTION='must-not-be-used'

printf -v expected_graph_root_q '%q' "$XDG_DATA_HOME/ltspice-linux/podman/storage"
printf -v expected_run_root_q '%q' "$XDG_RUNTIME_DIR/ltspice-linux/podman"

pass_count=0

pass() {
  printf 'ok - %s\n' "$1"
  ((pass_count += 1))
}

fail_test() {
  printf 'not ok - %s\n%s\n' "$1" "${2:-}" >&2
  exit 1
}

expect_status() {
  local expected=$1
  local name=$2
  shift 2
  local output
  local actual
  set +e
  output=$("$@" 2>&1)
  actual=$?
  set -e
  [[ $actual -eq $expected ]] || fail_test "$name" "expected status $expected, got $actual: $output"
  REPLY=$output
  pass "$name"
}

expect_contains() {
  local text=$1
  local expected=$2
  local name=$3
  [[ $text == *"$expected"* ]] || fail_test "$name" "missing '$expected' in: $text"
  pass "$name"
}

expect_file_contains() {
  local file=$1
  local expected=$2
  local name=$3
  grep -F -- "$expected" "$file" >/dev/null \
    || fail_test "$name" "missing '$expected' in $file: $(<"$file")"
  pass "$name"
}

expect_status 2 'usage without command' "$runner"
expect_contains "$REPLY" 'usage: scripts/ltspice' 'usage text is stable'

expect_status 0 'version succeeds with fake image' "$runner" version
expect_contains "$REPLY" 'runner_version=0.1.0' 'version includes runner identity'
expect_contains "$REPLY" 'ltspice_version=26.0.2' 'version includes LTspice identity'
expect_contains "$REPLY" 'using the existing normal-store reference image' 'missing preferred image is handled explicitly'
expect_status 0 'normal-store reference notice is not repeated' "$runner" version
if [[ $REPLY == *'using the existing normal-store reference image'* ]]; then
  fail_test 'normal-store reference notice is emitted only once'
fi
pass 'normal-store reference notice is emitted only once'
# The positional parameter is intentionally expanded by the inner Bash.
# shellcheck disable=SC2016
expect_status 0 'runner resolves its root outside the repository' \
  bash -c 'cd /tmp && "$1" version' bash "$runner"

printf 'wrong installer\n' >"$test_root/wrong-installer.msi"
: >"$FAKE_PODMAN_LOG"
FAKE_IMAGE_PRESENT=0 expect_status 1 'wrong installer hash is rejected' "$runner" build "$test_root/wrong-installer.msi"
if grep -F 'build ' "$FAKE_PODMAN_LOG" >/dev/null; then
  fail_test 'wrong installer does not invoke build'
fi
pass 'wrong installer does not invoke build'

printf 'test installer placeholder\n' >"$test_root/valid-installer.msi"
expect_status 1 'existing dedicated image is not overwritten' env PATH="$test_root/bin:$PATH" FAKE_DEDICATED_IMAGE_PRESENT=1 "$runner" build "$test_root/valid-installer.msi"
expect_contains "$REPLY" 'refusing to overwrite' 'existing image refusal is explained'

rm -f "$FAKE_DEDICATED_IMAGE_STATE"
: >"$FAKE_PODMAN_LOG"
expect_status 0 'build uses fake Podman successfully' env PATH="$test_root/bin:$PATH" FAKE_DEDICATED_IMAGE_PRESENT=0 "$runner" build "$test_root/valid-installer.msi"
expect_file_contains "$FAKE_PODMAN_LOG" '--layers=true' 'build enables space-efficient layer sharing'
expect_file_contains "$FAKE_PODMAN_LOG" '--force-rm=true' 'build forces intermediate cleanup'
expect_file_contains "$FAKE_PODMAN_LOG" 'localhost/ltspice-linux:26.0.2' 'build uses fixed image tag'
expect_file_contains "$FAKE_PODMAN_LOG" '--storage-driver overlay' 'build targets explicit overlay storage'
expect_file_contains "$FAKE_PODMAN_LOG" 'overlay.mount_program=' 'build targets fuse-overlayfs'
expect_file_contains "$FAKE_PODMAN_LOG" "$expected_graph_root_q" 'build uses XDG data path with spaces'
expect_file_contains "$FAKE_PODMAN_LOG" "$expected_run_root_q" 'build uses XDG runtime path with spaces'
if find "$TMPDIR" -maxdepth 1 -type d -name 'ltspice-linux-build.*' | grep . >/dev/null; then
  fail_test 'temporary build context is removed'
fi
pass 'temporary build context is removed'

deck_directory="$test_root/decks with spaces"
mkdir "$deck_directory"
printf '* valid deck\n.end\n' >"$deck_directory/one.cir"
: >"$FAKE_PODMAN_LOG"
expect_status 0 'run accepts a deck path containing spaces' "$runner" run "$deck_directory/one.cir"
expect_file_contains "$deck_directory/one.ltspice-run.txt" 'status=success' 'successful run provenance is written'
expect_file_contains "$deck_directory/one.ltspice-run.txt" 'raw_sha256=' 'raw output is recorded'
expect_file_contains "$deck_directory/one.ltspice-run.txt" 'database_sha256=' 'measurement database is recorded'
expect_file_contains "$deck_directory/one.ltspice-run.txt" 'storage_backend=dedicated-fuse' 'provenance records selected storage backend'
expect_file_contains "$FAKE_PODMAN_LOG" '--network=none' 'run disables container networking'
expect_file_contains "$FAKE_PODMAN_LOG" '--cap-drop=all' 'run drops all capabilities'
expect_file_contains "$FAKE_PODMAN_LOG" '--security-opt=no-new-privileges' 'run enables no-new-privileges'
expect_file_contains "$FAKE_PODMAN_LOG" '--userns=keep-id:uid=1000\,gid=1000' 'run maps the fixed internal UID and GID'
if grep -E '(^| )info ' "$FAKE_PODMAN_LOG" >/dev/null; then
  fail_test 'verified dedicated runtime avoids repeated Podman info probes' "$(<"$FAKE_PODMAN_LOG")"
fi
pass 'verified dedicated runtime avoids repeated Podman info probes'
if grep -F -- "$FAKE_GRAPH_ROOT" "$FAKE_PODMAN_LOG" >/dev/null; then
  fail_test 'dedicated run never targets the normal graph root'
fi
pass 'dedicated run never targets the normal graph root'

printf '* MISSING_MODEL\n.end\n' >"$deck_directory/fatal.cir"
expect_status 1 'fatal LTspice log is rejected' "$runner" run "$deck_directory/fatal.cir"
expect_file_contains "$deck_directory/fatal.ltspice-run.txt" 'reason=ltspice_log_fatal_error' 'fatal log provenance is explicit'

printf '* CONTAINER_FAIL\n.end\n' >"$deck_directory/container-fail.cir"
expect_status 1 'container failure is propagated' "$runner" run "$deck_directory/container-fail.cir"
expect_contains "$REPLY" 'container_status=42' 'container exit status is retained'

printf '* NO_LOG\n.end\n' >"$deck_directory/no-log.cir"
expect_status 1 'missing fresh log is rejected' "$runner" run "$deck_directory/no-log.cir"
expect_file_contains "$deck_directory/no-log.ltspice-run.txt" 'reason=fresh_log_missing' 'missing log provenance is explicit'

batch_directory="$test_root/batch"
mkdir "$batch_directory"
printf '* valid a\n.end\n' >"$batch_directory/a.cir"
printf '* MISSING_MODEL\n.end\n' >"$batch_directory/b.cir"
printf '* valid c\n.end\n' >"$batch_directory/c.cir"
: >"$FAKE_PODMAN_LOG"
expect_status 1 'batch continues and reports mixed results' "$runner" batch "$batch_directory"
expect_file_contains "$batch_directory/ltspice-batch-summary.txt" 'total=3' 'batch summary records total'
expect_file_contains "$batch_directory/ltspice-batch-summary.txt" 'passed=2' 'batch summary records passes'
expect_file_contains "$batch_directory/ltspice-batch-summary.txt" 'failed=1' 'batch summary records failures'
run_order=$(grep -- '--run' "$FAKE_PODMAN_LOG" | sed -nE 's/.*--run[[:space:]]+([^[:space:]]+).*/\1/p' | tr '\n' ' ')
[[ $run_order == *'/work/a.cir'*'/work/b.cir'*'/work/c.cir'* ]] \
  || fail_test 'batch decks run in filename order' "$run_order"
pass 'batch decks run in filename order'
inspect_count=$(grep -c -- 'image inspect' "$FAKE_PODMAN_LOG")
[[ $inspect_count -eq 1 ]] \
  || fail_test 'batch resolves image identity once per invocation' "inspect count: $inspect_count"
pass 'batch resolves image identity once per invocation'

empty_directory="$test_root/empty"
mkdir "$empty_directory"
expect_status 2 'empty batch directory is rejected' "$runner" batch "$empty_directory"

expect_status 0 'storage inspection succeeds' "$runner" storage
expect_contains "$REPLY" 'backend=dedicated-fuse' 'storage reports dedicated backend'
expect_contains "$REPLY" "graph_root=$XDG_DATA_HOME/ltspice-linux/podman/storage" 'storage reports dedicated graph root'
expect_contains "$REPLY" "run_root=$XDG_RUNTIME_DIR/ltspice-linux/podman" 'storage reports dedicated run root'
expect_contains "$REPLY" "mount_program=$(realpath "$LTSPICE_FUSE_OVERLAYFS")" 'storage reports the selected mount program'
expect_contains "$REPLY" 'supports_shifting=true' 'storage reports fuse shifting support'
expect_contains "$REPLY" 'uid_remapped_copy_expected=no' 'storage reports no remapped copy for fuse'
expect_contains "$REPLY" 'image_ref=localhost/ltspice-linux:26.0.2' 'storage identifies project image'
expect_contains "$REPLY" 'image_id=sha256:fake-dedicated-image' 'storage reports the selected image ID'
expect_contains "$REPLY" 'reported_image_size_bytes=2300000000' 'storage reports Podman image size'
expect_contains "$REPLY" 'storage_usage:' 'storage includes supported Podman usage accounting'

: >"$FAKE_PODMAN_LOG"
expect_status 0 'missing fuse falls back to normal store' env LTSPICE_FUSE_OVERLAYFS="$test_root/missing-fuse" "$runner" version
if grep -F -- '--root' "$FAKE_PODMAN_LOG" >/dev/null; then
  fail_test 'missing-fuse fallback does not target dedicated storage'
fi
pass 'missing-fuse fallback does not target dedicated storage'

expect_status 0 'native fallback storage reporting succeeds' env LTSPICE_FUSE_OVERLAYFS="$test_root/missing-fuse" "$runner" storage
expect_contains "$REPLY" 'backend=normal-store' 'native fallback backend is reported'
expect_contains "$REPLY" 'uid_remapped_copy_expected=yes' 'native fallback remap expectation is reported'
expect_contains "$REPLY" 'additional keep-id ownership-remapped layer copy' 'native fallback warning is informative'

: >"$FAKE_PODMAN_LOG"
expect_status 0 'unusable dedicated store falls back to normal store' env FAKE_DEDICATED_USABLE=0 "$runner" version
if grep -F -- '--root' "$FAKE_PODMAN_LOG" | grep -F -- ' run ' >/dev/null; then
  fail_test 'failed dedicated probe never runs a container in the dedicated store'
fi
pass 'failed dedicated probe never runs a container in the dedicated store'

expect_status 0 'SELinux host uses the safely configured normal-store fallback' \
  env FAKE_SELINUX_ENABLED=true "$runner" storage
expect_contains "$REPLY" 'backend=normal-store' 'SELinux fallback backend is reported'
expect_contains "$REPLY" 'backend_reason=dedicated_graphroot_selinux_labeling_not_configured' \
  'SELinux fallback explains why custom graphroot was not selected'

expect_status 1 'forced dedicated backend fails closed' env FAKE_DEDICATED_USABLE=0 LTSPICE_STORAGE_BACKEND=dedicated "$runner" version
expect_contains "$REPLY" 'dedicated fuse-overlayfs backend is unavailable' 'forced dedicated failure is explicit'

expect_status 0 'explicit normal backend remains supported' env LTSPICE_STORAGE_BACKEND=normal "$runner" version
expect_status 2 'invalid backend selection is rejected' env LTSPICE_STORAGE_BACKEND=surprise "$runner" version

mkdir "$test_root/non-1000-bin"
cat >"$test_root/non-1000-bin/id" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  -u|-g) printf '4242\n' ;;
  *) exec /usr/bin/id "$@" ;;
esac
EOF
chmod 0755 "$test_root/non-1000-bin/id"
cat >"$test_root/non-1000-bin/stat" <<'EOF'
#!/usr/bin/env bash
if [[ ${1:-} == -c && ${2:-} == %u && ${3:-} == -- \
    && ${4:-} == "${XDG_DATA_HOME}/ltspice-linux"* \
      || ${1:-} == -c && ${2:-} == %u && ${3:-} == -- \
    && ${4:-} == "${XDG_RUNTIME_DIR}/ltspice-linux/podman"* ]]; then
  printf '4242\n'
else
  exec /usr/bin/stat "$@"
fi
EOF
chmod 0755 "$test_root/non-1000-bin/stat"
: >"$FAKE_PODMAN_LOG"
expect_status 0 'host UID other than 1000 does not change the image identity mapping' \
  env PATH="$test_root/non-1000-bin:$PATH" "$runner" version
expect_file_contains "$FAKE_PODMAN_LOG" '--userns=keep-id:uid=1000\,gid=1000' \
  'non-1000 host still maps to fixed image UID 1000'

config_sha_after=$(/usr/bin/sha256sum "$test_root/xdg config/containers/storage.conf" | awk '{print $1}')
[[ $config_sha_after == "$config_sha_before" ]] \
  || fail_test 'runner does not modify global or user storage configuration'
pass 'runner does not modify global or user storage configuration'

printf '1..%d\n' "$pass_count"
