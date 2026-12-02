# Sourced by tests/run_tests.sh (uses check, ROOT, OUT). CI install hardening + consecutive-skip issue. No network, no real gh, no sleeping.
S2="$OUT/setup2"; rm -rf "$S2"; mkdir -p "$S2"
sr(){ n=$1; shift; ( cd "$S2"; rm -f "$n.out"; env HS_SETUP_SLEEP=0 GITHUB_OUTPUT="$S2/$n.out" "$@" bash "$ROOT/tools/ci_setup.sh" > "$S2/$n.log" 2>&1; echo $? > "$S2/$n.rc" ); }

# --- change 2: a failed GITHUB_OUTPUT write goes red ---
mkdir -p "$S2/isdir"
( cd "$S2"; env HS_SETUP_SLEEP=0 HS_NPM_CMD=true HS_PIP_CMD=true HS_PW_CMD=true HS_SETUP_SOFT=1 GITHUB_OUTPUT="$S2/isdir" bash "$ROOT/tools/ci_setup.sh" > o1.log 2>&1; echo $? > o1.rc )
check "O1 unwritable GITHUB_OUTPUT on a successful install exits 1 with ::error::, never silent green" "[ \$(cat $S2/o1.rc) = 1 ] && grep -q '::error' $S2/o1.log"
( cd "$S2"; env HS_SETUP_SLEEP=0 HS_NPM_CMD=true HS_PIP_CMD=true HS_PW_CMD=false HS_SETUP_SOFT=1 GITHUB_OUTPUT="$S2/isdir" bash "$ROOT/tools/ci_setup.sh" > o2.log 2>&1; echo $? > o2.rc )
check "O2 unwritable GITHUB_OUTPUT on a soft skip exits 1 (a missing ok= must not look like a green skip)" "[ \$(cat $S2/o2.rc) = 1 ] && grep -q '::error' $S2/o2.log"

# --- change 1: PyYAML installed in CI, W1 strict there ---
check "Y1 default pip command installs pyyaml" "grep -q 'pip install -q playwright pyyaml' $ROOT/tools/ci_setup.sh"

# --- optional: per-command timeout, input validation ---
t0=$(date +%s); sr t1 HS_NPM_CMD=true HS_PIP_CMD=true 'HS_PW_CMD=sleep 20' HS_SETUP_TRIES=2 HS_SETUP_TIMEOUT=1 HS_SETUP_SOFT=1; t1=$(date +%s)
check "T5 a hung install is killed at HS_SETUP_TIMEOUT, retried, then soft-skips (rc 124 in log, <10 s)" "[ \$(cat $S2/t1.rc) = 0 ] && grep -qx 'ok=false' $S2/t1.out && [ \$(grep -c 'rc=124' $S2/t1.log) = 2 ] && [ $((t1-t0)) -lt 10 ]"
sr t2 HS_SETUP_TRIES=abc
check "T6 non-numeric HS_SETUP_TRIES exits 1 with ::error:: instead of looping" "[ \$(cat $S2/t2.rc) = 1 ] && grep -q '::error' $S2/t2.log"
sr t3 HS_SETUP_TRIES=0
check "T7 HS_SETUP_TRIES=0 exits 1" "[ \$(cat $S2/t3.rc) = 1 ]"

# --- change 3: second consecutive scheduled skip opens a deduped hs-pending issue ---
F="$S2/fake"; mkdir -p "$F/bin"
cat > "$F/bin/gh" <<'GH'
#!/bin/bash
echo "gh $*" >> "$FAKE/calls.log"
case "$1 $2" in
  "run list")   [ -e "$FAKE/runs.fail" ] && exit 1; cat "$FAKE/runs.json";;
  "run view")   [ -e "$FAKE/view.fail" ] && exit 1; cat "$FAKE/view_$3.json";;
  "issue list") [ -e "$FAKE/issues.fail" ] && exit 1; cat "$FAKE/issues.json";;
  "issue create") [ -e "$FAKE/create.fail" ] && exit 1; echo "$*" | tr '\n' ' ' >> "$FAKE/create.log"; echo >> "$FAKE/create.log";;
  "label create") :;;
  *) exit 99;;
esac
GH
chmod +x "$F/bin/gh"
SKIPJ='{"jobs":[{"steps":[{"name":"Install wrangler + playwright (retried)","conclusion":"success"},{"name":"Setup blip report (scheduled run skipped, nothing deployed)","conclusion":"success"}]}]}'
OKJ='{"jobs":[{"steps":[{"name":"Install wrangler + playwright (retried)","conclusion":"success"},{"name":"Setup blip report (scheduled run skipped, nothing deployed)","conclusion":"skipped"},{"name":"Refresh","conclusion":"success"}]}]}'
OLDJ='{"jobs":[{"steps":[{"name":"Install wrangler + playwright","conclusion":"success"},{"name":"Refresh","conclusion":"success"}]}]}'
q(){  # q <name> <event> <prev view json|-> [extra shell to prep $F]
  n=$1; ev=$2; pj=$3; rm -rf "$F/$n"; mkdir -p "$F/$n"; local D="$F/$n"
  echo '[{"databaseId":900},{"databaseId":800},{"databaseId":700}]' > "$D/runs.json"; echo '[]' > "$D/issues.json"
  [ "$pj" != - ] && printf '%s' "$pj" > "$D/view_800.json"
  [ -n "${4:-}" ] && eval "$4"
  ( cd "$D"; env GH="bash $F/bin/gh" FAKE="$D" GITHUB_EVENT_NAME=$ev GITHUB_RUN_ID=900 GITHUB_REPOSITORY=o/r GITHUB_STEP_SUMMARY="$D/summary.md" HS_SETUP_REPORT="$D/report.json" bash "$ROOT/tools/setup_skip_report.sh" > "$D/log" 2>&1; echo $? > "$D/rc" )
}
nc(){ [ -s "$F/$1/create.log" ] && wc -l < "$F/$1/create.log" || echo 0; }
q q1 schedule "$OKJ"
check "Q1 first scheduled skip (previous run fine): no issue, green, skip-setup report + summary" "[ \$(cat $F/q1/rc) = 0 ] && [ \$(nc q1) = 0 ] && grep -q '\"status\":\"skip-setup\"' $F/q1/report.json && grep -q 'skip-setup' $F/q1/summary.md && python3 -c \"import json;json.load(open('$F/q1/report.json'))\""
q q2 schedule "$SKIPJ"
check "Q2 second consecutive scheduled skip opens exactly one hs-pending issue with both run links" "[ \$(cat $F/q2/rc) = 0 ] && [ \$(nc q2) = 1 ] && grep -q -- '--label hs-pending' $F/q2/create.log && grep -q 'toolchain install failing' $F/q2/create.log && grep -q 'runs/800' $F/q2/create.log && grep -q 'runs/900' $F/q2/create.log"
q q3 schedule "$SKIPJ" 'echo "[{\"title\":\"HS refresh: toolchain install failing (2+ consecutive scheduled skips)\"}]" > "$D/issues.json"'
check "Q3 same-title open issue dedupes: no second issue" "[ \$(cat $F/q3/rc) = 0 ] && [ \$(nc q3) = 0 ] && grep -q deduped $F/q3/log"
q q4 workflow_dispatch "$SKIPJ"
check "Q4 manual dispatch: no gh calls at all, fail-setup report, RED wording, exit 0 from this step" "[ \$(cat $F/q4/rc) = 0 ] && [ ! -e $F/q4/calls.log ] && grep -q 'fail-setup' $F/q4/report.json && grep -q 'RED' $F/q4/summary.md && ! grep -q 'next scheduled run retries' $F/q4/summary.md"
q q5 schedule - 'touch "$D/runs.fail"'
check "Q5 gh run list failing stays green with a ::warning:: and opens nothing" "[ \$(cat $F/q5/rc) = 0 ] && [ \$(nc q5) = 0 ] && grep -q '::warning' $F/q5/log"
q q6 schedule "$SKIPJ" 'touch "$D/create.fail"'
check "Q6 a failed issue create goes red (alert did not go out)" "[ \$(cat $F/q6/rc) = 1 ] && grep -q '::error' $F/q6/log"
q q7 schedule "$OLDJ"
check "Q7 previous run from before this change (no blip step) counts as not-a-skip" "[ \$(cat $F/q7/rc) = 0 ] && [ \$(nc q7) = 0 ]"
q q8 schedule - 'echo "[{\"databaseId\":900}]" > "$D/runs.json"'
check "Q8 only the current run in history: first skip stays quiet" "[ \$(cat $F/q8/rc) = 0 ] && [ \$(nc q8) = 0 ]"
q q9 schedule - 'touch "$D/view.fail"'
check "Q9 gh run view failing stays green with a ::warning:: and opens nothing" "[ \$(cat $F/q9/rc) = 0 ] && [ \$(nc q9) = 0 ] && grep -q '::warning' $F/q9/log"
q q10 schedule "$SKIPJ" 'touch "$D/issues.fail"'
check "Q10 cannot dedupe (issue list fails): opens nothing, stays green" "[ \$(cat $F/q10/rc) = 0 ] && [ \$(nc q10) = 0 ]"
