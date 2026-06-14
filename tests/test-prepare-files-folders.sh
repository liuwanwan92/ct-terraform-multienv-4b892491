#!/bin/bash
# Characterization tests for scripts/prepare-files-folders.sh.
# These pin down the CURRENT behaviour (we are NOT changing this script yet),
# including the behaviour that supplies the bug: it only cleans the directory
# for the current branch, so stale directories from other branches survive on a
# reused runner and become candidates for cross-environment bleed.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

# --- happy path: dir + rendered backend -------------------------------------
setup_sandbox; make_live
run_prepare BRANCH_NAME=dev TF_VAR_app_name=tfmultienv AWS_REGION=eu-west-1
assert_exit "prepare dev succeeds" 0 "$RC_CODE"
assert_dir  "  dev/ created" "$SANDBOX/dev"
assert_file "  dev/backend.tf rendered" "$SANDBOX/dev/backend.tf"
backend="$(cat "$SANDBOX/dev/backend.tf" 2>/dev/null)"
assert_contains "  bucket substituted"  "$backend" 'tfmultienv-state-dev'
assert_contains "  table substituted"   "$backend" 'tfmultienv-state-lock-dev'
assert_contains "  region substituted"  "$backend" 'eu-west-1'
assert_not_contains "  no APP_NAME left"    "$backend" 'APP_NAME'
assert_not_contains "  no ENVIRONMENT left" "$backend" 'ENVIRONMENT'
assert_not_contains "  no AWS_REGION left"  "$backend" 'AWS_REGION'
teardown_sandbox

# --- non-standard branch name slugs end to end ------------------------------
setup_sandbox; make_live
run_prepare BRANCH_NAME=feature/login TF_VAR_app_name=tfmultienv AWS_REGION=eu-west-1
assert_exit "prepare feature/login succeeds" 0 "$RC_CODE"
assert_dir  "  feature-login/ created" "$SANDBOX/feature-login"
assert_contains "  backend points at slugged env" \
    "$(cat "$SANDBOX/feature-login/backend.tf" 2>/dev/null)" 'tfmultienv-state-feature-login'
teardown_sandbox

# --- required inputs are enforced -------------------------------------------
setup_sandbox; make_live
run_prepare BRANCH_NAME=dev AWS_REGION=eu-west-1
assert_exit "missing TF_VAR_app_name fails" 1 "$RC_CODE"
assert_contains "  error names TF_VAR_app_name" "$RC_OUT" 'TF_VAR_app_name'
teardown_sandbox

setup_sandbox; make_live
run_prepare BRANCH_NAME=dev TF_VAR_app_name=tfmultienv
assert_exit "missing AWS_REGION fails" 1 "$RC_CODE"
assert_contains "  error names AWS_REGION" "$RC_OUT" 'AWS_REGION'
teardown_sandbox

# --- ROOT-CAUSE characterization: stale dirs from OTHER branches survive -----
# A previous pipeline left a prd/ directory. Running prepare for dev must NOT
# clean it up - this is the leftover that terraform.sh can later wander into.
setup_sandbox; make_live
write_backend prd prd   # simulate a leftover prd directory from an earlier run
run_prepare BRANCH_NAME=dev TF_VAR_app_name=tfmultienv AWS_REGION=eu-west-1
assert_exit "prepare dev succeeds with a stale prd/ present" 0 "$RC_CODE"
assert_dir  "  dev/ created" "$SANDBOX/dev"
assert_dir  "  stale prd/ STILL present (documents the bug supply)" "$SANDBOX/prd"
assert_contains "  stale prd/ still points at prd" \
    "$(cat "$SANDBOX/prd/backend.tf" 2>/dev/null)" 'tfmultienv-state-prd'
teardown_sandbox

# --- same-name dir IS rebuilt cleanly (rm -rf then recreate) -----------------
# If a dir with the CURRENT branch name is reused, prepare does overwrite it.
setup_sandbox; make_live
write_backend dev prd   # a dev/ dir wrongly pointing at prd
run_prepare BRANCH_NAME=dev TF_VAR_app_name=tfmultienv AWS_REGION=eu-west-1
assert_exit "prepare rebuilds an existing dev/ dir" 0 "$RC_CODE"
assert_contains "  dev/ now points at dev" \
    "$(cat "$SANDBOX/dev/backend.tf" 2>/dev/null)" 'tfmultienv-state-dev'
assert_not_contains "  dev/ no longer points at prd" \
    "$(cat "$SANDBOX/dev/backend.tf" 2>/dev/null)" 'tfmultienv-state-prd'
teardown_sandbox

finish
