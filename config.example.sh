# Herdr Flow — your settings. Copy to ~/.herdr-flow/config.sh and edit. Sourced by every script.

# --- your project ---
HF_TICKET_RE='DEMO-[0-9]+'               # what a ticket key looks like (extended regex)
HF_DEFAULT_PREFIX='DEMO-'                # `hf a 42` means DEMO-42
HF_MAIN="$HOME/code/myapp"              # the main checkout
HF_BASE='origin/main'                    # new ticket branches start here
HF_WORKTREE_ROOT="$HOME/code/.worktrees/myapp"   # one worktree per ticket: <root>/<KEY>
HF_SPECS_DIRS="$HOME/code/myapp/.claude/specs"   # where STATUS files live (space-separated)
HF_STATUS_HOME=""                        # where a new STATUS goes; empty = the main checkout's .claude/specs
HF_MACHINE=local                         # a label written in each STATUS

# --- people and bots ---
HF_ME=your-github-login                  # your login: events by you carry "by_me": true
HF_REVIEW_BOTS="github-actions copilot-pull-request-reviewer"   # review bots, handled without asking you
HF_CI_IGNORE=""                          # "|"-separated check names that are not CI (e.g. a required approval gate)

# --- Jira (read-only) ---
HF_JIRA_BIN="$HOME/.herdr-flow/bin/hf-jira-ro"   # empty = no Jira events (ticket_done, ticket_updated)
HF_DONE_STATES='Done'                    # "|"-separated Jira statuses that mean done: they trigger the cleanup

# --- agents ---
# Ticket ancestor (epic or initiative) -> Claude agent (~/.claude/agents/<name>.md), space-separated KEY=agent pairs.
# hf a walks the ticket's parent chain in Jira and starts the session with the first match.
HF_AGENTS=""                             # e.g. "DEMO-1=payments-agent DEMO-7=frontend-agent"

# --- sessions ---
HF_LANG=English                          # the language sessions talk to you in (code, commits and PRs stay English)
HF_CLAUDE_CMD='claude'                   # the launcher words (an array body), e.g. a shell function that wraps claude

# --- the watcher ---
HF_INTERVAL_SESSIONS=60 HF_INTERVAL_FORGE=300   # seconds between session passes / GitHub and Jira passes
HF_IDLE_CLOSE=1800                       # close a waiting session idle this long (nothing in the background)
HF_CHECKIN=3600                          # the orchestrator's hourly check-in
HF_CTX_WARN=70 HF_CTX_COMPACT=85 HF_ORCH_CTX=70  # context thresholds: warn, compact a ticket session, compact the orchestrator
HF_WORK_HOURS=8-19 HF_WORK_DAYS=1-5      # check-ins and reminders only inside these (hours, ISO weekdays)
HF_DAILY_AT=18                           # end-of-day summary
HF_WATER=1800                            # water reminder every 30 min (0 = off)
