#!/bin/zsh
# Everything that has to be green before a commit, as ONE command with one exit status, so that a commit
# can be made to depend on it (scripts/commit-checked.sh does):
#   scripts/precommit.sh                    the whole gate: the agents guide exported, the app built, the whole test
#                                           suite, the site built strictly, and every fast check. When a block merges
#                                           into main (scripts/merge-checked.sh runs it, or finds it green for the
#                                           branch's content), and before every release.
#   scripts/precommit.sh --paths <path>…    the gate for a commit of those paths (the-apps SIBLINGS.md 60820e0, Anders
#                                           2026-11-30): every fast check, and only the builds and tests the change
#                                           needs (scripts/gate-scope.py: the target, what depends on it directly, and
#                                           the tests that read the repository's own files).
# It takes the series' build lock around itself (one heavy build at a time across the three apps'
# sessions); run it without any other lock held (the order is: build lock, then GUI lock, then model lock).
#   JAMMER_PRECOMMIT_LOCKED=1 is set for the inner run; don't set it yourself.
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
tools="$root/../the-apps/tools"
if [[ -z "${JAMMER_PRECOMMIT_LOCKED:-}" && -x "$tools/with-build-lock.sh" ]]; then
  exec "$tools/with-build-lock.sh" jammer --wait "${BUILD_WAIT:-1800}" -- env JAMMER_PRECOMMIT_LOCKED=1 "$0" "$@"
fi
cd "$root"
out="${JAMMER_PRECOMMIT_OUT:-$root/build/precommit}"
mkdir -p "$out"
fail() { echo "precommit: NOT green: $1 (see $out)"; exit 1; }
app=1; guide=1; tests=all; scope="whole suite"
if [[ "${1:-}" == "--paths" ]]; then
  shift
  (( $# )) || fail "--paths without a path"
  scripts/gate-scope.py --self-test > "$out/scope.out" 2>&1 || fail "gate-scope doesn't choose what it should ($(head -1 "$out/scope.out"))"
  chosen=$(scripts/gate-scope.py "$@" 2>>"$out/scope.out") || fail "gate-scope couldn't read the change ($(tail -1 "$out/scope.out"))"
  eval "$chosen"
  print -r -- "$chosen" >> "$out/scope.out"
  scope="targeted"
fi
rm -f "$out/suite.out"
if (( guide )); then scripts/export-agents-guide.sh > "$out/guide.out" 2>&1 || fail "the agents guide didn't export"; fi
[[ ! -x "$tools/check-zsh-path.sh" ]] || "$tools/check-zsh-path.sh" scripts > "$out/path.out" 2>&1 || fail "a script uses zsh's path or status as a variable"
# The string catalogue and the code that uses it: placeholders, plural forms, keys, and no user text in moved files.
scripts/test-guest-clean.sh > "$out/guestclean.out" 2>&1 || fail "guest-clean.sh: $(tail -1 "$out/guestclean.out")"
scripts/test-gui-warnings.sh > "$out/guiwarnings.out" 2>&1 || fail "the GUI checks' warning scan: $(head -1 "$out/guiwarnings.out")"
scripts/check-no-system-events.sh > "$out/systemevents.out" 2>&1 || fail "a script sends keys to whatever app is in front: $(head -1 "$out/systemevents.out")"
scripts/check-no-debug-deletes.sh > "$out/debugdeletes.out" 2>&1 || fail "a script deletes something of the real app or the plain Debug app: $(head -1 "$out/debugdeletes.out")"
scripts/check-fetch-guard.sh > "$out/fetch.out" 2>&1 || fail "a script can fetch third-party code without a yes ($(head -1 "$out/fetch.out"))"
scripts/check-private-paths.py --self-test > "$out/private.out" 2>&1 || fail "the private-path check doesn't catch what it should ($(head -1 "$out/private.out"))"
scripts/check-private-paths.py >> "$out/private.out" 2>&1 || fail "$(tail -1 "$out/private.out")"
scripts/check-build-lock.py --self-test > "$out/buildlock.out" 2>&1 || fail "the build-lock check doesn't catch what it should ($(head -1 "$out/buildlock.out"))"
scripts/check-build-lock.py >> "$out/buildlock.out" 2>&1 || fail "a script builds without the build lock: $(grep 'builds without' "$out/buildlock.out" | head -1)"
scripts/commit-checked.sh --self-test > "$out/commitchecked.out" 2>&1 || fail "commit-checked doesn't refuse what it should ($(head -1 "$out/commitchecked.out"))"
scripts/merge-checked.sh --self-test > "$out/mergechecked.out" 2>&1 || fail "merge-checked doesn't refuse what it should ($(head -1 "$out/mergechecked.out"))"
scripts/check-agent-waits.py --self-test > "$out/agentwaits.out" 2>&1 || fail "the agent-waits check doesn't catch what it should ($(head -1 "$out/agentwaits.out"))"
scripts/check-agent-waits.py >> "$out/agentwaits.out" 2>&1 || fail "an agent's answer comes before its work is done: $(grep 'starts its work' "$out/agentwaits.out" | head -1)"
scripts/check-strings.py --self-test > "$out/strings.out" 2>&1 || fail "the catalogue check doesn't catch what it should ($(head -1 "$out/strings.out"))"
scripts/check-strings.py --require sv >> "$out/strings.out" 2>&1 || fail "the string catalogue: $(grep -c 'check-strings:' "$out/strings.out") fault(s), the first: $(grep 'check-strings:' "$out/strings.out" | head -1)"
# The manual and the FAQ against the menus (the kept copy, read from the English app by scripts/ax-audit.sh).
scripts/check-manual.py > "$out/manual.out" 2>&1 || fail "the manual names menu items or shortcuts the app doesn't have: $(grep '✘' "$out/manual.out" | head -1)"
# The project file is generated and not committed: made again whenever project.yml or the list of files is newer.
if (( app )); then
  xcodegen generate > /dev/null 2>&1 || fail "the project couldn't be generated"
  xcodebuild -project Jammer.xcodeproj -scheme Jammer -configuration Debug -derivedDataPath build/dd build > "$out/app.out" 2>&1 || fail "the app didn't build"
  scripts/test-language-switch.sh > "$out/language.out" 2>&1 || fail "the language switch: $(tail -1 "$out/language.out")"
  # The signed app's entitlements, read as the system reads them, against what is decided.
  scripts/check-entitlements.sh > "$out/entitlements.out" 2>&1 || fail "the signed app's entitlements are not what is decided ($(head -1 "$out/entitlements.out"))"
fi
if [[ "$tests" == all ]]; then
  scripts/test.sh > "$out/suite.out" 2>&1 || fail "the test suite: $(grep -c '✘ Test' "$out/suite.out") failing"
elif [[ -n "$tests" ]]; then
  filters=(); for t in ${=tests}; do filters+=(--filter "$t"); done
  scripts/test.sh "${filters[@]}" > "$out/suite.out" 2>&1 || fail "the tests for the change: $(grep -c '✘ Test' "$out/suite.out") failing"
fi
if [[ -f "$out/suite.out" ]]; then [[ "$(grep -c '✘' "$out/suite.out")" == 0 ]] || fail "the test suite printed a failure"; fi
# Into a folder of its own, removed after: two apps' gates building into the same site/dist made each other fail.
# --self jammer: Jämmer from this working tree, the other apps from their committed main (the-apps 7abcd08), so that
# another app's unfinished site can't stop this gate (2026-12-02: a picture missing in Drömmer's manual did).
site_out="$(mktemp -d)"
(cd "$tools/../site" && node build.mjs --strict --self jammer --out "$site_out/site") > "$out/site.out" 2>&1 || { rm -rf "$site_out"; fail "the strict site build"; }
rm -rf "$site_out"
count=0; [[ -f "$out/suite.out" ]] && count=$(grep -E 'Test run with' "$out/suite.out" | awk '{t+=$5} END {print t+0}')
what="$count tests"; [[ "$scope" == targeted ]] && { what="targeted: $count tests"; (( app )) && what="$what, the app built"; }
echo "precommit: green ($what)"
