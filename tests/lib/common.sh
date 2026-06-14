#!/bin/bash
# tests/lib/common.sh - tiny dependency-free test helpers + hermetic sandbox.
#
# No bats, no node, no cloud. Each test file sources this, runs the REAL scripts
# inside a throwaway temp directory with `git`/`aws`/`terraform` replaced by
# PATH stubs, and asserts on exit codes + output. The real live/backend.tf.tpl
# is copied into every sandbox so the tests stay coupled to the actual template.

# Resolve repo root from this file's location (tests/lib/common.sh -> ../..).
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export REPO_ROOT

# Hermeticity: the test process itself may run under a CI that sets these. Wipe
# them so resolve-env.sh only ever sees what each individual test passes in.
unset BRANCH_NAME DRONE_BRANCH CIRCLE_BRANCH TRAVIS_BRANCH \
      GITHUB_BASE_REF GITHUB_REF GITHUB_REF_SLUG \
      TF_VAR_app_name TF_VAR_region AWS_REGION AWS_DEFAULT_REGION 2>/dev/null || true

TEST_NAME="$(basename "${0}")"
TESTS_RUN=0
TESTS_FAILED=0

# ---- assertions ------------------------------------------------------------
_ok()      { TESTS_RUN=$((TESTS_RUN+1)); printf '  ok   %-3d %s\n' "$TESTS_RUN" "$1"; }
_not_ok()  { TESTS_RUN=$((TESTS_RUN+1)); TESTS_FAILED=$((TESTS_FAILED+1));
             printf '  FAIL %-3d %s\n' "$TESTS_RUN" "$1";
             [[ -n "${2:-}" ]] && printf '         %s\n' "$2"; }

assert_eq() { # desc expected actual
    if [[ "$2" == "$3" ]]; then _ok "$1"; else
        _not_ok "$1" "expected: [$2]  got: [$3]"; fi
}
assert_exit() { # desc expected_code actual_code
    if [[ "$2" == "$3" ]]; then _ok "$1 (exit $3)"; else
        _not_ok "$1" "expected exit $2, got exit $3"; fi
}
assert_contains() { # desc haystack needle
    if [[ "$2" == *"$3"* ]]; then _ok "$1"; else
        _not_ok "$1" "expected to contain: [$3]"; fi
}
assert_not_contains() { # desc haystack needle
    if [[ "$2" != *"$3"* ]]; then _ok "$1"; else
        _not_ok "$1" "expected NOT to contain: [$3]"; fi
}
assert_file() { # desc path
    if [[ -f "$2" ]]; then _ok "$1"; else _not_ok "$1" "missing file: $2"; fi
}
assert_dir() { # desc path
    if [[ -d "$2" ]]; then _ok "$1"; else _not_ok "$1" "missing dir: $2"; fi
}

# ---- run helpers (capture stdout+stderr+exit) ------------------------------
# Usage: run KEY=VAL ... -- <command...>   OR   run <command...>
# Sets RC_OUT and RC_CODE. Extra KEY=VAL are passed via `env` for that call only.
run() {
    local envs=()
    while [[ $# -gt 0 && "$1" == *=* ]]; do envs+=("$1"); shift; done
    [[ "${1:-}" == "--" ]] && shift
    RC_OUT="$(env "${envs[@]}" "$@" 2>&1)"
    RC_CODE=$?
}

run_diagnose() { run "$@" -- bash "$REPO_ROOT/scripts/diagnose-env.sh"; }
run_resolve()  { run "$@" -- bash "$REPO_ROOT/scripts/resolve-env.sh"; }
run_prepare()  { run "$@" -- bash "$REPO_ROOT/scripts/prepare-files-folders.sh"; }
run_terraform(){ run "$@" -- bash "$REPO_ROOT/scripts/terraform.sh"; }

# ---- sandbox ---------------------------------------------------------------
setup_sandbox() {
    SANDBOX="$(mktemp -d 2>/dev/null || mktemp -d -t tfmultienv)"
    cd "$SANDBOX" || exit 1
    _install_stubs
}
teardown_sandbox() {
    cd "$REPO_ROOT" || true
    [[ -n "${SANDBOX:-}" && -d "$SANDBOX" ]] && rm -rf "$SANDBOX"
    SANDBOX=""
}

# Copy the real IaC template into the sandbox so prepare/diagnose exercise it.
make_live() {
    mkdir -p "$SANDBOX/live"
    cp "$REPO_ROOT/live/"* "$SANDBOX/live/"
}

# Write a backend.tf for <env> ($1) whose bucket/table point at <target> ($2),
# region <region> ($3, default eu-west-1). Used to simulate a stale / bled dir.
write_backend() {
    local env="$1" target="$2" region="${3:-eu-west-1}" app="${4:-tfmultienv}"
    mkdir -p "$SANDBOX/$env"
    cat > "$SANDBOX/$env/backend.tf" <<EOF
terraform {
  backend "s3" {
    region         = "${region}"
    bucket         = "${app}-state-${target}"
    key            = "terraform.tfstate"
    dynamodb_table = "${app}-state-lock-${target}"
    encrypt        = false
  }
}
EOF
}

# PATH stubs for git / aws / terraform. Behaviour is driven by env vars the
# tests set per call: STUB_GIT_BRANCH, STUB_TF_LOG, STUB_AWS_LOG.
_install_stubs() {
    mkdir -p "$SANDBOX/bin"

    cat > "$SANDBOX/bin/git" <<'EOF'
#!/bin/bash
case "$1" in
  symbolic-ref) [[ -n "${STUB_GIT_BRANCH:-}" ]] && { echo "$STUB_GIT_BRANCH"; exit 0; }; exit 1 ;;
  branch)       echo "${STUB_GIT_BRANCH:-}"; exit 0 ;;
  rev-parse)    echo "${STUB_GIT_BRANCH:-HEAD}"; exit 0 ;;
  *)            exit 0 ;;
esac
EOF

    cat > "$SANDBOX/bin/aws" <<'EOF'
#!/bin/bash
[[ -n "${STUB_AWS_LOG:-}" ]] && echo "$*" >> "$STUB_AWS_LOG"
exit 0
EOF

    cat > "$SANDBOX/bin/terraform" <<'EOF'
#!/bin/bash
[[ -n "${STUB_TF_LOG:-}" ]] && echo "$*" >> "$STUB_TF_LOG"
case "$1" in
  plan) echo "No changes. Your infrastructure matches the configuration." ;;
esac
exit 0
EOF

    chmod +x "$SANDBOX/bin/git" "$SANDBOX/bin/aws" "$SANDBOX/bin/terraform"
    export PATH="$SANDBOX/bin:$PATH"
}

# ---- per-file summary ------------------------------------------------------
finish() {
    echo "  ----"
    if [[ "$TESTS_FAILED" -eq 0 ]]; then
        echo "  $TEST_NAME: all $TESTS_RUN passed"
        exit 0
    fi
    echo "  $TEST_NAME: $TESTS_FAILED of $TESTS_RUN FAILED"
    exit 1
}
