#!/bin/bash
# Unit tests for scripts/resolve-env.sh - the single source of truth that makes
# every CI entry resolve the SAME environment from its own native branch var.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

# Pull `key=value` from resolve-env's stdout.
field() { echo "$1" | grep -E "^$2=" | head -n1 | cut -d= -f2-; }

setup_sandbox

# --- slug rule (/ -> -), end to end -----------------------------------------
run_resolve BRANCH_NAME=feature/login TF_VAR_app_name=app AWS_REGION=eu-west-1
assert_exit "feature/login resolves" 0 "$RC_CODE"
assert_eq "  environment slugged"  "feature-login"                "$(field "$RC_OUT" environment)"
assert_eq "  work_dir == env"      "feature-login"                "$(field "$RC_OUT" work_dir)"
assert_eq "  bucket name"          "app-state-feature-login"      "$(field "$RC_OUT" state_bucket)"
assert_eq "  lock table name"      "app-state-lock-feature-login" "$(field "$RC_OUT" lock_table)"
assert_eq "  branch source"        "BRANCH_NAME"                  "$(field "$RC_OUT" branch_source)"

# --- precedence: explicit BRANCH_NAME beats every CI var --------------------
run_resolve BRANCH_NAME=dev DRONE_BRANCH=prd CIRCLE_BRANCH=qa TF_VAR_app_name=app AWS_REGION=eu-west-1
assert_eq "BRANCH_NAME wins over DRONE/CIRCLE" "dev" "$(field "$RC_OUT" environment)"
assert_eq "  source is BRANCH_NAME"            "BRANCH_NAME" "$(field "$RC_OUT" branch_source)"

# --- each CI's native variable resolves on its own --------------------------
run_resolve DRONE_BRANCH=stg TF_VAR_app_name=app AWS_REGION=eu-west-1
assert_eq "DRONE_BRANCH used when BRANCH_NAME unset" "stg" "$(field "$RC_OUT" environment)"
assert_eq "  source DRONE_BRANCH" "DRONE_BRANCH" "$(field "$RC_OUT" branch_source)"

run_resolve CIRCLE_BRANCH=circleci TF_VAR_app_name=app AWS_REGION=eu-west-1
assert_eq "CIRCLE_BRANCH used" "circleci" "$(field "$RC_OUT" environment)"

run_resolve TRAVIS_BRANCH=prd TF_VAR_app_name=app AWS_REGION=eu-west-1
assert_eq "TRAVIS_BRANCH used" "prd" "$(field "$RC_OUT" environment)"
assert_eq "  source TRAVIS_BRANCH" "TRAVIS_BRANCH" "$(field "$RC_OUT" branch_source)"

# --- GitHub: PR base ref must win over the head ref (plan targets base) ------
run_resolve GITHUB_BASE_REF=stg GITHUB_REF=refs/heads/feature-x TF_VAR_app_name=app AWS_REGION=eu-west-1
assert_eq "GITHUB_BASE_REF beats GITHUB_REF" "stg" "$(field "$RC_OUT" environment)"
assert_eq "  source GITHUB_BASE_REF" "GITHUB_BASE_REF" "$(field "$RC_OUT" branch_source)"

run_resolve GITHUB_REF=refs/heads/dev TF_VAR_app_name=app AWS_REGION=eu-west-1
assert_eq "GITHUB_REF strips refs/heads/" "dev" "$(field "$RC_OUT" environment)"

# --- region fallback chain --------------------------------------------------
run_resolve BRANCH_NAME=dev TF_VAR_app_name=app TF_VAR_region=us-east-1
assert_eq "region falls back to TF_VAR_region" "us-east-1" "$(field "$RC_OUT" region)"

# --- git fallback (real checked-out branch) ---------------------------------
run_resolve STUB_GIT_BRANCH=dev TF_VAR_app_name=app AWS_REGION=eu-west-1
assert_exit "git fallback resolves when branch is checked out" 0 "$RC_CODE"
assert_eq "  environment from git" "dev" "$(field "$RC_OUT" environment)"
assert_eq "  source git-symbolic-ref" "git-symbolic-ref" "$(field "$RC_OUT" branch_source)"

# --- detached HEAD / nothing set => fail closed, do NOT guess ----------------
run_resolve TF_VAR_app_name=app AWS_REGION=eu-west-1
assert_exit "unresolvable environment exits 3" 3 "$RC_CODE"
assert_eq "  source unresolved" "unresolved" "$(field "$RC_OUT" branch_source)"

teardown_sandbox
finish
