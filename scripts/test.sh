#!/usr/bin/env bash
set -euo pipefail

# ============================================================================
# AI Git Hooks - Test Suite
# ============================================================================
# Tests hook scripts with sample diffs and scenarios.
# Runs in dry-run mode by default to avoid API calls.
#
# Usage:
#   ./scripts/test.sh              # Run all tests
#   ./scripts/test.sh pre-commit   # Run tests for a specific hook
#
# Environment:
#   AI_HOOKS_DRY_RUN is automatically set to "1" during testing.
# ============================================================================

# --- Color and Formatting ---
RED='\033[0;31m'
# shellcheck disable=SC2034  # part of the shared color palette
YELLOW='\033[1;33m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
DIM='\033[2m'
RESET='\033[0m'

# Force dry-run mode during tests
export AI_HOOKS_DRY_RUN="1"

# --- Paths ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
TEST_DIR=""
FILTER="${1:-all}"

# Counters
TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0

# --- Utility Functions ---

print_header() {
  echo ""
  echo -e "${BOLD}${BLUE}======================================${RESET}"
  echo -e "${BOLD}${BLUE}  AI Git Hooks - Test Suite${RESET}"
  echo -e "${BOLD}${BLUE}======================================${RESET}"
  echo ""
}

print_test_group() {
  echo ""
  echo -e "${BOLD}${CYAN}--- $1 ---${RESET}"
  echo ""
}

pass() {
  local name="$1"
  echo -e "  ${GREEN}PASS${RESET} ${name}"
  ((TESTS_RUN++)) || true
  ((TESTS_PASSED++)) || true
}

fail() {
  local name="$1"
  local reason="${2:-}"
  echo -e "  ${RED}FAIL${RESET} ${name}"
  if [[ -n "${reason}" ]]; then
    echo -e "       ${DIM}${reason}${RESET}"
  fi
  ((TESTS_RUN++)) || true
  ((TESTS_FAILED++)) || true
}

# --- Test Helpers ---

# Usage: setup_test_repo [no-config]
# Pass "no-config" to leave .ai-hooks.yml out, which exercises each hook's
# built-in defaults path instead of the example config.
setup_test_repo() {
  local config_mode="${1:-with-config}"

  TEST_DIR=$(mktemp -d 2>/dev/null || mktemp -d -t 'ai-hooks-test')
  cd "${TEST_DIR}"
  git init --quiet
  git config user.email "test@example.com"
  git config user.name "Test User"

  # Copy example config
  if [[ "${config_mode}" != "no-config" ]] && [[ -f "${REPO_ROOT}/.ai-hooks.example.yml" ]]; then
    cp "${REPO_ROOT}/.ai-hooks.example.yml" ".ai-hooks.yml"
  fi

  # Create initial commit so HEAD exists
  echo "initial" > README.md
  git add README.md
  git commit --quiet -m "initial commit"
}

cleanup_test_repo() {
  if [[ -n "${TEST_DIR}" ]] && [[ -d "${TEST_DIR}" ]]; then
    cd "${REPO_ROOT}"
    rm -rf "${TEST_DIR}"
  fi
}

# Create a staged file for testing
stage_file() {
  local filename="$1"
  local content="${2:-test content}"
  echo "${content}" > "${filename}"
  git add "${filename}"
}

# Commit a file, then echo the stdin line git would hand the pre-push hook:
#   <local ref> <local sha> <remote ref> <remote sha>
# The remote sha is the commit before this one, so the hook scans exactly the
# new commit.
commit_and_ref_line() {
  local filename="$1"
  local content="$2"

  local base ref
  base=$(git rev-parse HEAD)
  ref="refs/heads/$(git rev-parse --abbrev-ref HEAD)"

  printf '%s\n' "${content}" > "${filename}"
  git add "${filename}"
  git commit --quiet -m "test: add ${filename}"

  echo "${ref} $(git rev-parse HEAD) ${ref} ${base}"
}

# Usage: set_pre_push_ignore <glob> [<glob> ...]
# Replaces the empty `ignore: []` default under hooks.pre-push with the given
# globs. The ignore-list tests supply their own patterns through this helper so
# they assert the mechanism rather than whatever .ai-hooks.example.yml happens
# to ship. Tightening or widening the shipped default cannot break them.
# Done in pure bash on purpose: passing the multi-line replacement through
# `awk -v` fails on the macOS awk with "newline in string".
set_pre_push_ignore() {
  local rewritten=""
  local line pattern

  while IFS= read -r line; do
    if [[ "${line}" == "    ignore: []" ]]; then
      rewritten="${rewritten}    ignore:"$'\n'
      for pattern in "$@"; do
        rewritten="${rewritten}      - \"${pattern}\""$'\n'
      done
    else
      rewritten="${rewritten}${line}"$'\n'
    fi
  done < .ai-hooks.yml

  printf '%s' "${rewritten}" > .ai-hooks.yml
}

# Usage: set_hook_max_length <hook-block> <value>
# Rewrites max_length inside one hook block of the test repo's config.
# `max_length` appears under two blocks, so the rewrite has to be scoped.
# Pure bash, like set_pre_push_ignore above, to keep awk out of the harness.
set_hook_max_length() {
  local block="  $1:"
  local value="$2"

  local rewritten=""
  local line
  local in_block=0
  # Any other two-space hook header ends the block. Held in a variable because
  # bash 3.2 and bash 4 disagree about quoting on the right of =~.
  local block_header_re='^  [a-z-]+:$'

  while IFS= read -r line; do
    if [[ "${line}" == "${block}" ]]; then
      in_block=1
    elif [[ "${line}" =~ ${block_header_re} ]]; then
      in_block=0
    fi

    if [[ "${in_block}" -eq 1 ]] && [[ "${line}" == "    max_length:"* ]]; then
      rewritten="${rewritten}    max_length: ${value}"$'\n'
    else
      rewritten="${rewritten}${line}"$'\n'
    fi
  done < .ai-hooks.yml

  printf '%s' "${rewritten}" > .ai-hooks.yml
}

# A syntactically valid but well-known-fake AWS access key ID. Built by
# concatenation so this test file does not itself contain a full match, which
# would make the repo's own pre-push hook flag it.
fake_aws_key() {
  echo "AKIA""IOSFODNN7EXAMPLE"
}

# Same idea for a classic GitHub token and a current OpenAI project key
fake_github_token() {
  echo "ghp_""abcdefghijklmnopqrstuvwxyz0123456789"
}

fake_openai_project_key() {
  echo "sk-""proj-Ab3_xY9-kL2mN8pQ4rS6tU1v"
}

# --- Pre-Commit Tests ---

test_pre_commit() {
  print_test_group "Pre-Commit: AI Code Review"

  local hook="${REPO_ROOT}/hooks/pre-commit/ai-review.sh"

  # Test: Script exists and is valid bash
  if [[ -f "${hook}" ]]; then
    if bash -n "${hook}" 2>/dev/null; then
      pass "Script syntax is valid"
    else
      fail "Script has syntax errors"
    fi
  else
    fail "Script not found: ${hook}"
    return
  fi

  # Test: No staged files should exit cleanly
  setup_test_repo
  local output
  if output=$(bash "${hook}" 2>&1); then
    if echo "${output}" | grep -qi "no staged files\|skipping"; then
      pass "No staged files: exits cleanly with info message"
    else
      pass "No staged files: exits with code 0"
    fi
  else
    fail "No staged files: should exit 0 but got non-zero"
  fi
  cleanup_test_repo

  # Test: With staged files in dry-run mode
  setup_test_repo
  stage_file "test.js" "const x = 1;"
  if output=$(bash "${hook}" 2>&1); then
    if echo "${output}" | grep -qi "dry.run\|no issues\|pass"; then
      pass "Dry-run mode: reviews staged files without API call"
    else
      pass "Dry-run mode: exits successfully"
    fi
  else
    fail "Dry-run mode: should not block commit" "$(echo "${output}" | tail -3)"
  fi
  cleanup_test_repo

  # Test: a staged file matching hooks.pre-commit.ignore is skipped, not reviewed
  setup_test_repo
  stage_file "package-lock.json" '{"lockfileVersion": 3}'
  if output=$(bash "${hook}" 2>&1); then
    if echo "${output}" | grep -qi "match ignore patterns"; then
      pass "Ignored files: package-lock.json skipped via config ignore list"
    else
      fail "Ignored files: exited 0 but did not report skipping the ignored file" "$(echo "${output}" | tail -3)"
    fi
  else
    fail "Ignored files: should exit 0" "$(echo "${output}" | tail -3)"
  fi
  cleanup_test_repo

  # Test: an ignore list belonging to a DIFFERENT hook block must not leak into
  # pre-commit. yaml_get_list opened its outer sed range on an unanchored
  # /pre-commit:/, which also matches a comment that merely mentions the hook.
  # A cross-reference comment inside the pre-push block therefore started the
  # range there and returned PRE-PUSH's ignore list, so pre-commit silently
  # skipped files it was supposed to review.
  setup_test_repo
  cat > .ai-hooks.yml <<'PROBE_EOF'
provider: claude
hooks:
  pre-push:
    # pre-commit: patterns for that hook live further down
    ignore:
      - "vendor/**"
  pre-commit:
    enabled: true
    severity: warn
    max_files: 20
PROBE_EOF
  mkdir -p vendor
  stage_file "vendor/leaky.js" "const leaked = 1;"
  if output=$(bash "${hook}" 2>&1); then
    if echo "${output}" | grep -qi "match ignore patterns"; then
      fail "Cross-block ignore: pre-push's ignore list must not suppress pre-commit review" "$(echo "${output}" | tail -3)"
    else
      pass "Cross-block ignore: pre-commit reads only its own block"
    fi
  else
    fail "Cross-block ignore: should exit 0 in dry-run mode" "$(echo "${output}" | tail -3)"
  fi
  cleanup_test_repo

  # Test: runs against built-in defaults when no .ai-hooks.yml exists
  setup_test_repo no-config
  stage_file "defaults.js" "const y = 2;"
  if output=$(bash "${hook}" 2>&1); then
    if echo "${output}" | grep -qi "no .ai-hooks.yml found"; then
      pass "No config: falls back to built-in defaults"
    else
      fail "No config: exited 0 but did not report using defaults" "$(echo "${output}" | tail -3)"
    fi
  else
    fail "No config: should not block the commit" "$(echo "${output}" | tail -3)"
  fi
  cleanup_test_repo

  # Test: a provider reply with findings is parsed and the block decision made.
  # AI_HOOKS_MOCK_RESPONSE stands in for the provider, so this runs the real
  # parser on a reply in the line protocol without an API key.
  setup_test_repo
  stage_file "users.js" "db.query('SELECT * FROM users WHERE id = ' + id);"
  if output=$(AI_HOOKS_MOCK_RESPONSE="ERROR|users.js:1|SQL built by string concatenation|Use a parameterized query
WARNING|users.js:1|id is not validated|Check it is an integer" bash "${hook}" 2>&1); then
    fail "Findings: an ERROR line should block at severity error" "$(echo "${output}" | tail -3)"
  elif echo "${output}" | grep -q "1 error(s).*1 warning(s)"; then
    pass "Findings: ERROR and WARNING lines counted, commit blocked at severity error"
  else
    fail "Findings: blocked, but the summary did not count 1 error and 1 warning" "$(echo "${output}" | tail -3)"
  fi
  cleanup_test_repo

  # Test: a reply that lists an ERROR and then also says NO_ISSUES still blocks.
  # The clean check used to match the token anywhere and returned before any
  # finding line was read.
  setup_test_repo
  stage_file "auth.js" "if (token = expected) { allow(); }"
  if output=$(AI_HOOKS_MOCK_RESPONSE="ERROR|auth.js:1|Assignment instead of comparison|Use ===
NO_ISSUES otherwise" bash "${hook}" 2>&1); then
    fail "NO_ISSUES with findings: the ERROR line must still block" "$(echo "${output}" | tail -3)"
  elif echo "${output}" | grep -q "Commit blocked"; then
    pass "NO_ISSUES with findings: ERROR line still blocks the commit"
  else
    fail "NO_ISSUES with findings: exited non-zero without a block message" "$(echo "${output}" | tail -3)"
  fi
  cleanup_test_repo

  # Test: Script handles missing jq gracefully (we can't easily test this
  # without removing jq, so we just verify the check exists in the script)
  if grep -q "command -v jq" "${hook}"; then
    pass "Dependency check: jq availability check present"
  else
    fail "Dependency check: missing jq check in script"
  fi
}

# --- Prepare-Commit-Msg Tests ---

test_prepare_commit_msg() {
  print_test_group "Prepare-Commit-Msg: Auto Message"

  local hook="${REPO_ROOT}/hooks/prepare-commit-msg/auto-message.sh"

  # Test: Script syntax
  if [[ -f "${hook}" ]]; then
    if bash -n "${hook}" 2>/dev/null; then
      pass "Script syntax is valid"
    else
      fail "Script has syntax errors"
    fi
  else
    fail "Script not found: ${hook}"
    return
  fi

  # Test: Skips when commit source is "message" (git commit -m)
  setup_test_repo
  local msg_file
  msg_file=$(mktemp)
  echo "" > "${msg_file}"
  if output=$(bash "${hook}" "${msg_file}" "message" 2>&1); then
    pass "Skips when user provides -m message"
  else
    fail "Should skip for -m commits"
  fi
  rm -f "${msg_file}"
  cleanup_test_repo

  # Test: Generates message in dry-run mode
  setup_test_repo
  stage_file "feature.js" "function hello() { return 'world'; }"
  msg_file=$(mktemp)
  echo "" > "${msg_file}"
  if output=$(bash "${hook}" "${msg_file}" "" 2>&1); then
    local generated
    generated=$(head -1 "${msg_file}")
    if [[ -n "${generated}" ]]; then
      pass "Dry-run: generates mock message: '${generated}'"
    else
      pass "Dry-run: runs without error"
    fi
  else
    fail "Dry-run: should not fail" "$(echo "${output}" | tail -3)"
  fi
  rm -f "${msg_file}"
  cleanup_test_repo

  # Test: Skips merge commits
  setup_test_repo
  msg_file=$(mktemp)
  echo "Merge branch 'feature'" > "${msg_file}"
  if output=$(bash "${hook}" "${msg_file}" "merge" 2>&1); then
    pass "Skips merge commits"
  else
    fail "Should skip merge commits"
  fi
  rm -f "${msg_file}"
  cleanup_test_repo

  # Test: Ticket detection patterns exist
  if grep -q "JIRA\|Linear\|grep -oE" "${hook}"; then
    pass "Ticket detection: branch name parsing present"
  else
    fail "Ticket detection: missing branch name parsing"
  fi

  # Test: the ticket prefix is spent out of the max_length budget, and when the
  # finished subject still will not pass commit-msg the generator says so.
  # Both hooks read their own max_length, so squeeze both to a value the mock
  # message cannot meet once "PROJ-42: " is prepended.
  setup_test_repo
  set_hook_max_length "prepare-commit-msg" 20
  set_hook_max_length "commit-msg" 20
  git checkout --quiet -b "feature/PROJ-42-add-login"
  stage_file "login.js" "function login() { return true; }"
  msg_file=$(mktemp)
  echo "" > "${msg_file}"
  if output=$(bash "${hook}" "${msg_file}" "" 2>&1); then
    if ! echo "${output}" | grep -q "commit-msg will reject it"; then
      fail "Length budget: prefixed subject is over max_length but no warning was printed" "$(echo "${output}" | tail -3)"
    elif bash "${REPO_ROOT}/hooks/commit-msg/validate.sh" "${msg_file}" >/dev/null 2>&1; then
      fail "Length budget: warned about a rejection the validator does not actually make"
    else
      pass "Length budget: generator warns, and commit-msg does reject the prefixed subject"
    fi
  else
    fail "Length budget: generator should still write a message" "$(echo "${output}" | tail -3)"
  fi
  rm -f "${msg_file}"
  cleanup_test_repo

  # Test: under the pre-commit framework the hook gets only the message file,
  # and the source arrives in PRE_COMMIT_COMMIT_MSG_SOURCE. A `git commit -m`
  # message must survive untouched, as it does when git passes $2.
  setup_test_repo
  stage_file "framework.js" "const z = 3;"
  msg_file=$(mktemp)
  echo "fix: keep my message" > "${msg_file}"
  if output=$(PRE_COMMIT_COMMIT_MSG_SOURCE="message" bash "${hook}" "${msg_file}" 2>&1); then
    if [[ "$(head -1 "${msg_file}")" == "fix: keep my message" ]]; then
      pass "pre-commit framework: -m message kept when the source comes from the environment"
    else
      fail "pre-commit framework: -m message was overwritten with '$(head -1 "${msg_file}")'"
    fi
  else
    fail "pre-commit framework: should exit 0" "$(echo "${output}" | tail -3)"
  fi
  rm -f "${msg_file}"
  cleanup_test_repo
}

# --- Commit-Msg Tests ---

test_commit_msg() {
  print_test_group "Commit-Msg: Validate"

  local hook="${REPO_ROOT}/hooks/commit-msg/validate.sh"

  # Test: Script syntax
  if [[ -f "${hook}" ]]; then
    if bash -n "${hook}" 2>/dev/null; then
      pass "Script syntax is valid"
    else
      fail "Script has syntax errors"
    fi
  else
    fail "Script not found: ${hook}"
    return
  fi

  # Test: Valid conventional commit message
  setup_test_repo
  local msg_file
  msg_file=$(mktemp)
  echo "feat(auth): add login functionality" > "${msg_file}"
  if output=$(bash "${hook}" "${msg_file}" 2>&1); then
    pass "Valid message: 'feat(auth): add login functionality' accepted"
  else
    fail "Valid message should pass validation" "$(echo "${output}" | tail -3)"
  fi
  rm -f "${msg_file}"
  cleanup_test_repo

  # Test: Valid message without scope
  setup_test_repo
  msg_file=$(mktemp)
  echo "fix: resolve null pointer exception" > "${msg_file}"
  if output=$(bash "${hook}" "${msg_file}" 2>&1); then
    pass "Valid message: 'fix: resolve null pointer exception' accepted"
  else
    fail "Valid scopeless message should pass"
  fi
  rm -f "${msg_file}"
  cleanup_test_repo

  # Test: Invalid message (no type prefix)
  setup_test_repo
  msg_file=$(mktemp)
  echo "fixed stuff" > "${msg_file}"
  if output=$(bash "${hook}" "${msg_file}" 2>&1); then
    fail "Invalid message 'fixed stuff' should be rejected"
  else
    if echo "${output}" | grep -qi "error\|fail\|invalid\|does not match"; then
      pass "Invalid message: 'fixed stuff' correctly rejected"
    else
      pass "Invalid message: rejected with exit code 1"
    fi
  fi
  rm -f "${msg_file}"
  cleanup_test_repo

  # Test: Empty commit message
  setup_test_repo
  msg_file=$(mktemp)
  echo "" > "${msg_file}"
  if output=$(bash "${hook}" "${msg_file}" 2>&1); then
    fail "Empty message should be rejected"
  else
    pass "Empty message: correctly rejected"
  fi
  rm -f "${msg_file}"
  cleanup_test_repo

  # Test: the ticket prefix must not let a message skip the description rules.
  # The prefix carries its own colon, so a naive "cut at the first colon" reads
  # the type as the description and the lowercase rule stops firing.
  setup_test_repo
  msg_file=$(mktemp)
  echo "PROJ-42: feat: Add login" > "${msg_file}"
  if output=$(bash "${hook}" "${msg_file}" 2>&1); then
    fail "Ticket prefix: uppercase description should be rejected, prefix or not" "$(echo "${output}" | tail -3)"
  else
    if echo "${output}" | grep -qi "start with lowercase"; then
      pass "Ticket prefix: 'PROJ-42: feat: Add login' still flagged for uppercase"
    else
      fail "Ticket prefix: rejected but not for the uppercase description" "$(echo "${output}" | tail -3)"
    fi
  fi
  rm -f "${msg_file}"
  cleanup_test_repo

  # Test: Message too long (config max_length is 72)
  setup_test_repo
  msg_file=$(mktemp)
  echo "feat: this is a very long commit message that exceeds the maximum allowed length of seventy-two characters and should be flagged" > "${msg_file}"
  if output=$(bash "${hook}" "${msg_file}" 2>&1); then
    fail "Long message: 128-char subject should be rejected" "$(echo "${output}" | tail -3)"
  else
    if echo "${output}" | grep -qi "characters (max"; then
      pass "Long message: correctly flagged for exceeding max_length"
    else
      fail "Long message: rejected but not for length" "$(echo "${output}" | tail -3)"
    fi
  fi
  rm -f "${msg_file}"
  cleanup_test_repo

  # Test: Breaking change indicator
  setup_test_repo
  msg_file=$(mktemp)
  echo "feat!: breaking change in API" > "${msg_file}"
  if output=$(bash "${hook}" "${msg_file}" 2>&1); then
    pass "Breaking change: 'feat!: ...' accepted"
  else
    fail "Breaking change format should be valid" "$(echo "${output}" | tail -3)"
  fi
  rm -f "${msg_file}"
  cleanup_test_repo

  # Test: round trip. Both message hooks are enabled by default, so whatever
  # prepare-commit-msg writes must pass commit-msg. With ticket_prefix on and a
  # Jira/Linear branch name, the generated subject carries a "PROJ-42: " prefix
  # -- if the validator rejects that, committing is impossible without
  # --no-verify.
  setup_test_repo
  local generator="${REPO_ROOT}/hooks/prepare-commit-msg/auto-message.sh"
  git checkout --quiet -b "feature/PROJ-42-add-login"
  stage_file "login.js" "function login() { return true; }"
  msg_file=$(mktemp)
  echo "" > "${msg_file}"
  if bash "${generator}" "${msg_file}" "" >/dev/null 2>&1; then
    local round_trip_msg
    round_trip_msg=$(head -1 "${msg_file}")
    if [[ "${round_trip_msg}" != PROJ-42:* ]]; then
      fail "Round trip: generator did not add the ticket prefix" "got: ${round_trip_msg}"
    elif output=$(bash "${hook}" "${msg_file}" 2>&1); then
      pass "Round trip: validator accepts generated '${round_trip_msg}'"
    else
      fail "Round trip: validator rejected the generated message" "got: ${round_trip_msg}"
    fi
  else
    fail "Round trip: generator failed to write a message"
  fi
  rm -f "${msg_file}"
  cleanup_test_repo

  # Test: round trip on a GitHub-issue branch. detect_ticket used to turn
  # gh-456 into "#456", and a leading hash is a comment: git strips it under
  # its default cleanup and read_commit_message drops every '^#' line, so the
  # generated subject was deleted and the user got an empty commit message.
  # The prefix is now GH-456, which needs no new validator pattern because it
  # already matches the Jira/Linear alternative.
  setup_test_repo
  git checkout --quiet -b "fix/gh-456-something"
  stage_file "repair.js" "function repair() { return 1; }"
  msg_file=$(mktemp)
  echo "" > "${msg_file}"
  if bash "${generator}" "${msg_file}" "" >/dev/null 2>&1; then
    local gh_msg
    gh_msg=$(head -1 "${msg_file}")
    if [[ "${gh_msg}" == \#* ]]; then
      fail "GitHub ticket: prefix starts with '#', which git treats as a comment" "got: ${gh_msg}"
    elif [[ "${gh_msg}" != GH-456:* ]]; then
      fail "GitHub ticket: expected a GH-456 prefix" "got: ${gh_msg}"
    elif output=$(bash "${hook}" "${msg_file}" 2>&1); then
      pass "GitHub ticket: validator accepts generated '${gh_msg}'"
    else
      fail "GitHub ticket: validator rejected the generated message" "got: ${gh_msg}"
    fi
  else
    fail "GitHub ticket: generator failed to write a message"
  fi
  rm -f "${msg_file}"
  cleanup_test_repo

  # Test: a message that is entirely comments must say so rather than exiting
  # silently. grep -v '^#' returns 1 when it selects nothing, and under
  # 'set -euo pipefail' that aborted the hook before main() reached its
  # "Commit message is empty." branch, so the user saw only the banner.
  setup_test_repo
  msg_file=$(mktemp)
  printf '#456: fix: repair thing\n' > "${msg_file}"
  if output=$(bash "${hook}" "${msg_file}" 2>&1); then
    fail "All-comment message: should not pass validation" "$(echo "${output}" | tail -3)"
  else
    if echo "${output}" | grep -qi "empty"; then
      pass "All-comment message: reports an empty message instead of failing silently"
    else
      fail "All-comment message: exited non-zero with no explanation" "$(echo "${output}" | tail -3)"
    fi
  fi
  rm -f "${msg_file}"
  cleanup_test_repo
}

# --- Pre-Push Tests ---

test_pre_push() {
  print_test_group "Pre-Push: Security Scan"

  local hook="${REPO_ROOT}/hooks/pre-push/security-scan.sh"

  # Test: Script syntax
  if [[ -f "${hook}" ]]; then
    if bash -n "${hook}" 2>/dev/null; then
      pass "Script syntax is valid"
    else
      fail "Script has syntax errors"
    fi
  else
    fail "Script not found: ${hook}"
    return
  fi

  # Test: Script contains secret patterns
  local pattern_count
  pattern_count=$(grep -c 'SECRET_PATTERNS' "${hook}" || echo "0")
  if [[ "${pattern_count}" -gt 0 ]]; then
    pass "Secret detection: patterns defined in script"
  else
    fail "Secret detection: no patterns found"
  fi

  # Test: Script checks for AWS keys
  if grep -q 'AKIA' "${hook}"; then
    pass "Secret detection: AWS key pattern present"
  else
    fail "Secret detection: missing AWS key pattern"
  fi

  # Test: Script checks for private keys
  if grep -q 'PRIVATE KEY' "${hook}"; then
    pass "Secret detection: private key pattern present"
  else
    fail "Secret detection: missing private key pattern"
  fi

  # Test: Large file detection exists
  if grep -q 'max_file_size\|MAX_FILE_SIZE\|large file\|Large file' "${hook}"; then
    pass "Large file detection: implemented"
  else
    fail "Large file detection: not found"
  fi

  # Test: npm audit integration exists
  if grep -q 'npm audit' "${hook}"; then
    pass "Dependency scanning: npm audit integration present"
  else
    fail "Dependency scanning: npm audit not found"
  fi

  # Tests: the audit tools run outside the repo, so its .npmrc and a committed
  # pip folder are out of reach. Stubs on PATH list the folder they start in.
  setup_test_repo
  local ref_line stub_dir
  stub_dir="${TEST_DIR}/.git/stubs"
  mkdir "${stub_dir}" pip
  # shellcheck disable=SC2016  # expanded by the stubs, not here
  printf '#!/bin/sh\nls -A > "$STUB_DIR/npm-saw"\necho %s\n' \
    "'{\"metadata\":{\"vulnerabilities\":{\"critical\":1}}}'" > "${stub_dir}/npm"
  # shellcheck disable=SC2016
  printf '#!/bin/sh\nls -A > "$STUB_DIR/pip-saw"\necho %s\n' \
    "'{\"dependencies\":[{\"vulns\":[{},{},{}]},{\"vulns\":[]}],\"fixes\":[]}'" > "${stub_dir}/pip-audit"
  chmod +x "${stub_dir}/npm" "${stub_dir}/pip-audit"
  echo '{}' > package-lock.json
  touch requirements.txt
  # shellcheck disable=SC2016  # npm expands the variable, not this test
  printf '%s\n' 'registry=https://registry.npmjs.org/' 'https-proxy=http://127.0.0.1:9/${DUMMY}' > .npmrc
  ref_line=$(commit_and_ref_line "package.json" '{}')
  if output=$(echo "${ref_line}" | STUB_DIR="${stub_dir}" PATH="${stub_dir}:${PATH}" AI_HOOKS_DRY_RUN=0 bash "${hook}" 2>&1); then
    fail "npm audit: a critical vulnerability should block the push" "$(echo "${output}" | tail -3)"
  elif [[ "$(tr '\n' ' ' < "${stub_dir}/npm-saw")" == "package-lock.json package.json " ]]; then
    pass "npm audit: runs on a copy without the repo's .npmrc, critical blocks"
  else
    fail "npm audit: started in a folder holding more than the two package files" "$(tr '\n' ' ' < "${stub_dir}/npm-saw")"
  fi
  if [[ -f "${stub_dir}/pip-saw" ]] && ! grep -qx 'pip' "${stub_dir}/pip-saw"; then
    pass "pip-audit: does not start in the repo, where a pip folder would run"
  else
    fail "pip-audit: not run, or started in the repo"
  fi
  if echo "${output}" | grep -q "pip-audit: 3 vulnerabilities"; then
    pass "pip-audit: counts the vulnerabilities, not the keys of the report"
  else
    fail "pip-audit: wrong count" "$(echo "${output}" | grep pip-audit)"
  fi
  mkdir "${stub_dir}/down"
  printf '#!/bin/sh\nexit 1\n' | tee "${stub_dir}/down/npm" > "${stub_dir}/down/pip-audit"
  chmod +x "${stub_dir}/down/npm" "${stub_dir}/down/pip-audit"
  output=$(echo "${ref_line}" | PATH="${stub_dir}/down:${PATH}" AI_HOOKS_DRY_RUN=0 bash "${hook}" 2>&1) || true
  if [[ "$(echo "${output}" | grep -c "gave no result")" -eq 2 ]] && ! echo "${output}" | grep -q "No dependency vulnerabilities"; then
    pass "Dependency scanning: an audit that fails is reported, not passed"
  else
    fail "Dependency scanning: a failed audit read as no vulnerabilities" "$(echo "${output}" | tail -3)"
  fi
  rm "${stub_dir}/npm-saw"
  # shellcheck disable=SC2016
  echo '@corp:registry=http://127.0.0.1:9/${DUMMY}/' > .npmrc
  output=$(echo "${ref_line}" | STUB_DIR="${stub_dir}" PATH="${stub_dir}:${PATH}" AI_HOOKS_DRY_RUN=0 bash "${hook}" 2>&1) || true
  if [[ ! -f "${stub_dir}/npm-saw" ]] && echo "${output}" | grep -q "npm audit skipped"; then
    pass "npm audit: skipped with a message when the repo sets its own registry"
  else
    fail "npm audit: a private registry in the repo's .npmrc should skip the audit" "$(echo "${output}" | tail -3)"
  fi
  cleanup_test_repo

  # Test: a committed secret is detected and blocks the push.
  # This is the headline behavior of the hook, so assert it end to end rather
  # than grepping the script for pattern literals.
  setup_test_repo
  ref_line=$(commit_and_ref_line "config.js" "const AWS_ACCESS_KEY_ID = '$(fake_aws_key)';")
  if output=$(echo "${ref_line}" | bash "${hook}" 2>&1); then
    fail "Secret scan: a staged AWS key should block the push" "$(echo "${output}" | tail -3)"
  else
    if echo "${output}" | grep -q "CRITICAL"; then
      pass "Secret scan: AWS key in config.js reported CRITICAL and blocked the push"
    else
      fail "Secret scan: exited non-zero but reported no CRITICAL finding" "$(echo "${output}" | tail -3)"
    fi
  fi
  cleanup_test_repo

  # Test: the shipped ignore list is empty, so a secret in a doc still blocks.
  # Wiring hooks.pre-push.ignore up must not quietly shrink what gets scanned.
  setup_test_repo
  ref_line=$(commit_and_ref_line "docs.md" "Example: AWS_ACCESS_KEY_ID = $(fake_aws_key)")
  if output=$(echo "${ref_line}" | bash "${hook}" 2>&1); then
    fail "Default ignore list: a secret in docs.md must still block the push" "$(echo "${output}" | tail -3)"
  else
    if echo "${output}" | grep -q "CRITICAL"; then
      pass "Default ignore list: empty by default, so docs.md is still scanned"
    else
      fail "Default ignore list: exited non-zero but reported no CRITICAL finding" "$(echo "${output}" | tail -3)"
    fi
  fi
  cleanup_test_repo

  # Test: an ignore list belonging to a DIFFERENT hook block must not leak into
  # pre-push. yaml_get_list once ended its outer sed range at '^[^ ]', which
  # only stops at a top-level key, so the range ran past '  pre-commit:' and
  # pre-push inherited that block's ignore list. With pre-push listed first and
  # carrying no ignore of its own, a pre-commit 'ignore: ["*.md"]' silently
  # turned off secret scanning for the whole push.
  setup_test_repo
  cat > .ai-hooks.yml <<'PROBE_EOF'
provider: claude
hooks:
  pre-push:
    enabled: true
    scan_secrets: true
    max_file_size: 5MB
  pre-commit:
    enabled: true
    ignore:
      - "*.md"
PROBE_EOF
  ref_line=$(commit_and_ref_line "notes.md" "Example: AWS_ACCESS_KEY_ID = $(fake_aws_key)")
  if output=$(echo "${ref_line}" | bash "${hook}" 2>&1); then
    fail "Cross-block ignore: a pre-commit ignore list must not disable the pre-push scan" "$(echo "${output}" | tail -3)"
  else
    if echo "${output}" | grep -q "CRITICAL"; then
      pass "Cross-block ignore: pre-push ignores only its own block"
    else
      fail "Cross-block ignore: exited non-zero but reported no CRITICAL finding" "$(echo "${output}" | tail -3)"
    fi
  fi
  cleanup_test_repo

  # Test: a secret in a file matching an opted-in hooks.pre-push.ignore pattern
  # does NOT block. This is the only escape hatch from a false positive in docs
  # or fixtures, so it has to actually work. The pattern comes from the test,
  # not from .ai-hooks.example.yml, so changing the shipped default cannot
  # break this assertion.
  setup_test_repo
  set_pre_push_ignore "docs/**"
  mkdir -p docs
  ref_line=$(commit_and_ref_line "docs/setup.md" "Example: AWS_ACCESS_KEY_ID = $(fake_aws_key)")
  if output=$(echo "${ref_line}" | bash "${hook}" 2>&1); then
    if echo "${output}" | grep -q "CRITICAL"; then
      fail "Ignore list: 'docs/**' was configured but still reported CRITICAL" "$(echo "${output}" | tail -3)"
    else
      pass "Ignore list: secret in docs/setup.md suppressed by configured pattern"
    fi
  else
    fail "Ignore list: 'docs/**' is ignored, so the push should not be blocked" "$(echo "${output}" | tail -3)"
  fi
  cleanup_test_repo

  # Test: falls back to scanning the working tree when git sends no ref lines.
  # Uses </dev/null, not `echo ""` -- a single blank line still enters the read
  # loop, so it never reaches this code path.
  setup_test_repo
  if output=$(bash "${hook}" < /dev/null 2>&1); then
    if echo "${output}" | grep -qi "no push data received"; then
      pass "No push data: falls back to scanning local changes and exits 0"
    else
      fail "No push data: exited 0 but did not take the fallback path" "$(echo "${output}" | tail -3)"
    fi
  else
    fail "No push data: should exit 0 on a clean repo" "$(echo "${output}" | tail -3)"
  fi
  cleanup_test_repo

  local zero_sha="0000000000000000000000000000000000000000"
  local branch_ref sha

  # Test: the first push of a repo (remote sha all zeros, nothing on any
  # remote) scans every pushed commit. The range used to be <sha>~10..<sha>,
  # which does not exist in a short history, so this push passed with a key.
  setup_test_repo
  branch_ref="refs/heads/$(git rev-parse --abbrev-ref HEAD)"
  commit_and_ref_line "keys.js" "const k = '$(fake_aws_key)';" >/dev/null
  commit_and_ref_line "later.js" "const fine = 1;" >/dev/null
  sha=$(git rev-parse HEAD)
  if output=$(echo "${branch_ref} ${sha} ${branch_ref} ${zero_sha}" | bash "${hook}" 2>&1); then
    fail "First push: a key two commits back should block" "$(echo "${output}" | tail -3)"
  elif echo "${output}" | grep -q "CRITICAL.*keys.js:1"; then
    pass "First push: key in an earlier commit found at keys.js:1, push blocked"
  else
    fail "First push: blocked, but the finding did not name keys.js:1" "$(echo "${output}" | tail -5)"
  fi
  cleanup_test_repo

  # Test: a new branch pushed to an existing remote scans only its own
  # commits. A key already on the remote's main is not reported again, and a
  # key added on the branch is.
  setup_test_repo
  local remote_dir
  remote_dir=$(mktemp -d 2>/dev/null || mktemp -d -t 'ai-hooks-remote')
  git init --quiet --bare "${remote_dir}"
  git remote add origin "${remote_dir}"
  commit_and_ref_line "old.js" "const k = '$(fake_aws_key)';" >/dev/null
  git push --quiet --no-verify origin HEAD 2>/dev/null
  git checkout --quiet -b feature/clean
  commit_and_ref_line "clean.js" "const fine = 1;" >/dev/null
  sha=$(git rev-parse HEAD)
  if output=$(echo "refs/heads/feature/clean ${sha} refs/heads/feature/clean ${zero_sha}" | bash "${hook}" 2>&1); then
    pass "New branch: a key already on the remote is not re-reported"
  else
    fail "New branch: only clean.js is new, but the push was blocked" "$(echo "${output}" | tail -5)"
  fi
  commit_and_ref_line "new.js" "token = '$(fake_github_token)'" >/dev/null
  sha=$(git rev-parse HEAD)
  if output=$(echo "refs/heads/feature/clean ${sha} refs/heads/feature/clean ${zero_sha}" | bash "${hook}" 2>&1); then
    fail "New branch: a GitHub token added on the branch should block" "$(echo "${output}" | tail -3)"
  elif echo "${output}" | grep -q "CRITICAL.*new.js:1" && ! echo "${output}" | grep -q "old.js"; then
    pass "New branch: token on the branch found at new.js:1, main's history not rescanned"
  else
    fail "New branch: blocked, but the findings were not exactly new.js:1" "$(echo "${output}" | tail -5)"
  fi
  rm -rf "${remote_dir}"
  cleanup_test_repo

  # Test: current OpenAI key shapes (sk-proj-, with '-' and '_') are detected
  setup_test_repo
  ref_line=$(commit_and_ref_line "openai.py" "OPENAI_API_KEY = '$(fake_openai_project_key)'")
  if output=$(echo "${ref_line}" | bash "${hook}" 2>&1); then
    fail "OpenAI project key: an sk-proj- key should block" "$(echo "${output}" | tail -3)"
  elif echo "${output}" | grep -q "OpenAI Project/Service Key found in openai.py:1"; then
    pass "OpenAI project key: sk-proj- key detected at openai.py:1"
  else
    fail "OpenAI project key: blocked, but not as an OpenAI project key" "$(echo "${output}" | tail -5)"
  fi
  cleanup_test_repo

  # Test: config-file credential shapes added from the benchmark are detected.
  # Values are split so this file does not match the patterns itself.
  local entry case_file case_text case_name
  local -a pattern_cases=(
    "deploy.json|  \"pass""word\": \"hunter2""hunter2\",|Hardcoded Password"
    "git-credentials|https://octo:s3cret""pass@github.com|Password in URL"
    "npmrc|//registry.npmjs.org/:_auth""Token=npm_abcdef""1234567890|npm Auth Token"
    "key.ppk|PuTTY-User-""Key-File-2: ssh-rsa|PuTTY Private Key File"
  )
  for entry in "${pattern_cases[@]}"; do
    case_file="${entry%%|*}"
    case_text="${entry#*|}"
    case_name="${case_text##*|}"
    case_text="${case_text%|*}"
    setup_test_repo
    ref_line=$(commit_and_ref_line "${case_file}" "${case_text}")
    if output=$(echo "${ref_line}" | bash "${hook}" 2>&1); then
      fail "Pattern: ${case_name} in ${case_file} should block" "$(echo "${output}" | tail -3)"
    elif echo "${output}" | grep -q "${case_name} found in ${case_file}:1"; then
      pass "Pattern: ${case_name} detected in ${case_file}"
    else
      fail "Pattern: blocked, but not as ${case_name}" "$(echo "${output}" | grep CRITICAL)"
    fi
    cleanup_test_repo
  done

  # Test: the look-alikes the noise benchmark turned up stay quiet: placeholder
  # proxy credentials, template URLs, and code that merely ends in '_auth'
  setup_test_repo
  ref_line=$(commit_and_ref_line "client.py" "proxy = 'http://user:pass@proxy:8080'
url = f'http://{USER}:{PASSWORD}@example.com/'
old_auth = requests.sessions.get_netrc_auth
this._authToken = options.token")
  if output=$(echo "${ref_line}" | bash "${hook}" 2>&1); then
    pass "Look-alikes: placeholder URL credentials and *_auth code are not flagged"
  else
    fail "Look-alikes: should not block" "$(echo "${output}" | grep CRITICAL)"
  fi
  cleanup_test_repo

  # Test: the reported line number is the line in the file, not in the diff
  setup_test_repo
  ref_line=$(commit_and_ref_line "settings.py" "DEBUG = False
ALLOWED_HOSTS = []
AWS_ACCESS_KEY_ID = '$(fake_aws_key)'")
  if output=$(echo "${ref_line}" | bash "${hook}" 2>&1); then
    fail "Line numbers: the key on line 3 should block" "$(echo "${output}" | tail -3)"
  elif echo "${output}" | grep -q "found in settings.py:3"; then
    pass "Line numbers: key reported at settings.py:3"
  else
    fail "Line numbers: expected settings.py:3" "$(echo "${output}" | grep CRITICAL)"
  fi
  cleanup_test_repo

  # Test: a non-ASCII file name is still scanned. git quotes such paths as
  # octal escapes by default, so they did not work as pathspecs and the file
  # was silently left out. A CJK name has no Unicode decomposition, so macOS
  # file systems cannot rewrite it.
  setup_test_repo
  local cjk_name
  cjk_name="$(printf '\346\227\245').txt"
  ref_line=$(commit_and_ref_line "${cjk_name}" "key = '$(fake_aws_key)'")
  if output=$(echo "${ref_line}" | bash "${hook}" 2>&1); then
    fail "Non-ASCII path: a key in ${cjk_name} should block" "$(echo "${output}" | tail -3)"
  elif echo "${output}" | grep -q "found in ${cjk_name}:1"; then
    pass "Non-ASCII path: key in a non-ASCII file name found and blocked"
  else
    fail "Non-ASCII path: blocked without naming the file" "$(echo "${output}" | grep CRITICAL)"
  fi
  cleanup_test_repo

  # Test: the size check measures the pushed blob. The working-tree copy is
  # deleted here, which the old 'wc -c < file' check skipped entirely.
  setup_test_repo
  cat > .ai-hooks.yml <<'PROBE_EOF'
hooks:
  pre-push:
    enabled: true
    scan_secrets: true
    max_file_size: 1KB
PROBE_EOF
  ref_line=$(commit_and_ref_line "big.txt" "$(head -c 2048 /dev/zero | tr '\0' 'a')")
  rm -f big.txt
  if output=$(echo "${ref_line}" | bash "${hook}" 2>&1); then
    if echo "${output}" | grep -q "Large file detected: big.txt (2 KB)"; then
      pass "Large file: 2 KB blob reported from the commit though the file is gone locally"
    else
      fail "Large file: expected 'big.txt (2 KB)'" "$(echo "${output}" | tail -5)"
    fi
  else
    fail "Large file: a size warning should not block the push" "$(echo "${output}" | tail -3)"
  fi
  cleanup_test_repo

  # Test: a file name with a space is still sized. The sizes come from one
  # 'git cat-file --batch-check' call, which would read "<ref>:big file.txt"
  # as missing if each input line were split at its first space.
  setup_test_repo
  cat > .ai-hooks.yml <<'PROBE_EOF'
hooks:
  pre-push:
    enabled: true
    scan_secrets: true
    max_file_size: 1KB
PROBE_EOF
  ref_line=$(commit_and_ref_line "big file.txt" "$(head -c 2048 /dev/zero | tr '\0' 'a')")
  if output=$(echo "${ref_line}" | bash "${hook}" 2>&1); then
    if echo "${output}" | grep -q "Large file detected: big file.txt (2 KB)"; then
      pass "Large file: name with a space sized from its blob"
    else
      fail "Large file: expected 'big file.txt (2 KB)'" "$(echo "${output}" | tail -5)"
    fi
  else
    fail "Large file: a size warning should not block the push" "$(echo "${output}" | tail -3)"
  fi
  cleanup_test_repo

  # Test: under the pre-commit framework the range arrives as
  # PRE_COMMIT_FROM_REF / PRE_COMMIT_TO_REF, with nothing on stdin
  setup_test_repo
  local from_sha
  from_sha=$(git rev-parse HEAD)
  commit_and_ref_line "fw.js" "const k = '$(fake_aws_key)';" >/dev/null
  if output=$(PRE_COMMIT_FROM_REF="${from_sha}" PRE_COMMIT_TO_REF="$(git rev-parse HEAD)" \
      PRE_COMMIT_REMOTE_NAME="origin" bash "${hook}" < /dev/null 2>&1); then
    fail "pre-commit framework: a key in the FROM..TO range should block" "$(echo "${output}" | tail -3)"
  elif echo "${output}" | grep -q "CRITICAL.*fw.js:1"; then
    pass "pre-commit framework: range read from PRE_COMMIT_FROM_REF/TO_REF, key blocked"
  else
    fail "pre-commit framework: blocked without naming fw.js:1" "$(echo "${output}" | tail -5)"
  fi
  cleanup_test_repo

  # Test: when the push includes the root commit, pre-commit sets no range,
  # only the remote and the local branch. The whole branch is scanned.
  setup_test_repo
  branch_ref="refs/heads/$(git rev-parse --abbrev-ref HEAD)"
  commit_and_ref_line "root.js" "const k = '$(fake_aws_key)';" >/dev/null
  commit_and_ref_line "after.js" "const fine = 1;" >/dev/null
  if output=$(PRE_COMMIT_REMOTE_NAME="origin" PRE_COMMIT_LOCAL_BRANCH="${branch_ref}" \
      bash "${hook}" < /dev/null 2>&1); then
    fail "pre-commit framework first push: the key should block" "$(echo "${output}" | tail -3)"
  elif echo "${output}" | grep -q "CRITICAL.*root.js:1"; then
    pass "pre-commit framework first push: whole branch scanned, key blocked"
  else
    fail "pre-commit framework first push: blocked without naming root.js:1" "$(echo "${output}" | tail -5)"
  fi
  cleanup_test_repo
}

# --- Install/Uninstall Tests ---

test_install() {
  print_test_group "Installation Scripts"

  local install_script="${REPO_ROOT}/scripts/install.sh"
  local uninstall_script="${REPO_ROOT}/scripts/uninstall.sh"

  # Test: Install script syntax
  if bash -n "${install_script}" 2>/dev/null; then
    pass "install.sh: syntax is valid"
  else
    fail "install.sh: syntax errors"
  fi

  # Test: Uninstall script syntax
  if bash -n "${uninstall_script}" 2>/dev/null; then
    pass "uninstall.sh: syntax is valid"
  else
    fail "uninstall.sh: syntax errors"
  fi

  # Test: Install to a test repo
  setup_test_repo
  if output=$(bash "${install_script}" "${REPO_ROOT}" 2>&1); then
    # Verify hooks were installed
    local hooks_installed=0
    local hook_name
    for hook_name in pre-commit prepare-commit-msg commit-msg pre-push; do
      if [[ -f "${TEST_DIR}/.git/hooks/${hook_name}" ]]; then
        hooks_installed=$((hooks_installed + 1))
      fi
    done

    if [[ "${hooks_installed}" -eq 4 ]]; then
      pass "install.sh: all 4 hooks installed"
    else
      fail "install.sh: only ${hooks_installed}/4 hooks installed"
    fi

    # Verify hooks are executable
    if [[ -x "${TEST_DIR}/.git/hooks/pre-commit" ]]; then
      pass "install.sh: hooks are executable"
    else
      fail "install.sh: hooks not marked executable"
    fi

    # Verify config was created
    if [[ -f "${TEST_DIR}/.ai-hooks.yml" ]]; then
      pass "install.sh: .ai-hooks.yml created"
    else
      fail "install.sh: .ai-hooks.yml not created"
    fi
  else
    fail "install.sh: exited with error" "$(echo "${output}" | tail -3)"
  fi

  # Test: Uninstall from the test repo
  if output=$(echo "n" | bash "${uninstall_script}" "${TEST_DIR}" 2>&1); then
    local hooks_remaining=0
    local hook_name
    for hook_name in pre-commit prepare-commit-msg commit-msg pre-push; do
      if [[ -f "${TEST_DIR}/.git/hooks/${hook_name}" ]]; then
        hooks_remaining=$((hooks_remaining + 1))
      fi
    done

    if [[ "${hooks_remaining}" -eq 0 ]]; then
      pass "uninstall.sh: all hooks removed"
    else
      fail "uninstall.sh: ${hooks_remaining} hooks still present"
    fi
  else
    fail "uninstall.sh: exited with error" "$(echo "${output}" | tail -3)"
  fi

  cleanup_test_repo

  # Test: the one-line installer clones the repo and installs into the project
  # it is run from. AI_GIT_HOOKS_REPO points it at a local snapshot of this
  # checkout, so the test needs no network and covers uncommitted changes.
  local get_script="${REPO_ROOT}/scripts/get.sh"
  local source_repo tool_home
  source_repo=$(mktemp -d 2>/dev/null || mktemp -d -t 'ai-hooks-src')
  tool_home="${source_repo}-home"
  cp -R "${REPO_ROOT}/hooks" "${REPO_ROOT}/scripts" "${REPO_ROOT}/.ai-hooks.example.yml" "${source_repo}/"
  git -C "${source_repo}" init --quiet
  git -C "${source_repo}" add -A
  git -C "${source_repo}" -c user.email=t@example.com -c user.name=T commit --quiet -m snapshot

  setup_test_repo
  if output=$(AI_GIT_HOOKS_REPO="${source_repo}" AI_GIT_HOOKS_HOME="${tool_home}" bash "${get_script}" 2>&1); then
    local got=0
    for hook_name in pre-commit prepare-commit-msg commit-msg pre-push; do
      [[ -x "${TEST_DIR}/.git/hooks/${hook_name}" ]] && got=$((got + 1))
    done
    if [[ "${got}" -eq 4 ]] && [[ -d "${tool_home}/.git" ]]; then
      pass "get.sh: cloned to AI_GIT_HOOKS_HOME and installed all 4 hooks"
    else
      fail "get.sh: ${got}/4 hooks installed"
    fi
  else
    fail "get.sh: exited with error" "$(echo "${output}" | tail -3)"
  fi

  # A second run updates the existing clone instead of failing on it
  if output=$(AI_GIT_HOOKS_REPO="${source_repo}" AI_GIT_HOOKS_HOME="${tool_home}" bash "${get_script}" 2>&1) \
      && echo "${output}" | grep -q "Updating"; then
    pass "get.sh: re-run updates the existing clone"
  else
    fail "get.sh: re-run should update the clone" "$(echo "${output}" | tail -3)"
  fi
  cleanup_test_repo

  # Outside a git repository it stops before cloning anything
  local not_a_repo
  not_a_repo=$(mktemp -d 2>/dev/null || mktemp -d -t 'ai-hooks-norepo')
  if output=$(cd "${not_a_repo}" && GIT_CEILING_DIRECTORIES="${not_a_repo%/*}" \
      AI_GIT_HOOKS_REPO="${source_repo}" AI_GIT_HOOKS_HOME="${not_a_repo}/home" bash "${get_script}" 2>&1); then
    fail "get.sh: should refuse to run outside a git repository"
  elif echo "${output}" | grep -q "Not inside a git repository" && [[ ! -e "${not_a_repo}/home" ]]; then
    pass "get.sh: refuses outside a git repository without cloning"
  else
    fail "get.sh: wrong failure outside a git repository" "$(echo "${output}" | tail -3)"
  fi
  rm -rf "${source_repo}" "${tool_home}" "${not_a_repo}"
}

# --- Config File Tests ---

test_config() {
  print_test_group "Configuration"

  # Test: Example config exists
  if [[ -f "${REPO_ROOT}/.ai-hooks.example.yml" ]]; then
    pass "Example config file exists"
  else
    fail "Example config file missing"
    return
  fi

  # Test: Example config has all expected sections
  local config="${REPO_ROOT}/.ai-hooks.example.yml"

  if grep -q "^provider:" "${config}"; then
    pass "Config: 'provider' key present"
  else
    fail "Config: missing 'provider' key"
  fi

  if grep -q "pre-commit:" "${config}"; then
    pass "Config: pre-commit section present"
  else
    fail "Config: missing pre-commit section"
  fi

  if grep -q "prepare-commit-msg:" "${config}"; then
    pass "Config: prepare-commit-msg section present"
  else
    fail "Config: missing prepare-commit-msg section"
  fi

  if grep -q "commit-msg:" "${config}"; then
    pass "Config: commit-msg section present"
  else
    fail "Config: missing commit-msg section"
  fi

  if grep -q "pre-push:" "${config}"; then
    pass "Config: pre-push section present"
  else
    fail "Config: missing pre-push section"
  fi

  # Test: every entry in the pre-commit framework manifest is a script that
  # exists and is executable, one per hook in hooks/
  local manifest="${REPO_ROOT}/.pre-commit-hooks.yaml"
  local entries entry missing=0 entry_count=0 hook_count
  entries=$(grep '^ *entry:' "${manifest}" 2>/dev/null | sed 's/^ *entry: *//' || true)
  while IFS= read -r entry; do
    [[ -z "${entry}" ]] && continue
    entry_count=$((entry_count + 1))
    [[ -x "${REPO_ROOT}/${entry}" ]] || missing=$((missing + 1))
  done <<< "${entries}"
  hook_count=$(find "${REPO_ROOT}/hooks" -name '*.sh' | wc -l | tr -d ' ')
  if [[ "${entry_count}" -eq "${hook_count}" ]] && [[ "${missing}" -eq 0 ]]; then
    pass "pre-commit manifest: ${entry_count} entries, all executable hook scripts"
  else
    fail "pre-commit manifest: ${entry_count} entries for ${hook_count} hooks, ${missing} missing or not executable"
  fi
}

# --- Summary ---

print_summary() {
  echo ""
  echo -e "${BOLD}${BLUE}======================================${RESET}"
  echo -e "${BOLD}${BLUE}  Test Results${RESET}"
  echo -e "${BOLD}${BLUE}======================================${RESET}"
  echo ""
  echo -e "  Total:  ${TESTS_RUN}"
  echo -e "  Passed: ${GREEN}${TESTS_PASSED}${RESET}"
  echo -e "  Failed: ${RED}${TESTS_FAILED}${RESET}"
  echo ""

  if [[ "${TESTS_FAILED}" -eq 0 ]]; then
    echo -e "  ${GREEN}${BOLD}All tests passed!${RESET}"
  else
    echo -e "  ${RED}${BOLD}${TESTS_FAILED} test(s) failed.${RESET}"
  fi
  echo ""
}

# --- Main ---

main() {
  print_header

  echo -e "${DIM}Running in dry-run mode (AI_HOOKS_DRY_RUN=1)${RESET}"
  echo -e "${DIM}Test filter: ${FILTER}${RESET}"

  case "${FILTER}" in
    pre-commit)
      test_pre_commit
      ;;
    prepare-commit-msg)
      test_prepare_commit_msg
      ;;
    commit-msg)
      test_commit_msg
      ;;
    pre-push)
      test_pre_push
      ;;
    install)
      test_install
      ;;
    config)
      test_config
      ;;
    all)
      test_config
      test_pre_commit
      test_prepare_commit_msg
      test_commit_msg
      test_pre_push
      test_install
      ;;
    *)
      echo -e "${RED}Unknown test filter: ${FILTER}${RESET}"
      echo "Usage: $0 [all|pre-commit|prepare-commit-msg|commit-msg|pre-push|install|config]"
      exit 1
      ;;
  esac

  print_summary

  # Exit with failure if any tests failed
  if [[ "${TESTS_FAILED}" -gt 0 ]]; then
    exit 1
  fi
}

# Ensure cleanup on exit
trap cleanup_test_repo EXIT

main
