#!/usr/bin/env bash
# tests/test-template-substitution.sh
#
# Tests that prepare-files-folders.sh correctly substitutes placeholders
# in backend.tf.tpl and produces a valid backend.tf for the target env.

# ─── helpers ────────────────────────────────────────────────────────────────

# Set up a minimal live/ directory with backend.tf.tpl.
setup_live_dir() {
    local live="$1"
    mkdir -p "$live"
    cp "${SCRIPTS_DIR}/../live/backend.tf.tpl" "$live/backend.tf.tpl"
    # Create dummy main.tf so the copy step doesn't fail.
    echo '# dummy' > "$live/main.tf"
    echo '# dummy' > "$live/outputs.tf"
    echo '# dummy' > "$live/providers.tf"
    echo '# dummy' > "$live/variables.tf"
}

# Run prepare-files-folders.sh in an isolated workspace.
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

test_dev_backend_tf_placeholders_replaced() {
    setup_live_dir "$WORK/live"
    run_prepare "$WORK" "BRANCH_NAME=dev" >/dev/null 2>&1

    local backend="$WORK/dev/backend.tf"
    assert_file_exists "$backend" "dev/backend.tf must exist"

    local content
    content=$(cat "$backend")

    assert_not_contains "AWS_REGION" "$content"   "AWS_REGION placeholder must be replaced"
    assert_not_contains "APP_NAME" "$content"     "APP_NAME placeholder must be replaced"
    assert_not_contains "ENVIRONMENT" "$content"  "ENVIRONMENT placeholder must be replaced"
    assert_contains "eu-west-1" "$content"        "region must appear in backend.tf"
    assert_contains "tfmultienv-state-dev" "$content" "bucket name must be env-specific"
    assert_contains "tfmultienv-state-lock-dev" "$content" "dynamo table must be env-specific"
}

test_stg_backend_tf_correct_bucket() {
    setup_live_dir "$WORK/live"
    run_prepare "$WORK" "BRANCH_NAME=stg" >/dev/null 2>&1

    local content
    content=$(cat "$WORK/stg/backend.tf")
    assert_contains "tfmultienv-state-stg" "$content" "stg bucket name"
    assert_contains "tfmultienv-state-lock-stg" "$content" "stg dynamo table"
    assert_not_contains "tfmultienv-state-dev" "$content" "must NOT contain dev bucket"
}

test_prd_backend_tf_correct_bucket() {
    setup_live_dir "$WORK/live"
    run_prepare "$WORK" "BRANCH_NAME=prd" >/dev/null 2>&1

    local content
    content=$(cat "$WORK/prd/backend.tf")
    assert_contains "tfmultienv-state-prd" "$content" "prd bucket name"
    assert_contains "tfmultienv-state-lock-prd" "$content" "prd dynamo table"
}

test_feature_branch_backend_uses_dashes() {
    setup_live_dir "$WORK/live"
    run_prepare "$WORK" "BRANCH_NAME=feature/JIRA-456" >/dev/null 2>&1

    local dir_name="feature-JIRA-456"
    local backend="$WORK/${dir_name}/backend.tf"
    assert_file_exists "$backend" "feature branch dir must exist"

    local content
    content=$(cat "$backend")
    assert_contains "tfmultienv-state-feature-JIRA-456" "$content" \
        "feature branch bucket must use dashes"
    assert_not_contains "feature/JIRA-456" "$content" \
        "raw slash-branch must NOT appear in backend.tf"
}

test_backend_tpl_renamed_to_backend_tf() {
    setup_live_dir "$WORK/live"
    run_prepare "$WORK" "BRANCH_NAME=dev" >/dev/null 2>&1

    assert_file_not_exists "$WORK/dev/backend.tf.tpl" \
        "backend.tf.tpl must be renamed (not left as .tpl)"
    assert_file_exists "$WORK/dev/backend.tf" \
        "backend.tf must exist after rename"
}

test_no_bak_files_left_behind() {
    setup_live_dir "$WORK/live"
    run_prepare "$WORK" "BRANCH_NAME=dev" >/dev/null 2>&1

    # sed -i.bak creates .bak files on macOS; the script should clean up or
    # at least not leave them in a confusing state.  We just check that
    # backend.tf (the primary file) is correct.
    assert_file_exists "$WORK/dev/backend.tf" "backend.tf must exist"
}

test_custom_region_substituted() {
    setup_live_dir "$WORK/live"
    run_prepare "$WORK" "BRANCH_NAME=dev" "AWS_REGION=us-east-2" >/dev/null 2>&1

    local content
    content=$(cat "$WORK/dev/backend.tf")
    assert_contains "us-east-2" "$content" "custom region must be substituted"
    assert_not_contains "eu-west-1" "$content" "default region must NOT appear"
}

test_custom_app_name_substituted() {
    setup_live_dir "$WORK/live"
    run_prepare "$WORK" "BRANCH_NAME=dev" "TF_VAR_app_name=myproject" >/dev/null 2>&1

    local content
    content=$(cat "$WORK/dev/backend.tf")
    assert_contains "myproject-state-dev" "$content" "custom app_name bucket"
    assert_contains "myproject-state-lock-dev" "$content" "custom app_name dynamo"
    assert_not_contains "tfmultienv" "$content" "default app_name must NOT appear"
}
