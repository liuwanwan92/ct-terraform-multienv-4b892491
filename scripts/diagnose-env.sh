#!/bin/bash
# diagnose-env.sh - Fail-closed guard against cross-environment state bleed.
#
# THE PROBLEM IT CATCHES
# In this template the working directory IS the environment IS the Terraform
# backend: prepare-files-folders.sh renders `<env>/backend.tf` (bucket
# `APP-state-<env>`, lock table `APP-state-lock-<env>`) and terraform.sh just
# `cd`s into `<env>/` and applies. terraform.sh never checks that the backend.tf
# in that directory actually belongs to the environment THIS run resolved. So a
# stale directory left by a previous run, a branch that drifted between steps, or
# two pipelines racing on a reused runner can make Terraform apply into a
# DIFFERENT environment's state - "apply succeeded", wrong bucket.
#
# WHAT THIS DOES
# It re-resolves the intended environment from scratch (via resolve-env.sh, the
# single source of truth shared by every CI entry), reads the backend.tf that
# Terraform is about to use, and refuses to continue unless the two agree. On any
# mismatch it prints exactly which environment / directory / backend was resolved
# vs found, and exits non-zero - turning a silent wrong-environment apply into a
# loud, legible failure. Because every entry funnels through the same resolver
# and the same checks, the verdict is identical no matter which CI ran it.
#
# Exit codes: 0 = backend matches resolved environment; 1 = mismatch / missing /
# corrupted; 3 = environment could not be resolved at all.

set -uo pipefail

_DIAG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/resolve-env.sh
source "${_DIAG_DIR}/resolve-env.sh"

# Directory the legacy scripts create relative to cwd; overridable for tests.
_BASE_DIR="${ENV_DIAG_BASE_DIR:-.}"

# Extract the quoted value of a HCL key (first match) from a backend.tf file.
#   bucket         = "tfmultienv-state-dev"   ->   tfmultienv-state-dev
# Uses BRE (not sed -E) to stay portable to busybox sed on alpine CI images.
_diag_hcl_value() {
    local key="$1" file="$2"
    sed -n 's/^[[:space:]]*'"$key"'[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$file" | head -n1
}

_PROBLEMS=()
_add_problem() { _PROBLEMS+=("$1"); }

# --- 1. Resolve the intended environment -----------------------------------
_RESOLVED_OK=0
resolve_env || _RESOLVED_OK=1

# Values shown in the diagnostic block; filled in as we learn them.
_ondisk_bucket="<n/a>"
_ondisk_table="<n/a>"
_ondisk_region="<n/a>"
_backend_file="${_BASE_DIR%/}/${RE_WORK_DIR}/backend.tf"

if [[ "$_RESOLVED_OK" -ne 0 || -z "$RE_ENVIRONMENT" ]]; then
    _add_problem "unresolved-environment: could not determine the branch/environment (source=${RE_BRANCH_SOURCE}); refusing to guess which environment to apply to"
fi
[[ -z "$RE_APP_NAME" ]] && _add_problem "missing-app-name: TF_VAR_app_name is not set, cannot derive the expected backend"
[[ -z "$RE_REGION"   ]] && _add_problem "missing-region: none of AWS_REGION / TF_VAR_region / AWS_DEFAULT_REGION is set"

# --- 2. Inspect the directory + backend.tf Terraform will actually use ------
if [[ -n "$RE_WORK_DIR" ]]; then
    if [[ ! -d "${_BASE_DIR%/}/${RE_WORK_DIR}" ]]; then
        _add_problem "missing-work-dir: the environment directory '${RE_WORK_DIR}/' does not exist - prepare-files-folders.sh did not run for this environment (or ran for a different branch)"
    elif [[ ! -f "$_backend_file" ]]; then
        _add_problem "missing-backend-file: '${_backend_file}' does not exist - backend was not rendered for this environment"
    else
        # Un-substituted placeholders => prepare-files-folders.sh substitution
        # failed or was partial; the backend is corrupt and unsafe to init.
        if grep -qE '(APP_NAME|AWS_REGION|ENVIRONMENT)' "$_backend_file"; then
            _add_problem "unsubstituted-placeholder: '${_backend_file}' still contains template placeholders (APP_NAME/AWS_REGION/ENVIRONMENT) - rendering did not complete"
        fi
        _ondisk_bucket="$(_diag_hcl_value 'bucket' "$_backend_file")"
        _ondisk_table="$(_diag_hcl_value 'dynamodb_table' "$_backend_file")"
        _ondisk_region="$(_diag_hcl_value 'region' "$_backend_file")"
        [[ -z "$_ondisk_bucket" ]] && _ondisk_bucket="<unparseable>"
        [[ -z "$_ondisk_table"  ]] && _ondisk_table="<unparseable>"
        [[ -z "$_ondisk_region" ]] && _ondisk_region="<unparseable>"

        # THE core check: does the backend on disk belong to THIS environment?
        if [[ -n "$RE_STATE_BUCKET" && "$_ondisk_bucket" != "$RE_STATE_BUCKET" ]]; then
            _add_problem "backend-mismatch(bucket): directory '${RE_WORK_DIR}/' points at state bucket '${_ondisk_bucket}' but environment '${RE_ENVIRONMENT}' expects '${RE_STATE_BUCKET}' - applying here would write state to the WRONG environment"
        fi
        if [[ -n "$RE_LOCK_TABLE" && "$_ondisk_table" != "$RE_LOCK_TABLE" ]]; then
            _add_problem "backend-mismatch(lock_table): directory '${RE_WORK_DIR}/' points at lock table '${_ondisk_table}' but environment '${RE_ENVIRONMENT}' expects '${RE_LOCK_TABLE}'"
        fi
        if [[ -n "$RE_REGION" && "$_ondisk_region" != "$RE_REGION" ]]; then
            _add_problem "backend-mismatch(region): backend region '${_ondisk_region}' != resolved region '${RE_REGION}'"
        fi
    fi
fi

# --- 3. Verdict -------------------------------------------------------------
_verdict="OK (on-disk backend matches resolved environment)"
if [[ "${#_PROBLEMS[@]}" -gt 0 ]]; then
    _verdict="FAILED (${#_PROBLEMS[@]} problem(s) - see below)"
fi

{
    echo "========== ENVIRONMENT DIAGNOSTIC =========="
    printf '  %-22s %s\n' "resolved.branch"      "${RE_BRANCH:-<none>}"
    printf '  %-22s %s\n' "resolved.branch_src"  "${RE_BRANCH_SOURCE:-<none>}"
    printf '  %-22s %s\n' "resolved.environment" "${RE_ENVIRONMENT:-<none>}"
    printf '  %-22s %s\n' "resolved.app_name"    "${RE_APP_NAME:-<none>}"
    printf '  %-22s %s\n' "resolved.region"      "${RE_REGION:-<none>}"
    printf '  %-22s %s\n' "resolved.work_dir"    "${RE_WORK_DIR:-<none>}/"
    printf '  %-22s %s\n' "expected.bucket"      "${RE_STATE_BUCKET:-<none>}"
    printf '  %-22s %s\n' "expected.lock_table"  "${RE_LOCK_TABLE:-<none>}"
    printf '  %-22s %s\n' "ondisk.backend_file"  "${_backend_file}"
    printf '  %-22s %s\n' "ondisk.bucket"        "${_ondisk_bucket}"
    printf '  %-22s %s\n' "ondisk.lock_table"    "${_ondisk_table}"
    printf '  %-22s %s\n' "ondisk.region"        "${_ondisk_region}"
    printf '  %-22s %s\n' "verdict"              "${_verdict}"
    if [[ "${#_PROBLEMS[@]}" -gt 0 ]]; then
        echo "  problems:"
        local_i=1
        for p in "${_PROBLEMS[@]}"; do
            printf '    %d) %s\n' "$local_i" "$p"
            local_i=$((local_i + 1))
        done
    fi
    echo "============================================"
} >&2

if [[ "${#_PROBLEMS[@]}" -eq 0 ]]; then
    exit 0
fi
# Unresolved environment is a distinct, more fundamental failure.
for p in "${_PROBLEMS[@]}"; do
    case "$p" in
        unresolved-environment*) exit 3 ;;
    esac
done
exit 1
