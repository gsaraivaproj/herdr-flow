# Herdr Flow

[![CI](https://github.com/gsaraivaproj/herdr-flow/actions/workflows/ci.yml/badge.svg)](https://github.com/gsaraivaproj/herdr-flow/actions/workflows/ci.yml)

One Claude Code session per ticket, from analysis to merge, coordinated by a deterministic watcher and one
orchestrator session, on top of the [Herdr](https://herdr.dev/) terminal.

This is my personal tooling: I use it every day on my own work, with several tickets open at once. It is not a
product. The repository is the base of that setup without anything specific to the places I work: one machine,
GitHub, Jira read-only, and your own ticket prefix.

## The problem

With several tickets in flight, each in its own Claude session, the work that eats the day is not the coding. It is
keeping track: which session is waiting for me, which PR has a new review comment, whose turn it is on that thread,
which CI run failed and whether it was ours, which base branch moved, which session is about to run out of context,
and which finished ticket still has a worktree and a session lying around.

An LLM watching all of that in a loop is slow, expensive and forgets. A script can't decide what to do about a review
comment. Herdr Flow splits the two: **scripts watch and keep state, Claude sessions judge and do the work, and I approve
anything that leaves my machine.**

## How it works

```
                ┌──────────────── hf-watch (script, no LLM) ────────────────┐
                │ every 60 s: sessions, context      every 5 min: PRs, CI,  │
                │ (Herdr terminals, turn files)      reviews, Jira (gh, jq) │
                └──────────────┬────────────────────────────────────────────┘
                               │ events, once per change (state/events.log)
                               ▼
                 Orchestrator (one long-lived Claude session)
            acts alone on the mechanical · asks me on everything else
                               │ hf-task
          ┌────────────────────┼────────────────────┐
          ▼                    ▼                    ▼
   DEMO-41 session      DEMO-42 session      DEMO-43 session      ← one per ticket, in its own worktree
   analysis             implementation       pr
```

Each ticket session moves through the phases and records where it is in a small STATUS file (frontmatter + log),
written only through `hf-status`:

```
analysis ──STOP 1 (my answers)──► plan ──STOP 2 (my approval)──► implementation
   ──► verification ──STOP 3 (my ok to deliver)──► commit + push + PR ──► pr ──► (Jira done) ──► cleanup
```

- **`hf a 42`** creates the worktree (branch `DEMO-42` from your base), the STATUS, and starts the session in the
  analysis phase. It picks a Claude agent from the ticket's epic if you map one (`HF_AGENTS`).
- **The watcher** (`hf-watch` → `hf-probe`) turns what changed into events: `ci_failed`, `new_comments`,
  `changes_requested`, `approved`, `conflict`, `merged`, `base_updated`, `blocker_pr_opened`, `ticket_updated`,
  `ticket_done`, `needs_you`, `idle`, `lost`, `ctx_70`, `ctx_85`, and a few schedules. Each fires once per change;
  snapshots in `state/watch/` remember what was already seen.
- **The orchestrator** wakes on events, reads the files (never its memory), and acts through a handful of tools.

### What runs alone, what asks

| Alone (with a notice) | Asks me first |
|---|---|
| CI failed: the ticket's session classifies it (ours, from the base, flaky, environment) and fixes only ours | Replies to people's review comments (prepared, not sent) |
| Merge conflict, rebase of my own stack after its base moved | A colleague's base PR changed: rebase? |
| Bot review comments: fix, push, reply | A blocker ticket got a PR or merged: re-analyse? |
| Closing a session idle for 30 min with nothing running in the background | The Jira ticket changed: re-analyse? |
| Compacting a session at 85% context | A working session disappeared: resume it? |
| Cleaning up a ticket when Jira says it is done | Anything that commits, pushes or opens a PR before STOP 3 |

It also knows **whose turn it is on a PR**: a thread whose last comment is mine waits on the reviewer, and the
orchestrator never asks me about it; changes requested before my last push are the reviewer's turn too.

### The delivery guard

A `PreToolUse` hook blocks `git push`, `gh pr create` and any `git commit` other than a local `WIP:` commit in a
ticket session until its STATUS says `delivery: approved`. That flag is set only when I give the ok at STOP 3. The
model can explain, verify and leave the page open for me to look at; it can't ship before I say so.

### The ticket lifecycle, including the orchestrator's own context

When Jira moves a ticket to a done state, the watcher emits `ticket_done` and the orchestrator runs `hf done`:

1. It **refuses** (exit 2, nothing touched) if anything would be lost: uncommitted changes, unpushed commits, a PR
   that isn't merged, or another open ticket stacked on this branch.
2. It moves the analysis and plan files from the worktree to the main checkout, stops the dev servers that run in the
   worktree, closes the session (still resumable), removes the worktree and the **local** branch (never the remote),
   and marks the STATUS done.
3. Then the orchestrator **compacts its own context**, dropping everything about that ticket. A session can't run
   `/compact` on itself, so `hf-compact-self` waits for the orchestrator's turn to end and types
   `/compact <instructions>` into its terminal through Herdr.

Ticket sessions get the same treatment at 85% context: the session drafts a targeted compact with the `smart-compact`
skill, saves it, and `hf-compact-session` closes and resumes it with `/compact <draft>`, then delivers anything that
was queued for it.

### Water

Every 30 minutes of work time the watcher emits `water`, and the orchestrator asks how much I drank and keeps the
day's total (`hf-water`). It started as a joke and stayed because it works. It is also the simplest example of the
design: a schedule is just another event.

## Requirements

- [Herdr](https://herdr.dev/) (the `hc` and `herdr-app` CLIs): terminals, labels, tabs, `hc wait`, `hc keys`.
- [Claude Code](https://code.claude.com).
- `gh` (logged in), `jq` 1.7 (the macOS system jq; jq 1.8 fails some checks, not fixed yet), `git`, bash 3.2+, `python3` (for the Jira reader). macOS is what I use; the scripts avoid
  GNU-only flags.
- Jira Cloud is optional: without it there are no `ticket_done` or `ticket_updated` events.

## Install

```bash
git clone https://github.com/gsaraivaproj/herdr-flow ~/.herdr-flow
cp ~/.herdr-flow/config.example.sh ~/.herdr-flow/config.sh   # your ticket regex, repo, base branch, login
bash ~/.herdr-flow/install.sh
```

`install.sh` backs up `~/.claude/settings.json`, registers the hooks (STATUS reminder, label, context guard, delivery
guard, session end), allows `hf-status`, links the commands into `~/.local/bin` and the two skills into
`~/.claude/skills` (never over an existing one), and sets the status line if you have none. The status line records
each session's context percentage, which is how the watcher knows when to compact. With your own status line, copy its
two "record" blocks.

For Jira, put `{"url": "https://<site>.atlassian.net", "email": "…", "token": "…"}` in
`~/.config/herdr-flow/jira.json` with mode 600. `hf-jira-ro` only does GET on issue and search paths, refuses
redirects and never prints a response body on errors.

## Commands

| Command | What it does |
|---|---|
| `hf a <KEY\|N> [--tab\|--bg] [--agent NAME]` | start a ticket: worktree, STATUS, session in the analysis phase |
| `hf r <KEY\|N> [--tab\|--bg] [--task "<msg>"]` | resume the ticket's session in its own folder |
| `hf o` | open, focus or resume the orchestrator tab (it starts the watcher) |
| `hf board` | print `BOARD.md`: waiting for you, in progress, recent notices, done |
| `hf done <KEY\|N>` | clean up a finished ticket (refuses while anything would be lost; `HF_DRY_RUN=1` prints instead) |
| `hf drop <KEY\|N> ["<reason>"]` | a ticket that ends here unfinished |
| `hf-status create\|set\|log\|get` | the only writer of STATUS files |
| `hf-task <KEY> "<message>"` | give a session a task: typed if idle, queued if busy, resumed if closed |

The rest (`hf-watch`, `hf-probe`, `hf-wait`, `hf-compact-*`, `hf-water`, `hf-jira-ro`) are called by the orchestrator
or the sessions; each script's header documents it.

## Tests

```bash
bash tests/run-all.sh
```

About 1,000 checks in 16 suites, with stubbed `gh`, Jira, `hc` and `herdr-app`, temp git repos with bare remotes, and
synthetic fixtures. `run-all.sh` copies the code to a temp tree and runs every suite with a temp `HOME`, so nothing
touches your real `~/.herdr-flow` or `~/.claude`.

## What's not here

My own setup has more that is tied to where I work: a second machine reached through Herdr, a server lock with a queue
for bug reproductions, a QA phase driven by Jira, release-date logic, chat channel digests, and a Herdr sidebar mod that
shows every ticket with its state. The sidebar is the most likely to come here next.

Design notes and the decisions behind it: [DESIGN.md](DESIGN.md).

## License

MIT
