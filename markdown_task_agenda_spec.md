# Markdown Task & Agenda Extension

This document describes a **Markdown-native task and agenda system**
inspired by Org-mode, designed to remain human-readable, Git-friendly,
and editor-agnostic while supporting agenda views and task history.

------------------------------------------------------------------------

## Core Task Syntax

``` md
- [ ] Write proposal #do(2026-01-05 10:00+08) #due(2026-01-06) #work ^20251229001
```

### Elements

- `- [ ]` / `- [x]` --- Open / completed task
- `#do(YYYY-MM-DD HH:MM±TZ)` --- Scheduled time (timezone required)
- `#due(YYYY-MM-DD)` --- Due date
- `#done(YYYY-MM-DD)` --- Completion marker
- `#kill(YYYY-MM-DD)` --- Cancellation marker
- `#work`, `#home`, etc --- Free-form tags
- `^20251229001` --- Stable task identifier

The task line represents **current state only**.

------------------------------------------------------------------------

## Task Logs (Event History)

Each task may have a corresponding log entry using Markdown reference
syntax.

``` md
[20251229001]:
:2025-01-02:
#do(2026-01-05 10:00+08)
Scheduled during planning session

:2025-01-04:
#done(2025-01-04)
Completed after final review
```

### Properties

- Logs are **append-only**
- Each entry is date-scoped
- State transitions are explicit
- Human-readable without tooling

------------------------------------------------------------------------

## Consistency Rule (Strongly Recommended)

> Every task state change MUST be reflected both: 1. On the task line 2.
> In the task log

This mirrors: - Task line → current truth - Log → historical record

------------------------------------------------------------------------

## Example: Completed Task

``` md
- [x] Write proposal
  #do(2026-01-05 10:00+08)
  #due(2026-01-06)
  #done(2025-01-04)
  #work
  ^20251229001
```

------------------------------------------------------------------------

## Why This Works

### Advantages

- Fully valid Markdown
- No hidden semantics
- Excellent Git diffs
- Editor-agnostic
- Timezone-safe
- Query-driven agenda views

### Compared to Org-mode

  Feature                    Org-mode   This System
  -------------------------- ---------- -------------
  Timezone-safe scheduling   ❌         ✅
  Hidden state               Yes        No
  Git friendliness           Poor       Excellent
  Editor lock-in             Emacs      None

------------------------------------------------------------------------

## Agenda Construction (Conceptual)

Agenda views are built by querying Markdown files:

- Find lines with `- [ ]`
- Extract `#do()` timestamps
- Exclude tasks with `#done()` or `#cancelled()`
- Sort by time

This can be implemented with: - ripgrep - Tree-sitter - Lua (Neovim) -
Go / Python scripts

------------------------------------------------------------------------

## Design Philosophy

- Markdown remains readable as plain text
- Structure is explicit and opt-in
- No magic indentation
- No invisible metadata

This is **Org-like power without Org-mode opacity**.

------------------------------------------------------------------------

## Status Vocabulary (Suggested)

- `#do()`
- `#due()`
- `#done()`
- `#cancelled()`
- `#rescheduled()`

------------------------------------------------------------------------

## Date & Time Format

- Dates: `YYYY-MM-DD`
- DateTimes: `YYYY-MM-DD HH:MM±TZ`

ISO 8601 only.

------------------------------------------------------------------------

## Closing Notes

This system is intentionally minimal. It favors explicitness,
auditability, and editor freedom over automation.

It scales from: - A single Markdown file - To a full repository of notes
and tasks

Without breaking Markdown semantics.
