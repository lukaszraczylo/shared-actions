#!/usr/bin/env bash
# Decide whether an update branch can be tested, and merge it locally into the
# default branch checkout when it can.
#
# Usage (from the repository checkout, on the default branch):
#   BRANCH=deps-autoupdate/batch BASE_SHA=<run-start default branch sha> \
#     GITHUB_OUTPUT=<output file> scripts/renovate-merge.sh
#
# Writes head, subject and skip (true|false) to GITHUB_OUTPUT.
#
# A branch that does not contain BASE_SHA was not updated or rebased by
# Renovate this run (Renovate skips a branch whose update is pending, for
# example minimumReleaseAge). Testing it would test stale dependencies. A
# branch that someone edited by hand is the exception: Renovate never rebases
# a modified branch, so it is tested even when behind.
set -eu

: "${BRANCH:?BRANCH is required}"
OUT="${GITHUB_OUTPUT:-/dev/stdout}"

# Commits Renovate creates in this workflow are authored by the GitHub Actions bot.
BOT_EMAIL="41898282+github-actions[bot]@users.noreply.github.com"

out() { echo "$1" >> "$OUT"; }

git config user.name "Lukasz Raczylo"
git config user.email "lukasz@raczylo.com"
git fetch origin "$BRANCH"
out "head=$(git rev-parse FETCH_HEAD)"
out "subject=$(git log -1 --format=%s FETCH_HEAD)"

if git merge-base --is-ancestor FETCH_HEAD HEAD; then
  echo "::notice::$BRANCH is already in the default branch."
  out "skip=true"
  exit 0
fi

# Only judge the branch behind while BASE_SHA is still in the default branch's
# history: after a force-push or history rewrite it is no longer an ancestor of
# HEAD, and every freshly rebased branch would look behind.
if [ -n "${BASE_SHA:-}" ] && git cat-file -e -- "${BASE_SHA}^{commit}" 2>/dev/null \
   && git merge-base --is-ancestor -- "$BASE_SHA" HEAD \
   && ! git merge-base --is-ancestor -- "$BASE_SHA" FETCH_HEAD; then
  # Commits on the branch that are not in the default branch.
  authors=$(git log --format=%ae FETCH_HEAD --not HEAD)
  if echo "$authors" | grep -Fxvq "$BOT_EMAIL"; then
    # Someone edited the branch by hand; Renovate cannot rebase it, so test it.
    echo "::notice::$BRANCH is behind the default branch but has hand edits, so it is tested."
  else
    echo "::warning::$BRANCH is behind the default branch (it does not contain $BASE_SHA), so Renovate did not update it this run. Renovate rebases it on a later run once its update is ready."
    out "skip=true"
    exit 0
  fi
fi

if git merge --no-ff --no-commit FETCH_HEAD; then
  # A lockfile that both sides changed merges as text and can be broken. Renovate regenerates it on the next run.
  base=$(git merge-base HEAD FETCH_HEAD)
  stale=""
  for lock in pnpm-lock.yaml package-lock.json yarn.lock; do
    for f in $(git ls-tree -r --name-only FETCH_HEAD | grep -E "(^|/)${lock//./\\.}$"); do
      if ! git diff --quiet "$base" HEAD -- "$f" && ! git diff --quiet "$base" FETCH_HEAD -- "$f"; then stale="$stale $f"; fi
    done
  done
  if [ -n "$stale" ]; then
    git merge --abort
    echo "::warning::$BRANCH and the default branch both changed${stale}. Renovate rebases it on the next run."
    out "skip=true"
  else
    out "skip=false"
  fi
else
  git merge --abort
  echo "::warning::$BRANCH conflicts with the default branch. Renovate rebases it on the next run."
  out "skip=true"
fi
