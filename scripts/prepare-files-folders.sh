#!/bin/bash
set -e
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"

_LIVE_DIR=${LIVE_DIR:=live}
_BACKEND_TPL=${BACKEND_TPL:=backend.tf.tpl}

_BRANCH_NAME="$(resolve_branch_name)"
validate_branch_name "$_BRANCH_NAME"

if [[ -z "$TF_VAR_app_name" ]]; then
    echo "[ERROR] Must set TF_VAR_app_name environment variable"
    exit 1
fi

if [[ -z "$AWS_REGION" ]]; then
    echo "[ERROR] Must set AWS_REGION environment variable"
    exit 1
fi


[[ -d "$_BRANCH_NAME" ]] && rm -rf "$_BRANCH_NAME"
mkdir -p "${_BRANCH_NAME}"/
cp "${_LIVE_DIR}"/* "${_BRANCH_NAME}"/
sed -i.bak -e "s~AWS_REGION~${AWS_REGION}~g" \
           -e "s~APP_NAME~${TF_VAR_app_name}~g" \
           -e "s~ENVIRONMENT~${_BRANCH_NAME}~g" \
    "${_BRANCH_NAME}/${_BACKEND_TPL}"
rm -f "${_BRANCH_NAME}/${_BACKEND_TPL}.bak"
mv "${_BRANCH_NAME}/${_BACKEND_TPL}" "${_BRANCH_NAME}"/backend.tf

# Write diagnostic fingerprint — records exactly which environment was
# resolved and which backend resources it points to.  Downstream scripts
# (prepare-backend.sh, terraform.sh) validate against this file to detect
# cross-environment contamination.
write_env_fingerprint ".env.fingerprint.json" \
    "$_BRANCH_NAME" "$TF_VAR_app_name" "$AWS_REGION" "$_LIVE_DIR" "$_BACKEND_TPL"

echo "[LOG] Prepared files and folders for the environment - $_BRANCH_NAME"
log_env_diagnostic "$_BRANCH_NAME" "prepare-files-folders"
ls -lah "$_BRANCH_NAME"
cat "${_BRANCH_NAME}"/backend.tf
