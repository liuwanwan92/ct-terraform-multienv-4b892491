# Environment-isolation tests

Dependency-free `bash` tests that reproduce the cross-environment state-bleed
regression and verify the diagnostic guard. **No AWS, no terraform, no node** —
`git`, `aws`, and `terraform` are replaced by PATH stubs and each test runs the
real scripts inside a throwaway temp directory.

## Run

```bash
bash tests/run.sh
```

Exit code is non-zero if any test fails. Run from anywhere.

## What each file covers

| File | Focus |
|------|-------|
| `test-resolve-env.sh`            | `scripts/resolve-env.sh` resolves the same environment from every CI's native branch var (BRANCH_NAME / DRONE_BRANCH / CIRCLE_BRANCH / TRAVIS_BRANCH / GITHUB_*), the `/`→`-` slug rule, region fallback, and fails closed on a detached HEAD instead of guessing. |
| `test-prepare-files-folders.sh`  | Characterizes `scripts/prepare-files-folders.sh`, **including** the root-cause behaviour: it only cleans the current branch's directory, so stale directories from other branches survive and become bleed candidates. |
| `test-diagnose-env.sh`           | The reproduction. The guard catches a `dev/` directory whose backend points at `prd` (the silent "apply into the wrong environment" case), branch drift, partial/failed renders, missing directories, and unresolvable environments — and stays quiet on correct dirs. |
| `test-cross-entry-consistency.sh`| The same logical branch fed through each CI's native variable produces an **identical** verdict (both the OK and the bled case). |
| `test-terraform-guard.sh`        | End-to-end: `scripts/terraform.sh` aborts **before** running `terraform init` when the backend belongs to another environment. |

## How the stubs behave

`tests/lib/common.sh` installs stubs driven by env vars set per test:

- `git` — `symbolic-ref`/`branch` echo `$STUB_GIT_BRANCH` (empty ⇒ detached HEAD).
- `terraform` — logs its args to `$STUB_TF_LOG`; `plan` prints "No changes".
- `aws` — logs its args to `$STUB_AWS_LOG`; never calls the cloud.
