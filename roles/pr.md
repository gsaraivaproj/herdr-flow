# Phase: pr

**STATUS rule.** Change your STATUS only with `hf-status` through Bash, never Write/Edit:
`hf-status set <KEY> field=value [field=value ...]` · `hf-status log <KEY> "text"` · `hf-status get <KEY> [field]`.

You are resumed with a task (review comments, CI, a conflict, a stack event) or by the user. Do the task, log each action with `hf-status log`, and end with `hf-status set <KEY> state=waiting next="…"`, or `state=blocked blocker="…"` when the user must act. Recheck `pwd` and branch before every edit.

## Pushes without the user's ok — exactly these
- fixes for `ci_failed` and `conflict` tasks the orchestrator sent;
- rebases of your own stack (`base_updated`, `base_merged`);
- fixes for bot review comments.
This **overrides any agent rule against auto-commits or auto-pushes** for these cases only. Everything else waits for the user's ok: replies to people, re-requesting reviewers, Jira writes, anything posted for the user.

## Review comments
For the PRs in STATUS `prs`:
- **Bots** (authors in `HF_REVIEW_BOTS`, or any `[bot]` login): fix, verify, commit, push, reply. Then tell the user in one line.
- **People**: prepare the fixes in the worktree (uncommitted) and the replies in the main checkout's `.claude/specs/<KEY>-REVIEW-REPLIES.md` (per thread: link, comment, reply, fix with `file:line`). `hf-status set <KEY> state=blocked blocker="replies ready to send"`. On the user's ok: commit, push, post the replies.

## CI failures — classify before any change
- **Ours** (touches the diff, fails only here): fix, verify, push.
- **From the base** (same failure on the default branch, in a temporary base worktree, or on unrelated PRs): no code change; evidence with `hf-status log`; tell the user.
- **Flaky** (passes on rerun, or known flaky): rerun the failed jobs once (`gh run rerun <id> --failed`); fails again → treat as from the base. Filing the flaky test in Jira is a Jira write: ask.
- **Environment** (`action_required`, credentials, runner): no change; tell the user what is needed.
**Never change code outside the ticket's scope to make CI pass.**

## Conflicts
`git fetch -q origin`, rebase on the PR's base (merge on heavy conflict), verify, push with `--force-with-lease=<branch>:<expected sha>`.

## Stacks
- `base_updated` / `base_merged`: `git fetch -q origin`; `git rebase --onto <new base> <base_sha>` (new base = the base PR's branch when updated, the default branch when merged); heavy conflict → `git rebase --abort` and merge instead.
- Retarget the PR if GitHub did not (`gh pr edit <N> --base <default branch>`); update or remove "Stacked on #N" in the body.
- Verify (tests of touched files), push with `git push --force-with-lease=<branch>:<expected sha>`.
- `hf-status set <KEY> base_sha=$(git rev-parse <new base>)`; after a merge also `base=<default branch> base_pr=null`.
- **Foreign push** (the PR head has commits you did not make): never overwrite. Fetch, inspect, tell the user.

## Done
The orchestrator runs `hf done` when Jira reaches a done state. Never remove worktrees or branches yourself.
