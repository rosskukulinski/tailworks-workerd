# tailworks-workerd

[workerd](https://github.com/cloudflare/workerd) with the patches that
[tailworks](https://github.com/rosskukulinski/tailworks) needs for
replicated Durable Object storage (workerd's cluster mode). tailworks
releases ship this build as `bin/workerd-cluster`, next to the stock
`bin/workerd`, and run it only for workloads in cluster mode. Its design is
tailworks' ADR "Releases ship a patched workerd"
(`docs/design/adr/*patched-workerd.md` in the tailworks repository).

This is not a Cloudflare project. Report problems with these builds to
tailworks, not to workerd.

## What is patched

Each patch adds an opt-in `ClusterConfig` setting. A patched workerd run
with a config that doesn't set it behaves like the stock one.

1. **Keep serving without Durable Objects when a cluster node loses its
   lease** (`degradeOnLeaseLoss`). Without it, a node that can't renew its
   lease exits the process, taking the stateless Worker down with the
   objects (tailworks#696).
2. **Let a cluster instance keep a stable node id across restarts**
   (`nodeId`, or `WORKERD_CLUSTER_NODE_ID`). Without it, a restarted
   process waits out its dead predecessor's lease (tailworks#697).
   From v1.20261219.1 (`-tw.2` on), a restarted process hands the alarms
   it inherits for namespaces it no longer serves to the peers that serve
   them, instead of leaving them unrun.

`patched/v1.20261219.1` (`-tw.3` on) and `patched/v1.20261221.1` also
carry a build fix that those workerd releases lack: boring-sys's bindgen
uses the hermetic clang (`CLANG_PATH`) instead of the runner's
`/usr/bin/clang`, whose host headers otherwise break the Linux builds.
workerd fixed this itself in v1.20261223.1 (cloudflare/workerd@561bff92d),
so `patched/v1.20261223.1` and later don't carry it.

The write-ups (motivation, design, tests) are in tailworks'
`docs/design/upstream/`.

## Branches, tags and releases

| Ref | What it is |
| --- | --- |
| `tailworks` (default) | This README, the build workflow and `rebase.sh`. No workerd source. |
| `patched/v<version>` | workerd's `v<version>` tag plus the patches, one commit each. |
| `v<version>` | workerd's own tag, mirrored as the patches' base. |
| `v<version>-tw.<n>` | A release: build `n` of `patched/v<version>`. |

Each release has, for darwin-arm64, linux-arm64 and linux-amd64:

- `workerd-cluster-<os>-<arch>`: the binary, built with
  workerd's own release configuration for that target
  (`release_macos_arm64`, `release_linux_arm64`, `release_linux_x64`).
  The darwin binary is ad-hoc signed. Built with `--strip=always`, as
  workerd's own releases are.
- `manifest.json`: the workerd version, the commit, each patch's SHA-256
  and each binary's SHA-256 and bazel config.
- `000N-*.patch`: the patches, as `git format-patch` output against
  `v<version>`.
- `SHA256SUMS`.

tailworks pins one release (tag and binary hashes) and checks the hashes
when it fetches the binaries.

## Building a release

Run the **Build patched workerd** workflow (Actions tab, or
`gh workflow run build.yml -R rosskukulinski/tailworks-workerd -f version=<version> -f release=<n>`).
For each target it:

1. runs workerd's cluster tests (`cluster_test`, `cluster-logic_test`,
   `workerd-cli_test`, `workerd-server_test`) in the release configuration;
2. builds `//src/workerd/server:workerd`;
3. checks that the binary runs, reports the pinned version, has both
   changes, is for the right arch, and (Linux) needs no glibc newer than
   2.35;

and then publishes the release. With `publish=false` it only builds and
tests.

## On a workerd version bump

tailworks pins workerd in its `package-lock.json`. When that moves to a
new version:

```sh
git clone https://github.com/rosskukulinski/tailworks-workerd && cd tailworks-workerd
git remote add upstream https://github.com/cloudflare/workerd
git show origin/tailworks:rebase.sh > /tmp/rebase.sh
sh /tmp/rebase.sh <old-version> <new-version>
# resolve any conflicts, then run the cluster tests:
bazel test //src/workerd/server/cluster:cluster_test \
  //src/workerd/server/cluster/logic:cluster-logic_test \
  //src/workerd/server:workerd-cli_test //src/workerd/server/server:workerd-server_test
git push origin patched/v<new-version> v<new-version>
gh workflow run build.yml -R rosskukulinski/tailworks-workerd -f version=<new-version> -f release=1
```

Then update tailworks' pin to the new release
(`scripts/workerd-cluster.json` there). Don't rewrite a published
`patched/v<version>` branch. To change a patch for the same version, add
a commit and release `-tw.<n+1>`.

## Tracking workerd's releases

`sync-upstream.sh` automates the version bump above as far as it can go
without a person. Run it in a clone (with `upstream` set as above) by hand
or on a timer. It:

1. fast-forwards the clone's `tailworks` branch;
2. when workerd publishes a release `v<new>` with no `patched/v<new>`
   yet, cherry-picks the newest `patched/v<old>`'s patches onto it in a
   scratch worktree and, if they apply cleanly, pushes `patched/v<new>`
   and the `v<new>` tag;
3. starts the build workflow for `v<new>` (release 1) once, if there is
   no `v<new>-tw.*` release yet. The workflow runs the cluster tests before
   it builds, so patches that apply but break publish nothing;
4. with `SYNC_BINARY_DIR` set, downloads the newest release's binary for
   the machine it runs on into `$SYNC_BINARY_DIR/<tag>/` (checked against
   `SHA256SUMS`) and points `$SYNC_BINARY_DIR/workerd-cluster` at it.

If the patches conflict, it pushes nothing and reports the conflicting
files (stderr and a macOS notification). Rebase by hand with `rebase.sh`
and push `patched/v<new>` and `v<new>`; the next run starts the build.
It never updates tailworks' pin.

## License

workerd is licensed under the Apache License 2.0 (`LICENSE` on each
`patched/v<version>` branch). The patches are modifications under the
same license; each patch commit states what it changes.
