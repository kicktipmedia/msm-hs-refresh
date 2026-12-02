#!/bin/bash
# CI toolchain install (wrangler + playwright/chromium) with retries.
# Why: hs-refresh run 46671315112 (Dec 1 7:46 AM MT) died here when apt could not
# fetch 3 font .deb files from security.ubuntu.com ("Could not wait for server fd").
# That is a runner/network blip, not an HS or deploy problem.
#
# Behaviour
#   - each install command is retried HS_SETUP_TRIES times (default 3), sleeping
#     HS_SETUP_SLEEP seconds * attempt number between tries (default 20)
#   - each attempt is killed after HS_SETUP_TIMEOUT seconds (default 600) and counts as a failure
#   - on success: writes ok=true to $GITHUB_OUTPUT, exit 0 (a failed write exits 1: red, never silent green)
#   - on final failure: writes ok=false, prints a ::warning::, and
#       HS_SETUP_SOFT=1 (scheduled runs)  -> exit 0 (job stays green, refresh is skipped, next cron retries)
#       otherwise (manual dispatch)       -> exit 1 (red; a human is watching)
# This script never touches the guard, the deploy, the verify or the rollback; those still fail red
# in tools/run.py. It only decides whether the *toolchain install* blip is allowed to turn the run red.
set -u
TRIES=${HS_SETUP_TRIES:-3}; SLEEP=${HS_SETUP_SLEEP:-20}; TMO=${HS_SETUP_TIMEOUT:-600}  # TMO = seconds allowed per install attempt
for v in TRIES SLEEP TMO; do case "${!v}" in ''|*[!0-9]*) echo "::error::ci_setup: HS_SETUP_$v must be a whole number, got '${!v}'"; exit 1;; esac; done
[ "$TRIES" -ge 1 ] && [ "$TMO" -ge 1 ] || { echo "::error::ci_setup: HS_SETUP_TRIES and HS_SETUP_TIMEOUT must be >= 1"; exit 1; }
NPM_CMD=${HS_NPM_CMD:-npm i -g wrangler@4}
PIP_CMD=${HS_PIP_CMD:-pip install -q playwright pyyaml}  # pyyaml: tests/run_tests.sh W1 (workflow wiring) must really run in CI
PW_CMD=${HS_PW_CMD:-python -m playwright install --with-deps chromium}
OUTF=${GITHUB_OUTPUT:-/dev/null}
log(){ echo "ci_setup: $*"; }
# A failed write must go red: a missing ok= output would make every gated step skip green.
setout(){ echo "$1" >> "$OUTF" || { echo "::error title=hs-refresh setup::cannot write '$1' to GITHUB_OUTPUT"; exit 1; }; }
retry(){  # retry <label> <cmd string>
  local label=$1 cmd=$2 n=1 rc
  while :; do
    timeout "$TMO" bash -c "$cmd" >/dev/null; rc=$?  # rc 124 = timed out, retried like any other failure
    [ $rc = 0 ] && { log "$label ok (attempt $n)"; return 0; }
    log "$label FAILED rc=$rc (attempt $n/$TRIES)"
    [ $n -ge "$TRIES" ] && return $rc
    sleep $((SLEEP * n)); n=$((n + 1))
  done
}
# apt: let apt itself retry flaky mirror connections (GitHub runners only)
if [ "${CI:-}" = true ] && command -v sudo >/dev/null 2>&1 && [ -d /etc/apt/apt.conf.d ]; then
  echo 'Acquire::Retries "5";' | sudo tee /etc/apt/apt.conf.d/80-hs-retries >/dev/null 2>&1 || true
fi
failed=
retry npm "$NPM_CMD" || failed="npm"
[ -z "$failed" ] && { retry pip "$PIP_CMD" || failed="pip"; }
[ -z "$failed" ] && { retry playwright "$PW_CMD" || failed="playwright"; }
if [ -z "$failed" ]; then setout ok=true; exit 0; fi
setout ok=false
msg="toolchain install failed after $TRIES tries ($failed): treated as a transient runner/network blip"
if [ "${HS_SETUP_SOFT:-}" = 1 ]; then
  echo "::warning title=hs-refresh setup blip::$msg. Refresh skipped this run; the next scheduled run retries. No deploy, guard or verify step ran."
  log "SOFT SKIP: $msg"
  exit 0
fi
echo "::error title=hs-refresh setup failed::$msg"
log "HARD FAIL: $msg"
exit 1
