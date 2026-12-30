# scripts/bump

The nightly `.github/workflows/bump.yml` uses these two scripts to move
`nix/versions.json` and `packages/openchamber-prebuilt/bun.lock` to the current
upstream releases, build them, and (only if the build passed) open a pull
request.

## Running them by hand

From the repository root, with network access:

```bash
/bin/bash -c '
  # what the workflow does, without pushing anything
  scripts/bump/resolve --out /tmp/bump.json --work /tmp/bump-work
  jq . /tmp/bump.json
'
```

`resolve` writes only the plan and its scratch directory; `apply` is what
touches the tree:

```bash
scripts/bump/apply --plan /tmp/bump.json --file nix/versions.json
git diff -- nix/versions.json packages/openchamber-prebuilt/bun.lock
```

A plan with `"changed": false` is refused by `apply`, so both are safe to run on
a day with no upstream release.

Useful flags:

| flag | effect |
| --- | --- |
| `resolve --openchamber 2.9.0` | resolve a specific openchamber instead of `latest` |
| `apply --body /tmp/pr.md --facts /tmp/facts.json` | render the pull request body from the plan plus measured build results |

There is no flag for opencode: it always follows the `@opencode/client` pin of
the openchamber release being resolved. `packages/openchamber-prebuilt` fails
its `installCheck` when `nix/versions.json` disagrees with that pin, so an
independent bump could not build anyway.

## What the numbers mean

- `hash` — sha256 of the upstream tarball (`nix store prefetch-file`).
- `depsHash` — sha256 of the installed `node_modules` of OpenChamber's runtime
  dependencies. It can only come from Nix: `resolve` builds the dependency
  derivation with a fake hash and takes the hash Nix reports, which is why it
  needs the same Bun the package builds with (`openchamber.passthru.bun`).
- `bun.lock` — regenerated from the new tarball's `package.json` (with
  `devDependencies` removed, matching `packages/openchamber-prebuilt`) with
  `bun install --lockfile-only`. It is only regenerated when the tarball
  actually changed; re-resolving an unchanged tarball would only churn `^`
  ranges against today's registry.
- `bun.minVersion` — a policy floor for the nixpkgs-unstable Bun, not an
  upstream version. `resolve` copies it into the plan so `apply` keeps it in
  `nix/versions.json`; it is raised by hand when the Bun requirement moves.

## Trying a version by hand

Point `--current` at a copy of the versions file with the versions you want to
pretend are live; the scripts then treat that as "what main has":

```bash
jq '.openchamber.version = "2.9.0"' nix/versions.json > /tmp/old.json
scripts/bump/resolve --current /tmp/old.json --out /tmp/bump.json
```