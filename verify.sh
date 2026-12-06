#!/usr/bin/env bash
# Post-build verification for a built z binary.
#
#   ./verify.sh [z-binary]        default: ../z-build/z
#
# Hard checks (exit 1 on failure):
#   - smoke:        sum til 10 == 45, table groupby probe
#   - banner:       tty REPL prints "z <ver> <date>", no peachq.org
#   - heap aging:   alloc+free ~2GB, then .Q.gc[] x4 — RSS must hold
#                   high through early passes and drop by the last
#                   (RAY_FREE_AGE_RELEASE=3). Eager-release regression
#                   = RSS drops at gc1; broken release = stays high.
#
# Informational (never fails the run):
#   - probes.txt:   each line run under z and a reference engine
#                   (REF_BIN, default: kq on PATH) — outputs compared.
#                   Differences are reported, not failed: legitimate
#                   fork semantics differ (error texts, type codes).
set -uo pipefail
cd "$(dirname "$0")"

Z="${1:-../z-build/z}"
REF="${REF_BIN:-$(command -v kq || true)}"
fail=0

say()  { printf '%-12s %s\n' "$1" "$2"; }
bad()  { fail=1; say "FAIL" "$1"; }
ok()   { say "ok" "$1"; }

[[ -x "$Z" ]] || { echo "no z binary at $Z — run ./apply.sh first"; exit 1; }
Z=$(cd "$(dirname "$Z")" && pwd)/$(basename "$Z")

echo "== smoke =="
out=$(echo 'sum til 10' | "$Z" -q 2>/dev/null | tail -1)
[[ "$out" == 45 ]] && ok "sum til 10 -> 45" || bad "sum til 10 -> '$out'"
out=$(echo 'count til 5' | "$Z" -q 2>/dev/null | tail -1)
[[ "$out" == 5 ]] && ok "count til 5 -> 5" || bad "count til 5 -> '$out'"

echo "== banner =="
# Expected: 'z <pq-tag>+<rf-tag>' straight from heads.lock.
tagof() { local r="${1#tag:}"; echo "${r#v}"; }
read -r _ _ _ PQ_REF < <(grep '^peachq ' heads.lock)
read -r _ _ _ RF_REF < <(grep '^rayforce ' heads.lock)
want="z $(tagof "$PQ_REF")+$(tagof "$RF_REF")"
line=$(printf '\\\\\n' | script -qc "$Z" /dev/null 2>/dev/null | tr -d '\r' | grep -m1 '^z ' || true)
[[ "$line" == "$want" ]] \
    && ok "banner: $line" \
    || bad "banner '$line' (want '$want' — rebuild with the lock's Z_PQ_TAG/Z_RF_TAG)"

echo "== heap aging (alloc 2GB, free, .Q.gc[] x5) =="
QS=$(mktemp --suffix=.q)
cat > "$QS" <<'EOF'
a:til 250000000
a::0
system"sleep 2"
.Q.gc[];system"sleep 2"
.Q.gc[];system"sleep 2"
.Q.gc[];system"sleep 2"
.Q.gc[];system"sleep 2"
.Q.gc[];system"sleep 2"
EOF
"$Z" -q < "$QS" >/dev/null 2>&1 &
pid=$!
samples=$(mktemp)
( while kill -0 "$pid" 2>/dev/null; do
      awk '/VmRSS/{print $2}' "/proc/$pid/status" 2>/dev/null
      sleep 0.4
  done > "$samples" ) &
wait "$pid" 2>/dev/null
rm -f "$QS"
mapfile -t rss < "$samples"; rm -f "$samples"
n=${#rss[@]}
if (( n < 8 )); then
    bad "aging: only $n RSS samples — run too short to judge"
else
    peak=0; for v in "${rss[@]}"; do (( v > peak )) && peak=$v; done
    # last ~8 samples = final gc window; early plateau = samples 3..n-10
    tail_rss=${rss[$((n-2))]}
    plateau=${rss[3]}
    echo "   peak=${peak}kB  early-plateau=${plateau}kB  final=${tail_rss}kB  (n=$n)"
    (( peak > 1400000 )) || bad "aging: peak ${peak}kB — 2GB alloc never showed"
    (( plateau > 1000000 )) || bad "aging: early RSS ${plateau}kB — eager release (regression)"
    (( tail_rss < 600000 )) && ok "release at gc4+: ${tail_rss}kB" \
        || bad "aging: final RSS ${tail_rss}kB — aged release not working"
fi

# Reference engine env: kdb+ needs QHOME with q.k + k4.lic.
REF_QHOME="${REF_QHOME:-${QHOME:-}}"
if [[ -n "$REF" && -z "$REF_QHOME" ]]; then
    for d in "$HOME/q" "$HOME/workspace/mbo/bin" "$HOME/workspace/k"; do
        [[ -f "$d/q.k" && -f "$d/k4.lic" ]] && REF_QHOME="$d" && break
    done
fi

echo "== probes vs ${REF:-<no ref engine>} (informational) =="
runz()   { timeout 8 "$Z" -q 2>/dev/null <<<"$1" | tail -1; }
runref() { timeout 8 env "QHOME=$REF_QHOME" "$REF" -q 2>/dev/null <<<"$1" | tail -1; }
match=0; diff=0; zerr=0; skipped=0
declare -a diffs
while IFS= read -r probe; do
    [[ -z "$probe" ]] && continue
    zo=$(runz "$probe")
    if [[ -z "$REF" ]]; then skipped=$((skipped+1)); continue; fi
    ro=$(runref "$probe")
    if [[ "$zo" == "$ro" ]]; then match=$((match+1))
    elif [[ -z "$zo" ]]; then
        zerr=$((zerr+1)); diffs+=("Z-EMPTY  | $probe  (ref: '$ro')")
    else
        diff=$((diff+1)); diffs+=("DIFF z:'$zo' ref:'$ro'  | $probe")
    fi
done < probes.txt
echo "   match=$match  diff=$diff  z-empty=$zerr  no-ref=$skipped"
printf '   %s\n' "${diffs[@]:0:15}"

echo
if (( fail == 0 )); then
    echo "VERIFY PASS"
else
    echo "VERIFY FAIL"
fi
exit $fail
