#!/usr/bin/env bash
# tests/test-environment-isolation.sh
#
# Tests that exercise the cross-environment contamination scenario:
#   1. A previous run for env-A leaves a directory behind.
#   2. A new run for env-B must NOT reuse env-A's directory or backend config.
#   3. Re-running the same env after failure must produce a clean result.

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

test_stale_dev_dir_cleaned_when_running_stg() {
    setup_live_dir "$WORK/live"

    # Simulate a previous run for dev.
    run_prepare "$WORK" "BRANCH_NAME=dev" >/dev/null 2>&1
    assert_file_exists "$WORK/dev/backend.tf" "dev/backend.tf from first run"
    assert_contains "tfmultienv-state-dev" "$(cat "$WORK/dev/backend.tf")" \
        "first run: dev bucket"

    # Now run for stg — the dev directory must be untouched, and stg must
    # get its own clean directory with stg-specific backend config.
    run_prepare "$WORK" "BRANCH_NAME=stg" >/dev/null 2>&1
    assert_file_exists "$WORK/stg/backend.tf" "stg/backend.tf from second run"

    local stg_content
    stg_content=$(cat "$WORK/stg/backend.tf")
    assert_contains "tfmultienv-state-stg" "$stg_content" "stg bucket in stg dir"
    assert_not_contains "tfmultienv-state-dev" "$stg_content" \
        "stg dir must NOT contain dev bucket (cross-contamination!)"

    # dev dir should still be valid and unchanged.
    local dev_content
    dev_content=$(cat "$WORK/dev/backend.tf")
    assert_contains "tfmultienv-state-dev" "$dev_content" \
        "dev dir must still have dev bucket"
}

test_rerun_same_env_overwrites_cleanly() {
    setup_live_dir "$WORK/live"

    # First run.
    run_prepare "$WORK" "BRANCH_NAME=dev" >/dev/null 2>&1
    local first_content
    first_content=$(cat "$WORK/dev/backend.tf")

    # Second run (simulates retry after failure).
    run_prepare "$WORK" "BRANCH_NAME=dev" >/dev/null 2>&1
    local second_content
    second_content=$(cat "$WORK/dev/backend.tf")

    assert_equals "$first_content" "$second_content" \
        "re-running same env must produce identical backend.tf"
}

test_rapid_sequential_runs_no_cross_contamination() {
    setup_live_dir "$WORK/live"

    # Run dev → stg → prd rapidly.
    run_prepare "$WORK" "BRANCH_NAME=dev" >/dev/null 2>&1
    run_prepare "$WORK" "BRANCH_NAME=stg" >/dev/null 2>&1
    run_prepare "$WORK" "BRANCH_NAME=prd" >/dev/null 2>&1

    # Each directory must have ONLY its own backend config.
    local dev_content stg_content prd_content
    dev_content=$(cat "$WORK/dev/backend.tf")
    stg_content=$(cat "$WORK/stg/backend.tf")
    prd_content=$(cat "$WORK/prd/backend.tf")

    assert_contains "tfmultienv-state-dev" "$dev_content" "dev bucket in dev dir"
    assert_not_contains "tfmultienv-state-stg" "$dev_content" "no stg in dev dir"
    assert_not_contains "tfmultienv-state-prd" "$dev_content" "no prd in dev dir"

    assert_contains "tfmultienv-state-stg" "$stg_content" "stg bucket in stg dir"
    assert_not_contains "tfmultienv-state-dev" "$stg_content" "no dev in stg dir"
    assert_not_contains "tfmultienv-state-prd" "$stg_content" "no prd in stg dir"

    assert_contains "tfmultienv-state-prd" "$prd_content" "prd bucket in prd dir"
    assert_not_contains "tfmultienv-state-dev" "$prd_content" "no dev in prd dir"
    assert_not_contains "tfmultienv-state-stg" "$prd_content" "no stg in prd dir"
}

test_stale_dir_with_wrong_backend_is_overwritten() {
    setup_live_dir "$WORK/live"

    # Manually create a stale dev/ directory that has prd's backend config
    # (simulates the exact contamination bug we're fixing).
    mkdir -p "$WORK/dev"
    cat > "$WORK/dev/backend.tf" <<'STALE'
terraform {
  backend "s3" {
    region         = "eu-west-1"
    bucket         = "tfmultienv-state-prd"
    key            = "terraform.tfstate"
    dynamodb_table = "tfmultienv-state-lock-prd"
    encrypt        = false
  }
}
STALE

    # Now run prepare for dev — it MUST overwrite the stale directory.
    run_prepare "$WORK" "BRANCH_NAME=dev" >/dev/null 2>&1

    local content
    content=$(cat "$WORK/dev/backend.tf")
    assert_contains "tfmultienv-state-dev" "$content" \
        "stale prd backend in dev dir must be overwritten with dev backend"
    assert_not_contains "tfmultienv-state-prd" "$content" \
        "stale prd bucket must NOT survive re-prepare"
}

test_empty_branch_does_not_create_root_dir() {
    setup_live_dir "$WORK/live"

    local rc=0
    (
        unset BRANCH_NAME CIRCLE_BRANCH DRONE_BRANCH TRAVIS_BRANCH
        unset GITHUB_REF_SLUG GITHUB_REF_NAME CI_COMMIT_REF_NAME
        cd "$WORK"
        export LIVE_DIR="${WORK}/live"
        export BACKEND_TPL="backend.tf.tpl"
        export TF_VAR_app_name="tfmultienv"
        export AWS_REGION="eu-west-1"
        # Mock git to return empty branch (detached HEAD).
        export PATH="$WORK/mock-git:$PATH"
        bash "${SCRIPTS_DIR}/prepare-files-folders.sh"
    ) >/dev/null 2>&1 || rc=$?

    assert_not_equals "0" "$rc" \
        "empty branch (detached HEAD) must cause prepare-files-folders.sh to fail"
}

test_fingerprint_written_after_prepare() {
    setup_live_dir "$WORK/live"
    run_prepare "$WORK" "BRANCH_NAME=dev" >/dev/null 2>&1

    assert_file_exists "$WORK/.env.fingerprint.json" \
        "fingerprint file must be written after prepare"

    local fp
    fp=$(cat "$WORK/.env.fingerprint.json")
    assert_contains "resolved_branch=dev" "$fp" "fingerprint must record dev"
    assert_contains "backend_bucket=tfmultienv-state-dev" "$fp" \
        "fingerprint must record correct bucket"
}
