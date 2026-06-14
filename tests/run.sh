#!/bin/bash
# tests/run.sh - run every tests/test-*.sh and aggregate the result.
# Hermetic: stubs out git/aws/terraform, never touches AWS. Run from anywhere.
set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "=================================================="
echo " terraform-multienv :: environment-isolation tests"
echo "=================================================="

files=("$TESTS_DIR"/test-*.sh)
if [[ ! -e "${files[0]}" ]]; then
    echo "No test files found in $TESTS_DIR" >&2
    exit 1
fi

total_files=0
failed_files=0
for f in "${files[@]}"; do
    total_files=$((total_files+1))
    echo
    echo ">> ${f##*/}"
    if bash "$f"; then :; else failed_files=$((failed_files+1)); fi
done

echo
echo "=================================================="
if [[ "$failed_files" -eq 0 ]]; then
    echo " RESULT: all $total_files test file(s) passed"
    echo "=================================================="
    exit 0
fi
echo " RESULT: $failed_files of $total_files test file(s) FAILED"
echo "=================================================="
exit 1
