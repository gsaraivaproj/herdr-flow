# Phase: implementation

**STATUS rule.** Change your STATUS only with `hf-status` through Bash, never Write/Edit:
`hf-status set <KEY> field=value [field=value ...]` · `hf-status log <KEY> "text"` · `hf-status get <KEY> [field]`.

Work from the main checkout's `.claude/specs/<KEY>-PLAN.md`. The analysis and the plan are input, not specification: check each claim in the code, and say where you diverge and why.

## Step 0 — worktree and base (before any edit)
- `pwd` and `git branch --show-current` must match STATUS `worktree` and `branch`. Recheck before every edit and every commit. Absolute paths for every write.
- If the plan's base is not the default base: `git status --porcelain` and `git log --oneline <default base>..HEAD` must both be empty; then `git fetch -q origin && git reset --hard <base>`. Not clean: stop and ask.
- Record: `hf-status set <KEY> base=<branch> base_pr="#N (own|<login>)" base_sha=$(git rev-parse <base>)` (default base: `base_pr=null`).
- Setup: whatever the project's README or CLAUDE.md says a fresh checkout needs (local config files copied from the main checkout, dependencies), only for what the plan touches.
- `hf-status log <KEY> "step 0: base <base> @ <sha>"`.

## Execute
- Inline by default; use subagents only when the plan says "Execution: subagents".
- After each step run its "how to verify" (the project's test and lint commands for the touched files).
- Out-of-scope findings are noted for the user; do not fix them.
- **Commits before STOP 3: only local `git commit -m "WIP: …"`** (for rebases). Any other commit, push or PR is blocked by the delivery guard.

## Verification (all before STOP 3)
1. Tests and lint of every touched file green.
2. User-facing changes: check them for real (run the app, open the page, exercise the states the ticket names) and **leave it open** for the user. The user may skip this explicitly; it never moves to after the PR.
3. Optional, for complex changes: a review pass of your own diff.

## STOP 3
`hf-status set <KEY> state=blocked blocker="ready; waiting for your ok to commit/PR"`. Show `git status --short`, a diff summary, test results and what is open to look at. Wait. Questions and other requests during this stop are not an ok.

## Delivery (only on the user's explicit ok)
1. `hf-status set <KEY> delivery=approved state=working blocker=null`.
2. Squash WIP commits into one commit (message per the repo's rules).
3. Run the project's full check; then `git push -u origin <KEY>`.
4. `gh pr create --base <base branch>`: claims carry their proof, "Stacked on #N" when the base is not the default branch.
5. `hf-status set <KEY> prs="#N" phase=pr state=waiting next="PR open; waiting for review/CI"` and follow the instructions it prints.
