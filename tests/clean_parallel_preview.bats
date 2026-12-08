#!/usr/bin/env bats

load helpers/common

# MadMole runs the clean preview with MOLE_CLEAN_PREVIEW_JOBS so independent
# sections scan at the same time. The preview must stay the one a sequential
# run writes: same rows, same sections, same order, same deduplication, and a
# cancelled section still stops every section after it.

setup_file() {
    mole_test_setup_home clean-parallel-preview
    mkdir -p "$HOME/.config/mole"
}

teardown_file() {
    mole_test_teardown_home
}

setup() {
    if [[ "$HOME" != "${BATS_TEST_DIRNAME}/tmp-clean-parallel-preview."* ]]; then
        printf 'FATAL: HOME is not a test temp dir: %s\n' "$HOME" >&2
        return 1
    fi
    rm -f "$HOME/.config/mole/clean-list.txt"
}

# Runs start_cleanup and perform_cleanup as `mo clean --dry-run` would, with
# every section stubbed. Earlier sections sleep longer than later ones, so a
# parallel run finishes them out of order. Args: jobs, mode.
run_stubbed_preview() {
    local jobs="$1"
    local mode="${2:-ok}"
    run env HOME="$HOME" PROJECT_ROOT="$PROJECT_ROOT" MOLE_DRY_RUN=1 \
        MOLE_CLEAN_PREVIEW_JOBS="$jobs" STUB_MODE="$mode" \
        /bin/bash --noprofile --norc << 'EOF'
set -euo pipefail
source "$PROJECT_ROOT/bin/clean.sh"
adopt_sudo_session() { return 1; }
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

candidate() {
    local path="$HOME/Library/Caches/$1"
    mkdir -p "$path"
    _MOLE_DRY_RUN_TARGET_PREVALIDATED=true record_dry_run_cleanup_target "$path" "$2" "$3" true
    note_activity
    echo "  row $1"
}
clean_user_essentials() {
    sleep 0.6
    candidate shared 400 4
    candidate early 100 1
}
clean_app_caches() {
    sleep 0.4
    # Inside "shared": counted under it, whichever section reaches it first.
    candidate shared/child 50 1
    candidate apps 200 2
}
clean_browsers() {
    sleep 0.2
    candidate browser 30 1
    # The same path again: only its first record counts.
    candidate early 100 1
    if [[ "$STUB_MODE" == "cancel" ]]; then
        return 124
    fi
}
clean_developer_tools() {
    candidate dev 70 1
}
check_large_file_candidates() {
    candidate late 10 1
}
start_cleanup
perform_cleanup
EOF
}

preview_rows() {
    grep -v '^# Mole Cleanup Preview - ' "$HOME/.config/mole/clean-list.txt"
}

@test "parallel clean preview writes the same list as a sequential run" {
    run_stubbed_preview 0
    [ "$status" -eq 0 ] || {
        echo "$output"
        return 1
    }
    local sequential_output="$output"
    local sequential_list
    sequential_list=$(preview_rows)
    [[ "$sequential_output" != *"@@mole-preview"* ]] || return 1

    run_stubbed_preview 4
    [ "$status" -eq 0 ] || {
        echo "$output"
        return 1
    }
    local parallel_list
    parallel_list=$(preview_rows)

    [[ "$parallel_list" == "$sequential_list" ]] || {
        diff <(echo "$sequential_list") <(echo "$parallel_list")
        return 1
    }
    [[ "$parallel_list" == *"Library/Caches/shared/child  # 51KB, counted under $HOME/Library/Caches/shared"* ]] || return 1
    [[ "$output" == *$'@@mole-preview\tstart\tUser essentials\t1\t13\n'* ]] || return 1
    [[ "$output" == *$'@@mole-preview\tend\tLarge files\n'* ]] || return 1
    [[ "$output" == *$'@@mole-preview\tdone\tProject artifacts\t13\t13\t'* ]] || return 1

    # Section output keeps the sequential order although later sections
    # finished first.
    local rows
    rows=$(printf '%s\n' "$output" | sed -n 's/^  row //p' | tr '\n' ',')
    [[ "$rows" == "shared,early,shared/child,apps,browser,early,dev,late," ]] || {
        echo "rows: $rows"
        return 1
    }
}

@test "parallel clean preview drops every section after a cancelled one" {
    run_stubbed_preview 4 cancel
    [ "$status" -eq 124 ] || {
        echo "$output"
        return 1
    }
    [[ "$output" == *"Dry run cancelled"* ]] || return 1
    [[ "$output" == *"clean_browsers timed out"* ]] || return 1

    local list
    list=$(preview_rows)
    [[ "$list" == *"Library/Caches/browser"* ]] || return 1
    # Developer tools and Large files finished before Browsers did, but a
    # sequential run never reaches them after the cancellation.
    [[ "$list" != *"Library/Caches/dev"* ]] || return 1
    [[ "$list" != *"Library/Caches/late"* ]] || return 1
    [[ "$output" != *"row dev"* ]] || return 1
    [[ "$output" != *"row late"* ]]
}

@test "a real cleanup ignores the parallel preview request" {
    run env HOME="$HOME" PROJECT_ROOT="$PROJECT_ROOT" MOLE_CLEAN_PREVIEW_JOBS=4 \
        /bin/bash --noprofile --norc << 'EOF'
set -euo pipefail
source "$PROJECT_ROOT/bin/clean.sh"
DRY_RUN=false
echo "real=$(clean_preview_parallel_jobs)"
DRY_RUN=true
echo "preview=$(clean_preview_parallel_jobs)"
EXTERNAL_VOLUME_TARGET=/Volumes/Example
echo "external=$(clean_preview_parallel_jobs)"
EXTERNAL_VOLUME_TARGET=""
MOLE_CLEAN_PREVIEW_JOBS=99
echo "capped=$(clean_preview_parallel_jobs)"
MOLE_CLEAN_PREVIEW_JOBS=1
echo "single=$(clean_preview_parallel_jobs)"
MOLE_CLEAN_PREVIEW_JOBS=abc
echo "invalid=$(clean_preview_parallel_jobs)"
EOF
    [ "$status" -eq 0 ] || return 1
    [[ "$output" == *"real=0"* ]] || return 1
    [[ "$output" == *"preview=4"* ]] || return 1
    [[ "$output" == *"external=0"* ]] || return 1
    [[ "$output" == *"capped=6"* ]] || return 1
    [[ "$output" == *"single=0"* ]] || return 1
    [[ "$output" == *"invalid=0"* ]]
}
