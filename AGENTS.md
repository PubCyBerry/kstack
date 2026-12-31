# kstack

## Commits and pull requests

- Write commit messages and PR titles as [Conventional Commits](https://www.conventionalcommits.org/): `type(scope): subject`. The `pr-title` workflow lists the allowed types and checks the PR title.
- Squash-merge pull requests. The PR title becomes the commit on `main`, and release-please reads that commit to choose the version and write the changelog.
- Use `feat` and `fix` only for changes that people who install the package will notice. Mark breaking changes with `!`, such as `feat!: subject`.

## Releases

The repository has one version. The Claude Code plugin and the Pi package share it, and a change to either one raises it. Tags use `vX.Y.Z`.

release-please opens a release PR when `main` has releasable commits. Merging that PR updates the version in `plugins/kstack/.claude-plugin/plugin.json` and `package.json`, then creates the tag and the GitHub release.

- Do not add a package to `release-please-config.json` or use a tag prefix such as `pi-`.
- Do not edit version numbers, `CHANGELOG.md` or `.release-please-manifest.json` by hand, and do not create tags or releases by hand.
