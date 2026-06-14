#!/bin/bash
# Cross-entry consistency: the SAME logical branch fed through each CI's native
# variable must produce the SAME verdict. This is the property the user needs -
# "different entry points must reach the same conclusion" - and the reason the
# resolver understands every CI's branch variable instead of just BRANCH_NAME.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

APP=tfmultienv
REG=eu-west-1

# How each entry surfaces the branch "dev":
ENTRIES=(
  "BRANCH_NAME=dev"            # Travis (explicit) / GH plan override
  "DRONE_BRANCH=dev"           # Drone
  "CIRCLE_BRANCH=dev"          # CircleCI
  "TRAVIS_BRANCH=dev"          # Travis (native)
  "GITHUB_REF=refs/heads/dev"  # GitHub Actions push
)

env_field() { echo "$1" | grep -F 'resolved.environment' | awk '{print $NF}'; }

# === All entries agree on a CORRECTLY prepared dev/ (verdict OK) ============
setup_sandbox; make_live
run_prepare BRANCH_NAME=dev TF_VAR_app_name=$APP AWS_REGION=$REG

first_env=""
for entry in "${ENTRIES[@]}"; do
    run_diagnose "$entry" TF_VAR_app_name=$APP AWS_REGION=$REG
    assert_exit     "OK verdict via [$entry]" 0 "$RC_CODE"
    assert_contains "  [$entry] resolves env dev" "$RC_OUT" 'tfmultienv-state-dev'
    e="$(env_field "$RC_OUT")"
    [[ -z "$first_env" ]] && first_env="$e"
    assert_eq "  [$entry] same environment as first entry" "$first_env" "$e"
done
assert_eq "consistency anchor resolved to dev" "dev" "$first_env"
teardown_sandbox

# === All entries agree on a BLED dev/ (verdict FAILED, identically) =========
setup_sandbox; make_live
write_backend dev prd     # dev directory secretly pointing at prd
for entry in "${ENTRIES[@]}"; do
    run_diagnose "$entry" TF_VAR_app_name=$APP AWS_REGION=$REG
    assert_exit     "FAIL verdict via [$entry]" 1 "$RC_CODE"
    assert_contains "  [$entry] flags backend-mismatch" "$RC_OUT" 'backend-mismatch(bucket)'
done
teardown_sandbox

finish
