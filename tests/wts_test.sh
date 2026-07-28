#!/usr/bin/env bash
# Portable integration tests for wts.
# Works on bash 3.2+.
# Usage: bash tests/wts_test.sh

set -euo pipefail

WTS="./wts"

if [[ ! -x "$WTS" ]]; then
  echo "wts script not found or not executable"
  exit 1
fi

MOCK_BIN=""
TEST_ROOT=""
FAILURES=0
TESTS_RUN=0

pass() { TESTS_RUN=$((TESTS_RUN + 1)); printf 'ok %s\n' "$1"; }
fail() { TESTS_RUN=$((TESTS_RUN + 1)); FAILURES=$((FAILURES + 1)); printf 'not ok %s\n  %s\n' "$1" "$2"; }

assert_contains() {
  local name="$1" hay="$2" needle="$3"
  if printf '%s' "$hay" | grep -Fq -- "$needle"; then
    pass "$name"
  else
    fail "$name" "expected to contain: $needle"
  fi
}

assert_not_contains() {
  local name="$1" hay="$2" needle="$3"
  if printf '%s' "$hay" | grep -Fq -- "$needle"; then
    fail "$name" "expected NOT to contain: $needle"
  else
    pass "$name"
  fi
}

setup() {
  TEST_ROOT="$(mktemp -d -t wts-test.XXXXXX)"
  MOCK_BIN="$(mktemp -d -t wts-mock.XXXXXX)"

  # Simple, very portable gh mock.
  cat > "$MOCK_BIN/gh" <<'MOCKGH'
#!/usr/bin/env bash
set -euo pipefail

if [[ "${1:-}" == "auth" && "${2:-}" == "status" ]]; then
  exit 0
fi

if [[ "${1:-}" == "pr" && "${2:-}" == "list" ]]; then
  # wts queries one branch at a time (--head). Emit the matching PR as
  #   "<number>\t<pr_state>\t<review_status>"
  head=""
  shift 2
  while [[ $# -gt 0 ]]; do
    case "$1" in --head) head="$2"; shift 2 ;; *) shift ;; esac
  done
  case "$head" in
    feat-open-pr)   printf '%d\t%s\t%s\n' 42 OPEN   review_required ;;
    feat-dirty-pr)  printf '%d\t%s\t%s\n' 45 OPEN   review_required ;;
    feat-ready-pr)  printf '%d\t%s\t%s\n' 43 OPEN   ready ;;
    feat-merged-pr) printf '%d\t%s\t%s\n' 44 MERGED merged ;;
    main)           printf '%d\t%s\t%s\n' 99 MERGED merged ;;  # stray PR on default branch
  esac
  exit 0
fi

echo "mock gh: unsupported $*" >&2
exit 1
MOCKGH
  chmod +x "$MOCK_BIN/gh"
  export PATH="$MOCK_BIN:$PATH"

  # Create real git repo + worktrees
  mkdir -p "$TEST_ROOT/repo"
  (
    cd "$TEST_ROOT/repo"
    git init -q -b main
    git config user.email t@t
    git config user.name t
    echo hello > README.md
    git add README.md
    git commit -q -m init
  )

  # open pr scenario
  (cd "$TEST_ROOT/repo" && git checkout -q -b feat-open-pr && git commit -q --allow-empty -m wip)
  (cd "$TEST_ROOT/repo" && git checkout -q main && git worktree add -q "$TEST_ROOT/wt-open" feat-open-pr)

  # dirty
  (cd "$TEST_ROOT/repo" && git checkout -q main && git checkout -q -b feat-dirty)
  (cd "$TEST_ROOT/repo" && git checkout -q main && git worktree add -q "$TEST_ROOT/wt-dirty" feat-dirty)
  echo dirty >> "$TEST_ROOT/wt-dirty/README.md"

  # untracked-only: debris (screenshots, tool caches) must not read as busy
  (cd "$TEST_ROOT/repo" && git checkout -q main && git worktree add -q "$TEST_ROOT/wt-untracked" -b feat-untracked)
  mkdir -p "$TEST_ROOT/wt-untracked/.serena"
  echo cache > "$TEST_ROOT/wt-untracked/.serena/cache.json"
  echo png > "$TEST_ROOT/wt-untracked/shot-1.png"
  echo png > "$TEST_ROOT/wt-untracked/shot-2.png"

  # tracked modification alongside untracked debris -> the tracked edit wins
  (cd "$TEST_ROOT/repo" && git checkout -q main && git worktree add -q "$TEST_ROOT/wt-mixed" -b feat-mixed)
  echo edited >> "$TEST_ROOT/wt-mixed/README.md"
  echo png > "$TEST_ROOT/wt-mixed/shot-3.png"

  # dirty tree that also has an open PR: the dirt must not hide the PR
  (cd "$TEST_ROOT/repo" && git checkout -q main && git worktree add -q "$TEST_ROOT/wt-dirty-pr" -b feat-dirty-pr)
  echo edited >> "$TEST_ROOT/wt-dirty-pr/README.md"

  # ahead
  (cd "$TEST_ROOT/repo" && git checkout -q main && git checkout -q -b feat-ahead && echo x > x.txt && git add x.txt && git commit -q -m ahead)
  (cd "$TEST_ROOT/repo" && git checkout -q main && git worktree add -q "$TEST_ROOT/wt-ahead" feat-ahead)

  # ready to merge -> should be GREEN
  (cd "$TEST_ROOT/repo" && git checkout -q main && git commit -q --allow-empty -m "ready wip" && git checkout -q -b feat-ready-pr)
  (cd "$TEST_ROOT/repo" && git checkout -q main && git worktree add -q "$TEST_ROOT/wt-ready" feat-ready-pr)

  # merged PR -> should be GREEN (free to reuse)
  (cd "$TEST_ROOT/repo" && git checkout -q main && git checkout -q -b feat-merged-pr && git commit -q --allow-empty -m "merged wip")
  (cd "$TEST_ROOT/repo" && git checkout -q main && git worktree add -q "$TEST_ROOT/wt-merged" feat-merged-pr)

  # path containing a space (regression: porcelain parsing must not split on it)
  (cd "$TEST_ROOT/repo" && git checkout -q main && git worktree add -q "$TEST_ROOT/wt space" -b feat-space)

  # back to main
  (cd "$TEST_ROOT/repo" && git checkout -q main)
}

teardown() {
  [[ -n "${TEST_ROOT:-}" ]] && rm -rf "$TEST_ROOT"
  [[ -n "${MOCK_BIN:-}" ]] && rm -rf "$MOCK_BIN"
}
trap teardown EXIT

setup

echo "=== syntax check ==="
bash -n "$WTS" && pass "syntax ok"

# === classify tests via the binary ===
main_out=$("$WTS" --repo "$TEST_ROOT/repo" --no-color 2>/dev/null || true)
assert_contains "main repo reports GREEN" "$main_out" "GREEN"
assert_contains "main worktree labelled base" "$main_out" "base"

# dirty
dirty_out=$("$WTS" --repo "$TEST_ROOT/wt-dirty" --no-color 2>/dev/null || true)
assert_contains "dirty -> RED" "$dirty_out" "RED"
assert_contains "dirty state label" "$dirty_out" "uncommitted"

# ahead
ahead_out=$("$WTS" --repo "$TEST_ROOT/wt-ahead" --no-color 2>/dev/null || true)
assert_contains "ahead -> RED" "$ahead_out" "RED"
assert_contains "ahead state label" "$ahead_out" "ahead"

# untracked-only debris must stay GREEN and get its own state label.
# --repo always lists every worktree, so pick out the row under test — other
# rows legitimately say "uncommitted" and would satisfy a whole-output match.
untracked_out=$("$WTS" --repo "$TEST_ROOT/wt-untracked" --no-color 2>/dev/null || true)
untracked_row=$(printf '%s\n' "$untracked_out" | grep 'wt-untracked' || true)
assert_contains "untracked-only -> GREEN" "$untracked_row" "GREEN"
assert_contains "untracked-only state label" "$untracked_row" "3 untracked"
assert_not_contains "untracked-only is not 'uncommitted'" "$untracked_row" "uncommitted"

# a modified tracked file outranks untracked debris in the same worktree
mixed_out=$("$WTS" --repo "$TEST_ROOT/wt-mixed" --no-color 2>/dev/null || true)
mixed_row=$(printf '%s\n' "$mixed_out" | grep 'wt-mixed' || true)
assert_contains "tracked edit beside debris -> RED" "$mixed_row" "RED"
assert_contains "tracked edit counted alone" "$mixed_row" "1 uncommitted"
mixed_json=$("$WTS" --repo "$TEST_ROOT/wt-mixed" --json 2>/dev/null || true)
assert_contains "json keeps both counts separate" "$mixed_json" "1 uncommitted, 1 untracked"

# a dirty tree stays RED, but must still surface its open PR
dirtypr_out=$("$WTS" --repo "$TEST_ROOT/wt-dirty-pr" --no-color 2>/dev/null || true)
dirtypr_row=$(printf '%s\n' "$dirtypr_out" | grep 'wt-dirty-pr' || true)
assert_contains "dirty tree with PR stays RED" "$dirtypr_row" "RED"
assert_contains "dirty tree with PR reports the dirt" "$dirtypr_row" "1 uncommitted"
assert_contains "dirty tree with PR still shows the PR" "$dirtypr_row" "PR open"

# open PR
(cd "$TEST_ROOT/wt-open" && git checkout -q feat-open-pr 2>/dev/null || true)
pr_out=$("$WTS" --repo "$TEST_ROOT/wt-open" --no-color 2>/dev/null || true)
assert_contains "open pr -> YELLOW" "$pr_out" "YELLOW"
assert_contains "open pr state label" "$pr_out" "PR open"
pr_json=$("$WTS" --repo "$TEST_ROOT/wt-open" --json 2>/dev/null || true)
assert_contains "json mentions PR 42" "$pr_json" "42"
assert_contains "json shows review status" "$pr_json" "review needed"

# ready to merge -> GREEN (not YELLOW)
ready_out=$("$WTS" --repo "$TEST_ROOT/wt-ready" --no-color 2>/dev/null || true)
assert_contains "ready to merge -> GREEN" "$ready_out" "GREEN"
assert_contains "ready state label" "$ready_out" "PR ready"

# merged PR -> GREEN, free to reuse
merged_out=$("$WTS" --repo "$TEST_ROOT/wt-merged" --no-color 2>/dev/null || true)
assert_contains "merged pr -> GREEN" "$merged_out" "GREEN"
assert_contains "merged state label" "$merged_out" "PR merged"

# full table + summary
full=$("$WTS" --repo "$TEST_ROOT/repo" --no-color 2>/dev/null || true)
assert_contains "has header" "$full" "Worktree"
assert_contains "has summary line" "$full" "Summary:"

# space path (porcelain parsing must keep it intact, not truncate at the space)
assert_contains "space path shown intact" "$full" "wt space"

# free-only
free=$("$WTS" --repo "$TEST_ROOT/repo" --free-only --no-color 2>/dev/null || true)
assert_not_contains "free-only should not show dirty" "$free" "wt-dirty"

# JSON output is well-formed (regression: paths/branches must be escaped)
json_out=$("$WTS" --repo "$TEST_ROOT/repo" --json 2>/dev/null || true)
assert_contains "json has status field" "$json_out" '"status"'
if command -v python3 >/dev/null 2>&1; then
  if printf '%s' "$json_out" | python3 -c 'import sys, json; json.load(sys.stdin)' 2>/dev/null; then
    pass "json parses as valid JSON"
  else
    fail "json parses as valid JSON" "python3 json.load rejected the output"
  fi
fi

# short flags behave like their long forms
short_free=$("$WTS" -r "$TEST_ROOT/repo" -f -n 2>/dev/null || true)
assert_not_contains "short -f hides dirty like --free-only" "$short_free" "wt-dirty"
short_json=$("$WTS" -r "$TEST_ROOT/repo" -j 2>/dev/null || true)
assert_contains "short -j emits JSON like --json" "$short_json" '"status"'

# === edge cases in an isolated repo (behind-only, detached HEAD) ===
EDGE="$TEST_ROOT/edge"
mkdir -p "$EDGE"
(
  cd "$EDGE"
  git init -q -b main
  git config user.email t@t
  git config user.name t
  echo a > f.txt && git add f.txt && git commit -q -m c1
  git checkout -q -b feat-behind          # branch sits at c1
  git checkout -q main
  echo b >> f.txt && git add f.txt && git commit -q -m c2   # main moves ahead
)

# behind-only worktree: clean, just behind default -> GREEN (free to reuse)
(cd "$EDGE" && git worktree add -q "$EDGE-wt-behind" feat-behind)
behind_out=$("$WTS" --repo "$EDGE-wt-behind" --no-color 2>/dev/null || true)
assert_contains "behind-only -> GREEN" "$behind_out" "GREEN"
assert_contains "behind-only reports behind count" "$behind_out" "behind"

# detached HEAD must not crash classification
(cd "$EDGE" && git worktree add -q --detach "$EDGE-wt-detached" main)
det_out=$("$WTS" --repo "$EDGE-wt-detached" --no-color 2>/dev/null || true)
assert_contains "detached HEAD still produces a summary" "$det_out" "Summary:"

# regression: the default branch must stay "base" even if a PR has head=main
# (the gh mock returns a merged PR for head=main; classify must not query it).
BASEPR="$TEST_ROOT/basepr"
mkdir -p "$BASEPR"
(
  cd "$BASEPR"
  git init -q -b main
  git config user.email t@t
  git config user.name t
  echo a > f.txt && git add f.txt && git commit -q -m init
)
basepr_out=$("$WTS" --repo "$BASEPR" --no-color 2>/dev/null || true)
assert_contains "default branch stays base with a stray PR" "$basepr_out" "base"
assert_not_contains "default branch not mislabelled as PR merged" "$basepr_out" "PR merged"

# === a stale local default branch must not inflate the "ahead" count ===
# In a worktree workflow the local default branch is the one you never check
# out, so refs/heads/main goes stale while origin/main keeps moving. A worktree
# cut from the *fresh* origin/main must be reported with only its own commits
# ahead, not with the upstream commits the stale local main happens to lack.
STALE="$TEST_ROOT/stale"
mkdir -p "$STALE"
git init -q --bare -b main "$STALE/remote.git"
git clone -q "$STALE/remote.git" "$STALE/work" 2>/dev/null
(
  cd "$STALE/work"
  git config user.email t@t
  git config user.name t
  echo a > f.txt && git add f.txt && git commit -q -m c1
  git push -q -u origin main
  c1=$(git rev-parse HEAD)

  # Upstream moves on by two commits (teammates merging into main).
  echo b >> f.txt && git commit -q -am c2
  echo c >> f.txt && git commit -q -am c3
  git push -q origin main

  # A feature branch cut from the fresh tip, carrying exactly one own commit.
  git checkout -q -b feat-fresh
  echo d >> f.txt && git commit -q -am feat

  # Rewind the local default branch: origin/main stays at c3, refs/heads/main
  # drops back to c1 — the base checkout nobody has pulled in a while.
  git checkout -q main
  git reset -q --hard "$c1"

  git worktree add -q "$STALE/wt-fresh" feat-fresh
)
stale_out=$("$WTS" --repo "$STALE/wt-fresh" --no-color 2>/dev/null || true)
assert_contains "stale local main: only own commits count as ahead" "$stale_out" "1 ahead"
assert_not_contains "stale local main: upstream commits not counted as ahead" "$stale_out" "3 ahead"

# no gh graceful
OLD_PATH=$PATH
PATH=/usr/bin:/bin
no_gh=$("$WTS" --repo "$TEST_ROOT/repo" --no-color 2>/dev/null || true)
assert_not_contains "no-gh does not explode on login message" "$no_gh" "gh auth login"
PATH=$OLD_PATH

# === docs consistency: every state the code can emit must appear in usage() ===
# State labels live in three places: the elif chain in classify(), the usage()
# heredoc, and README.md. Nothing kept them in sync, which is how "N behind"
# stayed undocumented from the initial commit onwards. Pull the literals out of
# the code and assert --help mentions each one, so the next added state cannot
# quietly skip the docs.
help_out=$("$WTS" --help 2>/dev/null || true)
# Strip ${var} / $var interpolations, then the leftover separators, so
# `state="${dcount} uncommitted"` reduces to the literal `uncommitted` and
# `state="${state}, ${pr_label}"` reduces to nothing and drops out.
state_literals=$(grep -E '^[[:space:]]*(state|pr_label)="' "$WTS" \
  | sed 's/.*="//; s/"$//' \
  | sed 's/[$]{[a-zA-Z_][a-zA-Z_0-9]*}//g; s/[$][a-zA-Z_][a-zA-Z_0-9]*//g' \
  | sed 's/^[ ,]*//; s/[ ,]*$//' \
  | grep -v '^$' \
  | sort -u)
missing=""
while IFS= read -r lit || [[ -n "$lit" ]]; do
  [[ -z "$lit" ]] && continue
  printf '%s' "$help_out" | grep -Fq -- "$lit" || missing="$missing '$lit'"
done <<< "$state_literals"
if [[ -z "$missing" ]]; then
  pass "every state literal is documented in usage()"
else
  fail "every state literal is documented in usage()" "missing from --help:$missing"
fi

echo
printf 'Ran %d tests, %d failures\n' "$TESTS_RUN" "$FAILURES"

[[ $FAILURES -eq 0 ]] && exit 0 || exit 1
