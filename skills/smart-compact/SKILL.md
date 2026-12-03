---
name: smart-compact
description: Use when the user asks to compact, summarize-and-compact, or "smart compact" the current conversation — draft a targeted /compact command that keeps durable state and drops noise, instead of a generic full-history compact. Triggers on "smart compact", "compact this keeping what matters", "draft a compact".
user-invocable: true
---

# Smart Compact

`/compact` accepts free-text instructions, but writing a good targeted instruction by hand every time is the actual work. This skill is that drafting step, done consistently.

**Hard constraint — read this first:** no Claude Code agent, including you, can invoke `/compact` on its own. Slash commands only fire from literal terminal input; text a model generates inside a turn never triggers one, no matter how it's formatted. So this skill never "runs" a compact — it produces the exact `/compact <instructions>` line and hands it to the user to paste themselves.

## Process

1. **Scan the conversation for what's durable vs. disposable.**
   - **Disposable:** resolved debugging/investigation detail once the fix is in and (if applicable) already written to a durable doc elsewhere (a project doc, memory, a committed file); superseded drafts/approaches abandoned mid-conversation; verbose tool output already acted on (long file dumps, command output, search results) whose *conclusion* is what matters, not the raw text; back-and-forth that converged — keep the decision, not the negotiation.
   - **Durable — must survive:** current state of any code/config/skill files touched (what they say now, not the diff history); open decisions or questions still awaiting the user's answer; active project/task status (what's in flight, blocked, or next); any external connection/session the conversation depends on (recruited agents, running daemons, batch ids); the user's most recent stated intent, so the next turn doesn't have to be re-explained.
   - If something is already captured in a memory file or a project doc the user maintains (check `MEMORY.md` and any project doc mentioned in-session), point at it by reference instead of restating it — that's what keeps the compact itself short.

2. **Draft the instruction text** in two clearly labeled parts, same shape every time:
   - What to discard (named specifically — not "old stuff," but "the daemon crash debugging, already in docs/incidents.md")
   - What to preserve (named specifically — file paths, ids, decisions, open questions)

3. **Output only the ready-to-paste command**, as its own fenced block, nothing before or after it competing for attention:
   ```
   /compact <the drafted instructions>
   ```
   Don't preface this with "here's what I'll do" or narrate the drafting — the block itself is the deliverable. A short one-line lead-in naming what's being dropped vs. kept is fine; don't pad it.

4. **Under Herdr Flow** (a ticket session asked to "save the draft with `hf-compact-save`", or the orchestrator): don't hand the block to the user. Save only the instruction text, without the leading `/compact`, with `hf-compact-save <KEY|orchestrator> -` (the text on stdin, e.g. a heredoc) and reply DONE; Herdr Flow closes the session and resumes it with `/compact <draft>`.

5. **If something is genuinely ambiguous** (unclear whether an in-flight thread is done or still needed), ask a single targeted question before drafting rather than guessing wrong and baking the guess into a compact the user can't easily undo.

## Why this exists

A bare `/compact` re-derives a generic summary from the whole transcript and tends to either over-keep (expensive, defeats the point) or under-keep (loses a live decision or an open thread). Naming exactly what to drop and what to keep, every time, is what makes the resulting summary actually usable for picking the conversation back up.
