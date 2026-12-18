---
name: cleanup
description: Wrap up the current work and clean up what this session left behind, including subagents, agent teams, background tasks, dev and test stacks, worktrees, branches, and temporary files. Use only when the user asks to clean up or wrap up a session, or says "작업 정리해줘", "뒷정리해줘", "worktree랑 브랜치 정리해줘". Not for cleaning up code or comments.
---

# Cleanup

End with nothing left running, the default branch checked out and up to date, and no work lost.

## Rules

- Ours means created in this conversation, by this session or its agents. Anything else in this repository may belong to the user or to another session that is still using it.
- Remove without asking only what is ours and would lose nothing. Put everything else in one list, with what would be lost, and ask once. No answer means keep it.
- Leave everything outside this repository alone, other projects' containers and processes included.
- A refusal from a tool means something would be lost. Look at what it is and ask. Do not get past it with `--force`, `branch -D`, `reset --hard`, `clean`, `stash drop`, or `down -v`.

## Steps

1. **Take stock.** List agents, background tasks, scheduled jobs, `git worktree list`, `git status --short` in every worktree, `git branch -vv`, `git stash list`, open PRs, and this project's containers and dev servers. Mark each as ours or not.
2. **Agents.** Stop them first, so that no file changes during the rest. Wait for one whose result is still needed, and pass on any result the user has not seen. Send teammates a `shutdown_request` with `SendMessage`, and use `TaskStop` for subagents and for teammates that do not answer. Cancel this session's scheduled jobs and monitors.
3. **Work in progress.** Commit finished work to its own branch. For unfinished work, say what remains and ask whether to commit it as is or leave it. Do not commit to the default branch, push, or open a PR unless the user asks.
4. **Stacks.** Stop dev servers with `TaskStop` and containers with `docker compose down` for that project only. Keep volumes and images. Then check that the ports are free, because a stopped shell can leave its child process running.
5. **Worktrees.** Run `git status --short --ignored` in each one first: git deletes ignored files such as `.env` or a local database without warning. On a detached HEAD, also check for commits that no branch holds. Leave the worktree, with `ExitWorktree` if `EnterWorktree` made it, then run `git worktree remove <path>`.
6. **Branches.** Run `git fetch --prune`, switch to the default branch, and `git pull --ff-only`. Delete a branch only when its work is in the default branch, which one of these proves:
   - `git branch --merged origin/<default>` lists it.
   - Its PR or MR is merged and the merged head commit is the branch's tip. Squash and rebase merges need this check, and then `branch -D` is fine.

   `git branch -d` succeeding proves nothing, because it also accepts a branch that was only pushed. Delete the remote branch too when it is ours, unless an open PR uses it as its base.
7. **Temporary files.** Delete the ones this session made, except those the user was pointed to.
8. **Check and report.** Take stock again. Report what was removed and what was kept. For each thing kept, name what only it holds, such as unmerged commits, uncommitted changes, or ignored files, and offer to remove it.
