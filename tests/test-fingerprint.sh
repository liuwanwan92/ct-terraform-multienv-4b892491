#!/usr/bin/env bash
# tests/test-fingerprint.sh
#
# Tests for the diagnostic fingerprint: format, content, round-trip, and
# cross-contamination detection via validate_fingerprint_match().

# ─── helpers ────────────────────────────────────────────────────────────────

setup_live_dir() {
    local live="$1"
    mkdir -p "$live"
    cp "${SCRIPTS_DIR}/../live/backend.tf.tpl" "$live/backend.tf.tpl"
    echo '# dummy' > "$live/main.tf"
    echo '# dummy' > "$live/outputs.tf"
    echo '# dummy' > "$live/providers.tf"
    echo '# dummy' > "$live/variables.tf"
}

run_prepare() {
    local work="$1"; shift
    (
        unset BRANCH_NAME CIRCLE_BRANCH DRONE_BRANCH TRAVIS_BRANCH
        unset GITHUB_REF_SLUG GITHUB_REF_NAME CI_COMMIT_REF_NAME
        for kv in "$@"; do export "$kv"; done
        cd "$work"
        export LIVE_DIR="${work}/live"
        export BACKEND_TPL="backend.tf.tpl"
        export TF_VAR_app_name="${TF_VAR_app_name:-tfmultienv}"
        export AWS_REGION="${AWS_REGION:-eu-west-1}"
        bash "${SCRIPTS_DIR}/prepare-files-folders.sh"
    )
}

# ─── tests ──────────────────────────────────────────────────────────────────

test_fingerprint_file_created() {
    setup_live_dir "$WORK/live"
    run_prepare "$WORK" "BRANCH_NAME=dev" >/dev/null 2>&1

    assert_file_exists "$WORK/.env.fingerprint.json" \
        "fingerprint must be created by prepare-files-folders.sh"
}

test_fingerprint_contains_all_fields() {
    setup_live_dir "$WORK/live"
    run_prepare "$WORK" "BRANCH_NAME=dev" >/dev/null 2>&1

    local fp
    fp=$(cat "$WORK/.env.fingerprint.json")

    assert_contains "resolved_branch=dev" "$fp"            "resolved_branch field"
    assert_contains "env_dir=" "$fp"                       "env_dir field"
    assert_contains "backend_bucket=tfmultienv-state-dev" "$fp" "backend_bucket field"
    assert_contains "backend_dynamodb=tfmultienv-state-lock-dev" "$fp" "backend_dynamodb field"
    assert_contains "backend_key=terraform.tfstate" "$fp"  "backend_key field"
    assert_contains "backend_region=eu-west-1" "$fp"       "backend_region field"
    assert_contains "app_name=tfmultienv" "$fp"            "app_name field"
    assert_contains "aws_region=eu-west-1" "$fp"           "aws_region field"
    assert_contains "timestamp=" "$fp"                     "timestamp field"
}

test_fingerprint_matches_actual_backend_tf() {
    setup_live_dir "$WORK/live"
    run_prepare "$WORK" "BRANCH_NAME=stg" >/dev/null 2>&1

    local fp backend
    fp=$(cat "$WORK/.env.fingerprint.json")
    backend=$(cat "$WORK/stg/backend.tf")

    # Extract bucket from fingerprint and verify it appears in backend.tf.
    local fp_bucket
    fp_bucket=$(echo "$fp" | grep '^backend_bucket=' | cut -d= -f2-)
    assert_contains "$fp_bucket" "$backend" \
        "fingerprint bucket must match what's in backend.tf"

    # Extract dynamo from fingerprint and verify.
    local fp_dynamo
    fp_dynamo=$(echo "$fp" | grep '^backend_dynamodb=' | cut -d= -f2-)
    assert_contains "$fp_dynamo" "$backend" \
        "fingerprint dynamo table must match what's in backend.tf"
}

test_fingerprint_overwritten_on_rerun() {
    setup_live_dir "$WORK/live"

    run_prepare "$WORK" "BRANCH_NAME=dev" >/dev/null 2>&1
    local fp1
    fp1=$(grep '^resolved_branch=' "$WORK/.env.fingerprint.json")

    run_prepare "$WORK" "BRANCH_NAME=dev" >/dev/null 2>&1
    local fp2
    fp2=$(grep '^resolved_branch=' "$WORK/.env.fingerprint.json")

    assert_equals "$fp1" "$fp2" \
        "fingerprint must be identical on re-run of same env"
}

test_read_fingerprint_exports_values() {
    setup_live_dir "$WORK/live"
    run_prepare "$WORK" "BRANCH_NAME=dev" >/dev/null 2>&1

    (
        source "${SCRIPTS_DIR}/lib.sh"
        read_fingerprint "$WORK/.env.fingerprint.json"
        assert_equals "dev" "$FP_resolved_branch" "read_fingerprint exports resolved_branch"
        assert_equals "tfmultienv-state-dev" "$FP_backend_bucket" "read_fingerprint exports backend_bucket"
        assert_equals "tfmultienv" "$FP_app_name" "read_fingerprint exports app_name"
    )
}

test_validate_fingerprint_match_succeeds_for_same_env() {
    setup_live_dir "$WORK/live"
    run_prepare "$WORK" "BRANCH_NAME=dev" >/dev/null 2>&1

    local rc=0
    (
        source "${SCRIPTS_DIR}/lib.sh"
        validate_fingerprint_match "$WORK/.env.fingerprint.json" "dev"
    ) || rc=$?
    assert_equals "0" "$rc" "fingerprint match should succeed for same env"
}

test_validate_fingerprint_match_fails_for_wrong_env() {
    setup_live_dir "$WORK/live"
    run_prepare "$WORK" "BRANCH_NAME=dev" >/dev/null 2>&1

    local rc=0
    (
        source "${SCRIPTS_DIR}/lib.sh"
        validate_fingerprint_match "$WORK/.env.fingerprint.json" "stg"
    ) >/dev/null 2>&1 || rc=$?
    assert_not_equals "0" "$rc" \
        "fingerprint must FAIL when resolved branch differs from recorded"
}

test_cross_contamination_detected_via_fingerprint() {
    # This is the key test: simulate the exact bug scenario.
    # 1. prepare runs for dev, writes fingerprint with resolved_branch=dev.
    # 2. Someone runs prepare-backend.sh with BRANCH_NAME=stg (wrong env!).
    # 3. validate_fingerprint_match should catch the mismatch.
    setup_live_dir "$WORK/live"
    run_prepare "$WORK" "BRANCH_NAME=dev" >/dev/null 2>&1

    # Simulate the second script resolving a different branch.
    local rc=0
    (
        source "${SCRIPTS_DIR}/lib.sh"
        validate_fingerprint_match "$WORK/.env.fingerprint.json" "stg"
    ) >/dev/null 2>&1 || rc=$?

    assert_not_equals "0" "$rc" \
        "cross-contamination must be detected: dev fingerprint vs stg resolution"
}

test_missing_fingerprint_is_warning_not_error() {
    # If no fingerprint file exists (e.g. first run with old scripts),
    # validation should warn but not fail.
    local rc=0
    (
        source "${SCRIPTS_DIR}/lib.sh"
        validate_fingerprint_match "/nonexistent/path" "dev"
    ) >/dev/null 2>&1 || rc=$?
    assert_equals "0" "$rc" \
        "missing fingerprint should be a warning, not a hard failure"
}
