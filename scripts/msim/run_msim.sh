#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Run the sim / apb / func tests of every Makefile.<PROTOCOL> (or the ones
# named) on minisim's msim instead of Icarus. The Makefiles stay as they
# are: SIM=ivl2msim turns each iverilog command line into a ./simv script
# that runs msim, and a vvp stand-in runs such a script. Synthesis is not
# run (the Makefiles' yosys steps are skipped). Pass / fail as in
# scripts/ci_regression.sh: TEST PASSED, and no ERROR for apb / func.
#   MSIM=/path/to/msim bash scripts/msim/run_msim.sh [JOBS] [PROTOCOL...]
# Environment: MSIM (default: msim on PATH), MSIM_FLAGS (default
# "-threads 1"; add e.g. "-seed 3"), MSIM_TIMEOUT per run in s (1200).
# Results: work/msim/summary.txt, logs in work/msim/logs/.
set -u
cd "$(dirname "$0")/../.."
ROOT=$(pwd)
JOBS="${1:-$(nproc)}"; shift || true
OUT=$ROOT/work/msim
export PATH="$ROOT/scripts/msim:$PATH" MSIM="${MSIM:-$(command -v msim)}" MSIM_FLAGS="${MSIM_FLAGS:--threads 1}" ROOT OUT
[ -x "$MSIM" ] || { echo "msim not found: set MSIM"; exit 2; }
rm -rf "$OUT"; mkdir -p "$OUT/logs" "$OUT/res" "$OUT/run"
one() {
  p=$1; mk=Makefile.$p; d=$OUT/run/$p; mkdir -p "$d/work"
  for f in "$ROOT"/*; do b=$(basename "$f"); case "$b" in work|simv*|*.vcd) ;; *) ln -s "$f" "$d/$b";; esac; done
  cd "$d"; r=""
  for t in sim apb func; do
    [ $t = sim ] || grep -q "^$t:" "$mk" || continue
    log=$OUT/logs/${t}_$p.log
    make -f "$mk" SIM=ivl2msim SYN=true "$t" >"$log" 2>&1
    if grep -q "TEST PASSED" "$log" && { [ $t = sim ] || ! grep -q "ERROR" "$log"; }; then r="$r $t:ok"; else r="$r $t:FAIL"; fi
  done
  echo "$r" > "$OUT/res/$p.res"; cd "$ROOT"; rm -rf "$d"
}
export -f one
if [ $# -gt 0 ]; then printf '%s\n' "$@"; else ls Makefile.* | sed 's/^Makefile\.//' | grep -vx common; fi | xargs -P "$JOBS" -I{} bash -c 'one {}'
pass=0; fail=0; failed=""
for res in "$OUT"/res/*.res; do
  p=$(basename "$res" .res)
  for t in $(cat "$res"); do
    if [ "${t#*:}" = ok ]; then pass=$((pass + 1)); else fail=$((fail + 1)); failed="$failed ${t%%:*}:$p"; fi
  done
done
{ echo "msim: $("$MSIM" -version 2>/dev/null | head -1)"; echo "PASS $pass FAIL $fail"; [ -n "$failed" ] && echo "FAILED:$failed"; } | tee "$OUT/summary.txt"
[ "$fail" -eq 0 ]
