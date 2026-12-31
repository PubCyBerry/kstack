# kstack

## Commits and pull requests

- Write commit messages and PR titles as [Conventional Commits](https://www.conventionalcommits.org/): `type(scope): subject`. The `pr-title` workflow lists the allowed types and checks the PR title.
- Squash-merge pull requests. The PR title becomes the commit on `main`, and release-please reads that commit to choose the version and write the changelog.
- Use `feat` and `fix` only for changes that people who install the package will notice. Mark breaking changes with `!`, such as `feat!: subject`.

## Releases

release-please releases each package separately and opens a release PR when `main` has releasable commits. Merging that PR creates the tag and the GitHub release.

| Path | Package | Tag | Version file |
|---|---|---|---|
| `plugins/kstack` | Claude Code plugin | `vX.Y.Z` | `plugins/kstack/.claude-plugin/plugin.json` |
| `pi` | Pi package | `pi-vX.Y.Z` | `package.json` |

- Do not edit version numbers, `CHANGELOG.md` or `.release-please-manifest.json` by hand, and do not create tags or releases by hand.
- release-please assigns a commit to a package by the paths it changes. A commit that changes only the root `package.json` does not release the Pi package.
