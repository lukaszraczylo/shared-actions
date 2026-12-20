#!/usr/bin/env bash
# Self-test for scripts/renovate-merge.sh: exercises the skip/merge decisions
# against a throwaway git repository with a bare origin.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
script="$here/renovate-merge.sh"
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
    git commit -qm "$4"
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
  local name="$1" setup="$2" base_sha="${3:-$BASE}" branch="deps-autoupdate/$1" out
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

echo "renovate-merge self-test passed"
