![go-bump: Bump goversion. Ship releases.](logo-og.png)

# go-bump

[![Actions Status][action-img]][action-url]

[action-img]: https://github.com/bcomnes/go-bump/actions/workflows/test.yml/badge.svg
[action-url]: https://github.com/bcomnes/go-bump/actions/workflows/test.yml

`go-bump` is a GitHub Action wrapper for creating and publishing Go module releases with [`goversion`](https://github.com/bcomnes/goversion).
`goversion` owns the release workflow: version updates, repository configuration (`.config/goversion.json`), the local release commit and tag, publish lifecycle hooks, atomic Git publication, GitHub Release creation and asset uploads, moving major action branches, and Go proxy verification.
`go-bump` adapts that workflow to GitHub Actions by translating action inputs into consumer-pinned `goversion` overrides and supplying GitHub Actions input validation, Git identity, credentials, and step outputs.

## Requirements

`go-bump` requires:

- One selected root or nested Go module per action invocation.
- An attached release branch rather than detached `HEAD`.
- Full Git history and tags.
- Go with tool dependencies enabled.
- `goversion v2.6.0` or newer committed as a Go tool dependency in the selected module.
- A dedicated version file compatible with `goversion`.
- `contents: write` when publication is enabled.

Repositories may contain multiple modules, but each invocation versions and publishes only the module selected by `workdir`.
Go workspaces are not used for module selection.

## Local setup

Pin the release tool once and commit the module changes:

```console
go get -tool github.com/bcomnes/goversion/v2@v2.6.0
git add go.mod go.sum
git commit -m "Add goversion v2.6.0 release tool"
```

The equivalent local release flow is:

```console
go tool github.com/bcomnes/goversion/v2 patch
go test ./...
go tool github.com/bcomnes/goversion/v2 publish
```

Shared release defaults can live in `.config/goversion.json` (or `goversion.json` / `.goversion.json`) so local runs and `go-bump` workflows stay in sync.
Any workflow input set in `with:` overrides the corresponding config file value.
`go-bump` does not install or upgrade `goversion` automatically.

## Example workflow

```yaml
name: Release

on:
  workflow_dispatch:
    inputs:
      version-type:
        description: Version bump
        required: true
        type: choice
        options:
          - patch
          - minor
          - major
          - premajor
          - preminor
          - prepatch
          - prerelease
          - custom
      new-version:
        description: Explicit semantic version for custom, such as 0.1.0 (no leading v)
        required: false
        type: string

permissions:
  contents: write

jobs:
  release:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with:
          ref: ${{ github.event.repository.default_branch }}
          fetch-depth: 0
          persist-credentials: false

      - uses: actions/setup-go@v5
        with:
          go-version-file: go.mod

      - run: go mod download
      - run: go test ./...

      - id: bump
        uses: bcomnes/go-bump@v0
        with:
          version-type: ${{ inputs.version-type }}
          new-version: ${{ inputs.new-version }}
          github-token: ${{ github.token }}
          pre-publish: go test ./...

      - run: echo "Published ${{ steps.bump.outputs.release-tag }}"
```

The initial test run validates the current source.
`pre-publish` validates the exact version commit and tag before `goversion publish` changes remote state.

For a module in a subdirectory, register `goversion` in that module's `go.mod`, point Go setup at it, and select the module with `workdir`. For example, a module under `tools/widget/` can use:

```yaml
- uses: actions/setup-go@v5
  with:
    go-version-file: tools/widget/go.mod

- uses: bcomnes/go-bump@v0
  with:
    workdir: tools/widget
    version-file: internal/version/version.go
    version-type: patch
    github-token: ${{ github.token }}
    pre-publish: make release-validation
```

The action runs from the repository root and invokes `goversion` inside `workdir`.
Version files, additional files, bump files, `post-bump`, `pre-publish`, `post-publish`, release assets, and explicit `config` paths are resolved relative to `workdir`.
For this example, `goversion` creates and publishes a tag such as `tools/widget/v0.1.1`.

For a custom release, select `custom` and provide an unprefixed semantic version:

```text
0.1.0
```

Do not provide a `v`-prefixed Git tag such as `v0.1.0` or `tools/widget/v0.1.0`.
`goversion` derives the canonical tag from the unprefixed version: `0.1.0` becomes `v0.1.0` for a root module or `tools/widget/v0.1.0` for the nested module above.
Use a repository-controlled command only; hook inputs execute trusted shell code.

## Publishing release binaries

With `goversion` v2.6.0 or newer and `go-bump` v0.1.3 or newer, use `.config/goversion.json` to define your local binary release pipeline.
Choose the CI pattern based on whether one runner has the toolchains to build all your targets.

```json
{
  "publish": {
    "timeout": "15m",
    "prePublish": "./scripts/pre-publish-release.sh",
    "releaseAssetsDir": "dist"
  }
}
```

In this example, the repository-owned script builds and packages the binaries into `dist/` before `goversion publish` uploads them to the GitHub Release.
Keep generated archives out of Git (for example, by ignoring `dist/`).

### Single runner: share the local build and upload pipeline

Use this pattern when one runner can build all targets, such as `ubuntu-latest` for pure-Go cross-compilation with `CGO_ENABLED=0`.
A macOS runner can also build native Darwin CGO targets and cross-compile pure-Go Linux targets, provided the build script supports that combination.
In the [example workflow](#example-workflow), choose that runner and replace the `go-bump` step with the one below, omitting the example's `pre-publish` override so CI inherits the build hook and asset directory from the same config as local publication.
Keep validation in the build hook if it must run against the exact release commit.

```yaml
- id: bump
  uses: bcomnes/go-bump@v0
  with:
    version-type: ${{ inputs.version-type }}
    new-version: ${{ inputs.new-version }}
    github-token: ${{ github.token }}
```

### Multiple runners: collect artifacts before publishing (recommended)

Pin a version of `goversion` that supports draft-first publishing for repositories with immutable releases enabled.
The action uses the `goversion` version registered in the consumer module; no new action inputs are needed.

1. **Prepare the release once.** In the `go-bump` job, push the release commit and tag without creating a GitHub Release by using the overrides below.
   If you use `publish: false` instead, the commit and tag remain local until you transfer or push them explicitly.
2. **Build on each runner.** Check out the exact `release-tag` output from the preparation job, build the target archive, and save it using `actions/upload-artifact` with a unique name per target.
   These jobs do not need `contents: write`.
3. **Publish in one dependent job.** Wait for the full matrix to succeed, check out the same tag, download the artifacts into `dist/`, and check that every expected target is present before publishing.
   Use `contents: write` and set `GH_TOKEN` for `gh`.
   Invoke `goversion publish` directly; invoking `go-bump` again would bump the version a second time.

Add these overrides to the preparation job's existing `go-bump` inputs:

```yaml
create-release: 'false'
seed-proxy: 'false'
major-branch: 'false'
run-publish-hooks: 'false'
upload-release-assets: 'false'
```

From the selected module directory in the detached tag checkout, publish with:

```bash
go tool github.com/bcomnes/goversion/v2 publish -tag "$RELEASE_TAG" \
  -no-release=false -major-branch=false -pre-publish= -release-assets-dir dist
```

The empty `-pre-publish` override prevents the local build hook from rebuilding the collected archives.
If your repository has additional configured asset patterns or a post-publish hook, make sure they also apply to the fan-in job or override them there.
If you need to advance a moving major branch, use normal publish mode from the prepared release branch at the exact release commit instead of `-tag`.

### Multiple runners: stage directly to a draft (opt-in)

If builders need to upload directly to GitHub rather than use workflow artifacts, pin a version of `goversion` that supports split publishing.
After preparing the remote tag, have **one coordinator** create the draft with `goversion publish -tag "$RELEASE_TAG" -stage-release` before starting the matrix.
Scope the coordinator's build hooks and asset inputs to any files it owns, or disable them if it only creates the draft.

Each builder checks out that tag and runs `goversion publish -tag "$RELEASE_TAG" -stage-release` with asset inputs scoped to its own uniquely named files.
After all builders succeed, a single dependent job checks out the same tag and runs `goversion publish -tag "$RELEASE_TAG" -finalize-release`, passing one `-expected-release-asset <name>` for each expected upload.
For these explicit-tag commands, pass `-major-branch=false` if the module config enables a moving major branch.
Jobs that stage or finalize the draft need `contents: write` and `GH_TOKEN`.
See the [staged release workflow](https://github.com/bcomnes/goversion#stage-and-finalize-a-multi-host-release-opt-in) for details.

### Multiple runners: publish first (mutable releases only)

Use this pattern only for repositories where published releases remain mutable.
GitHub rejects asset uploads to an immutable release after publication; use artifact fan-in or direct draft staging instead.
Keep the local config above, but set both `run-publish-hooks: 'false'` and `upload-release-assets: 'false'` in the CI release step.
The first clears the configured pre- and post-publish hooks so the release runner does not attempt the local build; the second clears inherited asset paths so publication does not look for a missing `dist/`.
The release job still creates the GitHub Release and publishes the module.
Do not disable GitHub Release creation in this job.

If the release runner needs a lighter pre-publish check, use `pre-publish: go test ./...` **instead of** `run-publish-hooks: 'false'` and keep `upload-release-assets: 'false'`.
A `pre-publish` override does not clear a configured `postPublish` hook, so use this alternative only if the configured post-hook can still run on the release runner (or no post-hook is configured).

Replace the `jobs:` block in the [example workflow](#example-workflow) with the following.
The matrix uses a repository-owned `scripts/build-release-archive.sh` that builds for the current runner and writes the archive to the supplied `ASSET_PATH`; adapt the script and filenames to your project.
The tag is forwarded unchanged so nested-module tags work too.

```yaml
jobs:
  release:
    runs-on: ubuntu-latest
    permissions:
      contents: write
    outputs:
      tag: ${{ steps.bump.outputs.release-tag }}
    steps:
      - uses: actions/checkout@v4
        with:
          ref: ${{ github.event.repository.default_branch }}
          fetch-depth: 0
          persist-credentials: false

      - uses: actions/setup-go@v5
        with:
          go-version-file: go.mod

      - id: bump
        uses: bcomnes/go-bump@v0
        with:
          version-type: ${{ inputs.version-type }}
          new-version: ${{ inputs.new-version }}
          github-token: ${{ github.token }}
          create-release: 'true'
          run-publish-hooks: 'false'
          upload-release-assets: 'false'

  publish-binaries:
    needs: release
    permissions:
      contents: write
    strategy:
      fail-fast: false
      matrix:
        include:
          - runner: ubuntu-latest
            asset: widget-linux.tar.gz
          - runner: macos-latest
            asset: widget-macos.tar.gz
          - runner: windows-latest
            asset: widget-windows.zip
    runs-on: ${{ matrix.runner }}
    env:
      RELEASE_TAG: ${{ needs.release.outputs.tag }}
      ASSET_PATH: dist/${{ matrix.asset }}
    steps:
      - uses: actions/checkout@v4
        with:
          ref: refs/tags/${{ needs.release.outputs.tag }}
          persist-credentials: false

      - uses: actions/setup-go@v5
        with:
          go-version-file: go.mod

      - name: Build and package the tagged source
        shell: bash
        run: bash ./scripts/build-release-archive.sh

      - name: Attach the archive to the existing release
        shell: bash
        env:
          GH_TOKEN: ${{ github.token }}
        run: gh release upload "$RELEASE_TAG" "$ASSET_PATH" --clobber
```

The matrix uploads assets to an existing release; it does not run `goversion publish` from its detached tag checkout.
Use distinct asset names per matrix entry so `--clobber` replaces only that target's archive on retry.
If the binary jobs live in a reusable workflow, pass the same tag as a workflow input.
Avoid also starting the binary workflow on tag pushes if contributors use local `goversion publish` to upload binaries, or local and CI uploads can race to overwrite the same assets.

## Inputs

Optional inputs without a `go-bump` default are forwarded to `goversion` only when explicitly set.
Leaving them unset lets `goversion` load repository defaults from `.config/goversion.json` (or `goversion.json` / `.goversion.json`) before falling back to its own built-in defaults.

### Versioning

| Input | Default | Description |
|---|---|---|
| `version-type` | none | `major`, `minor`, `patch`, `premajor`, `preminor`, `prepatch`, `prerelease`, or `custom` |
| `new-version` | none | Explicit version without a leading `v`, such as `0.1.0`, required for `custom` or when `version-type` is omitted |
| `workdir` | `.` | Repository-relative directory containing the selected module's `go.mod` and pinned `goversion` tool |
| `config` | auto | Optional `goversion` JSON config file relative to `workdir`, passed as `-config` |
| `use-config` | `true` | Optional `true` or `false`; set to `false` to pass `-config=""` and ignore repository config files |
| `version-file` | config / `./version.go` | Version file relative to `workdir`, passed as `-version-file` when set |
| `files` | config | Newline-delimited paths relative to `workdir`, passed as repeated `goversion -file` flags |
| `bump-files` | config | Newline-delimited paths relative to `workdir`, passed as repeated `goversion -bump-file` flags |
| `post-bump` | config | Executable relative to `workdir`, passed to `goversion -post-bump` |
| `skip-docs` | config / `false` | Optional `true` or `false` passed to `goversion -skip-docs` |

`from-git` and `dev` are not action release directives.
Cross-major explicit and prerelease transitions are rejected unless the literal `major` directive can perform the required Go module migration safely.

### Publishing

| Input | Default | Description |
|---|---|---|
| `publish` | `true` | Run `goversion publish` after creating and validating the local release |
| `publish-dry-run` | `false` | Run `goversion publish -dry` without executing publish hooks or changing remote state |
| `remote` | config / `origin` | Git remote passed to `goversion publish -remote` when set |
| `proxy` | config / `https://proxy.golang.org` | Proxy passed to `goversion publish -proxy` when set |
| `publish-timeout` | config / `2m` | Per-command timeout passed to `goversion publish -timeout` when set |
| `create-release` | config / `true` | Optional `true` or `false` forwarded as `-no-release=false` or `-no-release=true` |
| `seed-proxy` | config / `true` | Optional `true` or `false` forwarded as `-no-proxy=false` or `-no-proxy=true` |
| `major-branch` | config / `false` | Optional `true` or `false` forwarded as `-major-branch` to maintain the moving `vN` branch |
| `pre-publish` | config | Trusted shell command forwarded to `goversion publish -pre-publish` |
| `post-publish` | config | Trusted shell command forwarded to `goversion publish -post-publish` |
| `run-publish-hooks` | config / `true` | Optional `true` or `false`; set to `false` to clear configured `pre-publish` and `post-publish` hooks in CI |
| `release-assets` | config | Newline-delimited paths or globs relative to `workdir`, passed as repeated `-release-asset` flags |
| `release-assets-dir` | config | Directory relative to `workdir`, passed to `goversion publish -release-assets-dir` |
| `upload-release-assets` | config / `true` | Optional `true` or `false`; set to `false` to clear configured `release-asset` and `release-assets-dir` defaults in CI |

Set `seed-proxy: false` (or `"publish": {"noProxy": true}` in `.config/goversion.json`) for private modules or releases that must not contact a module proxy.
See [Publishing release binaries](#publishing-release-binaries) for how to combine hook and asset settings in single-runner and matrix workflows.
Publication-only inputs require `publish: true`.

Publication is resumable.
With draft-first `goversion`, rerunning `goversion publish` reuses matching remote refs and resumes a draft before continuing incomplete work such as proxy verification.
For an already published release, it can replace assets with `--clobber` only if the release is mutable.
For an immutable release, it checks configured assets against their published digests without modifying them.

### Identity and credentials

| Input | Default | Description |
|---|---|---|
| `git-username` | `github.actor` | Local release commit author name |
| `git-email` | actor noreply address | Local release commit author email |
| `github-token` | `github.token` | Token used for HTTPS Git authentication and `gh` |

### Publish hooks

`pre-publish` and `post-publish` are delegated directly to `goversion publish` so local releases and CI workflows execute hooks identically.
Hooks run in `workdir` (planned rather than executed under `publish-dry-run: true`) and receive `goversion`'s structured environment variables:

- `GOVERSION_VERSION`
- `GOVERSION_TAG`
- `GOVERSION_COMMIT`
- `GOVERSION_BRANCH`
- `GOVERSION_MODULE_PATH`
- `GOVERSION_DRY_RUN`

GitHub tokens are removed from local versioning (`goversion <bump>` and `-post-bump`).
During `goversion publish`, publish hooks run as trusted repository-controlled commands within the publication environment.

## Outputs

| Output | Description |
|---|---|
| `old-version` | Version before the release |
| `new-version` | Created release version |
| `release-tag` | Exact canonical module tag verified at `HEAD`, such as `v0.1.0` or `go/v0.1.0` |
| `release-commit` | Exact release commit SHA |
| `release-branch` | Attached release branch |
| `published` | `true` after successful non-dry publication |
| `publish-dry-run` | `true` after successful publication preflight |
| `major-branch` | Moving major action branch updated by the release, or empty when disabled |

## Moving major references for GitHub Actions

The `major-branch` feature exists specifically for publishing GitHub Actions that consumers reference as `uses: owner/action@vN`.
Ordinary Go modules do not need a moving major branch and should leave `major-branch` disabled.

Release tags such as `v1.4.2` are immutable.
When a GitHub Action release enables `major-branch`, `goversion` also advances the compatible moving branch, such as `v1`.

Consumers can choose an exact release:

```yaml
uses: bcomnes/go-bump@v1.4.2
```

Or they can receive compatible updates through the moving major branch:

```yaml
uses: bcomnes/go-bump@v1
```

Repository maintainers can find the self-release procedure in [`CONTRIBUTING.md`](CONTRIBUTING.md).

## Publication behavior

`goversion publish`:

1. Validates the selected root or nested module, clean worktree, attached branch, version, and canonical local tag.
2. Atomically pushes only incomplete exact branch and tag refs.
3. With draft-first `goversion`, creates or resumes a draft, uploads configured assets, and publishes the draft only after uploads succeed.
   An already-published immutable release is reused only if any configured assets match their published digests.
4. Seeds and verifies the module through the configured Go proxy.

Missing or unauthenticated `gh` is fatal when GitHub Release creation is enabled and release assets are configured.
Otherwise, standard publishing warns and skips the GitHub Release while continuing publication.
Set `create-release: false` to skip that stage intentionally.
An authenticated `gh` operation that fails remains fatal.

## Recovering a failed publication

`go-bump` does not expose a separate resume mode.
Do not rerun the entire `go-bump` action after it has created a release commit.
A full rerun can calculate the next version instead of resuming the interrupted publication.
Use the consumer-pinned `goversion` tool from the selected module directory to inspect and resume the existing release.

First, fetch the release branch and tags from the repository root:

```console
git fetch --tags origin
git switch <release-branch>
git pull --ff-only origin <release-branch>
```

Check the failed workflow log for the intended version, canonical tag, and commit.
If the exact tag was already pushed, verify that it identifies the branch tip using the reported `release-tag` or `expected-tag` value:

```console
git rev-parse HEAD
git rev-parse <release-tag>^{commit}
```

For example, a module selected with `workdir: go` reports a tag such as `go/v0.1.0`.

If the release commit and tag were created only on the failed runner and were not pushed, change to the selected module directory and recreate that candidate locally with the exact version rather than another relative bump:

```console
cd <workdir>
go tool github.com/bcomnes/goversion/v2 0.1.0
go test ./...
```

Then resume publication directly:

```console
go tool github.com/bcomnes/goversion/v2 publish
```

Use the equivalent publish flags when the action used nondefault settings:

```console
go tool github.com/bcomnes/goversion/v2 publish \
  -remote upstream \
  -proxy https://proxy.example.com \
  -timeout 5m \
  -no-release \
  -no-proxy \
  -major-branch
```

Include only the flags that match the failed action run.
Authenticate Git and `gh` locally before publishing when those stages are enabled.
`goversion publish` reuses matching branch and tag refs and an existing GitHub Release before continuing incomplete stages such as proxy verification or the moving major action branch.
Never delete, move, or recreate a published version tag as automated recovery.

## Development

```console
make all
```

This downloads dependencies, builds the small self-version package, runs Go tests, and runs action integration tests against temporary Git repositories.

## License

MIT

![Go gopher sweeping the workshop](logo-gopher.png)
