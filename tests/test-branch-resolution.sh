#!/usr/bin/env bash
# tests/test-branch-resolution.sh
#
# Tests that resolve_branch_name() returns the correct value for every
# supported CI system, for local git repos, for non-standard branch names,
# and that it fails loudly when no source provides a name.

# ─── helpers ────────────────────────────────────────────────────────────────

# Set up a fake git repo with a known current branch.
setup_git_repo() {
    local dir="$1" branch="$2"
    mkdir -p "$dir"
    ( cd "$dir" && git init -q && git checkout -qb "$branch" 2>/dev/null )
}

# Create a mock `git` binary that returns a fixed string for
# `branch --show-current` and fails for everything else.
setup_mock_git() {
    local mock_dir="$1" branch="$2"
    mkdir -p "$mock_dir"
    cat > "${mock_dir}/git" <<MOCK
#!/bin/bash
if [[ "\$*" == *"branch --show-current"* || "\$*" == *"branch"*"--show-current"* ]]; then
    echo "${branch}"
    exit 0
fi
# Forward to real git for init/checkout (used in setup)
exec "$(command -v git)" "\$@"
MOCK
    chmod +x "${mock_dir}/git"
}

# Create a mock git that returns empty for branch --show-current (detached HEAD).
setup_mock_git_detached() {
    local mock_dir="$1"
    mkdir -p "$mock_dir"
    cat > "${mock_dir}/git" <<'MOCK'
#!/bin/bash
if [[ "$*" == *"branch --show-current"* || "$*" == *"branch"*"--show-current"* ]]; then
    echo ""
    exit 0
fi
exec "$(command -v git)" "$@"
MOCK
    chmod +x "${mock_dir}/git"
}

# Run resolve_branch_name in a subshell with a clean CI-env.
# Usage: run_resolve <work_dir> [VAR=VAL ...]
run_resolve() {
    local work_dir="$1"; shift
    (
        # Scrub every CI variable that resolve_branch_name looks at.
        unset BRANCH_NAME CIRCLE_BRANCH DRONE_BRANCH TRAVIS_BRANCH
        unset GITHUB_REF_SLUG GITHUB_REF_NAME CI_COMMIT_REF_NAME
        # Apply caller-supplied overrides.
        for kv in "$@"; do export "$kv"; done
        cd "$work_dir"
        source "${SCRIPTS_DIR}/lib.sh"
        resolve_branch_name
    )
}

# ─── tests ──────────────────────────────────────────────────────────────────

test_explicit_branch_name_env() {
    setup_mock_git "$WORK/mock-git" "should-not-be-used"
    local result
    result=$(PATH="$WORK/mock-git:$PATH" run_resolve "$WORK" "BRANCH_NAME=dev")
    assert_equals "dev" "$result" "explicit BRANCH_NAME=dev"
}

test_circleci_branch() {
    setup_mock_git "$WORK/mock-git" "should-not-be-used"
    local result
    result=$(PATH="$WORK/mock-git:$PATH" run_resolve "$WORK" "CIRCLE_BRANCH=stg")
    assert_equals "stg" "$result" "CircleCI CIRCLE_BRANCH=stg"
}

test_drone_branch() {
    setup_mock_git "$WORK/mock-git" "should-not-be-used"
    local result
    result=$(PATH="$WORK/mock-git:$PATH" run_resolve "$WORK" "DRONE_BRANCH=prd")
    assert_equals "prd" "$result" "Drone DRONE_BRANCH=prd"
}

test_travis_branch() {
    setup_mock_git "$WORK/mock-git" "should-not-be-used"
    local result
    result=$(PATH="$WORK/mock-git:$PATH" run_resolve "$WORK" "TRAVIS_BRANCH=dev")
    assert_equals "dev" "$result" "Travis TRAVIS_BRANCH=dev"
}

test_github_ref_slug() {
    setup_mock_git "$WORK/mock-git" "should-not-be-used"
    local result
    result=$(PATH="$WORK/mock-git:$PATH" run_resolve "$WORK" "GITHUB_REF_SLUG=stg")
    assert_equals "stg" "$result" "GitHub Actions GITHUB_REF_SLUG=stg"
}

test_github_ref_name() {
    setup_mock_git "$WORK/mock-git" "should-not-be-used"
    local result
    result=$(PATH="$WORK/mock-git:$PATH" run_resolve "$WORK" "GITHUB_REF_NAME=prd")
    assert_equals "prd" "$result" "GitHub Actions GITHUB_REF_NAME=prd"
}

test_gitlab_branch() {
    setup_mock_git "$WORK/mock-git" "should-not-be-used"
    local result
    result=$(PATH="$WORK/mock-git:$PATH" run_resolve "$WORK" "CI_COMMIT_REF_NAME=dev")
    assert_equals "dev" "$result" "GitLab CI_COMMIT_REF_NAME=dev"
}

test_git_fallback() {
    local repo="$WORK/git-repo"
    setup_git_repo "$repo" "my-local-branch"
    local result
    result=$(run_resolve "$repo")
    assert_equals "my-local-branch" "$result" "git branch --show-current fallback"
}

test_feature_branch_slash_replaced() {
    setup_mock_git "$WORK/mock-git" "feature/JIRA-123"
    local result
    result=$(PATH="$WORK/mock-git:$PATH" run_resolve "$WORK")
    assert_equals "feature-JIRA-123" "$result" "slashes replaced with dashes"
}

test_feature_branch_via_env() {
    setup_mock_git "$WORK/mock-git" "should-not-be-used"
    local result
    result=$(PATH="$WORK/mock-git:$PATH" run_resolve "$WORK" "BRANCH_NAME=hotfix/urgent-fix")
    assert_equals "hotfix-urgent-fix" "$result" "env var slash replaced with dash"
}

test_detached_head_no_env_fails() {
    setup_mock_git_detached "$WORK/mock-git"
    local rc=0
    PATH="$WORK/mock-git:$PATH" run_resolve "$WORK" >/dev/null 2>&1 || rc=$?
    assert_not_equals "0" "$rc" "detached HEAD without env vars must fail"
}

test_empty_branch_name_env_fails() {
    setup_mock_git_detached "$WORK/mock-git"
    local rc=0
    PATH="$WORK/mock-git:$PATH" run_resolve "$WORK" "BRANCH_NAME=" >/dev/null 2>&1 || rc=$?
    assert_not_equals "0" "$rc" "empty BRANCH_NAME must fall through and fail"
}

test_priority_branch_name_over_ci_vars() {
    setup_mock_git "$WORK/mock-git" "git-branch"
    local result
    result=$(PATH="$WORK/mock-git:$PATH" run_resolve "$WORK" \
        "BRANCH_NAME=explicit" \
        "CIRCLE_BRANCH=circle" \
        "DRONE_BRANCH=drone" \
        "TRAVIS_BRANCH=travis")
    assert_equals "explicit" "$result" "BRANCH_NAME takes priority over CI vars"
}

test_priority_circle_over_drone() {
    setup_mock_git "$WORK/mock-git" "git-branch"
    local result
    result=$(PATH="$WORK/mock-git:$PATH" run_resolve "$WORK" \
        "CIRCLE_BRANCH=circle" \
        "DRONE_BRANCH=drone")
    assert_equals "circle" "$result" "CIRCLE_BRANCH takes priority over DRONE_BRANCH"
}
