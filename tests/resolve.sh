#!/usr/bin/env bash
# Mac-side tests of node-version, the resolver of nodeVersion. It needs bash and jq only, no sandbox.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
resolver=$repo/files/usr/local/lib/sbx-node/node-version
index=$repo/tests/index.json
fails=0

# resolve <spec>: the resolver reads the trimmed index on stdin
resolve() {
  "$resolver" "$1" <"$index"
}

# expect <what> <actual> <expected>
expect() {
  if [ "$2" = "$3" ]; then
    echo "PASS $1"
  else
    echo "FAIL $1: got '$2', want '$3'"
    fails=$((fails + 1))
  fi
}

expect "lts is the newest LTS" "$(resolve lts)" v26.15.0
expect "a major is its newest release" "$(resolve 24)" v24.24.0
expect "a major with no LTS still resolves" "$(resolve 25)" v25.9.0
expect "an exact version is itself" "$(resolve 24.23.0)" v24.23.0
expect "an exact version may be a release that is not LTS" "$(resolve 24.10.0)" v24.10.0
expect "a major with only prereleases fails: 27" "$(resolve 27 2>&1; echo rc=$?)" "no Node release for 27
rc=1"
expect "an exact prerelease-only major cannot be reached: 27.0.0" "$(resolve 27.0.0 2>/dev/null; echo rc=$?)" "rc=1"
expect "a major with no release fails" "$(resolve 99 2>/dev/null; echo rc=$?)" "rc=1"
expect "an unknown exact version fails" "$(resolve 24.99.0 2>/dev/null; echo rc=$?)" "rc=1"
expect "the failure names the spec" "$(resolve 99 2>&1 >/dev/null)" "no Node release for 99"
expect "the failure names an exact spec" "$(resolve 24.99.0 2>&1 >/dev/null)" "no Node release for 24.99.0"
# Dot boundary: 2 is a prefix of 24 and 22 but is no major of this index; 4.24.0 sits inside v24.24.0.
expect "a major matches on the dot: 2 is not 24" "$(resolve 2 2>/dev/null; echo rc=$?)" "rc=1"
expect "an exact version matches whole: 4.24.0 is not v24.24.0" "$(resolve 4.24.0 2>/dev/null; echo rc=$?)" "rc=1"
expect "an exact version matches whole: 24.2.0 is not v24.24.0" "$(resolve 24.2.0 2>/dev/null; echo rc=$?)" "rc=1"
expect "a prerelease spec is refused" "$(resolve 27.0.0-alpha.0.3.0 2>&1 >/dev/null)" "no Node release for 27.0.0-alpha.0.3.0"
expect "a spec of the wrong form is refused" "$(resolve latest 2>&1 >/dev/null)" "no Node release for latest"
expect "a spec with a v is refused" "$(resolve v24.24.0 2>/dev/null; echo rc=$?)" "rc=1"
expect "a major.minor spec is refused" "$(resolve 24.24 2>/dev/null; echo rc=$?)" "rc=1"
expect "an empty spec is refused" "$(resolve "" 2>&1 >/dev/null)" "no Node release for "
expect "a regex spec is refused" "$(resolve '.*' 2>/dev/null; echo rc=$?)" "rc=1"

echo
if [ "$fails" -eq 0 ]; then
  echo "all passed"
else
  echo "$fails failed"
fi
[ "$fails" -eq 0 ]
