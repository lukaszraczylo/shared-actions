#!/usr/bin/env bash
# Self-test for .github/actions/renovate-merge/renovate-merge.sh: exercises the skip/merge decisions
# against a throwaway git repository with a bare origin.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
script="$here/../.github/actions/renovate-merge/renovate-merge.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

BOT="41898282+github-actions[bot]@users.noreply.github.com"
HUMAN="dev@example.com"

git init -q --bare "$work/origin.git"
git init -q -b main "$work/repo"
cd "$work/repo"
git config user.name tester
git config user.email "$HUMAN"
git remote add origin "$work/origin.git"

commit_as() { # <email> <file> <content> <message>
  echo "$3" > "$2"
  git add "$2"
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL="$1" GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL="$1" \
    git commit -qm "$4" >/dev/null
}

# Reset main and origin to a clean two-commit base: first, second.
reset_base() {
  git checkout -q main
  git reset -q --hard "$BASE"
  git push -q -f origin main
  git branch --list 'deps-autoupdate/*' | while read -r b; do [ -n "$b" ] && git branch -D "$b" >/dev/null; done
}

commit_as "$HUMAN" base.txt base "base"
commit_as "$HUMAN" main.txt moved "main moves"
BASE=$(git rev-parse HEAD)
git push -q origin main

# run_case <name> <setup> [base_sha]
# setup builds branch deps-autoupdate/<name> from the current main; run_case
# then runs the script against it and prints "skip=<value> head=<sha>".
run_case() {
  local name="$1" setup="$2" base_sha="${3-$BASE}" branch="deps-autoupdate/$1" out
  reset_base
  "$setup" "$branch"
  git push -q origin "$branch"
  out="$work/out-$name"
  : > "$out"
  BRANCH="$branch" BASE_SHA="$base_sha" GITHUB_OUTPUT="$out" bash "$script" >"$work/log-$name" 2>&1
  echo "$(grep '^skip=' "$out" | cut -d= -f2) $(grep '^head=' "$out" | cut -d= -f2)"
}

setup_fresh() { # bot commit on top of BASE: contains BASE, tested
  git checkout -q -b "$1" "$BASE"
  commit_as "$BOT" dep.txt v2 "chore(deps): update"
  git checkout -q main
}

setup_stale() { # bot commit on BASE~1, main has BASE: branch lacks BASE, skipped
  git checkout -q -b "$1" "$BASE~1"
  commit_as "$BOT" dep.txt v2 "chore(deps): update"
  git checkout -q main
}

setup_hand_edited() { # bot commit + human commit on BASE~1: behind but tested
  git checkout -q -b "$1" "$BASE~1"
  commit_as "$BOT" dep.txt v2 "chore(deps): update"
  commit_as "$HUMAN" fix.txt fix "fix tests"
  git checkout -q main
}

setup_merged() { # branch already in main: skipped
  git checkout -q -b "$1" "$BASE"
  commit_as "$BOT" dep.txt v2 "chore(deps): update"
  git checkout -q main
  git merge -q --no-ff -m merge "$1"
}

setup_conflict() { # hand-edited branch on BASE~1 that conflicts with main: skipped on conflict
  git checkout -q -b "$1" "$BASE~1"
  commit_as "$BOT" dep.txt v2 "chore(deps): update"
  commit_as "$HUMAN" main.txt branch "hand edit"
  git checkout -q main
}

setup_rewritten_base() { # default branch history rewritten; branch rebased onto new head: tested
  git checkout -q --orphan rewritten
  commit_as "$HUMAN" base.txt newroot "new root"
  commit_as "$HUMAN" main.txt rewritten "main rewritten"
  git branch -q -M rewritten main
  git push -q -f origin main
  git checkout -q -b "$1" main
  commit_as "$BOT" dep.txt v2 "chore(deps): update"
  git checkout -q main
}

check() { # <case> <want> <skip value>
  local name="$1" want="$2" got="$3"
  if [ "$got" != "$want" ]; then
    echo "FAIL $name: want skip=$want got skip=$got" >&2
    cat "$work/log-$name" >&2
    exit 1
  fi
  echo "ok $name skip=$got"
}

res=$(run_case fresh setup_fresh); check fresh false "${res%% *}"
res=$(run_case stale setup_stale); check stale true "${res%% *}"
res=$(run_case edited setup_hand_edited); check edited false "${res%% *}"
res=$(run_case merged setup_merged); check merged true "${res%% *}"
res=$(run_case conflict setup_conflict); check conflict true "${res%% *}"
res=$(run_case badbase setup_stale 0000000000000000000000000000000000000000); check badbase false "${res%% *}"
res=$(run_case emptybase setup_fresh ""); check emptybase false "${res%% *}"
res=$(run_case rewritten setup_rewritten_base); check rewritten false "${res%% *}"

# A fetch failure must fail the step, not merge the wrong checkout.
reset_base
git checkout -q -b deps-autoupdate/unpushed "$BASE"
commit_as "$BOT" dep.txt v2 "chore(deps): update"
git checkout -q main
: > "$work/out-unpushed"
if BRANCH=deps-autoupdate/unpushed BASE_SHA="$BASE" GITHUB_OUTPUT="$work/out-unpushed" \
   bash "$script" >"$work/log-unpushed" 2>&1; then
  echo "FAIL unpushed: fetch failure did not fail the script" >&2
  cat "$work/log-unpushed" >&2
  exit 1
fi
[ ! -s "$work/out-unpushed" ] || { echo "FAIL unpushed: wrote output before failing" >&2; cat "$work/out-unpushed" >&2; exit 1; }
echo "ok unpushed exit nonzero, no output"

echo "renovate-merge self-test passed"
