#!/usr/bin/env bash
# Baseline-aware `dart analyze lib/` gate for CI.
#
# Problem: a bare `dart analyze lib/` tolerates exit code 2 (historical findings),
# which also lets NEW warnings/errors slip into main. This script compares the
# current analyzer diagnostics against `docs/qa-baseline.json` using the same
# finding identity as `scripts/qa/f2-quality.sh`: `(file, code, message)` as a
# count-based multiset, never line/column, so unrelated edits that shift lines do
# not break the gate, while an added duplicate of a known finding is caught.
#
# Generated FRB files under `lib/core/rust/generated/` are excluded from both
# sides (machine-generated and pinned to flutter_rust_bridge 2.12.0).
#
# Exit codes:
#   0  no new findings (historical baseline findings are tolerated)
#   1  new findings, analyzer hard failure, or missing/invalid baseline
#   2  usage error / missing required tool
#
# Usage:
#   scripts/ci/dart_analyze_baseline.sh [--baseline <path>] [--verbose]
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"

usage() {
  cat <<'EOF'
usage: scripts/ci/dart_analyze_baseline.sh [options]

Options:
  --baseline <path>  baseline JSON path (default: docs/qa-baseline.json)
  --verbose          print extra diagnostics
  -h, --help         show this help

Exit codes: 0 = no new findings; 1 = new findings / hard failure; 2 = usage error.
EOF
}

BASELINE="$REPO_ROOT/docs/qa-baseline.json"
VERBOSE=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --baseline)
      if [ "$#" -lt 2 ]; then
        echo "ERROR: --baseline requires a path" >&2
        exit 2
      fi
      BASELINE="$2"
      shift 2
      ;;
    --verbose) VERBOSE=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *)
      echo "ERROR: unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [ "${BASELINE#/}" = "$BASELINE" ]; then
  BASELINE="$REPO_ROOT/$BASELINE"
fi

for tool in dart python3; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "ERROR: required tool not found: $tool" >&2
    exit 2
  fi
done

cd "$REPO_ROOT"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

if [ "$VERBOSE" = 1 ]; then
  echo "[dart] dart analyze --format=json lib/" >&2
fi

set +e
dart analyze --format=json lib/ >"$WORK/out.json" 2>"$WORK/out.err"
DART_RC=$?
set -e

python3 - "$DART_RC" "$REPO_ROOT" "$BASELINE" "$WORK/out.json" "$WORK/out.err" <<'PY'
import json
import os
import sys
from collections import Counter

rc = int(sys.argv[1])
repo_root = sys.argv[2]
baseline_path = sys.argv[3]
out_path = sys.argv[4]
err_path = sys.argv[5]

GENERATED_DIR = 'lib/core/rust/generated/'


def repo_rel(p):
    if not p:
        return p
    a = os.path.abspath(p)
    try:
        return os.path.relpath(a, repo_root)
    except ValueError:
        return p


def norm_msg(s):
    return (s or '').strip()


if rc not in (0, 2):
    err = open(err_path, encoding='utf-8', errors='replace').read()[-400:]
    print('FAIL: dart analyze exited with rc=%d (expected 0=clean, 2=findings)' % rc)
    if err.strip():
        print('stderr tail:\n%s' % err)
    sys.exit(1)

raw = open(out_path, encoding='utf-8', errors='replace').read().strip()
parsed = []
if raw:
    try:
        parsed.append(json.loads(raw))
    except json.JSONDecodeError:
        for line in raw.splitlines():
            line = line.strip()
            if not line:
                continue
            try:
                parsed.append(json.loads(line))
            except json.JSONDecodeError as e:
                print('FAIL: dart analyze output is not valid JSON: %s' % e)
                sys.exit(1)

findings = []
for obj in parsed:
    for diag in (obj.get('diagnostics') or []):
        loc = diag.get('location') or {}
        file = loc.get('file')
        if not file:
            continue
        rel = repo_rel(file)
        if rel.startswith(GENERATED_DIR):
            continue
        findings.append((
            rel,
            diag.get('code') or '(no code)',
            norm_msg(diag.get('problemMessage') or ''),
        ))

if not os.path.exists(baseline_path):
    print('FAIL: baseline file not found: %s' % baseline_path)
    print('Hint: run `bash scripts/qa/f2-quality.sh --capture-baseline` to refresh it (coordinator decision).')
    sys.exit(1)

try:
    with open(baseline_path, encoding='utf-8') as fh:
        base = json.load(fh)
except (OSError, json.JSONDecodeError) as e:
    print('FAIL: baseline file is not valid JSON: %s (%s)' % (baseline_path, e))
    sys.exit(1)

base_findings = []
for item in (base.get('dart') or []):
    file = item.get('file')
    if not file:
        continue
    rel = repo_rel(file)
    if rel.startswith(GENERATED_DIR):
        continue
    base_findings.append((
        rel,
        item.get('code') or '(no code)',
        norm_msg(item.get('message') or ''),
    ))

cur = Counter(findings)
old = Counter(base_findings)
new_items = []
fixed_items = []
for key in sorted(set(cur) | set(old)):
    c_count = cur.get(key, 0)
    b_count = old.get(key, 0)
    if c_count > b_count:
        new_items.append((key, c_count - b_count))
    elif b_count > c_count:
        fixed_items.append((key, b_count - c_count))


def fmt(key):
    return '%s [%s] %s' % key


print('== dart analyze baseline gate ==')
print('baseline: %s' % os.path.relpath(baseline_path, repo_root))
print('dart analyze: rc=%d current=%d (baseline %d)' % (
    rc, len(findings), len(base_findings)))

new_total = sum(n for _, n in new_items)
fixed_total = sum(n for _, n in fixed_items)
print('new findings: %d' % new_total)
for key, n in new_items:
    print('  NEW dart: %s (x%d)' % (fmt(key), n))
if fixed_total:
    print('fixed findings: %d (informational only)' % fixed_total)
    for key, n in fixed_items[:20]:
        print('  FIXED dart: %s (x%d)' % (fmt(key), n))
    if len(fixed_items) > 20:
        print('  ... and %d more fixed finding identities' % (len(fixed_items) - 20))

if new_total > 0:
    print('FAIL: %d new analyzer finding(s) must be fixed or explicitly baselined by the coordinator' % new_total)
    sys.exit(1)

print('PASS: no new analyzer findings (baseline only: %d)' % len(base_findings))
sys.exit(0)
PY
