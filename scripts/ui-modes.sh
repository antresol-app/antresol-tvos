#!/bin/bash
# Runs the UI tests that need the mock server in a mode of its own (its flags, or «Вход на ТВ»); a plain run skips them.
#
#   scripts/ui-modes.sh <simulator-udid> [log-dir [group...]]
#
# Builds the app once (SKIP_BUILD=1: it is built already), then runs each group, or the named ones, against its own
# mock server. Every group runs even when one fails;
# the exit status is 1 if any did. The logs are build.log, modes-<group>.log and mock-<group>.log in the log dir (default: .).
# Used by the nightly run (.github/workflows/full.yml), which names the groups of each of its machines. See README, «UI tests», for what each group needs.
set -uo pipefail

udid=${1:?usage: ui-modes.sh <simulator-udid> [log-dir [group...]]}
logs=${2:-.}
shift; [ $# -eq 0 ] || shift
groups=" $* "
port=${MODES_PORT:-8441}
derived=${DERIVED_DATA:-}
mkdir -p "$logs"
common=(-project Antresol.xcodeproj -scheme AntresolTV -destination "id=$udid")
[ -z "$derived" ] || common+=(-derivedDataPath "$derived")

mock=""
stop() { [ -z "$mock" ] || { kill "$mock" 2>/dev/null; wait "$mock" 2>/dev/null; }; mock=""; }
trap stop EXIT

if [ -z "${SKIP_BUILD:-}" ] && ! xcodebuild build-for-testing "${common[@]}" > "$logs/build.log" 2>&1; then
  grep -E 'error:' "$logs/build.log" | sort -u | head -n 60
  tail -n 40 "$logs/build.log"
  exit 1
fi

failed=0
ran=" "
# run <group> <mock flags> <VAR=value> <test>...
run() {
  local group=$1 flags=$2 variable=$3; shift 3
  [ "$groups" = "  " ] || [[ "$groups" == *" $group "* ]] || return 0
  ran+="$group "
  local only=(); for t in "$@"; do only+=("-only-testing:AntresolTVUITests/$t"); done
  local log="$logs/modes-$group.log"
  # shellcheck disable=SC2086 # the flags are words
  python3 scripts/mock-server.py --port "$port" $flags > "$logs/mock-$group.log" 2>&1 &
  mock=$!
  # Python looks up its own host name as it starts, which takes several seconds on some machines.
  if ! curl -fsS --retry 60 --retry-delay 1 --retry-connrefused --max-time 90 "http://127.0.0.1:$port/api/health" > /dev/null 2>&1; then
    echo "$group: the mock server did not start"; tail -n 20 "$logs/mock-$group.log"; failed=1; stop; return
  fi
  env "TEST_RUNNER_ANTRESOL_MOCK_SERVER=127.0.0.1:$port" "TEST_RUNNER_$variable" \
    xcodebuild test-without-building "${common[@]}" "${only[@]}" > "$log" 2>&1
  local status=$?
  grep -E 'Executed [0-9]+ test' "$log" | tail -n 1
  # A renamed test is not run and a changed switch skips it: neither is a failure to xcodebuild.
  if [ $status -ne 0 ]; then
    echo "$group: failed"; failed=1
    grep -E ': error: |Test Case .* failed' "$log" | cut -c1-400 | head -n 40
  elif ! grep -Eq "Test Case .* passed" "$log" || grep -Eq "Test Case .* skipped" "$log"; then
    echo "$group: tests were skipped or not found"; failed=1
    grep -E "Test Case .* skipped" "$log" | head -n 20
  else
    echo "$group: passed"
  fi
  stop
}

run family --family ANTRESOL_MOCK_FAMILY=1 FamilyUITests
run logos --logos ANTRESOL_MOCK_LOGOS=1 TitleLogoUITests
run offers "--addons --offers --catalog" ANTRESOL_MOCK_OFFERS=1 OffersUITests
run anime --anime ANTRESOL_MOCK_ANIME=1 AnimeSeasonUITests
run requests --requests ANTRESOL_MOCK_REQUESTS=1 RuntimeTests/testAKidAsksAParent RuntimeTests/testAKidAsksForAnAlbum
run addons --addons ANTRESOL_MOCK_ADDONS=1 RuntimeTests/testAddonWays RuntimeTests/testAddonStreamStartsOver RuntimeTests/testSearchOpensATitleTheLibraryLacks RuntimeTests/testNoAddonWaysForAKid RuntimeTests/testChooserLayout
export MOCK_TV_REMEMBER=0
run signin "" "ANTRESOL_MOCK_TV_SIGNIN=127.0.0.1:$port" ProfileConfirmUITests
# A name that is no group would otherwise run nothing and pass.
for group in $groups; do
  [[ "$ran" == *" $group "* ]] || { echo "no group: ${group}"; failed=1; }
done
exit $failed
