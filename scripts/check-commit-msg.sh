#!/bin/sh
# scripts/check-commit-msg.sh <message-file> | --range <rev-range>
# Commit message rules: Conventional Commits in English, scope when it helps (fix(builder): ..., ci: ...)
# and no AI attribution (no Co-Authored-By trailer, no "Generated with Claude" line). Merge and Revert
# subjects made by git are accepted. Used by .githooks/commit-msg (enable it once with
# `git config core.hooksPath .githooks`) and by .github/workflows/commits.yml on every pushed commit.
set -eu
# A mention of CLAUDE.md or .claude/ is fine: only attribution lines are refused.
ATTRIBUTION_RE='^co-authored-by:|generated (with|by) .*claude|noreply@anthropic\.com'
# Commits are written in English: an accented letter or a French function word in the subject
# is refused (both caught agents writing French subjects in the 2026-12-14 ablation).
FRENCH_RE='[^ -~]| (les|des|du|une|sur|pour|dans|aux|avec|sans|et|le|la|au) '
SUBJECT_RE='^(feat|fix|refactor|perf|docs|test|chore|ci|build|deps|style)(\([a-z0-9/_.-]+\))?!?: .+'

check() { # $1 label, message on stdin
  # git commit -v appends the diff below the scissors line: only the message is checked.
  message=$(sed '/^# -* >8 -*$/,$d')
  subject=$(printf '%s\n' "$message" | sed -n '/^[^#]/{p;q;}')
  case "$subject" in Merge\ *|Revert\ *) return 0 ;; esac
  if ! printf '%s\n' "$subject" | grep -qE "$SUBJECT_RE"; then
    echo "$1: subject is not 'type(scope): description': $subject" >&2
    return 1
  fi
  if printf '%s\n' "$subject" | LC_ALL=C grep -qiE "$FRENCH_RE"; then
    echo "$1: subject is not in English: $subject" >&2
    return 1
  fi
  if printf '%s\n' "$message" | grep -v '^#' | grep -qiE "$ATTRIBUTION_RE"; then
    echo "$1: the message carries an AI attribution (Co-Authored-By or Claude)" >&2
    return 1
  fi
}

if [ "${1:-}" = "--range" ]; then
  range=$2
  # After a force-push the old tip is gone: check the last commit only.
  case "$range" in *..*) git cat-file -e "${range%%..*}^{commit}" 2>/dev/null || range="${range##*..}~1..${range##*..}" ;; esac
  shas=$(git rev-list "$range") || { echo "cannot list commits of $range" >&2; exit 2; }
  failed=0
  for sha in $shas; do
    git log -1 --format=%B "$sha" | check "$(git log -1 --format=%h "$sha")" || failed=1
  done
  exit $failed
fi
check "commit message" < "$1"
