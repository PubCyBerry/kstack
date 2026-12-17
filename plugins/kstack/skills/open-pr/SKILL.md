---
name: open-pr
description: Open a pull request (or GitLab merge request) for the current work, with a conventional title, a short briefing body, and before/after evidence attached. Use when the user asks to open, create, or raise a PR or MR, or says "PR 올려줘", "PR 만들어줘", "MR 생성해줘". Not for reviewing, watching, or merging an existing PR.
---

### Opening a PR

Work on a branch off the default branch, and keep unrelated work out of it. If the work sits on the default branch, create a branch first. Rebase into small, landable commits, and push the branch.

Title: `type(scope): subject`, naming a real symbol when one carries the change. Write the title and body in the language of the repository's recent commit messages. Body: a one-minute briefing under 40 lines with these `##` headings in order, dropping empty ones: `## Why`, `## What changed`, `## Demo`, `## Scope` (what this PR covers and what it leaves out), `## Tradeoffs` (only rejected alternatives a reviewer would otherwise ask about), `## Blast Radius` (what breaks, and for whom, if this change is wrong), `## Verification`. Use the repository's PR template instead when one exists.

Show the change, not just describe it. When it shows on screen or in feel (speed, UI and UX, design, output quality, performance), record one GIF before and one after: check out the base branch in a separate worktree for the before, and use the same page, window size, input and steps for both. Do not cut waits or speed up playback when the change is about speed. Put the two side by side in `## Demo` as a `| Before | After |` table. When a recording cannot show the change, or alongside one for performance work, measure before and after with the same command, input and machine, and put the numbers in `## Verification`; attach a chart image when a table alone is hard to read. Docs, tests and internal cleanup need neither; drop `## Demo`. If recording or measuring is not possible here, say so in `## Verification` rather than skip it silently.

Attach files with the platform CLI; never commit them to a branch to link them.

- GitHub, `gh`: write `![Before](./before.gif)` where each file goes in the body file, then `gh pr create --body-file body.md --attach ./before.gif --attach ./after.gif`. Each reference is rewritten to the uploaded asset; paths resolve from the body file's directory. On an open PR, `gh pr edit <number> --body-file body.md --attach <file>`. If some uploads fail, the PR is still created and the command exits non-zero: check the body.
- GitLab, `glab`: `glab mr create` has no attach flag. Upload each file first with `glab api --method POST projects/:id/uploads --form "file=@./before.gif"`, put the returned `markdown` value in the description file, then `glab mr create --description-file body.md`.

Stack follow-ups by base branch. Open PRs ready, not as drafts: no `--draft` on `gh pr create` or `glab mr create`. Report the PR URL. Opening a PR does not start watching it, and never merges it.
