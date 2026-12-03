# Design notes

The decisions behind Herdr Flow, and what I learned while making them. It was built in conversation with Claude
Code, one decision at a time, then tested in layers before I used it on real tickets.

## Scripts watch, sessions judge

The watcher (`hf-watch`, `hf-probe`) has no LLM. It reads the forge, Jira, the Herdr terminals and a few files, and it
turns changes into events that fire **once per change**: a snapshot per ticket in `state/watch/` remembers what was
already seen. On the first sight of a ticket, *state* events fire when their condition already holds (merged, CI
failing, conflict, Jira done), while *change* events only seed the snapshot (new comments, a foreign push, a moved
base), so a restart never replays history.

The orchestrator is one long-lived Claude session that sleeps between events. It is woken by Herdr when its child, the
watcher, exits after a pass with events, so an idle day costs nothing. The decision about what to do with an event is
the only part that needs a model.

## The state is in files, not in a conversation

The orchestrator's memory is `BOARD.md`, `state/events.log`, `state/waiting.json` and each ticket's STATUS. It rereads
the files an event touches on every wake and never trusts what it remembers. That is what makes compaction safe: the
conversation is disposable, so it can drop a finished ticket entirely, and `hf o` rebuilds everything after a crash
or a reboot.

Each ticket session owns its STATUS (phase, state, blocker, next step, PRs, base, a log) and writes it only through
`hf-status`. A worktree-isolated session can't write into the main checkout with the file tools, and a single writer
also keeps the format stable for the scripts that read it.

## One session per ticket, born with its worktree

`hf a` creates the worktree and the session together, so the session starts in the right folder and `hf r` always
resumes there. The session's name is the ticket number, which is how I already resumed sessions by hand. The phase
changes only when the session decides (the hooks only remind it), and each phase change prints that phase's
instructions (`roles/<phase>.md`), so a session never carries the rules of phases it is not in.

## Three stops, and a hook for the last one

The flow stops for me three times: after the analysis (my answers to its open questions), after the plan (my
approval), and before delivery. Verification happens before STOP 3, with the page open for me to look at.

The first version relied on the role text for STOP 3, and a session read an unrelated request as permission to
commit. So delivery became a hook: in a ticket session, `git push`, `gh pr create` and every commit except a local
`WIP:` one are denied until the STATUS says `delivery: approved`, which is set only on my ok. The exceptions are
exactly the fixes the orchestrator triggers itself (a CI failure that is ours, a conflict), and they are written into
the role, because an agent's own "never auto-push" rule would otherwise block them.

## Act alone on the mechanical, ask on everything else

What the orchestrator does alone is what has one right answer: send the CI failure to the session to classify, send
the conflict, rebase my own stack, answer bots, close a session that has been idle with nothing running, compact at
85%, clean up a done ticket after the checks pass. What it asks about is everything with a person on the other side:
replies to reviewers, a colleague's branch, re-analysing after the ticket changed. Before asking anything it reads the
STATUS, because the session or I may have handled it already.

CI failures are classified before any change (ours, from the base, flaky, environment), and code outside the ticket's
scope is never changed to make CI pass.

## Whose turn is it

Early on the orchestrator asked me about PRs where I had already answered. A PR now carries a *ball*: an unresolved
thread whose last comment is mine waits on the reviewer; a change request is the reviewer's turn once I pushed after
it, or once I have the last word in every one of their threads. Bots never hold the ball. `new_comments` and
`changes_requested` carry it, `review_waiting` fires once when a PR changes hands, and the orchestrator never asks me
about a PR whose ball is the reviewer's.

## Identity: only a label counts

Matching a ticket's terminal by name, number or folder went wrong: a main checkout hosts unrelated Claude sessions, so
the orchestrator once closed a terminal that wasn't the ticket's and reported live sessions as lost. Now the
status-label hook labels a session's own terminal with `ticket=<KEY>` (from the STATUS whose `session` is its session
id), and that label is the only thing that identifies it. No label, no live terminal.

Events by me are marked too (`HF_ME`): my own pushes are not "foreign", my own comments are not events.

## The real turn state

Claude Code reports `working` to Herdr while background tasks run (a dev server, a watch, a subagent), so a session
waiting for me looked busy forever and its queued tasks were never delivered. The hooks now record the turn itself
(`busy` on each prompt, `idle` on Stop) and that file wins over Herdr. Background tasks are counted apart: they don't
make a session busy, but a session with any running is never closed as idle.

## Compaction is part of the lifecycle

Long-lived sessions fill their context. Ticket sessions compact at 85% with a targeted draft (`smart-compact`) instead
of a generic summary; the orchestrator compacts itself at 70% and after every finished ticket, dropping that ticket.
A session can't type `/compact` into itself, so a detached helper waits for the turn to end and types it through
`hc keys`. Those keys are typed one by one, so the instructions are fed to `hc` directly rather than through `xargs`,
which once choked on an apostrophe and silently typed nothing (the test suite now types the orchestrator role's exact
instruction).

## Testing in layers

1. Unit tests for every script and hook, with stubbed `gh`, Jira and Herdr (the ~1,000 checks in `tests/`).
2. Stacks and rebases against local bare remotes.
3. The watcher read-only against real PRs and tickets, checked against known history.
4. The orchestrator with injected events and throwaway keys.
5. One real ticket end to end to STOP 1 before using it every day.

No test pushes, opens a PR, posts a comment or writes to Jira: outward writes go to local remotes, stubs or dry runs.

## Why I dropped the earlier design

Before this I built an MCP server that coordinated a *batch* of tickets: a lead agent created the batch, executor
agents claimed tickets atomically, reported progress, opened stacked PRs and released dependents. It worked as a
coordination layer (atomic claims, dependency and file-overlap checks, about a hundred tests), and building it taught
me most of what is in this design, but using it every day showed the wrong split:

- **The lead was an LLM doing a watcher's job.** It waited passively for reports, didn't notice a stalled executor, and
  needed nudging to treat a refusal as a blocker. Polling and remembering are what scripts do well.
- **Coordination state lived in a server the agents wrote to**, so a `done` reported by an executor released its
  dependents whether or not the work was real. Here the state is files, the watcher reads the forge itself, and a
  ticket is done when Jira says so.
- **It optimised the part that wasn't my bottleneck.** Dispatching tickets in parallel was rarely the problem; the day
  goes to reviews, CI, context and cleanup, which the batch model didn't cover.
- **It needed its own UI**, and the one I used didn't fit how I work. Herdr already shows the terminals; Herdr Flow
  only adds labels, a board and one tab.

So the rule became: keep it simple and grow it gradually. One session per ticket, a script that watches, one session
that decides, and me at the three stops.
