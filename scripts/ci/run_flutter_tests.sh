#!/usr/bin/env bash
# Split Flutter tests into a blocking CI gate and a non-blocking environment
# quarantine bucket.
#
# Background (docs/flutter-test-baseline.txt): a full `flutter test` on a Linux
# host had 51 failures that were environmental, not Dart source regressions.
#   - 6 SQLite failures (snapshot_store_test, backup_js_channel_test) are fixed
#     by installing the host `libsqlite3-dev` package in CI, so those files stay
#     inside the blocking gate.
#   - 42 local HTTP/proxy/TLS fixture failures in the files below come from
#     `flutter_test`'s default HttpOverrides blocking real loopback sockets;
#     fixing them requires test-side changes (out of scope for WS-H).
#   - app_image_loader_test has a harness load failure in the baseline.
#   - update_prefs_migration_test depends on a locally built release
#     `rust/gstore_host/target/release/libgstore_host.so`.
#
# Therefore the blocking gate runs every test file EXCEPT the documented
# quarantine list, while CI still executes the quarantine bucket in a separate
# non-blocking step so its state remains visible and it can be promoted back
# once the test-side fixes land.
#
# Usage:
#   scripts/ci/run_flutter_tests.sh gate [extra flutter test args...]
#   scripts/ci/run_flutter_tests.sh env  [extra flutter test args...]
#   scripts/ci/run_flutter_tests.sh list-gate
#   scripts/ci/run_flutter_tests.sh list-env
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"

usage() {
  cat <<'EOF'
usage: scripts/ci/run_flutter_tests.sh <gate|env|list-gate|list-env> [extra flutter test args...]

Modes:
  gate        run all test files except the tracked environment quarantine list
  env         run only the tracked environment quarantine list
  list-gate   print gate test files (one per line)
  list-env    print existing quarantine test files (one per line)
EOF
}

if [ "$#" -lt 1 ]; then
  usage >&2
  exit 2
fi

MODE="$1"
shift

case "$MODE" in
  gate | env | list-gate | list-env) ;;
  -h | --help) usage; exit 0 ;;
  *)
    echo "ERROR: unknown mode: $MODE" >&2
    usage >&2
    exit 2
    ;;
esac

# Tracked environment-dependent suites. Keep reasons and promotion criteria in
# the header above; see docs/flutter-test-baseline.txt for the original 51.
QUARANTINE=(
  "test/app_image_loader_test.dart"                 # baseline suite load failure ("no current invoker")
  "test/module_downloader_test.dart"                # loopback HttpServer blocked by flutter_test HttpOverrides
  "test/module_manifest_bundled_fallback_test.dart" # loopback HttpServer blocked by flutter_test HttpOverrides
  "test/module_release_resolver_test.dart"          # loopback HttpServer blocked by flutter_test HttpOverrides
  "test/request_debug_sender_test.dart"             # loopback HttpServer/TLS blocked by flutter_test HttpOverrides
  "test/update_prefs_migration_test.dart"           # requires host release libgstore_host.so + sqlite3 CLI
)

is_quarantined() {
  local rel="$1"
  local q
  for q in "${QUARANTINE[@]}"; do
    if [ "$rel" = "$q" ]; then
      return 0
    fi
  done
  return 1
}

cd "$REPO_ROOT"

if [ ! -d test ]; then
  echo "ERROR: test/ directory not found under $REPO_ROOT" >&2
  exit 2
fi

mapfile -t ALL_TESTS < <(find test -type f -name '*_test.dart' -print | LC_ALL=C sort)
if [ "${#ALL_TESTS[@]}" -eq 0 ]; then
  echo "ERROR: no test files found" >&2
  exit 2
fi

GATE_TESTS=()
ENV_TESTS=()
for f in "${ALL_TESTS[@]}"; do
  if is_quarantined "$f"; then
    ENV_TESTS+=("$f")
  else
    GATE_TESTS+=("$f")
  fi
done

if [ "${#GATE_TESTS[@]}" -eq 0 ]; then
  echo "ERROR: gate test file list is empty" >&2
  exit 2
fi

case "$MODE" in
  list-gate)
    printf '%s\n' "${GATE_TESTS[@]}"
    exit 0
    ;;
  list-env)
    if [ "${#ENV_TESTS[@]}" -gt 0 ]; then
      printf '%s\n' "${ENV_TESTS[@]}"
    fi
    exit 0
    ;;
  gate)
    echo "[flutter-test] mode=gate files=${#GATE_TESTS[@]} excluded_env_files=${#ENV_TESTS[@]}"
    flutter test "${GATE_TESTS[@]}" "$@"
    ;;
  env)
    if [ "${#ENV_TESTS[@]}" -eq 0 ]; then
      echo "[flutter-test] mode=env no environment-quarantined test files present"
      exit 0
    fi
    echo "[flutter-test] mode=env files=${#ENV_TESTS[@]} (non-blocking report; expected env failures may remain)"
    flutter test "${ENV_TESTS[@]}" "$@"
    ;;
esac
