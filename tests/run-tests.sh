#!/usr/bin/env bash
# tests/run-tests.sh — Lightweight bash test runner.
#
# Usage:
#   bash tests/run-tests.sh                    # run all tests
#   bash tests/run-tests.sh test-fingerprint   # run one file
#   VERBOSE=1 bash tests/run-tests.sh          # show test output
#
set -euo pipefail

# ─── paths ──────────────────────────────────────────────────────────────────

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SCRIPTS_DIR="$(cd "${TESTS_DIR}/../scripts" && pwd)"

# ─── colours ────────────────────────────────────────────────────────────────

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m' # no colour

# ─── counters ───────────────────────────────────────────────────────────────

TOTAL=0
PASSED=0
FAILED=0
CURRENT_FILE=""

# ─── assertion helpers (used by test files) ─────────────────────────────────

assert_equals() {
    local expected="$1" actual="$2" msg="${3:-}"
    if [[ "$expected" != "$actual" ]]; then
        echo -e "  ${RED}ASSERT FAILED${NC}: ${msg}" >&2
        echo "    expected: $(echo "$expected" | head -5)" >&2
        echo "    actual  : $(echo "$actual" | head -5)" >&2
        return 1
    fi
}

assert_not_equals() {
    local not_expected="$1" actual="$2" msg="${3:-}"
    if [[ "$not_expected" == "$actual" ]]; then
        echo -e "  ${RED}ASSERT FAILED${NC}: ${msg}" >&2
        echo "    must not be: $(echo "$not_expected" | head -5)" >&2
        echo "    but was    : $(echo "$actual" | head -5)" >&2
        return 1
    fi
}

assert_contains() {
    local needle="$1" haystack="$2" msg="${3:-}"
    if [[ "$haystack" != *"$needle"* ]]; then
        echo -e "  ${RED}ASSERT FAILED${NC}: ${msg}" >&2
        echo "    expected to find: ${needle}" >&2
        echo "    in: $(echo "$haystack" | head -5)" >&2
        return 1
    fi
}

assert_not_contains() {
    local needle="$1" haystack="$2" msg="${3:-}"
    if [[ "$haystack" == *"$needle"* ]]; then
        echo -e "  ${RED}ASSERT FAILED${NC}: ${msg}" >&2
        echo "    must NOT contain: ${needle}" >&2
        echo "    in: $(echo "$haystack" | head -5)" >&2
        return 1
    fi
}

assert_file_exists() {
    local path="$1" msg="${2:-}"
    if [[ ! -f "$path" ]]; then
        echo -e "  ${RED}ASSERT FAILED${NC}: ${msg}" >&2
        echo "    file not found: ${path}" >&2
        return 1
    fi
}

assert_file_not_exists() {
    local path="$1" msg="${2:-}"
    if [[ -f "$path" ]]; then
        echo -e "  ${RED}ASSERT FAILED${NC}: ${msg}" >&2
        echo "    file must NOT exist: ${path}" >&2
        return 1
    fi
}

# ─── mock helper (shared across test files) ────────────────────────────────

setup_mock_git() {
    local mock_dir="$1" branch="$2"
    mkdir -p "$mock_dir"
    local real_git
    real_git="$(command -v git)"
    cat > "${mock_dir}/git" <<MOCK
#!/bin/bash
if [[ "\$*" == *"branch --show-current"* || "\$*" == *"branch"*"--show-current"* ]]; then
    echo "${branch}"
    exit 0
fi
exec "${real_git}" "\$@"
MOCK
    chmod +x "${mock_dir}/git"
}

# ─── test runner ────────────────────────────────────────────────────────────

run_test_function() {
    local func_name="$1"
    local work_dir
    work_dir="$(mktemp -d "${TMPDIR:-/tmp}/tftest.XXXXXX")"
    export WORK="$work_dir"

    local output rc=0
    output=$("$func_name" 2>&1) || rc=$?

    if [[ $rc -eq 0 ]]; then
        PASSED=$((PASSED + 1))
        echo -e "  ${GREEN}  PASS${NC}  ${func_name}"
        if [[ "${VERBOSE:-}" == "1" && -n "$output" ]]; then
            echo "$output" | sed 's/^/           /'
        fi
    else
        FAILED=$((FAILED + 1))
        echo -e "  ${RED}  FAIL${NC}  ${func_name}"
        if [[ -n "$output" ]]; then
            echo "$output" | sed 's/^/           /'
        fi
    fi

    rm -rf "$work_dir"
    TOTAL=$((TOTAL + 1))
}

run_test_file() {
    local file="$1"
    CURRENT_FILE="$(basename "$file" .sh)"
    echo -e "\n${BOLD}${CYAN}${CURRENT_FILE}${NC}"

    # Source the test file in a subshell-like scope to get its functions.
    # We need to source it to discover test_* functions.
    (
        source "$file"
        # Discover all functions starting with test_
        local funcs
        funcs=$(declare -F | awk '{print $3}' | grep '^test_' | sort)

        for func in $funcs; do
            run_test_function "$func"
        done
    )
    # Capture the counters from the subshell.
    # Since subshells can't modify parent vars, we use a temp file.
}

# The subshell approach above loses counter state.  Instead, source each
# test file directly and run its functions in the current shell.
run_test_file() {
    local file="$1"
    CURRENT_FILE="$(basename "$file" .sh)"
    echo -e "\n${BOLD}${CYAN}── ${CURRENT_FILE} ${NC}"

    # Source the file to load its test functions.
    source "$file"

    # Discover test_* functions defined in this file.
    local funcs
    funcs=$(declare -F | awk '{print $3}' | grep '^test_' | sort)

    for func in $funcs; do
        run_test_function "$func"
    done

    # Unset the test functions to avoid name collisions between files.
    for func in $funcs; do
        unset -f "$func" 2>/dev/null || true
    done
}

# ─── main ───────────────────────────────────────────────────────────────────

echo -e "${BOLD}=== Terraform Multi-Env Test Suite ===${NC}"
echo "Scripts dir : ${SCRIPTS_DIR}"
echo "Tests dir   : ${TESTS_DIR}"

# Determine which files to run.
if [[ $# -gt 0 ]]; then
    FILES=()
    for arg in "$@"; do
        if [[ -f "${TESTS_DIR}/${arg}.sh" ]]; then
            FILES+=("${TESTS_DIR}/${arg}.sh")
        elif [[ -f "${TESTS_DIR}/${arg}" ]]; then
            FILES+=("${TESTS_DIR}/${arg}")
        elif [[ -f "${arg}" ]]; then
            FILES+=("${arg}")
        else
            echo -e "${RED}Unknown test file: ${arg}${NC}" >&2
            exit 1
        fi
    done
else
    FILES=("${TESTS_DIR}"/test-*.sh)
fi

for f in "${FILES[@]}"; do
    run_test_file "$f"
done

# ─── summary ────────────────────────────────────────────────────────────────

echo ""
echo -e "${BOLD}=== Results ===${NC}"
echo -e "  Total  : ${TOTAL}"
echo -e "  ${GREEN}Passed : ${PASSED}${NC}"
if [[ $FAILED -gt 0 ]]; then
    echo -e "  ${RED}Failed : ${FAILED}${NC}"
fi

if [[ $FAILED -gt 0 ]]; then
    echo -e "\n${RED}${BOLD}FAILED${NC}"
    exit 1
else
    echo -e "\n${GREEN}${BOLD}ALL PASSED${NC}"
    exit 0
fi
