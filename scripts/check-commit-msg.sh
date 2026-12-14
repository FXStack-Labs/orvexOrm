#!/bin/sh
# scripts/check-commit-msg.sh <message-file> | --range <rev-range>
# Commit message rules: Conventional Commits, scope when it helps (fix(builder): ..., ci: ...)
# and no AI attribution (no Co-Authored-By trailer, no "Generated with Claude" line). Merge and Revert
# subjects made by git are accepted. Used by .githooks/commit-msg (enable it once with
# `git config core.hooksPath .githooks`) and by the CI on every pushed commit.
set -eu
# A mention of CLAUDE.md or .claude/ is fine: only attribution lines are refused.
ATTRIBUTION_RE='^co-authored-by:|generated (with|by) .*claude|noreply@anthropic\.com'
SUBJECT_RE='^(feat|fix|refactor|perf|docs|test|chore|ci|build|deps|style)(\([a-z0-9/_.-]+\))?!?: .+'

check() { # $1 label, message on stdin
  message=$(cat)
  subject=$(printf '%s\n' "$message" | sed -n '/^[^#]/{p;q;}')
  case "$subject" in Merge\ *|Revert\ *) return 0 ;; esac
  if ! printf '%s\n' "$subject" | grep -qE "$SUBJECT_RE"; then
    echo "$1: subject is not 'type(scope): description': $subject" >&2
    return 1
  fi
  if printf '%s\n' "$message" | grep -v '^#' | grep -qiE "$ATTRIBUTION_RE"; then
    echo "$1: the message carries an AI attribution (Co-Authored-By or Claude)" >&2
    return 1
  fi
}

if [ "${1:-}" = "--range" ]; then
  shas=$(git rev-list "$2") || { echo "cannot list commits of $2" >&2; exit 2; }
  failed=0
  for sha in $shas; do
    git log -1 --format=%B "$sha" | check "$(git log -1 --format=%h "$sha")" || failed=1
  done
  exit $failed
fi
check "commit message" < "$1"
