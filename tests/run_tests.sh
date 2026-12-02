#!/bin/bash
# Offline-safe test suite; each test runs on a throwaway copy of the repo (no deploy).
set -u; ROOT=$(cd "$(dirname "$0")/.." && pwd); OUT=${1:-/tmp/hs-tests}; rm -rf "$OUT"; mkdir -p "$OUT"; fail=0
# Drop a committed production hold. Offline tests must not inherit one; production
# still refuses to deploy when the root they are given actually has hold set.
fresh_state(){ jq 'del(.hold)' "$1" > "$2"; }
copy(){ rm -rf "$OUT/$1"; mkdir -p "$OUT/$1"; cp -a "$ROOT/site" "$ROOT/data" "$OUT/$1/"; fresh_state "$ROOT/state.json" "$OUT/$1/state.json"; }
# Throwaway copy without recorded state finals (rid F). Tests that need the synthetic
# sf_final.html (6A-F Skyridge 21-17) to publish must use this: once site/ is resynced to
# a live tree that already shows the real finals, the recorded 6A-F row makes that fixture a
# CONFLICT -> pending -> "no site change -> skip deploy", so the mocked deploy/verify/rollback
# path is never reached and B1/B2/wrangler/verify-timeout fail-close (hs-refresh Nov 25-26).
copy_nof(){ copy "$1"; python3 -c "import json,sys;p=sys.argv[1];d=json.load(open(p));d['finals']=[f for f in d['finals'] if f.get('rid')!='F'];json.dump(d,open(p,'w'),indent=1)" "$OUT/$1/data/hs_scores.json"; }
run(){ name=$1; shift; copy $name; python3 "$ROOT/tools/run.py" --root "$OUT/$name" "$@" > "$OUT/$name.log" 2>&1; echo $? > "$OUT/$name.rc"; }
check(){ if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fail=1; fi; }
# T1 frozen fixture of finals already in data/hs_scores.json: full path is a no-op.
# Do not drop --fixture. A live KSL fetch fails this check whenever KSL posts a new
# final, which fail-closes hs-refresh before the Refresh step can publish it.
# Clear the recorded input_hash in the throwaway copy so T1 always exercises the full
# read->build->diff path (otherwise a committed hash short-circuits to skip-unchanged).
# Run manually (not via run()) so the reset applies; T1b repeats the same fixture.
FX1="$ROOT/tests/fixtures/posted_r1.html"
copy t1_dry; jq '.input_hash=null' "$OUT/t1_dry/state.json" > "$OUT/t1_state.tmp" && mv "$OUT/t1_state.tmp" "$OUT/t1_dry/state.json"
# Overlay frozen R1-era hub/standings HTML. T1 --now is Oct 31 (QF still upcoming
# in the ticker). After site/ is synced to a later live snapshot (QF scores, SF
# ticker), the Oct 31 patcher would rewrite those pages and fail-close this check.
cp "$ROOT/tests/fixtures/posted_r1_hs_index.html" "$OUT/t1_dry/site/high-school/index.html"
cp "$ROOT/tests/fixtures/posted_r1_hs_standings.html" "$OUT/t1_dry/site/high-school/standings/index.html"
cp "$ROOT/tests/fixtures/posted_r1_hs_recruiting.html" "$OUT/t1_dry/site/high-school/recruiting/index.html"
# Keep T1 on the R1-only scores snapshot. Recorded later-round finals in
# data/hs_scores.json would patch this throwaway tree and fail-close the no-op.
cp "$ROOT/tests/fixtures/posted_r1_scores.json" "$OUT/t1_dry/data/hs_scores.json"
python3 "$ROOT/tools/run.py" --root "$OUT/t1_dry" --fixture "$FX1" --now 2026-10-31T07:05:00-06:00 --event dispatch > "$OUT/t1_dry.log" 2>&1; echo $? > "$OUT/t1_dry.rc"
check "T1 fixture dry run is no-op skip" "grep -q '\"status\": \"skip-nochange\"' $OUT/t1_dry/report.json && grep -q 'changed files \[\]' $OUT/t1_dry.log && grep -q 'sources: 1 pages, 16 score lines' $OUT/t1_dry.log"
# T1b second run with the same fixture hits cheap skip (hash, not a second live fetch)
python3 "$ROOT/tools/run.py" --root "$OUT/t1_dry" --fixture "$FX1" --now 2026-10-31T07:35:00-06:00 > "$OUT/t1b.log" 2>&1
check "T1b repeat run hits input-hash skip" "grep -q skip-unchanged $OUT/t1_dry/report.json && grep -q 'inputs unchanged since last run -> skip' $OUT/t1b.log"
# T2 scheduled run outside window
run t2_window --event schedule --now 2026-10-31T12:00:00-06:00
check "T2 schedule outside window skips before fetch" "grep -q skip-window $OUT/t2_window/report.json"
# T3 new final: synthetic unrecorded state final. Semifinals are already in
# data/hs_scores.json, so an SF fixture would conflict instead of patch.
# Drop already-recorded state finals from the throwaway scores so 21-17 still publishes
# (live data/hs_scores.json now has the Nov 20 6A/5A finals).
copy t3_newfinal
python3 -c "import json;p='$OUT/t3_newfinal/data/hs_scores.json';d=json.load(open(p));d['finals']=[f for f in d['finals'] if f.get('rid')!='F'];json.dump(d,open(p,'w'),indent=1)"
python3 "$ROOT/tools/run.py" --root "$OUT/t3_newfinal" --fixture "$ROOT/tests/fixtures/sf_final.html" --now 2026-11-07T07:05:00-07:00 --event dispatch --target none > "$OUT/t3_newfinal.log" 2>&1; echo $? > "$OUT/t3_newfinal.rc"
check "T3 new final patches only high-school/*" "python3 -c \"import json;r=json.load(open('$OUT/t3_newfinal/report.json'));c=r['changed'];assert r['status']=='dry-run' and c and all(x.startswith('high-school/') for x in c),r\""
diff -ru "$ROOT/site" "$OUT/t3_newfinal/out" > "$OUT/t3_newfinal.diff"
check "T3 synthetic 6A final Skyridge 21-17 in bracket + ticker" "grep -q 'Skyridge 21' $OUT/t3_newfinal.diff && grep -q 'Corner Canyon 17' $OUT/t3_newfinal.diff"
# T4 conflict fixture. Strip recorded state finals so the 5A-F conflict still has
# nothing posted, matching the original assertion.
copy t4_conflict
python3 -c "import json;p='$OUT/t4_conflict/data/hs_scores.json';d=json.load(open(p));d['finals']=[f for f in d['finals'] if f.get('rid')!='F'];json.dump(d,open(p,'w'),indent=1)"
python3 "$ROOT/tools/run.py" --root "$OUT/t4_conflict" --fixture "$ROOT/tests/fixtures/conflict_a.html" --fixture "$ROOT/tests/fixtures/conflict_b.html" --now 2026-11-07T07:05:00-07:00 --event dispatch --target none > "$OUT/t4_conflict.log" 2>&1; echo $? > "$OUT/t4_conflict.rc"
check "T4 conflict -> pending + issue, no score published" "python3 -c \"import json;r=json.load(open('$OUT/t4_conflict/report.json'));s=json.load(open('$OUT/t4_conflict/data/hs_scores.json'));assert any(i['title'].startswith('HS pending: 5A-F') for i in r['issues']);assert any(p.get('class')=='5A' and p.get('rid')=='F' for p in s['pending']);assert not any(f.get('rid')=='F' for f in s['finals'])\""
check "T4 no conflict final score in output" "! diff -ru $ROOT/site $OUT/t4_conflict/out | grep -E '^\+.*(West 24|Orem 21|Orem 27)'"
# --- B1/B2 (mocked Cloudflare/wrangler/fetch via HS_MOCK; never touches network deploy) ---
L=$(jq -r .live_id "$ROOT/state.json"); FX="$ROOT/tests/fixtures/sf_final.html"; NOW=2026-11-07T07:05:00-07:00
gitinit(){ (cd "$OUT/$1" && git init -q && git add -A && git -c user.name=t -c user.email=t@t commit -qm base); }
# workflow failure step, copied from hs-refresh.yml
wf_fail(){ (cd "$OUT/$1" && git checkout -- data site && git clean -fdq data site && if jq -e .hold state.json >/dev/null && ! git diff --quiet -- state.json; then git add state.json && git -c user.name=t -c user.email=t@t commit -qm hold; else git checkout -- state.json; fi); }
echo "{\"canon\":[\"$L\",\"$L\"],\"verify_bad\":true}" > "$OUT/m_b1.json"
copy_nof t5_b1; gitinit t5_b1
HS_MOCK="$OUT/m_b1.json" python3 "$ROOT/tools/run.py" --root "$OUT/t5_b1" --target production --fixture "$FX" --now $NOW > "$OUT/t5_b1.log" 2>&1; echo $? > "$OUT/t5_b1.rc"
check "B precondition: sf_final fixture changes site (mocked deploy path reached)" "grep -q 'changed files \['\''high-school/' $OUT/t5_b1.log && ! grep -q 'no site change -> skip deploy' $OUT/t5_b1.log"
check "B1 verify fail -> exit 16, rollback confirmed, hold set" "[ \$(cat $OUT/t5_b1.rc) = 16 ] && grep -q 'ROLLED BACK to .* confirmed' $OUT/t5_b1.log && jq -e '.hold.code==16' $OUT/t5_b1/state.json >/dev/null"
wf_fail t5_b1
check "B1 data/site not committed (HEAD~1..HEAD touches only state.json, tree clean)" "(cd $OUT/t5_b1 && [ \"\$(git diff --name-only HEAD~1 HEAD)\" = state.json ] && git diff --quiet HEAD -- data site)"
echo "{\"canon\":[\"$L\"]}" > "$OUT/m_ok.json"
HS_MOCK="$OUT/m_ok.json" python3 "$ROOT/tools/run.py" --root "$OUT/t5_b1" --target production --fixture "$FX" --now $NOW --force > "$OUT/t5_b1b.log" 2>&1; echo $? > "$OUT/t5_b1b.rc"
check "B1 hold blocks next production run (exit 18, no deploy)" "[ \$(cat $OUT/t5_b1b.rc) = 18 ] && ! grep -q deployed $OUT/t5_b1b.log && grep -q 'production on HOLD' $OUT/t5_b1/report.json"
# B2 rollback raises
echo "{\"canon\":[\"$L\"],\"verify_bad\":true,\"rollback_raises\":true}" > "$OUT/m_b2.json"
copy_nof t6_b2
HS_MOCK="$OUT/m_b2.json" python3 "$ROOT/tools/run.py" --root "$OUT/t6_b2" --target production --fixture "$FX" --now $NOW > "$OUT/t6_b2.log" 2>&1; echo $? > "$OUT/t6_b2.rc"
check "B2 rollback exception -> exit 17 + report.json + PRODUCTION ROLLBACK FAILED issue + hold" "[ \$(cat $OUT/t6_b2.rc) = 17 ] && jq -e '.exit==17 and .status==\"fail-rollback\" and any(.issues[]; .title==\"PRODUCTION ROLLBACK FAILED\")' $OUT/t6_b2/report.json >/dev/null && jq -e '.hold.code==17' $OUT/t6_b2/state.json >/dev/null"
# B2b rollback 'succeeds' but canonical still the bad deploy
echo "{\"canon\":[\"$L\",\"deadbeef-bad\"],\"verify_bad\":true}" > "$OUT/m_b2b.json"
copy_nof t6_b2b
HS_MOCK="$OUT/m_b2b.json" python3 "$ROOT/tools/run.py" --root "$OUT/t6_b2b" --target production --fixture "$FX" --now $NOW > "$OUT/t6_b2b.log" 2>&1; echo $? > "$OUT/t6_b2b.rc"
check "B2 rollback unconfirmed (live != pre-deploy) -> exit 17" "[ \$(cat $OUT/t6_b2b.rc) = 17 ] && grep -q 'deadbeef-bad != pre-deploy' $OUT/t6_b2b.log"
# wrangler fails but canonical moved -> rollback
echo "{\"canon\":[\"$L\",\"moved-1234\",\"$L\"],\"deploy\":{\"rc\":1,\"out\":\"boom\"}}" > "$OUT/m_w.json"
copy_nof t7_wr
HS_MOCK="$OUT/m_w.json" python3 "$ROOT/tools/run.py" --root "$OUT/t7_wr" --target production --fixture "$FX" --now $NOW > "$OUT/t7_wr.log" 2>&1; echo $? > "$OUT/t7_wr.rc"
check "wrangler fail + canonical moved -> rollback confirmed, exit 15, hold" "[ \$(cat $OUT/t7_wr.rc) = 15 ] && grep -q 'ROLLED BACK to .* confirmed' $OUT/t7_wr.log && jq -e '.hold.code==15' $OUT/t7_wr/state.json >/dev/null"
# path guard catches deletions
copy t8_del; echo '{"delete":["robots.txt"]}' > "$OUT/m_del.json"
HS_MOCK="$OUT/m_del.json" python3 "$ROOT/tools/run.py" --root "$OUT/t8_del" --fixture "$FX" --now $NOW > "$OUT/t8_del.log" 2>&1; echo $? > "$OUT/t8_del.rc"
check "path guard: file missing from output (deletion) -> exit 14" "[ \$(cat $OUT/t8_del.rc) = 14 ] && grep -q 'DELETED robots.txt' $OUT/t8_del.log"
# Post-deploy fetch error and post-verify canonical read must roll back and hold (exit 16), not crash as rc 1.
echo "{\"canon\":[\"$L\",\"$L\"],\"verify_raises\":true}" > "$OUT/m_vr.json"
copy_nof t_vr
HS_MOCK="$OUT/m_vr.json" python3 "$ROOT/tools/run.py" --root "$OUT/t_vr" --target production --fixture "$FX" --now $NOW > "$OUT/t_vr.log" 2>&1; echo $? > "$OUT/t_vr.rc"
check "verify fetch timeout -> rollback confirmed, hold, exit 16" "[ \$(cat $OUT/t_vr.rc) = 16 ] && grep -q 'verify fetch failed' $OUT/t_vr.log && grep -q 'ROLLED BACK to .* confirmed' $OUT/t_vr.log && jq -e '.hold.code==16' $OUT/t_vr/state.json >/dev/null"
echo "{\"canon\":[\"$L\",\"$L\"],\"canon_raises\":true,\"verify_match_out\":true}" > "$OUT/m_cr.json"
copy_nof t_cr
HS_MOCK="$OUT/m_cr.json" python3 "$ROOT/tools/run.py" --root "$OUT/t_cr" --target production --fixture "$FX" --now $NOW > "$OUT/t_cr.log" 2>&1; echo $? > "$OUT/t_cr.rc"
check "post-verify canonical read timeout -> rollback confirmed, hold, exit 16" "[ \$(cat $OUT/t_cr.rc) = 16 ] && grep -q 'canonical read failed' $OUT/t_cr.log && grep -q 'ROLLED BACK to .* confirmed' $OUT/t_cr.log && jq -e '.hold.code==16' $OUT/t_cr/state.json >/dev/null"
# allowlist
check "allowlist KSL-only + https" "python3 -c \"import sys;sys.path.insert(0,'$ROOT/tools');import hs;a=hs.allowed;assert a('https://sports.ksl.com/prep/x') and a('https://www.ksl.com/a');assert not any(a(u) for u in ['https://uhsaa.org/x','https://evilksl.com','https://ksl.com.evil.io','https://www.maxpreps.com','http://sports.ksl.com/','https://x.k12.ut.us'])\""
# Committed state.json may carry a production hold. The suite copy must not.
copy t0_clean
printf '%s\n' '{"hold":{"code":16,"reason":"planted"},"live_id":"x"}' > "$OUT/planted-hold.json"
fresh_state "$OUT/planted-hold.json" "$OUT/planted-clean.json"
check "offline copy does not inherit a committed hold" "! jq -e .hold $OUT/t0_clean/state.json >/dev/null && ! jq -e .hold $OUT/planted-clean.json >/dev/null"
# production hold behavior itself stays: a root that actually has hold exits 18
copy t0_hold
jq '.hold={"code":16,"reason":"planted","at":"2026-11-13T18:55-07:00","live_id_expected":"x"}' "$OUT/t0_hold/state.json" > "$OUT/t0_hold/s" && mv "$OUT/t0_hold/s" "$OUT/t0_hold/state.json"
python3 "$ROOT/tools/run.py" --root "$OUT/t0_hold" --target production --fixture "$FX" --now $NOW > "$OUT/t0_hold.log" 2>&1; echo $? > "$OUT/t0_hold.rc"
check "planted production hold still blocks deploy (exit 18)" "[ \$(cat $OUT/t0_hold.rc) = 18 ] && grep -q 'production on HOLD' $OUT/t0_hold/report.json && ! grep -q deployed $OUT/t0_hold.log"
# Frozen KSL semifinal pages (no live fetch) plus a finals-style line and bytecmp/token checks.
python3 - << PY > "$OUT/ksl_parse.out" 2> "$OUT/ksl_parse.err"; echo $? > "$OUT/ksl_parse.rc"
import json, os, subprocess, sys
sys.path.insert(0, "$ROOT/tools")
import hs
from check_cf_token import classify, decide, judge, verify_urls
sched = json.load(open("$ROOT/data/hs_schedule.json"))
scores = json.load(open("$ROOT/data/hs_scores.json"))
# This block still covers "finals style parses as new rows." Live data now has 6A-F/5A-F,
# so drop those posted finals here; scores_live below keeps them for the no-op / hub path.
scores["finals"] = [f for f in scores["finals"] if f.get("rid") != "F"]
pages = [
    ("$ROOT/tests/fixtures/ksl_578933_6a_sf.html", "https://sports.ksl.com/prep/6a-4a-semifinals-recap/578933"),
    ("$ROOT/tests/fixtures/ksl_578934_5a_sf.html", "https://sports.ksl.com/prep/uhsaa-playoffs-4a-5a-recap/578934"),
]
cands = []
for p, u in pages:
    cands += hs.parse_ksl(open(p, encoding="utf-8").read(), u)
assert not any(c["cls"] == "4A" for c in cands), cands
def pair(c):
    names = tuple(sorted([c["a"], c["b"]]))
    return (c["cls"], c["round"], tuple(sorted([c["a_score"], c["b_score"]])), names)
got = sorted(pair(c) for c in cands)
# Names may carry a single trailing mascot; scores and schools must be these four.
def schoolish(names, a, b):
    def hit(want):
        return any(n == want or n.endswith(" " + want) or n.startswith(want + " ") for n in names)
    return hit(a) and hit(b)
expect_scores = {("6A", "SF", (34, 35)), ("6A", "SF", (28, 34)), ("5A", "SF", (12, 29)), ("5A", "SF", (10, 56))}
assert {g[:3] for g in got} == expect_scores, got
by_score = {g[2]: g[3] for g in got}
assert schoolish(by_score[(34, 35)], "Skyridge", "Herriman")
assert schoolish(by_score[(28, 34)], "Corner Canyon", "Mountain Ridge")
assert schoolish(by_score[(12, 29)], "West", "Bountiful")
assert schoolish(by_score[(10, 56)], "Orem", "Woods Cross")
new, conflicts, unmatched = hs.merge(sched, scores, cands, "2026-11-14")
assert new == [] and conflicts == [] and unmatched == [], (new, conflicts, unmatched)
posted = {(f["class"], f["rid"], f["home"], f["home_score"], f["away"], f["away_score"]) for f in scores["finals"] if f.get("rid") == "SF"}
assert posted == {
    ("6A", "SF", "Skyridge", 35, "Herriman", 34),
    ("6A", "SF", "Mountain Ridge", 28, "Corner Canyon", 34),
    ("5A", "SF", "West", 29, "Bountiful", 12),
    ("5A", "SF", "Orem", 56, "Woods Cross", 10),
}
prot = {"field", "ridge", "cross"}
assert hs._label_hits("West Panthers", "West", prot)
assert not hs._label_hits("West Field", "West", prot)
assert hs._label_hits("West Field", "West Field", prot)
assert hs._label_hits("Woods Cross Wildcats", "Woods Cross", prot)
bad = "<h2>Class 6A semifinals</h2><h3>Skyridge beat Herriman</h3><p><strong>maybe 35-34</strong></p>"
assert hs.parse_ksl(bad, "fixture://unparseable") == []
fin = """<h2>Class 6A finals</h2><h3>No. 1 Skyridge 21, No. 3 Corner Canyon 17</h3>
<h3>Class 5A — Championship</h3>
<p><strong>No. 1 West Panthers 14, </strong><strong>No. 2 Orem Tigers 10 </strong></p>
<h2>Notes</h2><p><strong>No. 9 Nobody 1, No. 8 Else 2</strong></p>"""
rows = hs.parse_ksl(fin, "fixture://finals-style")
assert len(rows) == 2 and all(r["round"] == "F" for r in rows), rows
newF, confF, unF = hs.merge(sched, scores, rows, "2026-11-21")
assert confF == [] and unF == [] and len(newF) == 2, (newF, confF, unF)
assert {(n["class"], n["home"], n["home_score"], n["away"], n["away_score"]) for n in newF} == {
    ("6A", "Skyridge", 21, "Corner Canyon", 17),
    ("5A", "West", 14, "Orem", 10),
}

# 2026 title-game KSL shape: slug championship-football-friday, heading "Championship Game",
# 5A score split across adjacent <strong> tags, 4A ignored.
idx = """
<a href="https://sports.ksl.com/prep/championship-football-friday/579084">champ</a>
<a href="https://sports.ksl.com/prep/uhsaa-playoffs-4a-5a-recap/578934">sf5</a>
<a href="https://sports.ksl.com/prep/6a-4a-semifinals-recap/578933">sf6</a>
<a href="https://sports.ksl.com/prep/playoffs-week-3/578813">qf</a>
<a href="https://sports.ksl.com/prep/playoffs-streaming-guide/578712">stream</a>
"""
found = hs.ksl_discover(idx)
assert found[0] == "https://sports.ksl.com/prep/championship-football-friday/579084", found
assert "578934" in found[1] and len(found) == 4, found
assert all("streaming-guide" not in u for u in found), found
# without championship in the slug, this page was previously skipped
old_idx = idx.replace("championship-football-friday", "friday-night-lights")
assert all("579084" not in u for u in hs.ksl_discover(old_idx)), hs.ksl_discover(old_idx)
champ = """<h3>Class 5A — Championship Game</h3>
<p><strong>No. 1 West Panthers 30, </strong><strong>No. 2 Orem Tigers 21</strong></p>
<h3>Class 6A — Championship Game</h3>
<p><strong>No. 1 Skyridge Falcons 44, No. 3 Corner Canyon Chargers 45</strong></p>
<h3>Class 4A — Championship Game (6 p.m. MT Kickoff)</h3>
<p><strong>No. 1 Ridgeline Riverhawks 14, No. 6 Skyline Eagles 41</strong></p>"""
ch_rows = hs.parse_ksl(champ, "https://sports.ksl.com/prep/championship-football-friday/579084")
assert [(r["cls"], r["round"], r["a"], r["a_score"], r["b"], r["b_score"]) for r in ch_rows] == [
    ("5A", "F", "West Panthers", 30, "Orem Tigers", 21),
    ("6A", "F", "Skyridge Falcons", 44, "Corner Canyon Chargers", 45),
], ch_rows
scores_live = json.load(open("$ROOT/data/hs_scores.json", encoding="utf-8"))
newC, confC, unC = hs.merge(sched, scores_live, ch_rows, "2026-11-25")
assert newC == [] and confC == [] and unC == [], (newC, confC, unC)

empty_tk = '<div class="ticker" data-lvl="hs"><div><span class="tkh"></span><span class="tkh" aria-hidden="true"></span></div><template class="tkf"></template></div>'
# live scores already include the posted 6A-F / 5A-F rows
sc_tk = json.load(open("$ROOT/data/hs_scores.json", encoding="utf-8"))
G_tk, fin_tk, pend_tk, win_tk = hs.resolve(sched, sc_tk)
filled = hs.p_ticker(empty_tk, G_tk, fin_tk, pend_tk, win_tk, "2026-11-25")
assert "West 30, Orem 21" in filled and "Corner Canyon 45, Skyridge 44" in filled, filled
assert filled.count("data-kt") >= 4, filled  # two finals x two .tkh copies
assert "/high-school/#hs-6a-final" in filled and "/high-school/#hs-5a-final" in filled, filled
assert "/high-school/#hs-corner-canyon" not in filled and "/high-school/#hs-west" not in filled, filled
assert "tabindex=\"-1\"" in filled
assert "<span class=\"tkh\"></span>" not in filled

# Hub shows state-final .c1w cards (not quarterfinals) once 6A-F and 5A-F are sourced.
# A second pass is a no-op, so a later cron run cannot revert the cards.
hub_src = open("$ROOT/tests/fixtures/posted_qf_hs_index.html", encoding="utf-8").read()
assert "hs-skyridge" in hub_src and "6A <em>quarterfinals</em>" in hub_src
G_h, fin_h, pend_h, _ = hs.resolve(sched, scores_live)
assert hs.current_hub_round(G_h, fin_h, pend_h, "2026-11-25") == "F"
hub2, n_hub = hs.p_hub(hub_src, G_h, fin_h, pend_h, "2026-11-25")
hub3, n_hub2 = hs.p_hub(hub2, G_h, fin_h, pend_h, "2026-11-25")
assert n_hub == 2 and hub3 == hub2, (n_hub, n_hub2, hub3 == hub2)
assert "hs-6a-final" in hub2 and "hs-5a-final" in hub2
assert '<article id="hs-skyridge"' not in hub2 and '<article id="hs-west"' not in hub2
assert "6A <em>quarterfinals</em>" not in hub2 and "5A <em>quarterfinals</em>" not in hub2
assert "6A <em>state final</em>" in hub2 and "5A <em>state final</em>" in hub2
assert "UHSAA state playoffs · State finals Fri Nov 20" in hub2
assert "Corner Canyon 45, Skyridge 44" in hub2 and "West 30, Orem 21" in hub2
assert "https://sports.ksl.com/prep/championship-football-friday/579084" in hub2
assert "Rice-Eccles Stadium" in hub2 and "2:30 PM MT" in hub2 and "11:00 AM MT" in hub2
for aid, cls in (("hs-6a-final", "6A"), ("hs-5a-final", "5A")):
    i = hub2.find(f'<span id="{aid}" class="hs-jump"')
    assert i >= 0, aid
    h2 = hub2.find(f'<h2 class="hsh">{cls} <em>state final</em></h2>', i)
    assert h2 > i, (aid, 'heading must follow the jump sentinel')
    j = hub2.find("<article ", h2)
    a = hub2[j:hub2.find("</article>", j)+10]
    assert hs.div_balance(a) == 0, (aid, hs.div_balance(a), a[:120])
    assert "quarterfinals" not in a.lower()
    assert f'<article id="{aid}"' not in hub2
local = b'<p>Email <a href="mailto:huddle@mtnsportsmedia.com">huddle@mtnsportsmedia.com</a> thanks.</p>'
remote = b'<p>Email <a href="/cdn-cgi/l/email-protection#abc" class="__cf_email__" data-cfemail="abc">[email&#160;protected]</a><script data-cfasync="false" src="/cdn-cgi/scripts/5c5dd728/cloudflare-static/email-decode.min.js"></script> thanks.</p>'
remote2 = b'<p>Email <a class="__cf_email__" data-cfemail="abc" href="/cdn-cgi/l/email-protection">[email&#160;protected]</a> thanks.</p>'
assert hs.strip_cf_email(local) == hs.strip_cf_email(remote) == hs.strip_cf_email(remote2)
wrapped = b'<a href="/cdn-cgi/l/email-protection#abc"><span class="__cf_email__" data-cfemail="abc">[email&#160;protected]</span></a>'
assert hs.strip_cf_email(wrapped) == b'@'
assert hs.strip_cf_email(local) != hs.strip_cf_email(local.replace(b"thanks", b"thank you"))
kept = b'<script src="/cdn-cgi/scripts/other.js"></script><a href="/high-school/">HS</a>'
assert hs.strip_cf_email(kept) == kept
unclosed = b'<a href="mailto:huddle@mtnsportsmedia.com">email Skyridge 35 <a href="/high-school/">link</a>'
masked = hs.strip_cf_email(unclosed)
assert b'Skyridge 35' in masked and b'href="/high-school/"' in masked, masked
ot_line = {
    "(OT)": "No. 1 Skyridge 21, No. 3 Corner Canyon 17 (OT)",
    "(2OT)": "No. 1 Skyridge 21, No. 3 Corner Canyon 17 (2OT)",
    ", OT": "No. 1 Skyridge 21, No. 3 Corner Canyon 17, OT",
    "OT": "No. 1 Skyridge 21, No. 3 Corner Canyon 17 OT",
    "period": "No. 1 Skyridge 21, No. 3 Corner Canyon 17.",
}
for label, line in ot_line.items():
    got = hs.parse_ksl(f'<h3>Class 6A — Final</h3><p><strong>{line}</strong></p>', "fixture://ot")
    assert len(got) == 1 and (got[0]["a"], got[0]["a_score"], got[0]["b"], got[0]["b_score"]) == ("Skyridge", 21, "Corner Canyon", 17), (label, got)
assert hs.parse_ksl("<h3>Class 6A — Final</h3><h3>maybe 35-34</h3>", "fixture://nope") == []
kept_class = """<h2>Class 6A finals</h2>
<h3>maybe 35-34</h3>
<h3>No. 1 Skyridge 21, No. 3 Corner Canyon 17 (OT)</h3>
<p><strong>No. 3 Corner Canyon 10, No. 1 Skyridge 14.</strong></p>"""
kept_rows = hs.parse_ksl(kept_class, "fixture://keep-class")
assert [(r["a_score"], r["b_score"]) for r in kept_rows] == [(21, 17), (10, 14)], kept_rows
stale = "<h3>Class 6A — Final</h3><h3>Season series</h3><strong>No. 1 Skyridge 28, No. 3 Corner Canyon 14</strong>"
assert hs.parse_ksl(stale, "fixture://season-series") == []
digit_pages = [
    "<h3>Class 6A — Final</h3><p><strong>No. 1 Skyridge 3 5, No. 3 Corner Canyon 34</strong></p>",
    "<h3>Class 6A — Final</h3><p><strong>No. 1 Skyridge 21, No. 3 Corner Canyon 1 7</strong></p>",
]
for page in digit_pages:
    rows = hs.parse_ksl(page, "fixture://digit-mascot")
    assert len(rows) == 1, rows
    newD, confD, unD = hs.merge(sched, scores, rows, "2026-11-21")
    assert newD == [] and confD == [] and len(unD) == 1, (page, newD, confD, unD)
assert hs.parse_ksl(digit_pages[0], "fixture://digit-mascot")[0]["a_score"] == 5
assert hs.parse_ksl(digit_pages[1], "fixture://digit-mascot")[0]["b_score"] == 7
for school in ("St. Joseph", "Juan Diego", "Mid-Valley", "O'Hara"):
    assert hs._label_hits(school, school, set()), school
    assert hs._label_hits(school + " Knights", school, set()), school
code, msg = classify(401, '{"success":false,"errors":[{"code":9109,"message":"Invalid access token"}]}')
assert code == 1 and "CLOUDFLARE_API_TOKEN is invalid" in msg and "9109" in msg and "Bearer" not in msg
active = '{"success":true,"result":{"status":"active"},"errors":[]}'
code, msg = classify(200, active)
assert code == 0 and "active" in msg
code, msg = classify(None, "", "URLError: <urlopen error [Errno -2] Name or service not known>")
assert code == 0 and "transient" in msg
assert judge(429, '{"success":false,"errors":[{"code":971,"message":"Rate limited"}]}')[0] == "transient"
assert judge(200, "<html>not json</html>")[0] == "transient"
urls = verify_urls("acct123")
assert urls[0].endswith("/accounts/acct123/tokens/verify") and urls[1].endswith("/user/tokens/verify")
assert verify_urls("") == [urls[1]]
acct_401 = judge(401, '{"success":false,"errors":[{"code":1000,"message":"Invalid API Token"}]}')
user_active = judge(200, active)
assert acct_401[0] == "invalid" and user_active[0] == "active"
assert decide([user_active])[0] == 0
assert decide([acct_401, user_active])[0] == 0
bad_both = decide([acct_401, judge(401, '{"success":false,"errors":[{"code":9109,"message":"Invalid access token"}]}')])
assert bad_both[0] == 1 and "9109" in bad_both[1]
assert decide([judge(429, "")])[0] == 0
assert decide([judge(200, "not-json")])[0] == 0
env = {k: v for k, v in os.environ.items() if k != "CLOUDFLARE_API_TOKEN"}
r = subprocess.run([sys.executable, "$ROOT/tools/check_cf_token.py"], env=env, capture_output=True, text=True)
assert r.returncode == 1 and "missing or empty" in r.stderr and "Bearer" not in r.stderr + r.stdout
print("parser, bytecmp, token classify ok")
PY
check "frozen KSL semis match the four posted rows; finals style parses; email norm is exact; bad token message" "[ \$(cat $OUT/ksl_parse.rc) = 0 ] && grep -q 'parser, bytecmp, token classify ok' $OUT/ksl_parse.out"
STALE='No. 1 Skyridge 28, No. 3 Corner Canyon 14'
# (a) h4 under an h3 class is invisible to an h2/h3-only scan
python3 - << PY > "$OUT/d1a.out" 2> "$OUT/d1a.err"; echo $? > "$OUT/d1a.rc"
import json, sys
sys.path.insert(0, "$ROOT/tools")
import hs
page = "<h3>Class 6A — Final</h3><h4>Season series</h4><strong>$STALE</strong>"
rows = hs.parse_ksl(page, "fixture://d1a")
sched = json.load(open("$ROOT/data/hs_schedule.json"))
scores = json.load(open("$ROOT/data/hs_scores.json"))
new, conf, un = hs.merge(sched, scores, rows, "2026-11-21")
assert rows == [] and new == [], (rows, new)
print("ok")
PY
check "h4 Season series under an h3 class posts no final" "[ \$(cat $OUT/d1a.rc) = 0 ]"
# (b) a digit-free h3 clears an h2 class before a bolded score
python3 - << PY > "$OUT/d1b.out" 2> "$OUT/d1b.err"; echo $? > "$OUT/d1b.rc"
import json, sys
sys.path.insert(0, "$ROOT/tools")
import hs
page = "<h2>Class 6A — Final</h2><h3>Last meeting</h3><strong>$STALE</strong>"
rows = hs.parse_ksl(page, "fixture://d1b")
sched = json.load(open("$ROOT/data/hs_schedule.json"))
scores = json.load(open("$ROOT/data/hs_scores.json"))
new, conf, un = hs.merge(sched, scores, rows, "2026-11-21")
assert rows == [] and new == [], (rows, new)
print("ok")
PY
check "h3 Last meeting under an h2 class posts no final" "[ \$(cat $OUT/d1b.rc) = 0 ]"
# (c) same break, with the stale score itself in an h3
python3 - << PY > "$OUT/d1c.out" 2> "$OUT/d1c.err"; echo $? > "$OUT/d1c.rc"
import json, sys
sys.path.insert(0, "$ROOT/tools")
import hs
page = "<h2>Class 6A — Final</h2><h3>Last meeting</h3><h3>$STALE</h3>"
rows = hs.parse_ksl(page, "fixture://d1c")
sched = json.load(open("$ROOT/data/hs_schedule.json"))
scores = json.load(open("$ROOT/data/hs_scores.json"))
new, conf, un = hs.merge(sched, scores, rows, "2026-11-21")
assert rows == [] and new == [], (rows, new)
print("ok")
PY
check "h3 Last meeting under an h2 class posts no final when the score is an h3" "[ \$(cat $OUT/d1c.rc) = 0 ]"
# (d) an unparsed score heading at the class level drops the following bolded line
python3 - << PY > "$OUT/d1d.out" 2> "$OUT/d1d.err"; echo $? > "$OUT/d1d.rc"
import sys
sys.path.insert(0, "$ROOT/tools")
import hs
page = "<h3>Class 6A — Final</h3><h3>Skyridge wins: $STALE</h3><strong>$STALE</strong>"
rows = hs.parse_ksl(page, "fixture://d1d")
assert rows == [], rows
print("ok")
PY
check "unparsed score heading at the class level yields no rows" "[ \$(cat $OUT/d1d.rc) = 0 ]"
# C1 card tag balance: the final-score swap must replace the whole countdown block.
# Old regex '<div class="cd".*?</div>(?=</div>)' left one stray </div> per final card
# (Nov 13 and Nov 21 verify fails: 6A cards escaped .c1w, 21px overflow at 320).
python3 - << PY > "$OUT/c1.out" 2> "$OUT/c1.err"; echo $? > "$OUT/c1.rc"
import re, sys
sys.path.insert(0, "$ROOT/tools")
import hs
s = open("$ROOT/tests/fixtures/posted_r1_hs_index.html", encoding="utf-8").read()
cd = '<div class="cd" aria-label="Final: A 21, B 28"><div class="lbl"><i>FINAL</i></div><div><b>21</b><i>A</i></div><div><b>28</b><i>B</i></div><div><b>B</b><i>WINS</i></div></div>'
arts = [s[m.start():s.find('</article>', m.start()) + 10] for m in re.finditer(r'<article\b', s)]
arts = [a for a in arts if '<div class="cd"' in a]
assert arts, "no countdown cards in fixture"
for a in arts:
    assert hs.div_balance(a) == 0, ("fixture card unbalanced", a[:80])
    new = hs.CD_BLOCK.sub(lambda _m: cd, a, count=1)
    assert new != a and hs.div_balance(new) == 0, ("swap unbalanced", new[:200])
    old = re.sub(r'<div class="cd".*?</div>(?=</div>)', cd, a, count=1)
    assert hs.div_balance(old) == -1, "old-regex guard: test would not catch the bug"
print("ok", len(arts))
PY
check "C1 final-score swap keeps every card's div tags balanced" "[ \$(cat $OUT/c1.rc) = 0 ]"
# C2 patched output never changes a card's tag balance (T3 tree vs site/)
python3 - << PY > "$OUT/c2.out" 2> "$OUT/c2.err"; echo $? > "$OUT/c2.rc"
import re, sys, os
sys.path.insert(0, "$ROOT/tools")
import hs
def cards(p):
    s = open(p, encoding="utf-8").read()
    return {re.search(r'id="([^"]+)"', s[m.start():m.start()+200]).group(1): hs.div_balance(s[m.start():s.find('</article>', m.start())]) for m in re.finditer(r'<article id=', s)}
for f in hs.PAGES:
    a = cards(os.path.join("$ROOT/site", f)); b = cards(os.path.join("$OUT/t3_newfinal/out", f))
    for k, v in b.items():
        assert v == a.get(k, 0), (f, k, a.get(k), v)
print("ok")
PY
check "C2 patched HS pages keep per-card div balance" "[ \$(cat $OUT/c2.rc) = 0 ]"

# Hub polish: name wrap CSS, hash nav, leftover QF hrefs resolve, second pass no-op.
python3 "$ROOT/tests/hspolish_check.py" "$ROOT" > "$OUT/hspolish.out" 2> "$OUT/hspolish.err"; echo $? > "$OUT/hspolish.rc"
check "HS polish: name wrap CSS, in-site hashes resolve, tab JS, second pass no-op" "[ \$(cat $OUT/hspolish.rc) = 0 ]"

# Offseason champions: sourced 6A/5A state finals stay on the HS ticker until the next season has a posted game; earlier rounds keep the 7-day rule.
python3 "$ROOT/tests/champs_check.py" "$ROOT" > "$OUT/champs.out" 2> "$OUT/champs.err"; echo $? > "$OUT/champs.rc"
check "HS ticker keeps sourced state finals through the offseason, rolls off on a next-season game, earlier rounds expire in 7 days" "[ \$(cat $OUT/champs.rc) = 0 ]"
# CI toolchain install (tools/ci_setup.sh): a transient apt/npm blip is retried; a persistent one soft-skips scheduled runs
# (ok=false, exit 0) and hard-fails dispatch runs (exit 1). Fake commands, no network, no sleeping.
S="$OUT/setup"; mkdir -p "$S"
sh_run(){ n=$1; shift; ( cd "$S"; rm -f "$n.out" "$n.cnt"; env -u GITHUB_OUTPUT HS_SETUP_SLEEP=0 GITHUB_OUTPUT="$S/$n.out" "$@" bash "$ROOT/tools/ci_setup.sh" > "$S/$n.log" 2>&1; echo $? > "$S/$n.rc" ); }
# fail the first 2 calls, then succeed (the Dec 1 apt blip)
FLAKY="n=\$(cat $S/s1.cnt 2>/dev/null || echo 0); echo \$((n+1)) > $S/s1.cnt; [ \$n -ge 2 ]"
sh_run s1 HS_NPM_CMD=true HS_PIP_CMD=true "HS_PW_CMD=$FLAKY"
check "S1 flaky playwright/apt install is retried and ends ok=true, exit 0" "[ \$(cat $S/s1.rc) = 0 ] && grep -qx 'ok=true' $S/s1.out && [ \$(cat $S/s1.cnt) = 3 ]"
sh_run s2 HS_NPM_CMD=true HS_PIP_CMD=true HS_PW_CMD=false HS_SETUP_SOFT=1
check "S2 persistent failure on a scheduled run soft-skips: exit 0, ok=false, ::warning::, no ok=true" "[ \$(cat $S/s2.rc) = 0 ] && grep -qx 'ok=false' $S/s2.out && ! grep -q 'ok=true' $S/s2.out && grep -q '::warning' $S/s2.log"
sh_run s3 HS_NPM_CMD=true HS_PIP_CMD=true HS_PW_CMD=false
check "S3 persistent failure on a manual dispatch stays red: exit 1, ok=false, ::error::" "[ \$(cat $S/s3.rc) = 1 ] && grep -qx 'ok=false' $S/s3.out && grep -q '::error' $S/s3.log"
sh_run s4 HS_NPM_CMD=false HS_PIP_CMD='touch '$S'/s4.pipran' HS_PW_CMD='touch '$S'/s4.pwran' HS_SETUP_SOFT=1
check "S4 a failed npm install stops before pip/playwright and never reports ok=true" "[ \$(cat $S/s4.rc) = 0 ] && grep -qx 'ok=false' $S/s4.out && [ ! -e $S/s4.pipran ] && [ ! -e $S/s4.pwran ]"
sh_run s5 HS_NPM_CMD=true HS_PIP_CMD=true HS_PW_CMD=true HS_SETUP_SOFT=1
check "S5 clean install: ok=true, exit 0, first attempt" "[ \$(cat $S/s5.rc) = 0 ] && grep -qx 'ok=true' $S/s5.out"
# Workflow wiring: every step that runs the refresh/tests/token check is gated on setup ok; guard/deploy failures still map to the red 'Fail on nonzero' step.
python3 - << PY > "$OUT/wf.out" 2> "$OUT/wf.err"; echo $? > "$OUT/wf.rc"
try:
    import yaml
except ImportError:
    import os
    if os.environ.get("CI") == "true": raise SystemExit("PyYAML missing in CI: ci_setup.sh must install it")  # never vacuous on the runner
    print("skip: no PyYAML (local only)"); raise SystemExit(0)
w = yaml.safe_load(open("$ROOT/.github/workflows/hs-refresh.yml"))
st = {x.get("name"): x for x in w["jobs"]["refresh"]["steps"] if x.get("name")}
g = lambda n: next(v for k, v in st.items() if k.startswith(n))
setup = g("Install wrangler")
assert setup["id"] == "setup" and "HS_SETUP_SOFT" in setup["env"] and "schedule" in setup["env"]["HS_SETUP_SOFT"], "soft only on schedule"
assert "pyyaml" in open("$ROOT/tools/ci_setup.sh").read(), "pyyaml install"
assert w["permissions"].get("actions") == "read" and w["permissions"].get("issues") == "write", "perms"
blip = g("Setup blip report")
assert "steps.setup.outputs.ok == 'false'" in blip["if"] and blip["run"].strip() == "bash tools/setup_skip_report.sh", "blip step"
assert "STEP_PREFIX='Setup blip report'" in open("$ROOT/tools/setup_skip_report.sh").read(), "detector prefix == step name"
for n in ("Offline tests", "Check Cloudflare API token", "Refresh", "Open hs-pending"):
    assert "steps.setup.outputs.ok == 'true'" in g(n)["if"], n
assert "steps.run.outputs.rc != '0'" in g("Fail on nonzero")["if"] and "continue-on-error" not in g("Fail on nonzero")
assert "continue-on-error" not in setup and "continue-on-error" not in g("Refresh")
print("ok")
PY
check "W1 workflow: install step soft only on schedule; tests/token/refresh/issues gated on setup; Fail-on-nonzero still red" "[ \$(cat $OUT/wf.rc) = 0 ]"
. "$ROOT/tests/setup_check.sh"
exit $fail
