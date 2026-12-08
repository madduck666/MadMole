#!/usr/bin/env bats

load helpers/common

# MadMole passes the preview rows the user unticked in MOLE_CLEAN_SKIP_LIST.
# They are protected for that one run: the row, everything inside it and any
# folder that holds it. A list that was given but cannot be used stops the run
# before anything is cleaned.

setup_file() {
    mole_test_setup_home clean-skip-list
}

teardown_file() {
    mole_test_teardown_home
}

setup() {
    if [[ "$HOME" != "${BATS_TEST_DIRNAME}/tmp-clean-skip-list."* ]]; then
        printf 'FATAL: HOME is not a test temp dir: %s\n' "$HOME" >&2
        return 1
    fi
    rm -rf "$HOME/Library" "$HOME/.config" # SAFE: test-owned fixture HOME
    mkdir -p "$HOME/.config/mole" "$HOME/Library/Caches"
}

@test "skip list protects unticked rows, their contents and their parents" {
    local list="$HOME/skip.txt"
    printf '%s\n' "$HOME/Library/Caches/keep" "$HOME/Library/Caches/odd[1]*name/" > "$list"

    run env HOME="$HOME" PROJECT_ROOT="$PROJECT_ROOT" MOLE_CLEAN_SKIP_LIST="$list" \
        /bin/bash --noprofile --norc << 'EOF'
set -euo pipefail
source "$PROJECT_ROOT/bin/clean.sh"
for path in \
    "$HOME/Library/Caches/keep" \
    "$HOME/Library/Caches/keep/inner/file" \
    "$HOME/Library/Caches" \
    "$HOME/Library/Caches/other" \
    "$HOME/Library/Caches/keeper" \
    "$HOME/Library/Caches/odd[1]*name" \
    "$HOME/Library/Caches/odd[1]*name/inner"; do
    if is_path_whitelisted "$path"; then
        echo "kept ${path#"$HOME"/}"
    else
        echo "open ${path#"$HOME"/}"
    fi
done
EOF
    [ "$status" -eq 0 ] || {
        echo "$output"
        return 1
    }
    [[ "$output" == *"kept Library/Caches/keep"$'\n'* ]] || return 1
    [[ "$output" == *"kept Library/Caches/keep/inner/file"* ]] || return 1
    [[ "$output" == *"kept Library/Caches"$'\n'* ]] || return 1
    [[ "$output" == *"open Library/Caches/other"* ]] || return 1
    [[ "$output" == *"open Library/Caches/keeper"* ]] || return 1
    [[ "$output" == *"kept Library/Caches/odd[1]*name"$'\n'* ]] || return 1
    [[ "$output" == *"kept Library/Caches/odd[1]*name/inner"* ]]
}

@test "without a skip list the same rows stay cleanable" {
    run env HOME="$HOME" PROJECT_ROOT="$PROJECT_ROOT" \
        /bin/bash --noprofile --norc << 'EOF'
set -euo pipefail
source "$PROJECT_ROOT/bin/clean.sh"
is_path_whitelisted "$HOME/Library/Caches/keep" && echo kept || echo open
EOF
    [ "$status" -eq 0 ] || return 1
    [[ "$output" == "open" ]]
}

@test "a real cleanup keeps an unticked row and cleans its sibling" {
    mkdir -p "$HOME/Library/Caches/keep/inner" "$HOME/Library/Caches/gone"
    echo data > "$HOME/Library/Caches/keep/inner/file"
    echo data > "$HOME/Library/Caches/gone/file"
    local list="$HOME/skip.txt"
    printf '%s\n' "$HOME/Library/Caches/keep" > "$list"

    run env HOME="$HOME" PROJECT_ROOT="$PROJECT_ROOT" MOLE_CLEAN_SKIP_LIST="$list" \
        MOLE_TEST_NO_AUTH=1 /bin/bash --noprofile --norc << 'EOF'
set -euo pipefail
source "$PROJECT_ROOT/bin/clean.sh"
check_tcc_permissions() { :; }
start_legacy_analyzer_cache_sweep() { :; }
for fn in clean_user_essentials clean_finder_metadata clean_app_caches \
    clean_browsers run_cloud_and_office_cleanup clean_developer_tools \
    clean_user_gui_applications clean_virtualization_tools \
    clean_application_support_logs clean_orphaned_app_data \
    clean_orphaned_system_services clean_orphaned_container_stubs \
    show_user_launch_agent_hint_notice \
    clean_apple_silicon_caches clean_cached_device_firmware \
    clean_time_machine_failed_backups check_large_file_candidates \
    show_project_artifact_hint_notice; do
    eval "$fn() { return 0; }"
done
clean_user_essentials() {
    safe_clean "$HOME/Library/Caches/keep" "Kept cache"
    safe_clean "$HOME/Library/Caches/keep/inner" "Kept cache inside"
    safe_clean "$HOME/Library/Caches/gone" "Removed cache"
}
start_cleanup
perform_cleanup
EOF
    [ "$status" -eq 0 ] || {
        echo "$output"
        return 1
    }
    [[ -f "$HOME/Library/Caches/keep/inner/file" ]] || {
        echo "$output"
        return 1
    }
    [[ ! -e "$HOME/Library/Caches/gone" ]] || {
        echo "$output"
        return 1
    }
}

@test "a skip list that cannot be used stops the run before any cleanup" {
    mkdir -p "$HOME/Library/Caches/gone"
    echo data > "$HOME/Library/Caches/gone/file"

    run env HOME="$HOME" MOLE_CLEAN_SKIP_LIST="$HOME/missing.txt" MOLE_TEST_NO_AUTH=1 \
        /bin/bash "$PROJECT_ROOT/bin/clean.sh"
    [ "$status" -eq 1 ] || return 1
    [[ "$output" == *"cannot be read, so nothing was cleaned"* ]] || return 1
    [[ "$output" == *"Start the cleanup again from MadMole"* ]] || return 1

    printf '%s\n' "Library/Caches/relative" > "$HOME/bad.txt"
    run env HOME="$HOME" MOLE_CLEAN_SKIP_LIST="$HOME/bad.txt" MOLE_TEST_NO_AUTH=1 \
        /bin/bash "$PROJECT_ROOT/bin/clean.sh"
    [ "$status" -eq 1 ] || return 1
    [[ "$output" == *"has an invalid line, so nothing was cleaned: Library/Caches/relative"* ]] || return 1

    printf '%s\n' "$HOME/Library/Caches/../Caches/gone" > "$HOME/bad.txt"
    run env HOME="$HOME" MOLE_CLEAN_SKIP_LIST="$HOME/bad.txt" MOLE_TEST_NO_AUTH=1 \
        /bin/bash "$PROJECT_ROOT/bin/clean.sh"
    [ "$status" -eq 1 ] || return 1
    [[ -f "$HOME/Library/Caches/gone/file" ]]
}
