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
mkdir -p "$test_root/bin" "$test_root/graph-root" "$test_root/tmp"

cat >"$test_root/bin/podman-fake" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

: "${FAKE_PODMAN_LOG:?}"
: "${FAKE_IMAGE_STATE:?}"
printf '%q ' "$@" >>"$FAKE_PODMAN_LOG"
printf '\n' >>"$FAKE_PODMAN_LOG"

image_available() {
  [[ ${FAKE_IMAGE_PRESENT:-1} == 1 || -e "$FAKE_IMAGE_STATE" ]]
}

case "${1:-} ${2:-}" in
  'image inspect')
    image_available || exit 1
    printf 'sha256:fake-ltspice-image\n'
    ;;
  'system df')
    printf 'TYPE TOTAL ACTIVE SIZE RECLAIMABLE\nImages 1 0 2.6GB 0B\n'
    ;;
  *)
    case "${1:-}" in
      info)
        printf '%s\n' "${FAKE_GRAPH_ROOT:?}"
        ;;
      build)
        touch "$FAKE_IMAGE_STATE"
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
export FAKE_IMAGE_STATE="$test_root/image-state"
export FAKE_GRAPH_ROOT="$test_root/graph-root"
export PODMAN_BIN="$test_root/bin/podman-fake"
export TMPDIR="$test_root/tmp"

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
  grep -F -- "$expected" "$file" >/dev/null || fail_test "$name" "missing '$expected' in $file"
  pass "$name"
}

expect_status 2 'usage without command' "$runner"
expect_contains "$REPLY" 'usage: scripts/ltspice' 'usage text is stable'

expect_status 0 'version succeeds with fake image' "$runner" version
expect_contains "$REPLY" 'runner_version=0.1.0' 'version includes runner identity'
expect_contains "$REPLY" 'ltspice_version=26.0.2' 'version includes LTspice identity'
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
expect_status 1 'existing image is not overwritten' env PATH="$test_root/bin:$PATH" FAKE_IMAGE_PRESENT=1 "$runner" build "$test_root/valid-installer.msi"
expect_contains "$REPLY" 'refusing to overwrite' 'existing image refusal is explained'

rm -f "$FAKE_IMAGE_STATE"
: >"$FAKE_PODMAN_LOG"
expect_status 0 'build uses fake Podman successfully' env PATH="$test_root/bin:$PATH" FAKE_IMAGE_PRESENT=0 "$runner" build "$test_root/valid-installer.msi"
expect_file_contains "$FAKE_PODMAN_LOG" '--layers=false' 'build disables layer cache'
expect_file_contains "$FAKE_PODMAN_LOG" '--force-rm=true' 'build forces intermediate cleanup'
expect_file_contains "$FAKE_PODMAN_LOG" 'localhost/ltspice-linux:26.0.2' 'build uses fixed image tag'
if find "$TMPDIR" -maxdepth 1 -type d -name 'ltspice-linux-build.*' | grep . >/dev/null; then
  fail_test 'temporary build context is removed'
fi
pass 'temporary build context is removed'

deck_directory="$test_root/decks with spaces"
mkdir "$deck_directory"
printf '* valid deck\n.end\n' >"$deck_directory/one.cir"
expect_status 0 'run accepts a deck path containing spaces' "$runner" run "$deck_directory/one.cir"
expect_file_contains "$deck_directory/one.ltspice-run.txt" 'status=success' 'successful run provenance is written'
expect_file_contains "$deck_directory/one.ltspice-run.txt" 'raw_sha256=' 'raw output is recorded'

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

empty_directory="$test_root/empty"
mkdir "$empty_directory"
expect_status 2 'empty batch directory is rejected' "$runner" batch "$empty_directory"

expect_status 0 'storage inspection succeeds' "$runner" storage
expect_contains "$REPLY" 'image_ref=localhost/ltspice-linux:26.0.2' 'storage identifies project image'

printf '1..%d\n' "$pass_count"
