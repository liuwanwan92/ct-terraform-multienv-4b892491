#!/bin/bash
# End-to-end proof that the guard is a real chokepoint inside terraform.sh:
# terraform must NOT run init/apply when the backend on disk belongs to another
# environment. This is what stops "apply succeeded, into the wrong environment".
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

APP=tfmultienv
REG=eu-west-1

assert_nonzero() { # desc code
    if [[ "$2" -ne 0 ]]; then _ok "$1 (exit $2)"; else _not_ok "$1" "expected non-zero exit"; fi
}

# === HAPPY PATH: correct dir -> terraform actually runs =====================
setup_sandbox; make_live
run_prepare   BRANCH_NAME=dev TF_VAR_app_name=$APP AWS_REGION=$REG
run_terraform BRANCH_NAME=dev TF_VAR_app_name=$APP TF_VAR_region=$REG AWS_REGION=$REG \
              STUB_TF_LOG="$SANDBOX/tf.log"
assert_exit     "terraform.sh succeeds on a correct dir" 0 "$RC_CODE"
assert_contains "  terraform init was invoked" "$(cat "$SANDBOX/tf.log" 2>/dev/null)" 'init'
teardown_sandbox

# === GUARDED: bled dir -> terraform.sh aborts BEFORE touching terraform =====
setup_sandbox; make_live
write_backend dev prd                                   # dev dir, prd backend
run_terraform BRANCH_NAME=dev TF_VAR_app_name=$APP TF_VAR_region=$REG AWS_REGION=$REG \
              STUB_TF_LOG="$SANDBOX/tf.log"
assert_nonzero  "terraform.sh aborts on cross-environment backend" "$RC_CODE"
assert_contains "  diagnostic explains why" "$RC_OUT" 'backend-mismatch(bucket)'
assert_not_contains "  terraform was NEVER invoked" "$(cat "$SANDBOX/tf.log" 2>/dev/null)" 'init'
teardown_sandbox

finish
