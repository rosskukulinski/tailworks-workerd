#!/bin/sh
# sync-upstream.sh: track workerd's releases. Run it (by hand or on a
# timer) in a clone of this repository with workerd as the "upstream"
# remote. It:
#
# 1. fast-forwards this checkout's `tailworks` branch;
# 2. finds workerd's latest release v<new>; if there is no
#    patched/v<new> yet, cherry-picks the newest patched/v<old>'s patches
#    onto v<new> (in a scratch worktree, so this checkout is untouched)
#    and pushes patched/v<new> and the v<new> tag;
# 3. starts the build workflow for v<new> (release 1) once, if there is
#    no v<new>-tw.* release yet;
# 4. with SYNC_BINARY_DIR set, downloads the newest release's binary for
#    this machine into $SYNC_BINARY_DIR/<tag>/, checks it against
#    SHA256SUMS, and points $SYNC_BINARY_DIR/latest at it.
#
# On a cherry-pick conflict it pushes nothing, says so (stderr, and a
# macOS notification), and leaves the rebase to a human: see README.md,
# "On a workerd version bump".
set -eu

REPO=${SYNC_REPO:-rosskukulinski/tailworks-workerd}
UPSTREAM=cloudflare/workerd

cd "$(git rev-parse --show-toplevel)"
gitdir=$(git rev-parse --absolute-git-dir)
state=$gitdir/sync-upstream.dispatched
lock=$gitdir/sync-upstream.lock

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') sync-upstream: $*"; }
notify() {
  log "$*" >&2
  command -v osascript >/dev/null 2>&1 &&
    osascript -e "display notification \"$*\" with title \"tailworks-workerd\"" >/dev/null 2>&1 || true
}

rc=0
mkdir "$lock" 2>/dev/null || { log "another sync is running ($lock)"; exit 0; }
scratch=
cleanup() {
  if [ -n "$scratch" ]; then git worktree remove --force "$scratch" 2>/dev/null || true; fi
  rmdir "$lock"
}
trap cleanup EXIT INT TERM

# 1. Keep this checkout current.
git fetch --quiet --prune --tags origin
if [ "$(git branch --show-current)" = tailworks ] && [ -z "$(git status --porcelain --untracked-files=no)" ]; then
  git merge --quiet --ff-only origin/tailworks || log "tailworks has diverged from origin/tailworks; not updating it"
fi

# 2. Rebase the patches onto workerd's latest release.
latest=$(gh api "repos/$UPSTREAM/releases/latest" --jq .tag_name)
new=${latest#v}
echo "$new" | grep -Eqx '1\.[0-9]{8}\.[0-9]+' || { notify "workerd's latest release '$latest' is not a version"; exit 1; }

if git rev-parse --quiet --verify "refs/remotes/origin/patched/v$new" >/dev/null; then
  log "patched/v$new exists"
else
  old=$(git for-each-ref --format='%(refname:lstrip=4)' 'refs/remotes/origin/patched/v*' | sed 's/^v//' | sort -V | tail -1)
  [ -n "$old" ] || { notify "no patched/v* branch to take the patches from"; exit 1; }
  if [ "$(printf '%s\n%s\n' "$old" "$new" | sort -V | tail -1)" = "$old" ]; then
    log "latest workerd release v$new is not newer than patched/v$old; nothing to do"
  else
    log "workerd v$new is out; moving the patches from patched/v$old"
    git fetch --quiet --no-tags --filter=blob:none upstream "refs/tags/v$new:refs/tags/v$new"
    git rev-parse --quiet --verify "refs/tags/v$old" >/dev/null ||
      git fetch --quiet --no-tags --filter=blob:none upstream "refs/tags/v$old:refs/tags/v$old"
    n=$(git rev-list --count "v$old..origin/patched/v$old")
    scratch=$(mktemp -d "${TMPDIR:-/tmp}/tw-sync.XXXXXX")
    rmdir "$scratch"
    git worktree add --quiet --detach "$scratch" "v$new"
    if git -C "$scratch" cherry-pick "v$old..origin/patched/v$old" >/dev/null 2>&1; then
      head=$(git -C "$scratch" rev-parse HEAD)
      git push --quiet origin "$head:refs/heads/patched/v$new" "refs/tags/v$new:refs/tags/v$new"
      git fetch --quiet origin
      notify "pushed patched/v$new ($n patches from patched/v$old)"
    else
      conflicts=$(git -C "$scratch" diff --name-only --diff-filter=U | tr '\n' ' ')
      git -C "$scratch" cherry-pick --abort 2>/dev/null || true
      notify "v$new: the patches from patched/v$old conflict ($conflicts); rebase by hand: sh rebase.sh $old $new"
      rc=1
    fi
  fi
fi

# 3. Build v<new> once.
if git rev-parse --quiet --verify "refs/remotes/origin/patched/v$new" >/dev/null; then
  released=$(gh release list -R "$REPO" --limit 100 --json tagName --jq ".[].tagName | select(startswith(\"v$new-tw.\"))" | head -1)
  if [ -n "$released" ]; then
    log "v$new is released as $released"
  elif grep -qx "$new" "$state" 2>/dev/null; then
    log "build of v$new already started; see https://github.com/$REPO/actions"
  else
    gh workflow run build.yml -R "$REPO" --ref tailworks -f version="$new" -f release=1 -f publish=true
    echo "$new" >> "$state"
    notify "started the build of v$new-tw.1"
  fi
fi

# 4. Fetch the newest release's binary for this machine.
[ -n "${SYNC_BINARY_DIR:-}" ] || exit $rc
case "$(uname -s)-$(uname -m)" in
  Darwin-arm64) target=darwin-arm64 ;;
  Linux-aarch64 | Linux-arm64) target=linux-arm64 ;;
  Linux-x86_64) target=linux-amd64 ;;
  *) log "no release binary for $(uname -s)-$(uname -m)"; exit $rc ;;
esac
tag=$(gh release list -R "$REPO" --limit 100 --json tagName --jq '.[].tagName' | grep -E '^v1\.[0-9]{8}\.[0-9]+-tw\.[0-9]+$' |
  sed 's/-tw\./ /' | sort -V -k1,1 -k2,2n | tail -1 | sed 's/ /-tw./')
[ -n "$tag" ] || { log "no releases yet"; exit $rc; }
dest=$SYNC_BINARY_DIR/$tag
bin=workerd-cluster-$target
if [ ! -x "$dest/$bin" ]; then
  mkdir -p "$dest.partial"
  gh release download "$tag" -R "$REPO" --dir "$dest.partial" --clobber -p "$bin" -p SHA256SUMS -p manifest.json
  (cd "$dest.partial" && grep " $bin\$" SHA256SUMS | shasum -a 256 -c -) >/dev/null ||
    { rm -rf "$dest.partial"; notify "$tag: $bin does not match SHA256SUMS"; exit 1; }
  chmod 755 "$dest.partial/$bin"
  rm -rf "$dest"
  mv "$dest.partial" "$dest"
  notify "downloaded $tag ($target)"
fi
ln -sfn "$tag" "$SYNC_BINARY_DIR/latest"
ln -sfn "$tag/$bin" "$SYNC_BINARY_DIR/workerd-cluster"
log "latest build: $SYNC_BINARY_DIR/workerd-cluster -> $tag"
exit $rc
