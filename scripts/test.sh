#!/bin/sh
# Runs the package tests. The engine's realtime guard runs as part of the build
# (-Werror=function-effects), so a passing build is itself a check.
set -eu
# Builds only under the series' build lock (re-entrant: under precommit or commit-checked it runs as it is;
# scripts/check-build-lock.py holds every script that builds to this).
apps_tools="$(cd "$(dirname "$0")/../.." && pwd)/the-apps/tools"
case ":${APPS_HELD_LOCKS:-}:" in *":/tmp/the-apps-build.lock:"*) ;; *) [ ! -x "$apps_tools/with-build-lock.sh" ] || exec "$apps_tools/with-build-lock.sh" jammer --wait "${BUILD_WAIT:-3600}" -- "$0" "$@" ;; esac
# This Mac's own settings (JAMMER_TEST_MEDIA, model folders), never in the repository: scripts/local.env.
local_env="$(dirname "$0")/local.env"
if [ -f "$local_env" ]; then set -a; . "$local_env"; set +a; fi
cd "$(dirname "$0")/../Packages/JammerKit"
swift build
# Tests reach only this Mac (Tests/Support/TestNetGuard): a request to anywhere else is refused and
# written here, and the run fails on it even if the test that made it passed.
JAMMER_NETGUARD_LOG="${TMPDIR:-/tmp}/jammer-netguard.$$.log"
export JAMMER_NETGUARD_LOG
rm -f "$JAMMER_NETGUARD_LOG"
status=0
# A watchdog (2026-11-30: the whole suite hung for two hours on renders that waited on each other, holding the
# build lock for every app in the series; a suite's .timeLimit can't end a test blocked on a semaphore). After
# JAMMER_TEST_LIMIT seconds (20 minutes) the run and everything it started are stopped, and the tests that started
# and never ended are named. The tests run behind a pseudo-terminal (script) so that their lines reach the log as
# they are printed (into a file they were buffered, and the end was lost when the run was stopped); the log is
# printed when the run is over.
limit="${JAMMER_TEST_LIMIT:-1200}"
log="${TMPDIR:-/tmp}/jammer-test.$$.log"
: > "$log"
NO_COLOR=1 TERM=dumb script -q "$log" swift test "$@" > /dev/null 2>&1 &
test_pid=$!
tree() { for c in $(pgrep -P "$1"); do tree "$c"; done; echo "$1"; }
( sleep "$limit"
  if kill -0 "$test_pid" 2>/dev/null; then
    : > "$log.stopped"
    pids=$(tree "$test_pid")
    kill -TERM $pids; sleep 5; kill -KILL $pids
  fi ) 2>/dev/null &
dog=$!
wait "$test_pid" || status=$?
# The watchdog put away without the shell's "Terminated" line.
exec 3>&2 2>/dev/null
pkill -P "$dog" || true; kill "$dog" || true; wait "$dog" || true
exec 2>&3 3>&-
tr -d '\r' < "$log"
if [ -f "$log.stopped" ]; then
  echo "✘ test.sh: the tests ran over ${limit} s and were stopped. Started and never ended:" >&2
  tr -d '\r' < "$log" | awk '
    /◇ Test "/ { s = $0; sub(/^.*◇ Test "/, "", s); sub(/" started\.$/, "", s); open[s] = 1 }
    /[✔✘] Test "/ { s = $0; sub(/^.*[✔✘] Test "/, "", s); sub(/" (passed|failed).*$/, "", s); delete open[s] }
    END { for (s in open) print "  " s }' >&2
  status=1
fi
rm -f "$log" "$log.stopped"
if [ -s "$JAMMER_NETGUARD_LOG" ]; then
  echo "test.sh: tests asked for addresses that are not this Mac (refused by the guard):" >&2
  sort "$JAMMER_NETGUARD_LOG" | uniq -c >&2
  status=1
fi
rm -f "$JAMMER_NETGUARD_LOG"
exit $status
