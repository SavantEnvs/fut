#!/usr/bin/env bash
#
# mayhem/test.sh — run fut's own error-diagnostics suite (upstream `make test-error`) against the
# fut that mayhem/build.sh built with normal flags (mayhem/out/fut).
#
# Every test/error/*.fu carries `//ERROR: <message>` comments on the lines fut must reject. As in
# upstream's Makefile rule test/bin/%/error.txt: fut must exit with status 1 and its stderr must
# equal, line for line, "<file>(<line>): ERROR: <message>" built from those comments (golden diff).
# Then every test/*.fu (with test/Runner.fu) must transpile to C++ and to C without errors, and the
# output must define the Test class (a known-output check on the generators).
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"
: "${SRC:=/mayhem}"
cd "$SRC"

emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

FUT="$SRC/mayhem/out/fut"
if [ ! -x "$FUT" ]; then
  echo "test.sh: $FUT missing — mayhem/build.sh must build it" >&2
  emit_ctrf "fut-test-error" 0 1
  exit 1
fi
WORK="$(mktemp -d "${TMPDIR:-/tmp}/fut-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

passed=0 failed=0
for f in test/error/*.fu; do
  n="$(basename "$f" .fu)"
  "$FUT" -o "$WORK/$n.cs" "$f" 2>"$WORK/$n.err" >/dev/null
  rc=$?
  perl -ne 'print "$ARGV($.): $1\n" while m!//(ERROR: .+?)(?=$| //)!g' "$f" >"$WORK/$n.exp"
  if [ "$rc" -eq 1 ] && [ -s "$WORK/$n.exp" ] && diff -u --strip-trailing-cr "$WORK/$n.exp" "$WORK/$n.err" >"$WORK/$n.diff"; then
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
    echo "FAIL error/$n (exit $rc)"; head -20 "$WORK/$n.diff"
  fi
done

for f in test/*.fu; do
  n="$(basename "$f" .fu)"
  [ "$n" = Runner ] && continue
  for lang in cpp c; do
    case "$n" in MainArgs|MainMember|MainThrow|MainVoid) inputs=("$f") ;; *) inputs=("$f" test/Runner.fu) ;; esac
    out="$WORK/$n/Test.$lang"
    mkdir -p "$WORK/$n"
    D="$(echo "$lang" | tr a-z A-Z)"
    ns=(); [ "$n" = Namespace ] && ns=(-n Ns)
    "$FUT" -o "$out" "${ns[@]}" -D "$D" -I test "${inputs[@]}" >/dev/null 2>"$WORK/$n/$lang.err"
    rc=$?
    if [ "$rc" -ne 0 ] && grep -q "//FAIL:.*\<$lang\>" "$f"; then
      passed=$((passed + 1))   # upstream marks this test as an expected failure for $lang
    elif [ "$rc" -eq 0 ] && grep -q '\<Test\>' "$out"; then
      passed=$((passed + 1))
    else
      failed=$((failed + 1))
      echo "FAIL $n.$lang (exit $rc)"; head -5 "$WORK/$n/$lang.err"
    fi
  done
done

emit_ctrf "fut-test-error" "$passed" "$failed"
