#!/bin/bash
# CI toolchain install (wrangler + playwright/chromium) with retries.
# Why: hs-refresh run 46671315112 (Dec 1 7:46 AM MT) died here when apt could not
# fetch 3 font .deb files from security.ubuntu.com ("Could not wait for server fd").
# That is a runner/network blip, not an HS or deploy problem.
#
# Behaviour
#   - each install command is retried HS_SETUP_TRIES times (default 3), sleeping
#     HS_SETUP_SLEEP seconds * attempt number between tries (default 20)
#   - on success: writes ok=true to $GITHUB_OUTPUT, exit 0
#   - on final failure: writes ok=false, prints a ::warning::, and
#       HS_SETUP_SOFT=1 (scheduled runs)  -> exit 0 (job stays green, refresh is skipped, next cron retries)
#       otherwise (manual dispatch)       -> exit 1 (red; a human is watching)
# This script never touches the guard, the deploy, the verify or the rollback; those still fail red
# in tools/run.py. It only decides whether the *toolchain install* blip is allowed to turn the run red.
set -u
TRIES=${HS_SETUP_TRIES:-3}; SLEEP=${HS_SETUP_SLEEP:-20}
NPM_CMD=${HS_NPM_CMD:-npm i -g wrangler@4}
PIP_CMD=${HS_PIP_CMD:-pip install -q playwright}
PW_CMD=${HS_PW_CMD:-python -m playwright install --with-deps chromium}
OUTF=${GITHUB_OUTPUT:-/dev/null}
log(){ echo "ci_setup: $*"; }
retry(){  # retry <label> <cmd string>
  local label=$1 cmd=$2 n=1 rc
  while :; do
    bash -c "$cmd" >/dev/null; rc=$?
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
if [ -z "$failed" ]; then echo "ok=true" >> "$OUTF"; exit 0; fi
echo "ok=false" >> "$OUTF"
msg="toolchain install failed after $TRIES tries ($failed): treated as a transient runner/network blip"
if [ "${HS_SETUP_SOFT:-}" = 1 ]; then
  echo "::warning title=hs-refresh setup blip::$msg. Refresh skipped this run; the next scheduled run retries. No deploy, guard or verify step ran."
  log "SOFT SKIP: $msg"
  exit 0
fi
echo "::error title=hs-refresh setup failed::$msg"
log "HARD FAIL: $msg"
exit 1
