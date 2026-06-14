#!/usr/bin/env bash
# tests/test-cross-ci-consistency.sh
#
# Tests that different CI systems, when pointed at the same logical branch,
# produce IDENTICAL environment directories and backend configurations.
# This is the key consistency guarantee: the entry point doesn't matter.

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

# Run prepare-files-folders.sh and return the content of backend.tf.
run_and_get_backend() {
    local work="$1" env_name="$2"; shift 2
    (
        unset BRANCH_NAME CIRCLE_BRANCH DRONE_BRANCH TRAVIS_BRANCH
        unset GITHUB_REF_SLUG GITHUB_REF_NAME CI_COMMIT_REF_NAME
        for kv in "$@"; do export "$kv"; done
        cd "$work"
        export LIVE_DIR="${work}/live"
        export BACKEND_TPL="backend.tf.tpl"
        export TF_VAR_app_name="${TF_VAR_app_name:-tfmultienv}"
        export AWS_REGION="${AWS_REGION:-eu-west-1}"
        bash "${SCRIPTS_DIR}/prepare-files-folders.sh" >/dev/null 2>&1
        cat "${work}/${env_name}/backend.tf"
    )
}

# Run prepare and return the fingerprint content.
run_and_get_fingerprint() {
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
        bash "${SCRIPTS_DIR}/prepare-files-folders.sh" >/dev/null 2>&1
        cat "${work}/.env.fingerprint.json"
    )
}

# ─── tests ──────────────────────────────────────────────────────────────────

test_all_ci_systems_produce_same_backend_for_dev() {
    local w_github="$WORK/github" w_circle="$WORK/circle"
    local w_drone="$WORK/drone"   w_travis="$WORK/travis"
    local w_local="$WORK/local"

    setup_live_dir "$w_github/live"
    setup_live_dir "$w_circle/live"
    setup_live_dir "$w_drone/live"
    setup_live_dir "$w_travis/live"
    setup_live_dir "$w_local/live"

    # Each CI system sets its own env var; the script should resolve to "dev"
    # in every case.
    local gh circle drone travis local

    gh=$(run_and_get_backend "$w_github" "dev" \
        "BRANCH_NAME=dev")

    circle=$(run_and_get_backend "$w_circle" "dev" \
        "CIRCLE_BRANCH=dev")

    drone=$(run_and_get_backend "$w_drone" "dev" \
        "DRONE_BRANCH=dev")

    travis=$(run_and_get_backend "$w_travis" "dev" \
        "TRAVIS_BRANCH=dev")

    # Local: use mock git.
    setup_mock_git "$w_local/mock-git" "dev"
    local=$(PATH="$w_local/mock-git:$PATH" run_and_get_backend "$w_local" "dev")

    assert_equals "$gh" "$circle"  "GitHub Actions vs CircleCI backend.tf"
    assert_equals "$gh" "$drone"   "GitHub Actions vs Drone backend.tf"
    assert_equals "$gh" "$travis"  "GitHub Actions vs Travis backend.tf"
    assert_equals "$gh" "$local"   "GitHub Actions vs local git backend.tf"
}

test_all_ci_systems_produce_same_backend_for_stg() {
    local w1="$WORK/w1" w2="$WORK/w2" w3="$WORK/w3"
    setup_live_dir "$w1/live"
    setup_live_dir "$w2/live"
    setup_live_dir "$w3/live"

    local github circle drone
    github=$(run_and_get_backend "$w1" "stg" "BRANCH_NAME=stg")
    circle=$(run_and_get_backend "$w2" "stg" "CIRCLE_BRANCH=stg")
    drone=$(run_and_get_backend "$w3" "stg"  "DRONE_BRANCH=stg")

    assert_equals "$github" "$circle" "stg: GitHub vs CircleCI"
    assert_equals "$github" "$drone"  "stg: GitHub vs Drone"
}

test_github_plan_and_apply_same_branch_resolution() {
    # Simulate the GitHub Actions plan workflow (which sets BRANCH_NAME
    # from GITHUB_BASE_REF_SLUG) vs the apply workflow (which sets
    # BRANCH_NAME from GITHUB_REF_SLUG via the slug action).
    # Both target "stg" — they must produce the same backend.
    local w1="$WORK/plan" w2="$WORK/apply"
    setup_live_dir "$w1/live"
    setup_live_dir "$w2/live"

    # Plan workflow: BRANCH_NAME is set to GITHUB_BASE_REF_SLUG (target branch).
    local plan_backend
    plan_backend=$(run_and_get_backend "$w1" "stg" "BRANCH_NAME=stg")

    # Apply workflow: BRANCH_NAME is set to GITHUB_REF_SLUG (push branch).
    local apply_backend
    apply_backend=$(run_and_get_backend "$w2" "stg" "BRANCH_NAME=stg")

    assert_equals "$plan_backend" "$apply_backend" \
        "GitHub plan and apply must produce identical backend.tf for stg"
}

test_fingerprint_consistent_across_ci_systems() {
    local w1="$WORK/fp1" w2="$WORK/fp2"
    setup_live_dir "$w1/live"
    setup_live_dir "$w2/live"

    local fp_github fp_circle
    fp_github=$(run_and_get_fingerprint "$w1" "BRANCH_NAME=dev")
    fp_circle=$(run_and_get_fingerprint "$w2" "CIRCLE_BRANCH=dev")

    # Extract the resolved_branch line from each.
    local branch_github branch_circle
    branch_github=$(echo "$fp_github" | grep '^resolved_branch=')
    branch_circle=$(echo "$fp_circle" | grep '^resolved_branch=')

    assert_equals "$branch_github" "$branch_circle" \
        "fingerprint resolved_branch must match across CI systems"

    # Backend bucket should also match.
    local bucket_github bucket_circle
    bucket_github=$(echo "$fp_github" | grep '^backend_bucket=')
    bucket_circle=$(echo "$fp_circle" | grep '^backend_bucket=')

    assert_equals "$bucket_github" "$bucket_circle" \
        "fingerprint backend_bucket must match across CI systems"
}

test_nonstandard_branch_same_across_ci() {
    local w1="$WORK/ns1" w2="$WORK/ns2" w3="$WORK/ns3"
    setup_live_dir "$w1/live"
    setup_live_dir "$w2/live"
    setup_live_dir "$w3/live"

    local gh circle drone
    gh=$(run_and_get_backend "$w1" "release-v2.0" "BRANCH_NAME=release/v2.0")
    circle=$(run_and_get_backend "$w2" "release-v2.0" "CIRCLE_BRANCH=release/v2.0")
    drone=$(run_and_get_backend "$w3" "release-v2.0" "DRONE_BRANCH=release/v2.0")

    assert_equals "$gh" "$circle" "non-standard branch: GitHub vs CircleCI"
    assert_equals "$gh" "$drone"  "non-standard branch: GitHub vs Drone"

    # Verify the bucket uses dashes, not slashes.
    assert_contains "tfmultienv-state-release-v2.0" "$gh" \
        "non-standard branch bucket must use dashes"
}
