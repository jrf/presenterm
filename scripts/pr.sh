#!/usr/bin/env bash
#
# pr.sh - fork maintenance helper for collecting upstream PRs
#
# The upstream project (mfontanini/presenterm) has stalled on merging community
# PRs. This helper makes it easy to inspect, test, and collect those PRs onto an
# integration branch in this fork.
#
# Prereqs (already configured in this repo):
#   - a git remote named `upstream` pointing at github.com/mfontanini/presenterm
#   - upstream fetch refspec `+refs/pull/*/head:refs/remotes/upstream-pr/*`
#     so every PR head is available locally as `upstream-pr/<N>`.
#
# Usage:
#   scripts/pr.sh sync                 # fetch upstream + all PR heads, ff master
#   scripts/pr.sh list                 # list open non-draft PRs (needs curl)
#   scripts/pr.sh status               # mergeability of open PRs vs master
#   scripts/pr.sh show <N>             # summary + diffstat of PR N vs master
#   scripts/pr.sh try <N> [<N>...]     # build a throwaway branch merging PR(s), cargo build
#   scripts/pr.sh take <N> [<N>...]    # merge PR(s) onto the integration branch
#   scripts/pr.sh integration          # print/create the integration branch name
#
# The integration branch (default: fork-integration) is where you accumulate the
# PRs you have decided to keep. Rebuild your usable binary from it any time.
set -euo pipefail

REPO="mfontanini/presenterm"
INTEGRATION_BRANCH="${PRESENTERM_INTEGRATION_BRANCH:-fork-integration}"
API="https://api.github.com/repos/${REPO}"

die() { echo "error: $*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

ensure_ref() {
  local n="$1"
  git rev-parse -q --verify "upstream-pr/${n}" >/dev/null \
    || die "PR #${n} not fetched. Run: scripts/pr.sh sync"
}

cmd_sync() {
  git fetch upstream
  echo "master is at: $(git rev-parse --short master) ($(git log -1 --format=%s master))"
  local behind
  behind=$(git rev-list --count master..upstream/master)
  if [ "$behind" -gt 0 ]; then
    echo "master is $behind commit(s) behind upstream/master."
    echo "fast-forwarding master..."
    git switch master
    git merge --ff-only upstream/master
  else
    echo "master is up to date with upstream."
  fi
}

cmd_list() {
  have curl || die "curl required for 'list'"
  have jq   || die "jq required for 'list'"
  for page in 1 2 3; do
    curl -s "${API}/pulls?state=open&sort=created&direction=asc&per_page=100&page=${page}"
  done | jq -s 'add | map(select(.draft==false)) | .[]
    | "#\(.number)\t\(.created_at[0:10])\t\(.user.login)\t\(.title)"' -r
}

cmd_status() {
  have curl || die "curl required for 'status'"
  have jq   || die "jq required for 'status'"
  local nums
  nums=$(for page in 1 2 3; do
    curl -s "${API}/pulls?state=open&sort=created&direction=asc&per_page=100&page=${page}"
  done | jq -s 'add | map(select(.draft==false)) | .[].number' -r)
  printf "%-6s %-9s %s\n" "PR" "MERGE" "TITLE"
  for n in $nums; do
    if ! git rev-parse -q --verify "upstream-pr/${n}" >/dev/null; then
      printf "#%-5s %-9s %s\n" "$n" "no-ref" "(run sync)"
      continue
    fi
    if git merge-tree --write-tree --no-messages master "upstream-pr/${n}" >/dev/null 2>&1; then
      verdict="CLEAN"
    else
      verdict="CONFLICT"
    fi
    printf "#%-5s %-9s\n" "$n" "$verdict"
  done
}

cmd_show() {
  local n="${1:?usage: pr.sh show <N>}"
  ensure_ref "$n"
  local base
  base=$(git merge-base master "upstream-pr/${n}")
  echo "=== PR #${n} ==="
  git log --oneline "${base}..upstream-pr/${n}"
  echo
  git diff --stat "${base}..upstream-pr/${n}"
}

cmd_try() {
  [ "$#" -ge 1 ] || die "usage: pr.sh try <N> [<N>...]"
  local tmp="try/$(date +%s)"
  git switch -c "$tmp" master >/dev/null 2>&1
  local ok=1
  for n in "$@"; do
    ensure_ref "$n"
    echo ">> merging PR #${n}"
    if ! git merge --no-edit "upstream-pr/${n}"; then
      echo "!! PR #${n} conflicts with the current set; aborting"
      git merge --abort || true
      ok=0
      break
    fi
  done
  if [ "$ok" -eq 1 ]; then
    echo ">> cargo build"
    cargo build --release && echo "BUILD OK" || ok=0
  fi
  git switch master >/dev/null 2>&1
  git branch -D "$tmp" >/dev/null 2>&1
  [ "$ok" -eq 1 ] || die "try failed"
  echo "try succeeded for: $*"
}

cmd_take() {
  [ "$#" -ge 1 ] || die "usage: pr.sh take <N> [<N>...]"
  if ! git rev-parse -q --verify "$INTEGRATION_BRANCH" >/dev/null; then
    echo "creating integration branch '$INTEGRATION_BRANCH' from master"
    git branch "$INTEGRATION_BRANCH" master
  fi
  git switch "$INTEGRATION_BRANCH"
  for n in "$@"; do
    ensure_ref "$n"
    echo ">> merging PR #${n} into ${INTEGRATION_BRANCH}"
    git merge --no-edit -m "Merge upstream PR #${n} into ${INTEGRATION_BRANCH}" "upstream-pr/${n}"
  done
  echo "done. ${INTEGRATION_BRANCH} is at $(git rev-parse --short HEAD)"
}

cmd_integration() {
  echo "$INTEGRATION_BRANCH"
}

sub="${1:-}"; shift || true
case "$sub" in
  sync)        cmd_sync "$@" ;;
  list)        cmd_list "$@" ;;
  status)      cmd_status "$@" ;;
  show)        cmd_show "$@" ;;
  try)         cmd_try "$@" ;;
  take)        cmd_take "$@" ;;
  integration) cmd_integration "$@" ;;
  ""|-h|--help|help)
    sed -n '2,40p' "$0" | sed 's/^# \{0,1\}//'
    ;;
  *) die "unknown command: $sub (try: sync list status show try take)" ;;
esac
