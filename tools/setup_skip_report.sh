#!/bin/bash
# Runs only after tools/ci_setup.sh reported ok=false (toolchain install failed after retries).
#  - always: write the skip report + step summary (wording differs for a manual dispatch)
#  - scheduled run only: if the PREVIOUS completed scheduled run was also a setup skip, open ONE deduped
#    hs-pending issue ("HS refresh: toolchain install failing"). The first skip stays quiet (no issue, no email).
# How "previous run was a skip" is detected: its job has the step named "Setup blip report..." with
# conclusion success (or failure, if that run's issue call failed). That step only runs after a failed install.
# gh/API trouble never turns a green skip red: the check is skipped with a ::warning::.
# A failed `gh issue create` DOES exit 1: a real alert that did not go out should be visible.
set -u
GH=${GH:-gh}  # tests point this at a fake (/dev/shm is noexec, so PATH tricks do not work there)
EVENT=${GITHUB_EVENT_NAME:-schedule}; RUN=${GITHUB_RUN_ID:-0}
REPORT=${HS_SETUP_REPORT:-/tmp/hs-setup-report.json}; SUM=${GITHUB_STEP_SUMMARY:-/dev/null}
STEP_PREFIX='Setup blip report'
TITLE='HS refresh: toolchain install failing (2+ consecutive scheduled skips)'
now=$(date -u +%FT%TZ)
if [ "$EVENT" = schedule ]; then
  status=skip-setup; text='Toolchain install failed after retries (transient runner/network blip). Refresh was not attempted and nothing was deployed. The next scheduled run retries.'
else
  status=fail-setup; text="Toolchain install failed after retries on a manual $EVENT. This run is RED. Refresh was not attempted and nothing was deployed. Re-run the workflow."
fi
printf '{"now":"%s","target":"none","event":"%s","status":"%s","exit":%s,"steps":["toolchain install failed after retries; refresh not attempted; guard/deploy/verify did not run"],"issues":[]}\n' \
  "$now" "$EVENT" "$status" "$([ "$EVENT" = schedule ] && echo 0 || echo 1)" > "$REPORT" || exit 1
{ echo "## HS refresh: $status"; echo; echo "$text"; } >> "$SUM"
[ "$EVENT" = schedule ] || exit 0

runs=$($GH run list -w hs-refresh.yml --event schedule --status completed --limit 10 --json databaseId 2>/dev/null) \
  || { echo "::warning::setup_skip_report: gh run list failed; consecutive-skip check skipped"; exit 0; }
prev=$(printf '%s' "$runs" | jq -r --arg me "$RUN" '[.[] | select((.databaseId|tostring) != $me)][0].databaseId // empty' 2>/dev/null)
[ -n "$prev" ] || { echo "setup_skip_report: no previous completed scheduled run found; first skip stays quiet"; exit 0; }
pj=$($GH run view "$prev" --json jobs 2>/dev/null) \
  || { echo "::warning::setup_skip_report: gh run view $prev failed; consecutive-skip check skipped"; exit 0; }
hit=$(printf '%s' "$pj" | jq -r --arg p "$STEP_PREFIX" '[.jobs[].steps[] | select((.name|startswith($p)) and (.conclusion=="success" or .conclusion=="failure"))] | length' 2>/dev/null)
if [ "${hit:-0}" = 0 ]; then echo "setup_skip_report: previous scheduled run $prev was not a setup skip; first skip stays quiet"; exit 0; fi
echo "setup_skip_report: previous scheduled run $prev was also a setup skip -> second consecutive skip"
open=$($GH issue list --label hs-pending --state open --limit 200 --json title 2>/dev/null) \
  || { echo "::warning::setup_skip_report: gh issue list failed; cannot dedupe, not opening an issue"; exit 0; }
if printf '%s' "$open" | jq -e --arg t "$TITLE" 'any(.[]; .title == $t)' >/dev/null 2>&1; then
  echo "setup_skip_report: issue already open (deduped by title)"; exit 0
fi
$GH label create hs-pending --color D93F0B -f >/dev/null 2>&1 || true
url="${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-}/actions/runs"
body="Two scheduled hs-refresh runs in a row could not install wrangler/playwright after retries and skipped ($url/$prev, then $url/$RUN). Nothing was deployed and live HS pages are unchanged, but no refresh has run since.

Likely a runner image or apt/npm/playwright change, not an HS data problem. Check the 'Install wrangler + playwright' step in the latest run. If install works again, close this issue. A new one opens only if two more consecutive skips happen."
$GH issue create --label hs-pending --title "$TITLE" --body "$body" || { echo "::error::setup_skip_report: gh issue create failed"; exit 1; }
