#!/bin/bash
# Reproduction + verification tests for scripts/diagnose-env.sh.
#
# This is the closed loop: given the directory terraform is about to use, does
# its backend.tf actually belong to the environment this run resolved? Each test
# reproduces one of the reported failure modes and asserts the guard catches it
# (or, for the happy paths, that it stays out of the way).
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

APP=tfmultienv
REG=eu-west-1

# === HAPPY PATH: correctly prepared directory passes ========================
setup_sandbox; make_live
run_prepare   BRANCH_NAME=dev TF_VAR_app_name=$APP AWS_REGION=$REG
run_diagnose  BRANCH_NAME=dev TF_VAR_app_name=$APP AWS_REGION=$REG
assert_exit     "correct dev/ passes the guard" 0 "$RC_CODE"
assert_contains "  verdict OK"        "$RC_OUT" 'OK (on-disk backend matches'
assert_contains "  shows resolved env" "$RC_OUT" 'resolved.environment'
assert_contains "  shows the bucket"  "$RC_OUT" 'tfmultienv-state-dev'
teardown_sandbox

# === THE BLEED: a dev/ directory whose backend points at prd ================
# This is the dangerous silent case - "apply succeeds" but writes prd state.
setup_sandbox; make_live
write_backend dev prd                                  # dev dir, prd backend
run_diagnose  BRANCH_NAME=dev TF_VAR_app_name=$APP AWS_REGION=$REG
assert_exit     "cross-environment backend is caught" 1 "$RC_CODE"
assert_contains "  flags backend-mismatch"  "$RC_OUT" 'backend-mismatch(bucket)'
assert_contains "  names the WRONG bucket"  "$RC_OUT" 'tfmultienv-state-prd'
assert_contains "  names the RIGHT bucket"  "$RC_OUT" 'tfmultienv-state-dev'
assert_contains "  warns about wrong env"   "$RC_OUT" 'WRONG environment'
teardown_sandbox

# === BRANCH DRIFT: dir built for one branch, run resolves another ===========
# prepare ran for prd (left prd/), but this step resolves dev. dev/ is absent.
setup_sandbox; make_live
run_prepare   BRANCH_NAME=prd TF_VAR_app_name=$APP AWS_REGION=$REG   # only prd/ exists
run_diagnose  BRANCH_NAME=dev TF_VAR_app_name=$APP AWS_REGION=$REG   # now resolving dev
assert_exit     "branch drift -> missing dir is caught" 1 "$RC_CODE"
assert_contains "  flags missing-work-dir" "$RC_OUT" 'missing-work-dir'
teardown_sandbox

# === PARTIAL / FAILED RENDER: placeholders still in backend.tf ==============
setup_sandbox; make_live
mkdir -p "$SANDBOX/dev"
cp "$SANDBOX/live/backend.tf.tpl" "$SANDBOX/dev/backend.tf"   # never substituted
run_diagnose  BRANCH_NAME=dev TF_VAR_app_name=$APP AWS_REGION=$REG
assert_exit     "un-rendered backend is caught" 1 "$RC_CODE"
assert_contains "  flags placeholder" "$RC_OUT" 'unsubstituted-placeholder'
teardown_sandbox

# === MISSING backend.tf inside an existing dir ==============================
setup_sandbox; make_live
mkdir -p "$SANDBOX/feature-x"
run_diagnose  BRANCH_NAME=feature-x TF_VAR_app_name=$APP AWS_REGION=$REG
assert_exit     "missing backend.tf is caught" 1 "$RC_CODE"
assert_contains "  flags missing-backend-file" "$RC_OUT" 'missing-backend-file'
teardown_sandbox

# === UNRESOLVABLE ENVIRONMENT (detached HEAD, no CI var) ====================
setup_sandbox; make_live
run_diagnose  TF_VAR_app_name=$APP AWS_REGION=$REG          # no branch, git detached
assert_exit     "unresolved environment exits 3" 3 "$RC_CODE"
assert_contains "  flags unresolved-environment" "$RC_OUT" 'unresolved-environment'
teardown_sandbox

# === NON-STANDARD BRANCH NAME, correctly prepared, passes ===================
setup_sandbox; make_live
run_prepare   BRANCH_NAME=feature/login TF_VAR_app_name=$APP AWS_REGION=$REG
run_diagnose  BRANCH_NAME=feature/login TF_VAR_app_name=$APP AWS_REGION=$REG
assert_exit     "non-standard branch passes when consistent" 0 "$RC_CODE"
assert_contains "  resolves slugged env" "$RC_OUT" 'tfmultienv-state-feature-login'
teardown_sandbox

# === REGION MISMATCH in the backend ========================================
setup_sandbox; make_live
write_backend dev dev us-east-1                              # right env, wrong region
run_diagnose  BRANCH_NAME=dev TF_VAR_app_name=$APP AWS_REGION=$REG
assert_exit     "region mismatch is caught" 1 "$RC_CODE"
assert_contains "  flags backend-mismatch(region)" "$RC_OUT" 'backend-mismatch(region)'
teardown_sandbox

finish
