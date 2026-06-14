#!/bin/bash
# resolve-env.sh - Single source of truth for "which environment is this run?"
#
# Every CI entry (GitHub Actions, Drone, CircleCI, Travis) names the branch in a
# different variable, and the legacy scripts each re-derive it independently with
# only a `BRANCH_NAME` -> `git branch --show-current` fallback. That fallback is
# empty on a detached-HEAD CI checkout, so different steps/entries can silently
# disagree about the environment. This resolver normalises all of those inputs to
# ONE answer, using the SAME slug rule as the existing scripts (`/` -> `-`), so
# the diagnostic verdict is identical no matter which entry invokes it.
#
# Usage:
#   source scripts/resolve-env.sh && resolve_env   # sets RE_* variables
#   scripts/resolve-env.sh                          # prints key=value to stdout
#
# Resolved variables (RE_ prefix when sourced):
#   RE_BRANCH         raw branch as it was provided (before slugging)
#   RE_BRANCH_SOURCE  which input variable the branch came from
#   RE_ENVIRONMENT    slugged environment name (`/` -> `-`)
#   RE_APP_NAME       application name (TF_VAR_app_name)
#   RE_REGION         AWS region (AWS_REGION | TF_VAR_region | AWS_DEFAULT_REGION)
#   RE_WORK_DIR       directory terraform runs in (== environment, cwd-relative)
#   RE_STATE_BUCKET   expected S3 state bucket  (APP-state-ENV)
#   RE_LOCK_TABLE     expected DynamoDB lock table (APP-state-lock-ENV)

# Resolve the branch from the first input that is set, recording its origin.
# Mirrors how each CI entry surfaces the branch; BRANCH_NAME (an explicit
# override, e.g. the PR base ref in terraform-plan) always wins.
_resolve_env__branch() {
    if [[ -n "${BRANCH_NAME:-}" ]]; then
        RE_BRANCH="${BRANCH_NAME}"; RE_BRANCH_SOURCE="BRANCH_NAME"; return 0
    fi
    if [[ -n "${DRONE_BRANCH:-}" ]]; then
        RE_BRANCH="${DRONE_BRANCH}"; RE_BRANCH_SOURCE="DRONE_BRANCH"; return 0
    fi
    if [[ -n "${CIRCLE_BRANCH:-}" ]]; then
        RE_BRANCH="${CIRCLE_BRANCH}"; RE_BRANCH_SOURCE="CIRCLE_BRANCH"; return 0
    fi
    if [[ -n "${TRAVIS_BRANCH:-}" ]]; then
        RE_BRANCH="${TRAVIS_BRANCH}"; RE_BRANCH_SOURCE="TRAVIS_BRANCH"; return 0
    fi
    # On a GitHub pull_request, GITHUB_BASE_REF is the target environment we are
    # planning/applying against - it must win over the head ref (GITHUB_REF).
    if [[ -n "${GITHUB_BASE_REF:-}" ]]; then
        RE_BRANCH="${GITHUB_BASE_REF}"; RE_BRANCH_SOURCE="GITHUB_BASE_REF"; return 0
    fi
    if [[ -n "${GITHUB_REF_SLUG:-}" ]]; then
        RE_BRANCH="${GITHUB_REF_SLUG}"; RE_BRANCH_SOURCE="GITHUB_REF_SLUG"; return 0
    fi
    if [[ -n "${GITHUB_REF:-}" ]]; then
        RE_BRANCH="${GITHUB_REF#refs/heads/}"; RE_BRANCH_SOURCE="GITHUB_REF"; return 0
    fi
    # Last resort: a real checked-out branch. Deliberately NOT `git branch
    # --show-current` / `rev-parse --abbrev-ref` because those return empty or
    # the literal "HEAD" on a detached checkout - guessing the environment there
    # is exactly how state bleeds across environments. Empty => caller fails closed.
    local git_branch=""
    git_branch=$(git symbolic-ref --short -q HEAD 2>/dev/null || true)
    if [[ -n "$git_branch" ]]; then
        RE_BRANCH="$git_branch"; RE_BRANCH_SOURCE="git-symbolic-ref"; return 0
    fi
    RE_BRANCH=""; RE_BRANCH_SOURCE="unresolved"; return 1
}

# Populate RE_* from the environment. Returns non-zero only when the branch
# (and therefore the environment) cannot be determined at all.
resolve_env() {
    RE_BRANCH="" RE_BRANCH_SOURCE="" RE_ENVIRONMENT=""
    RE_APP_NAME="${TF_VAR_app_name:-}"
    RE_REGION="${AWS_REGION:-${TF_VAR_region:-${AWS_DEFAULT_REGION:-}}}"
    RE_WORK_DIR="" RE_STATE_BUCKET="" RE_LOCK_TABLE=""

    local resolved=0
    _resolve_env__branch || resolved=1

    # Slug rule kept identical to prepare-files-folders.sh / terraform.sh.
    RE_ENVIRONMENT="${RE_BRANCH//\//-}"
    RE_WORK_DIR="${RE_ENVIRONMENT}"

    # Backend names mirror live/backend.tf.tpl exactly:
    #   bucket         = "APP_NAME-state-ENVIRONMENT"
    #   dynamodb_table = "APP_NAME-state-lock-ENVIRONMENT"
    if [[ -n "$RE_APP_NAME" && -n "$RE_ENVIRONMENT" ]]; then
        RE_STATE_BUCKET="${RE_APP_NAME}-state-${RE_ENVIRONMENT}"
        RE_LOCK_TABLE="${RE_APP_NAME}-state-lock-${RE_ENVIRONMENT}"
    fi

    return "$resolved"
}

# When executed directly, print the resolved tuple as key=value lines.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    set -uo pipefail
    if resolve_env; then
        :
    else
        echo "[ERROR] resolve-env: could not determine the branch/environment from" >&2
        echo "        BRANCH_NAME / DRONE_BRANCH / CIRCLE_BRANCH / TRAVIS_BRANCH /" >&2
        echo "        GITHUB_BASE_REF / GITHUB_REF / git. Refusing to guess." >&2
    fi
    echo "branch=${RE_BRANCH}"
    echo "branch_source=${RE_BRANCH_SOURCE}"
    echo "environment=${RE_ENVIRONMENT}"
    echo "app_name=${RE_APP_NAME}"
    echo "region=${RE_REGION}"
    echo "work_dir=${RE_WORK_DIR}"
    echo "state_bucket=${RE_STATE_BUCKET}"
    echo "lock_table=${RE_LOCK_TABLE}"
    [[ "$RE_BRANCH_SOURCE" == "unresolved" ]] && exit 3
    exit 0
fi
