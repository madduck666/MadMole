#!/usr/bin/env bats

load helpers/common

# A same-bundle scan that cannot finish keeps shared leftovers. The preview
# must say which check did not finish, and the machine-wide receipt walk runs
# once per batch instead of timing out again for every selected app.

setup_file() {
    mole_test_setup_home uninstall-scan-doubt
}

teardown_file() {
    mole_test_teardown_home
}

setup() {
    if [[ "$HOME" != "${BATS_TEST_DIRNAME}/tmp-uninstall-scan-doubt."* ]]; then
        printf 'FATAL: HOME is not a test temp dir: %s\n' "$HOME" >&2
        return 1
    fi
}

@test "a same-bundle scan whose receipt check runs out of time names that check" {
    run env HOME="$HOME" PROJECT_ROOT="$PROJECT_ROOT" /bin/bash --noprofile --norc << 'EOF'
set -euo pipefail
source "$PROJECT_ROOT/lib/core/common.sh"
source "$PROJECT_ROOT/lib/uninstall/batch.sh"
_MOLE_UNINSTALL_LIVE_APP_ROOTS=()
_MOLE_UNINSTALL_LIVE_VOLUMES_ROOT="$HOME/no-volumes"
pkg_receipt_nonstandard_app_paths() { return 124; }
rc=0
uninstall_live_bundle_has_other_install com.example.Managed "$HOME/Applications/Managed.app" || rc=$?
echo "rc=$rc partial=$MOLE_UNINSTALL_SCAN_PARTIAL"
echo "doubt=$_MOLE_UNINSTALL_SCAN_DOUBT"
echo "unreadable=$_MOLE_UNINSTALL_SCAN_UNREADABLE"
EOF
    [ "$status" -eq 0 ] || {
        echo "$output"
        return 1
    }
    [[ "$output" == *"rc=3 partial=3"* ]] || return 1
    [[ "$output" == *"doubt=installer receipt check ran out of time"* ]] || return 1
    [[ "$output" == *"unreadable="$'\n'* || "$output" == *"unreadable=" ]]
}

@test "a complete scan leaves no doubt behind" {
    run env HOME="$HOME" PROJECT_ROOT="$PROJECT_ROOT" /bin/bash --noprofile --norc << 'EOF'
set -euo pipefail
source "$PROJECT_ROOT/lib/core/common.sh"
source "$PROJECT_ROOT/lib/uninstall/batch.sh"
_MOLE_UNINSTALL_LIVE_APP_ROOTS=()
_MOLE_UNINSTALL_LIVE_VOLUMES_ROOT="$HOME/no-volumes"
_MOLE_UNINSTALL_SCAN_DOUBT="left over from another app"
pkg_receipt_nonstandard_app_paths() { return 0; }
rc=0
uninstall_live_bundle_has_other_install com.example.Managed "$HOME/Applications/Managed.app" || rc=$?
echo "rc=$rc doubt=[$_MOLE_UNINSTALL_SCAN_DOUBT]"
EOF
    [ "$status" -eq 0 ] || return 1
    [[ "$output" == *"rc=1 doubt=[]"* ]]
}

@test "the uninstall preview says which check kept the shared leftovers" {
    mkdir -p "$HOME/Applications/Managed.app"
    run env HOME="$HOME" PROJECT_ROOT="$PROJECT_ROOT" /bin/bash --noprofile --norc << 'EOF'
set -euo pipefail
source "$PROJECT_ROOT/lib/core/common.sh"
source "$PROJECT_ROOT/lib/uninstall/batch.sh"
brew() { :; }
start_inline_spinner() { :; }
stop_inline_spinner() { :; }
pgrep() { return 1; }
find_app_files() { return 0; }
find_app_system_files() { return 0; }
ensure_sudo_session() { return 1; }
pkg_receipt_nonstandard_app_paths() { return 0; }
# Bundle identity reads BSD stat fields; the note under test comes after it.
_batch_selected_app_identity() { echo "1:2"; }
_batch_selected_app_info_identity() { echo "3:4"; }
uninstall_live_bundle_has_other_install() {
	_MOLE_UNINSTALL_LIVE_SIBLING_FINGERPRINT=""
	_MOLE_UNINSTALL_LIVE_SIBLING_PATHS=()
	_MOLE_UNINSTALL_SCAN_UNREADABLE=""
	_MOLE_UNINSTALL_SCAN_DOUBT="installer receipt check ran out of time"
	return "$MOLE_UNINSTALL_SCAN_PARTIAL"
}
stop_launch_services() { :; }
unregister_app_bundle() { :; }
remove_login_item() { :; }
force_kill_app() { return 0; }
mole_delete() { return 0; }

selected_apps=("0|$HOME/Applications/Managed.app|Managed|com.example.Managed|0|Never")
files_cleaned=0
total_items=0
total_size_cleaned=0

printf 'n' | MOLE_TEST_MODE=1 MOLE_DRY_RUN=1 batch_uninstall_applications 2>&1
EOF
    [[ "$output" == *"Shared leftovers kept (installer receipt check ran out of time)"* ]] || {
        echo "$output"
        return 1
    }
}

@test "a receipt walk that runs out of time once is not repeated for every app" {
    run env HOME="$HOME" PROJECT_ROOT="$PROJECT_ROOT" /bin/bash --noprofile --norc << 'EOF'
set -euo pipefail
source "$PROJECT_ROOT/lib/core/common.sh"
source "$PROJECT_ROOT/lib/uninstall/batch.sh"
calls="$HOME/receipt-calls"
: > "$calls"
pkg_receipt_nonstandard_app_paths() {
    echo "walk budget=${MOLE_PKG_RECEIPT_SCAN_TIMEOUT:-}" >> "$HOME/receipt-calls"
    return "$WALK_RC"
}
out="$(create_temp_file)"

WALK_RC=124
_uninstall_warm_pkg_receipts
rc=0
_uninstall_materialize_complete_pkg_apps "$out" "$((SECONDS + 60))" || rc=$?
echo "slow: rc=$rc calls=$(wc -l < "$calls" | tr -d ' ')"
head -1 "$calls"

: > "$calls"
WALK_RC=0
_uninstall_warm_pkg_receipts
rc=0
_uninstall_materialize_complete_pkg_apps "$out" "$((SECONDS + 60))" || rc=$?
echo "fast: rc=$rc calls=$(wc -l < "$calls" | tr -d ' ')"
EOF
    [ "$status" -eq 0 ] || {
        echo "$output"
        return 1
    }
    # The batch walk gets its own longer budget; after it times out, the
    # per-app call returns the same verdict without walking again.
    [[ "$output" == *"slow: rc=124 calls=1"* ]] || {
        echo "$output"
        return 1
    }
    [[ "$output" == *"walk budget=90"* ]] || return 1
    # A walk that finished (and filled the cache) lets every app read it.
    [[ "$output" == *"fast: rc=0 calls=2"* ]]
}

@test "a signal during the batch receipt walk stops the uninstall" {
    run env HOME="$HOME" PROJECT_ROOT="$PROJECT_ROOT" /bin/bash --noprofile --norc << 'EOF'
set -euo pipefail
source "$PROJECT_ROOT/lib/core/common.sh"
source "$PROJECT_ROOT/lib/uninstall/batch.sh"
pkg_receipt_nonstandard_app_paths() { return 130; }
rc=0
_uninstall_warm_pkg_receipts || rc=$?
echo "rc=$rc"
EOF
    [ "$status" -eq 0 ] || return 1
    [[ "$output" == *"rc=130"* ]]
}
