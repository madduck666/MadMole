#!/bin/bash
# Runs `mole clean --dry-run` on this Mac twice, sequentially and with the
# parallel preview MadMole asks for, each from an identical copy of a fixture
# HOME, and fails when the two candidate lists differ. Prints both durations.
#
# Usage: app/Tests/preview_parity.sh
# Exit:  0 same list, 1 the lists or exit codes differ, 2 setup failure.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d "${RUNNER_TEMP:-$HOME}/madmole-parity.XXXXXX")" || exit 2
trap 'rm -rf -- "$WORK"' EXIT # SAFE: private mktemp folder of this script

seed="$WORK/seed"
make_file() {
    mkdir -p "$(dirname "$seed/$1")"
    head -c "$2" /dev/zero > "$seed/$1"
}
make_file "Library/Caches/com.example.parity/data.bin" 3000000
make_file "Library/Caches/com.example.parity/more/blob.bin" 500000
make_file "Library/Caches/org.example.other/cache.db-old" 800000
make_file "Library/Logs/ExampleApp/old.log" 400000
make_file "Library/Caches/Google/Chrome/Default/Cache/Cache_Data/f_000001" 900000
make_file "Library/Caches/Firefox/Profiles/x.default/cache2/entries/A1" 300000
make_file ".npm/_cacache/content-v2/sha512/aa/bb" 700000
make_file "Library/Caches/pip/http/a/b" 200000
make_file "Library/Developer/Xcode/DerivedData/Demo-abc/Build/out.o" 600000
make_file "Library/Application Support/Code/CachedData/1/c.bin" 250000
mkdir -p "$seed/.config/mole"
# Old enough for the age rules of the log and orphan scans.
find "$seed" -exec touch -t 202501010000 {} +

run_preview() {
    local name="$1" jobs="$2"
    local home="$WORK/$name"
    cp -Rp "$seed" "$home"
    local started ended rc=0
    started=$(perl -MTime::HiRes=time -e 'printf "%.2f", time')
    env -i HOME="$home" PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin" \
        TERM=dumb LANG=en_US.UTF-8 MOLE_TEST_NO_AUTH=1 MOLE_CLEAN_PREVIEW_JOBS="$jobs" \
        /bin/bash "$ROOT_DIR/bin/clean.sh" --dry-run < /dev/null > "$WORK/$name.out" 2>&1 || rc=$?
    ended=$(perl -MTime::HiRes=time -e 'printf "%.2f", time')
    echo "$rc" > "$WORK/$name.rc"
    echo "$name: exit $rc, $(perl -e "printf '%.1f', $ended - $started") s"
    local list="$home/.config/mole/clean-list.txt"
    if [[ -f "$list" ]]; then
        # The scan itself makes npm write a debug log under ~/.npm/_logs, and
        # whether the npm logs step sees it depends on when another section
        # ran npm, so those rows and the item count they join are left out.
        # Rows outside the fixture home (the runner's own clang module cache)
        # change size while the runner works, so only their paths compare,
        # and so does the total they are part of.
        grep -v -e '^# Mole Cleanup Preview - ' -e '^# Potential cleanup:' -e '^# Items:' \
            -e '/\.npm/_logs/' "$list" | sed -e "s|$home|~|g" \
            -e 's|^\(/.*\)  # .*$|\1|' > "$WORK/$name.list"
    else
        : > "$WORK/$name.list"
    fi
}

run_preview sequential ""
run_preview parallel 4

status=0
if [[ "$(cat "$WORK/sequential.rc")" != "$(cat "$WORK/parallel.rc")" ]]; then
    echo "FAIL: exit codes differ"
    status=1
fi
if ! diff -u "$WORK/sequential.list" "$WORK/parallel.list"; then
    echo "FAIL: candidate lists differ"
    status=1
fi
if ! grep -q $'^@@mole-preview\tdone\t' "$WORK/parallel.out"; then
    echo "FAIL: the parallel run printed no progress"
    status=1
fi
if grep -q '^@@mole-preview' "$WORK/sequential.out"; then
    echo "FAIL: the sequential run printed progress lines"
    status=1
fi
echo "rows: $(grep -c '^/\|^~' "$WORK/parallel.list" || true)"
if [[ $status -ne 0 ]]; then
    echo "--- sequential output"
    cat "$WORK/sequential.out"
    echo "--- parallel output"
    cat "$WORK/parallel.out"
fi
exit "$status"
