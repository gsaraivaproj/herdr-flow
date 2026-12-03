---
name: analyze-ticket
description: Use when a Herdr Flow ticket session is in its analysis phase, or the user asks to analyze or plan a Jira ticket ("/analyze-ticket DEMO-42", "analyze this ticket", "write the plan"). Reads the ticket and the code, writes <KEY>-ANALYSIS.md with the open questions (STOP 1), and after the answers writes <KEY>-PLAN.md (STOP 2). Never edits code.
user-invocable: true
---

# Analyze a ticket

The first deliverable is **understanding**: what the ticket really asks, how the code is today, what will be hard,
and how the change can be verified. The plan comes only after the user answers the open questions. Never edit code
in this skill.

Files go to the **main checkout's** `.claude/specs/` (from a worktree: the first path of `git worktree list`), so they
survive the worktree. The language of these files is the one the session talks to the user in (`HF_LANG`); code,
commits and PRs stay in English.

## 1. The ticket and its neighbourhood
Read the ticket read-only (`hf-jira-ro /rest/api/3/issue/<KEY>?fields=summary,description,status,parent,issuelinks,comment`).
Read its parent (epic) and the linked tickets that block it or that it blocks. Comments can change the scope:
the latest decision wins, and say which comment it came from.

## 2. The code
Find the code the ticket touches (search first, then read it for real, with its callers). Read the git history of
the central files (`git log -p --follow` on what matters) to learn why it is the way it is.

## 3. Tests and verification
Which tests protect this area today, which are missing, and how the change will be verified end to end
(test command, a page to open, a request to send).

## 4. Write `<KEY>-ANALYSIS.md`

```markdown
# <KEY> — <ticket title>

# Part 1 — What the ticket asks
## What it asks (in your own words, with the acceptance criteria as a checklist)
## Neighbourhood in Jira (parent, blockers, related)
## How the code is today (file:line for every claim)
## Relevant history
## Tests and verification
## Difficulties
### D1. <difficulty> — why it is hard, and the options
## Assumptions (each one marked, so the user can correct it)

# Part 2 — Open questions
### Q1. <question>
Why it matters: <…> · Suggested answer: <…>
**Answer:** _(the user's answer, dated)_

# Part 3 — Out of scope (findings, risks, pre-existing bugs; never fixed here)
```

Questions are only what the code and the ticket cannot answer. Each has a suggested answer.

## 5. STOP 1
Summarise in chat (what the ticket asks, the biggest difficulty, the questions) and wait for the answers. Under
Herdr Flow, the phase role says how to record the stop in STATUS.

## 6. The plan: `<KEY>-PLAN.md` (after the answers)

```markdown
# <KEY> — Plan

## Decisions this plan rests on (the Part 2 answers)
## Step 0 — worktree and base (which base and why: the default branch, an own earlier branch, a colleague's PR)
## What changed in the base since the analysis
## Files
## Steps
### 1. <step> — files · what changes · **how to verify**
## Execution: inline | subagents (subagents only for large work with independent parts)
## Delivery (needs the user's approval): commit, push, PR
```

Every step has its own "how to verify". Then STOP 2: summarise and wait for approval.
