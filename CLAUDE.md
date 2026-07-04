# CLAUDE.md

Guidance for AI assistants (and humans) working in this repository.

## What this is

`wts` ("worktree status") is a **single-file Bash CLI** that scans a git
repository's worktrees and prints a traffic-light view of which ones are free
for a new coding agent to use. It answers one question at a glance: which
worktree is busy (🔴), which is waiting on review (🟡), and which is free (🟢).

The entire program is one executable script: **`wts`** at the repo root. There
is no build step, no package manager, no dependencies to install. It runs with
`git` alone and uses `gh` (GitHub CLI) opportunistically for PR state.

## Repository layout

```
wts               # the entire program — one Bash script (executable)
tests/wts_test.sh # integration tests: real temp git repos + a gh mock
docs/demo.svg     # static terminal-output demo image used in the README
README.md         # user-facing documentation
LICENSE           # MIT
.gitignore
```

That's the whole project. When you change behavior, the files that matter are
`wts` (the logic), `tests/wts_test.sh` (the tests), and `README.md` (the docs).

## How the program works

`main()` (bottom of `wts`) drives everything. It only runs when the file is
executed directly (`[[ "${BASH_SOURCE[0]}" == "${0}" ]]`), so the script can
also be sourced for testing without side effects. The flow:

1. **Parse args** — `-r/--repo`, `-f/--free-only`, `-j/--json`, `-n/--no-color`,
   `-h/--help`, plus a bare positional repo path.
2. **Resolve the default branch** once via `default_branch()` (uses
   `origin/HEAD`, falling back to `main`/`master`/`develop`).
3. **List worktrees** via `worktree_paths()` (`git worktree list --porcelain`).
   The first entry is always the base/main checkout → stored in `BASE_PATH`.
4. **Classify each worktree in parallel** (`classify()`), capped at 8 concurrent
   jobs, each writing to an index-named temp file so rows reassemble in
   base-first order. A sequential fallback runs if `mktemp` is unavailable.
5. **Count and filter**, then render either the human table (`print_human()`)
   or a JSON array, followed by a `Summary:` line.

### Classification rules (`classify()`)

Each worktree becomes one internal row:
`status FS name FS state FS branch FS path FS info`. The traffic-light priority,
which the tests pin down, is:

1. Dirty working tree → **RED** (`N uncommitted`)
2. Open PR, approved/mergeable → **GREEN** (`PR ready`)
3. Open PR, not yet mergeable → **YELLOW** (`PR open`)
4. Merged PR → **GREEN** (`PR merged`, free to reuse)
5. Clean but commits ahead of default with no PR → **RED** (`N ahead`)
6. Otherwise → **GREEN** (`clean`, `base`, or `N behind`)

The base checkout, when clean and on the default branch, is labelled `base`
(🏠). The default branch deliberately **skips** its PR lookup so a stray PR with
`head=<default>` (e.g. a fork sync) never mislabels the base worktree.

### Key implementation details — preserve these

- **Field separator `FS`** is the unit-separator control char (`$'\037'`), not
  `|`, so branch names/paths containing pipes, spaces, or tabs never collide
  with the delimiter. Keep using `FS`, never a printable separator.
- **PR lookups are targeted and cheap.** `pr_lookup()` runs
  `gh pr list --head <branch>`, so cost scales with the number of worktrees, not
  the repo's total PR count. It **never** requests the `mergeable` field —
  GitHub test-merges the PR for that, which is slow. Don't add it.
- **`gh` is optional.** `gh_ready()` only checks the binary exists (no
  `gh auth status` network round-trip). If `gh` is missing or unauthenticated,
  PR queries fail quietly and the tool degrades to git-only RED/GREEN.
- **Emoji auto-disable** when stdout is not a TTY (`[[ ! -t 1 ]]`), so piped
  output stays parseable.
- **The spinner** writes to stderr only and no-ops unless stderr is a TTY, so
  stdout/JSON stay clean. It's cleared before any stdout is written.
- **JSON is hand-escaped** via `json_escape()` (backslash, quote, tab, newline,
  CR). If you touch JSON output, keep it valid — the tests parse it with
  `python3 json.load`.

## Development workflow

No install, no build. Edit `wts` directly, then:

```bash
bash -n wts             # syntax check — REQUIRED, portability depends on it
bash tests/wts_test.sh  # run the integration suite
./wts                   # try it against the current repo
```

The test suite creates real temporary git repositories and a minimal `gh` mock
(so it needs no GitHub credentials), exercises every status/state, and asserts
on both human and JSON output. It cleans up after itself via an `EXIT` trap.
Add or update a test in `tests/wts_test.sh` for any behavior change.

## Conventions & constraints — read before editing

- **Bash 3.2 compatibility is a hard requirement.** The script must run on stock
  macOS `/bin/bash` (3.2). Avoid Bash 4+ features: no associative arrays, no
  `${var,,}`/`${var^^}` case conversion, no `mapfile`/`readarray`, no `&>>`,
  no negative array indices. Prefer the portable idioms already in the file
  (e.g. `split_two()` instead of here-string reads in hot paths).
- **`set -euo pipefail`** is on. Guard commands that may fail with
  `|| true` / `|| return 0` (as the git and gh helpers already do) so partial
  info never aborts the run. Exit code stays 0 even on partial info.
- **No new dependencies.** git is the only hard requirement; gh is optional and
  must stay optional. Don't reach for `jq` in the script, Python, etc.
- **stdout is the data channel; stderr is for progress/errors.** Keep the
  spinner and diagnostics on stderr so `--json` and piped output remain clean.
- **Keep it self-contained and sourceable** — the `main`-only-on-direct-exec
  guard at the bottom must stay.
- **Match the existing style**: two-space indent, lowercase function names,
  local variables, and the verbose explanatory comments that document *why*
  (portability, performance trade-offs). Keep that comment density.
- When you change flags, states, or output, update **both** `README.md` and the
  `usage()` heredoc in `wts` so they stay in sync.

## Git / contribution notes

- Keep every change bash-3.2 compatible and covered by a test where practical.
- Run `bash -n wts` and `bash tests/wts_test.sh` before committing.
- Licensed under MIT.
