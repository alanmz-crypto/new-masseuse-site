#!/usr/bin/env bash
# One command for every code gate. Read-only: it touches no server and writes nothing into the tree.
#
#   scripts/check-all.sh                                   syntax and lint gates only (offline)
#   scripts/check-all.sh https://staging31.thaisolitude.com   the same, plus the rendered-page verifiers against that URL (read-only GETs)
#
# Gates:   PHP lint on the same pinned PHP image the practice stack uses (production is PHP 8.5.11)
#          bash -n on every shell script; shellcheck (warnings fatal in work-with-me-employer/, errors fatal elsewhere)
#          Python syntax on every file (no .pyc written); ruff for real errors only (syntax, undefined names)
#          installer drift: each generated staging installer differs from its localhost original only in allow-list, mode names
#          and messages, and no allow-list names a production host
#          structured-data installer: its snippet output and exact-bytes guard, tested offline against stubbed WordPress functions
#          headers installer: the old and new security-headers snippet run in a header-capturing harness (logged in/out, https/http)
#          posture check self-test: a mock site, then the same site broken one way at a time; every break must be caught
#          wording tiers self-test (the banned-word list and its research-section exemption) and the --check gate for each generated page or content fragment listed below
#          with a URL: verify-home.py and verify-client-pages.py, and (for thaisolitude.com hosts) posture-check.py
# Not a gate: verify-rendered.py (the older whole-site check; run it by hand: python3 work-with-me-employer/verify-rendered.py URL).
# shellcheck disable=SC2329  # the gate functions below are called indirectly through `gate`
set -u

here=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$here")
fails=0
gate() { # gate NAME COMMAND...
  local name=$1; shift
  local out
  if out=$("$@" 2>&1); then echo "PASS  $name"; else echo "FAIL  $name"; printf '%s\n' "$out" | sed 's/^/        /' | head -25; fails=$((fails + 1)); fi
}
skip() { echo "SKIP  $1 ($2)"; }

# ---- PHP -----------------------------------------------------------------------------------------------------------------------------
img=$(sed -n 's/^[[:space:]]*image:[[:space:]]*\(wordpress:cli[^[:space:]]*\).*/\1/p' "$root/docker-compose.yml" | head -1)
php_lint() {
  docker run --rm --network none --entrypoint sh -v "$here:/s:ro" "$img" -c \
    'n=0; bad=0; for f in $(find /s -name "*.php" | sort); do n=$((n+1)); php -l "$f" >/dev/null 2>/tmp/e || { cat /tmp/e; bad=$((bad+1)); }; done; echo "$n files, $bad failing"; [ "$n" -gt 0 ] && [ "$bad" -eq 0 ]'
}
if [ -n "$img" ] && command -v docker >/dev/null; then gate "php -l (pinned image)" php_lint; else skip "php -l" "docker or the pinned wordpress:cli image is not available"; fi

# ---- shell ---------------------------------------------------------------------------------------------------------------------------
mapfile -t sh_all < <(find "$here" -name '*.sh' -not -path '*/node_modules/*' | sort)
mapfile -t sh_new < <(find "$here/work-with-me-employer" -maxdepth 1 -name '*.sh' | sort)
bash_n() { local f; for f in "${sh_all[@]}"; do bash -n "$f" || return 1; done; echo "${#sh_all[@]} files"; }
gate "bash -n" bash_n
if command -v shellcheck >/dev/null; then
  gate "shellcheck, work-with-me-employer (warnings fatal)" shellcheck -S warning "${sh_new[@]}"
  gate "shellcheck, all scripts (errors fatal)" shellcheck -S error "${sh_all[@]}"
else skip "shellcheck" "not installed"; fi

# ---- Python --------------------------------------------------------------------------------------------------------------------------
mapfile -t py_all < <(find "$here" -name '*.py' -not -path '*/node_modules/*' | sort)
py_syntax() {
  python3 -I -B - "${py_all[@]}" <<'PY'
import ast, sys
bad = 0
for f in sys.argv[1:]:
    try:
        ast.parse(open(f, encoding="utf-8").read(), f)
    except SyntaxError as e:
        print("syntax error:", f, e); bad += 1
print(len(sys.argv) - 1, "files")
sys.exit(1 if bad else 0)
PY
}
gate "python syntax" py_syntax
if command -v ruff >/dev/null; then gate "ruff (syntax and undefined names)" ruff check --select E9,F63,F7,F82 --no-cache "$here"; else skip "ruff" "not installed"; fi

# ---- installer drift and allow-lists ---------------------------------------------------------------------------------------------------
gate "staging installers match their localhost originals; no production host in any allow-list" python3 -I -B "$here/work-with-me-employer/check-installer-drift.py"

# ---- structured-data installer: snippet behaviour and guard, offline --------------------------------------------------------------------
sd_test() { docker run --rm --network none --entrypoint php -v "$here/work-with-me-employer/structured-data:/pkg:ro" "$img" /pkg/tests/snippet-test.php; }
if [ -n "$img" ] && command -v docker >/dev/null; then gate "structured-data snippet and guard (offline test)" sd_test; else skip "structured-data offline test" "docker or the pinned image is not available"; fi

# ---- headers installer: security-headers snippet and CSP, offline -----------------------------------------------------------------------
hd_test() { docker run --rm --network none --entrypoint php -v "$here/work-with-me-employer/headers:/pkg:ro" "$img" /pkg/tests/csp-snippet-test.php; }
if [ -n "$img" ] && command -v docker >/dev/null; then gate "headers snippet and CSP (offline test)" hd_test; else skip "headers offline test" "docker or the pinned image is not available"; fi

# ---- posture check: self-test, offline --------------------------------------------------------------------------------------------------
gate "posture check self-test (mock site and deliberate breaks)" python3 -I -B "$here/work-with-me-employer/posture/tests/selftest.py"

# ---- wording tiers (banned-word list with the research exemption, 2026-10-19): self-test, offline -------------------------------------------
gate "wording tiers self-test (deliberate breaks, mutation-checked)" python3 -I -B "$here/work-with-me-employer/client-pages/tests/wording-tiers-selftest.py"
gate "Peek summary schema, planned anchors and regulated wording" python3 -I -B "$here/work-with-me-employer/link-ideas/lint-gists.py"
gate "Peek summary lint refusal tests" python3 -I -B "$here/work-with-me-employer/link-ideas/tests/gists-selftest.py"
peek_test() {
  docker run --rm --network none --entrypoint php -v "$here/work-with-me-employer/link-ideas:/pkg:ro" "$img" /pkg/test-installer.php &&
  docker run --rm --network none --entrypoint php -v "$here/work-with-me-employer/link-ideas:/pkg:ro" "$img" /pkg/tests/core-data-test.php &&
  docker run --rm --network none --entrypoint php -v "$here/work-with-me-employer/link-ideas:/pkg:ro" "$img" /pkg/rail-input/test-installer.php
}
if [ -n "$img" ] && command -v docker >/dev/null; then gate "Peek installer ownership, recovery and current-page JSON (offline)" peek_test; else skip "Peek installer and JSON tests" "docker or the pinned image is not available"; fi
peek_release_test() { docker run --rm --network none --entrypoint php -v "$here/work-with-me-employer/link-ideas:/pkg:ro" "$img" /pkg/peek-release/test-installer.php; }
if [ -n "$img" ] && command -v docker >/dev/null; then gate "Peek visitor first-install ownership and exact recovery (offline)" peek_release_test; else skip "Peek visitor first-install tests" "docker or the pinned image is not available"; fi
# Proposed live path retains the real localhost marker contract. Only synthetic
# rows/markers are used; /backups exists only inside this disposable container.
peek_release_proposal_test() {
  local temp rc=0
  temp=$(mktemp -d) || return 1
  docker run --rm --network none --user 0 --entrypoint sh -v "$here/work-with-me-employer/link-ideas:/pkg:ro" "$img" -c \
    'php /pkg/peek-release/test-installer.php /pkg/peek-release local-marker-contract /tmp/emitted >/dev/null && tar -cf - -C /tmp/emitted .' > "$temp/markers.tar" || rc=$?
  if [ "$rc" -eq 0 ]; then tar -xf "$temp/markers.tar" -C "$temp" && python3 -I -B "$here/work-with-me-employer/link-ideas/peek-release/test-local-markers.py" "$temp" || rc=$?; fi
  if [ "$rc" -eq 0 ]; then docker run --rm --network none --entrypoint php -v "$here/work-with-me-employer/link-ideas:/pkg:ro" "$img" /pkg/peek-release/test-render.php || rc=$?; fi
  rm -rf "$temp"
  return "$rc"
}
if [ -n "$img" ] && command -v docker >/dev/null; then gate "Peek visitor live proposal local-marker compatibility and response identity (offline)" peek_release_proposal_test; else skip "Peek visitor proposal compatibility tests" "docker or the pinned image is not available"; fi
gate "Peek visitor live proposal backup, partial recovery and exact marker binding (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/peek-release/test-push.py"
peek_live30_reader_test() { docker run --rm --network none --entrypoint php -v "$here/work-with-me-employer/link-ideas:/pkg:ro" "$img" /pkg/peek-release/test-inspect-live30-before.php; }
if [ -n "$img" ] && command -v docker >/dev/null; then gate "LIVE30 fixed backup reader and redaction (offline)" peek_live30_reader_test; else skip "LIVE30 backup reader tests" "docker or the pinned image is not available"; fi
gate "LIVE30 cold-cache evidence and exact delta refusals (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/peek-release/test-cold-cache-evidence.py"
gate "LIVE30 isolated cold-copy IO and failure controls (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/peek-release/test-live30-cold.py"
gate "LIVE30 incident receipt and recovery-marker binding (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/peek-release/test-incident-markers.py"
gate "LIVE30 actual-state recovery-copy evidence (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/peek-release/test-recovery-copy-evidence.py"
search_contrast_test() { docker run --rm --network none --entrypoint php -v "$here/work-with-me-employer/search-contrast:/pkg:ro" "$img" /pkg/test-installer.php; }
if [ -n "$img" ] && command -v docker >/dev/null; then gate "Search contrast exact CSS ownership and recovery (offline)" search_contrast_test; else skip "Search contrast installer tests" "docker or the pinned image is not available"; fi
gate "Search contrast deployment backups and exact snapshot guards (offline)" python3 -I -B "$here/work-with-me-employer/search-contrast/test-push.py"
gate "Search contrast rehearsal, browser and post-browser recovery guards (offline)" python3 -I -B "$here/work-with-me-employer/search-contrast/test-rehearsal.py"
gate "Rail deployment backups, cache stability and snapshot verification (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/rail-input/test-push.py"
gate "Peek input-focus deployment snapshot, rendering order and historical dispatch (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/core-input-focus/test-push.py"
gate "Peek input-focus rehearsal snapshot binding and post-browser recovery (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/core-input-focus/test-rehearsal.py"
gate "Peek neighbour deployment snapshot, rendering order and own-lane guards (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/core-neighbours/test-push.py"
gate "Peek neighbour rehearsal snapshots, failure stops and post-browser recovery (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/core-neighbours/test-rehearsal.py"
gate "Peek index clearance deployment snapshots, exact rendering and own-lane guards (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/core-index-clearance/test-push.py"
gate "Peek index clearance rehearsal snapshots, failure stops and post-browser recovery (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/core-index-clearance/test-rehearsal.py"
gate "Peek quiet navigation deployment snapshots, exact rendering and own-lane guards (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/core-quiet-nav/test-push.py"
gate "Peek quiet navigation rehearsal snapshots, failure stops and post-browser recovery (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/core-quiet-nav/test-rehearsal.py"
gate "Peek title resize deployment snapshots, CSS preservation and own-lane guards (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/core-title-resize/test-push.py"
gate "Peek title resize rehearsal snapshots, failure stops and post-browser recovery (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/core-title-resize/test-rehearsal.py"
gate "Peek title resize owned-copy cleanup and evidence (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/core-title-resize/test-cleanup.py"
gate "Peek visitor-release snapshot, rollback rendering and evidence guards (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/peek-release/test-rehearsal.py"
gate "Peek isolated-copy loopback transport (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/peek-release/test-loopback.py"
production_navigation() (
  dir="$here/work-with-me-employer/peek-navigation-v2-production"
  temp=$(mktemp -d) || exit 1
  trap 'rm -rf "$temp"' EXIT
  python3 -I -B "$dir/package.py" "$temp/navigation.zip" || exit 1
  node --check "$dir/navigation.js" || exit 1
  node --check "$dir/verify-browser.cjs"
)
gate "Production navigation payload pins and JavaScript syntax" production_navigation

peek_js_syntax() {
  local file
  while IFS= read -r file; do node --check "$file" || return 1; done < <(find "$here/work-with-me-employer/link-ideas" "$here/work-with-me-employer/search-contrast" -name '*.mjs' -not -path '*/node_modules/*' | sort)
}
if command -v node >/dev/null; then
  gate "Peek browser checker and wrapper syntax (offline)" peek_js_syntax
  gate "Peek wrapper evidence, invalid and failure guards (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/tests/wrapper-selftest.py"
  gate "Peek input wrapper evidence, complete logs and stop guards (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/tests/input-wrappers-selftest.py"
  gate "Peek neighbour browser evidence, complete logs and engine gates (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/core-neighbours/test-gates.py"
  gate "Peek index clearance browser evidence, complete logs and engine gates (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/core-index-clearance/test-gates.py"
  gate "Peek quiet navigation browser evidence, complete logs and engine gates (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/core-quiet-nav/test-gates.py"
  gate "Peek title resize focused and retained browser evidence (offline)" python3 -I -B "$here/work-with-me-employer/link-ideas/core-title-resize/test-gates.py"
  gate "Rail anonymous HAR capture and artifact guards (offline)" node "$here/work-with-me-employer/link-ideas/rail-input/test-har-capture.mjs"
else skip "Peek browser checker syntax and wrapper guards" "node is not installed"; fi
# the generated Thai content must be what the builder produces (a hand edit or a stale build is caught here)
gate "Thai evidence content matches its builder" python3 -I -B "$here/work-with-me-employer/thai/build-thai-evidence.py" --check
gate "Therapeutic evidence content matches its builder" python3 -I -B "$here/work-with-me-employer/therapeutic/build-therapeutic-evidence.py" --check
gate "Deep Tissue evidence content matches its builder" python3 -I -B "$here/work-with-me-employer/deep-tissue/build-deep-tissue-evidence.py" --check
gate "Accessibility page text matches its builder" python3 -I -B "$here/work-with-me-employer/accessibility/build-accessibility-page.py" --check
gate "Home corporate card content and CSS match their builder" python3 -I -B "$here/work-with-me-employer/home-card/build-home-corporate-card.py" --check
gate "Sandwich update content matches its builders" python3 -I -B "$here/work-with-me-employer/evidence-update/build-sandwich-update.py" --check
gate "Corporate massage content matches its builder" python3 -I -B "$here/work-with-me-employer/corporate/build-corporate-massage.py" --check
gate "Availability update content matches its builder" python3 -I -B "$here/work-with-me-employer/availability/build-availability-update.py" --check
gate "Privacy policy text matches its builder" python3 -I -B "$here/work-with-me-employer/privacy/build-privacy-page.py" --check
gate "Booking date content matches its builder" python3 -I -B "$here/work-with-me-employer/booking-date/build-booking-date.py" --check
gate "Chair Massage content matches its builder (and passes its wording gate)" python3 -I -B "$here/work-with-me-employer/chair-massage/build-chair-massage.py" --check
gate "Winding Willow page matches its builder (frozen staging39 capture + 4 approved changes)" python3 -I -B "$here/work-with-me-employer/winding-willow/build-winding-willow.py" --check
gate "SEO booking path content matches its builder (FAQ sentence, 3 descriptions, LocalBusiness sameAs)" python3 -I -B "$here/work-with-me-employer/seo-booking/build-seo-booking.py" --check
gate "Review Bundle A exact fragments and new wording match their builder" python3 -I -B "$here/work-with-me-employer/review-a/build-bundle-a.py" --check
gate "Review Bundle B source values and approved wording match their builder" python3 -I -B "$here/work-with-me-employer/review-b/build-bundle-b.py" --check
gate "Review Bundle C frozen fragments and runtime sources match their builder" python3 -I -B "$here/work-with-me-employer/review-c/build-bundle-c.py" --check
gate "Review Bundle D frozen copy and research fragments match their builder" python3 -I -B "$here/work-with-me-employer/review-d/build-bundle-d.py" --check
gate "Review Bundle E image fragments, prepared WebP and runtime sources match their builder" python3 -I -B "$here/work-with-me-employer/review-e/build-bundle-e.py" --check

# ---- rendered pages (read-only) ------------------------------------------------------------------------------------------------------
if [ -n "${1:-}" ] && ! edge_msg=$("$here/work-with-me-employer/posture/edge-check.sh" "$1" 2>&1); then
  # the web edge did not answer with the site (SiteGround bot challenge, or no answer): every verifier would fail for that one reason, so say it once
  echo "FAIL  the site is not reachable for testing: $edge_msg"; fails=$((fails + 1))
  skip "rendered-page verifiers and posture check" "not run: see the line above (INVALID, not a failure of the site)"
elif [ -n "${1:-}" ]; then
  gate "verify-home.py $1" python3 -I -B "$here/work-with-me-employer/home/verify-home.py" "$1"
  gate "verify-client-pages.py $1" python3 -I -B "$here/work-with-me-employer/client-pages/verify-client-pages.py" "$1"
  case "$1" in
    *//staging27.thaisolitude.com*|*//staging30.thaisolitude.com*) gate "posture-check.py $1 (no CSP: cloned before the 2026-10-17 deploy)" python3 -I -B "$here/work-with-me-employer/posture/posture-check.py" "$1" --csp skip ;;
    *//thaisolitude.com*|*.thaisolitude.com*) gate "posture-check.py $1" python3 -I -B "$here/work-with-me-employer/posture/posture-check.py" "$1" ;;
    *) skip "posture check" "only meaningful for thaisolitude.com hosts" ;;
  esac
else skip "rendered-page verifiers" "give a URL as the first argument to run them"; fi

echo
if [ "$fails" -eq 0 ]; then echo "ALL GATES PASSED"; else echo "$fails GATE(S) FAILED"; fi
exit $(( fails > 0 ))

# ref: ../docker-compose.yml — source of the pinned PHP image; ./practice-image-parity.sh — the PHP-version parity check
# ref: ./work-with-me-employer/home/verify-home.py, ./work-with-me-employer/client-pages/verify-client-pages.py, ./work-with-me-employer/posture/posture-check.py — the verifiers run with a URL
