#!/bin/sh
# rebase.sh <old-version> <new-version>: start patched/v<new-version> at
# workerd's v<new-version> tag and cherry-pick patched/v<old-version>'s
# patches onto it, in order. Run it in a clone of this repository with
# workerd as the "upstream" remote. On a conflict, resolve it and run
# `git cherry-pick --continue`; nothing is pushed.
set -eu
[ $# = 2 ] || { echo "usage: rebase.sh <old-version> <new-version>" >&2; exit 2; }
old=$1
new=$2
git fetch --filter=blob:none upstream "refs/tags/v$new:refs/tags/v$new"
git fetch --filter=blob:none origin "refs/tags/v$old:refs/tags/v$old" "refs/heads/patched/v$old:refs/remotes/origin/patched/v$old"
n=$(git rev-list --count "v$old..origin/patched/v$old")
echo "rebase: $n patch(es) from patched/v$old onto v$new"
git switch -c "patched/v$new" "v$new"
git cherry-pick "v$old..origin/patched/v$old"
git log --oneline "v$new..HEAD"
