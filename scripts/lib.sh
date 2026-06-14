#!/bin/bash
# lib.sh — Shared functions for environment resolution, validation, and diagnostics.
# Source this file from other scripts:
#   SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
#   # shellcheck source=lib.sh
#   source "${SCRIPT_DIR}/lib.sh"

# ─────────────────────────────────────────────────────────────────────────────
# resolve_branch_name
#
# Resolves the current branch/environment name using a deterministic fallback
# chain that covers every CI system this project supports.  Slashes in the
# branch name (e.g. feature/JIRA-123) are replaced with dashes so the result
# is safe to use as a directory name and S3 bucket suffix.
#
# Fallback order:
#   1. BRANCH_NAME           — generic / explicitly set by CI workflow
#   2. CIRCLE_BRANCH         — CircleCI
#   3. DRONE_BRANCH          — Drone CI
#   4. TRAVIS_BRANCH         — Travis CI
#   5. GITHUB_REF_SLUG       — GitHub Actions (via rlespinasse/github-slug-action)
#   6. GITHUB_REF_NAME       — GitHub Actions (native, push events)
#   7. CI_COMMIT_REF_NAME    — GitLab CI
#   8. git branch --show-current — local development / fallback
#
# Returns the resolved (sanitised) name on stdout.
# Returns exit-code 1 and prints an error message to stderr when no name can
# be determined (e.g. detached HEAD in CI without any env var set).
# ─────────────────────────────────────────────────────────────────────────────
resolve_branch_name() {
    local _name=""

    if [[ -n "${BRANCH_NAME:-}" ]]; then
        _name="$BRANCH_NAME"
    elif [[ -n "${CIRCLE_BRANCH:-}" ]]; then
        _name="$CIRCLE_BRANCH"
    elif [[ -n "${DRONE_BRANCH:-}" ]]; then
        _name="$DRONE_BRANCH"
    elif [[ -n "${TRAVIS_BRANCH:-}" ]]; then
        _name="$TRAVIS_BRANCH"
    elif [[ -n "${GITHUB_REF_SLUG:-}" ]]; then
        _name="$GITHUB_REF_SLUG"
    elif [[ -n "${GITHUB_REF_NAME:-}" ]]; then
        _name="$GITHUB_REF_NAME"
    elif [[ -n "${CI_COMMIT_REF_NAME:-}" ]]; then
        _name="$CI_COMMIT_REF_NAME"
    else
        _name="$(git branch --show-current 2>/dev/null || true)"
    fi

    # Sanitise: replace / with -
    _name="${_name//\//-}"

    if [[ -z "$_name" ]]; then
        echo "[ERROR] Could not resolve branch name from any source." >&2
        echo "[ERROR] Checked: BRANCH_NAME, CIRCLE_BRANCH, DRONE_BRANCH," >&2
        echo "        TRAVIS_BRANCH, GITHUB_REF_SLUG, GITHUB_REF_NAME," >&2
        echo "        CI_COMMIT_REF_NAME, git branch --show-current" >&2
        echo "[ERROR] Set BRANCH_NAME explicitly to fix this." >&2
        return 1
    fi

    echo "$_name"
}

# ─────────────────────────────────────────────────────────────────────────────
# validate_branch_name <name>
#
# Rejects empty or whitespace-only branch names with a clear error.
# ─────────────────────────────────────────────────────────────────────────────
validate_branch_name() {
    local name="$1"
    if [[ -z "${name// /}" ]]; then
        echo "[ERROR] Resolved branch name is empty or whitespace-only: '${name}'" >&2
        echo "[ERROR] This would cause state-backend cross-contamination." >&2
        return 1
    fi
}

# ─────────────────────────────────────────────────────────────────────────────
# write_env_fingerprint <file_path> <branch> <app_name> <region> <live_dir> <backend_tpl>
#
# Writes a machine-readable diagnostic file that records exactly which
# environment was resolved, which backend resources will be targeted, and
# which inputs produced those values.  The file is plain text (not JSON) to
# avoid a jq dependency; the format is one KEY=VALUE per line.
#
# Call this right after the environment directory and backend.tf have been
# created, so the fingerprint always matches what is actually on disk.
# ─────────────────────────────────────────────────────────────────────────────
write_env_fingerprint() {
    local file="$1"
    local branch="$2"
    local app_name="$3"
    local region="$4"
    local live_dir="$5"
    local backend_tpl="$6"

    cat > "$file" <<EOF
resolved_branch=${branch}
env_dir=$(pwd)/${branch}
backend_bucket=${app_name}-state-${branch}
backend_dynamodb=${app_name}-state-lock-${branch}
backend_key=terraform.tfstate
backend_region=${region}
app_name=${app_name}
aws_region=${region}
live_dir=${live_dir}
backend_tpl=${backend_tpl}
source_script=prepare-files-folders.sh
timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
EOF
    echo "[DIAG] Environment fingerprint written to ${file}"
}

# ─────────────────────────────────────────────────────────────────────────────
# read_fingerprint <file_path>
#
# Reads a fingerprint file and exports every KEY=VALUE pair into the current
# shell environment (prefixed with FP_ to avoid collisions).
# Returns 1 if the file does not exist.
# ─────────────────────────────────────────────────────────────────────────────
read_fingerprint() {
    local file="$1"
    if [[ ! -f "$file" ]]; then
        echo "[WARN] Fingerprint file not found: ${file}" >&2
        return 1
    fi
    while IFS='=' read -r key value; do
        [[ -z "$key" || "$key" == \#* ]] && continue
        export "FP_${key}=${value}"
    done < "$file"
}

# ─────────────────────────────────────────────────────────────────────────────
# validate_fingerprint_match <file_path> <resolved_branch>
#
# Reads the fingerprint file and checks that the recorded resolved_branch
# matches the supplied value.  This is the main cross-contamination guard:
# if the two don't match, a previous run (or a parallel pipeline) left behind
# a fingerprint for a *different* environment, and proceeding would risk
# writing Terraform state to the wrong backend.
# ─────────────────────────────────────────────────────────────────────────────
validate_fingerprint_match() {
    local file="$1"
    local resolved="$2"

    if [[ ! -f "$file" ]]; then
        echo "[WARN] No fingerprint file at ${file} — skipping cross-check" >&2
        return 0
    fi

    local recorded
    recorded="$(grep '^resolved_branch=' "$file" | head -1 | cut -d= -f2-)"

    if [[ "$recorded" != "$resolved" ]]; then
        echo "[ERROR] Environment fingerprint mismatch — possible cross-contamination!" >&2
        echo "[ERROR]   Fingerprint file : ${file}" >&2
        echo "[ERROR]   Recorded branch  : ${recorded}" >&2
        echo "[ERROR]   Resolved branch  : ${resolved}" >&2
        echo "[ERROR]   Refusing to proceed. Delete ${file} or fix BRANCH_NAME." >&2
        return 1
    fi

    echo "[DIAG] Fingerprint matches: branch=${resolved}"
}

# ─────────────────────────────────────────────────────────────────────────────
# log_env_diagnostic <branch> <label>
#
# One-line diagnostic suitable for CI logs.  Call this at the start of every
# script that touches environment-specific state so the log always shows
# exactly which environment is being operated on.
# ─────────────────────────────────────────────────────────────────────────────
log_env_diagnostic() {
    local branch="$1"
    local label="${2:-script}"
    echo "[DIAG] ${label}: resolved_branch=${branch}  env_dir=$(pwd)/${branch}  bucket=${TF_VAR_app_name:-?}-state-${branch}"
}
