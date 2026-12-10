# Markdown Task & Agenda Extension

This document describes a **Markdown-native task and agenda system**
inspired by Org-mode, designed to remain human-readable, Git-friendly,
and editor-agnostic while supporting agenda views and task history.

> Syntax note (2026-12-05): reserved metadata uses the `@` prefix
> (`@do()`, `@done()`, ...) both on task lines and in task logs. `#` is kept
> for free-form content tags only. The original `#do()`-style markers are
> legacy: still read, never written.

------------------------------------------------------------------------

## Core Task Syntax

``` md
- [ ] Write proposal @do(2026-01-05 10:00+08) @due(2026-01-06) #work @add(2025-12-29) ^a3f7b2
```

### Checkbox states

- `- [ ]` --- Open
- `- [/]` --- Done
- `- [X]` --- Killed (cancelled or expired); `- [x]` is also accepted

### Reserved tags (`@` prefix)

- `@do(YYYY-MM-DD [HH:MM[±TZ]])` --- Scheduled: when to start (timezone optional)
- `@due(YYYY-MM-DD [HH:MM[±TZ]])` --- Deadline
- `@done(YYYY-MM-DD [HH:MM])` --- Completion marker
- `@kill(YYYY-MM-DD)` --- Cancellation marker. On an *open* task it is an
  expiry date: once it has passed, the task is hidden from the agenda
- `@add(YYYY-MM-DD)` --- Creation date
- `@bday(YYYY-MM-DD +1y [-Nx])` / `@ann(YYYY-MM-DD +1y [-Nx])` --- Recurring
  birthday / anniversary (see below)
- `@in` / `@inbox` --- Inbox marker
- `@meet()` / `@rdv()` --- Appointment at a fixed time (see
  [Appointments and Events](#appointments-and-events))
- `@event()` --- Multi-day event or date range

### Other elements

- `#work`, `#home`, etc --- Free-form content tags. Any `#word` *not*
  followed by `(` is a tag
- `^a3f7b2` --- Stable task identifier: 6 hex characters, added the first
  time an action needs it (complete, kill, log)

The task line represents **current state only**.

------------------------------------------------------------------------

## Dates, Repeaters and Warnings

- Dates: `YYYY-MM-DD`
- Date-times: `YYYY-MM-DD HH:MM` or `YYYY-MM-DD HH:MM±TZ`
- ISO weeks: `YYYY-Www`

ISO 8601 only.

Inside `@do()` / `@due()`, after the date:

| Modifier | Meaning |
|----------|---------|
| `+Nx`    | Repeat: shift by the interval from the original date |
| `++Nx`   | Catch-up: shift into the future, keeping the day of week |
| `.+Nx`   | Restart: shift relative to the completion date |
| `-Nx`    | Warning: show in the agenda N units before the date |

Units: `h` hour, `d` day, `w` week, `m` month, `y` year.

``` md
- [ ] Monthly OKR checkpoint @due(2026-12-27 +1m -3d) ^213e99
```

### Birthdays and anniversaries

``` md
- [ ] Mom's Birthday - 1951-06-06 @bday(2027-06-06 +1y -10w) ^c1aa9a
- [ ] Father's Day - 2026-06-21 Sun @ann(2027-06-20 +1y) ^565d78
```

The date in the text (`- 1951-06-06`) is the original event and gives the
ordinal ("76th"). The date inside the tag is the next occurrence; marking
it done logs the event and advances it by the repeater, and the task stays
open. A `+1y` repeater keeps the calendar date, so events tied to a weekday
(Mother's Day, Father's Day) need their date checked each year.

------------------------------------------------------------------------

## Appointments and Events

> Implemented 2026-12-05 (`parser.lua` calendar section, `agenda.lua`,
> `actions.lua`; tests in `tests/calendar_spec.lua`).

`@do()` says when to *start working* on something. Appointments and events
are different: they *happen* at a fixed time whether or not you act, so they
get their own tags.

### Calendar entries: plain bullets

A plain bullet (`-` or `*`, no checkbox) carrying `@meet()`, `@rdv()` or
`@event()` is a **calendar entry**. This is the preferred form: an
appointment is something that happens, not something to finish.

``` md
- Coffee with Gabe @meet(2026-12-13 14:00-16:00)
* Christmas in Ireland @event(2026-12-20--2026-12-28)
```

- A task line with the same tags (`- [ ] … @meet(…)`) is also allowed, for
  an appointment that needs a follow-up or a done/killed record.
- A calendar entry has no state. It cannot be done, killed or reopened, and
  it is never overdue.
- A repeating entry (`+1w`) shows every occurrence; there is nothing to
  complete and advance.
- Date shifts in the agenda (`S-Left`/`S-Right`, `.`) edit the date inside
  the tag.
- Entries are kept apart from tasks. They appear in the agenda only, not in
  dashboard task groups or task counts.
- The tag must start a word (`@meet(` after a space or at line start), so
  addresses like `x@event(` never match.
- Not scanned: fenced code blocks, template folders and the task log folder.

### `@meet()` and `@rdv()`: appointments

``` md
- [ ] Coffee with Gabe @meet(2026-12-13 14:00-16:00)
- [ ] Supervisor check-in @rdv(2026-12-15 10:00-10:30+10 +1w -1d)
- [ ] Dentist @meet(2027-01-08 09:15)
- [ ] Late call with Hawaii @meet(2026-12-20 22:00-01:00+00)
```

- `@rdv()` (rendezvous) is an exact alias of `@meet()`. Both are read the
  same way; tada keeps whichever one you wrote.
- Format: `DATE START[-END][±TZ] [repeater] [warning]`
  - `START` / `END` are `HH:MM`. `END` is optional (a point-in-time
    appointment).
  - An `END` earlier than `START` crosses midnight and ends the next day.
  - One timezone suffix applies to both times: `14:00-16:00+10`.
  - A half-hour negative offset straight after a start-only time must be
    written without the colon (`10:00-0530`); `10:00-05:30` reads as an end
    time.

### `@event()`: multi-day events and date ranges

``` md
- [ ] Christmas in Ireland @event(2026-12-20--2026-12-28)
- [ ] AAS conference @event(2027-01-10--2027-01-14 -3w)
- [ ] Flight SIN to HNL @event(2027-01-02 22:00+08--2027-01-02 11:00-10)
- [ ] Family week at the lake @event(2027-07-03--2027-07-10 +1y -6w)
```

- Start and end are separated by `--` (as in org-mode ranges). Both ends
  are inclusive.
- Each end is a date, or a date-time with its own optional timezone. That
  is what lets a flight start in one zone and land in another.
- Date-only ranges are whole days and carry no timezone. A date-only end
  means "through the end of that day".
- A single date (`@event(2026-12-20)`) is a one-day event.
- An end that falls before the start (compared in absolute time when both
  ends carry a timezone) makes the tag invalid, and it is ignored.

### Shared rules for all three

- **Repeaters** (`+Nx`, `++Nx`, `.+Nx`) shift the whole appointment or
  range and keep its length. Marking a repeating one done logs it and moves
  it to the next occurrence, and the task stays open (as `@ann` does).
- **Warnings** (`-Nx`) count back from the *start*.
- **Timezones** are optional everywhere, as with `@do()`. Times are shown as
  written; the offset is displayed but not converted to local time.
- Repeaters shorter than a day (`+2h`) are ignored on calendar tags.
- Order inside the parentheses is always: when, then repeater, then warning.
  This matches `@do()` / `@due()`.

### In the agenda

- **Day view, Today:** a timed appointment sits in the time grid at its
  start, labelled `14:00-16:00`; an untimed one is labelled `MEET:`.
  `@event` shows on every day of its range with its position, e.g.
  `Trip (2/3)`; a timed first day shows the start time, a timed last day
  `-11:00`, and other days `EVENT:`. A timezone shows after the text:
  `(+10)`, or `(+08→-10)` for a range whose ends differ. An overnight
  appointment shows on its second day as `-01:00 … (2/2)`.
- **Day view, Due Soon:** the next occurrence shows from its warning start
  (`-3w`), or within `dueSoonDays` when it has no warning:
  `In  3 d.:  Event: Flight …`. Due Soon groups claim it by tag as usual.
- **Week/month view:** every day of every occurrence, as
  `14:00-16:00 | Meet: Coffee` or `Event: Trip (2/3)`. Warnings are not
  shown there.
- None of them become **overdue**. An appointment in the past is simply
  past. To record that it happened, mark it done (task lines only).
- **Marking done / killing** a task line with a repeating calendar tag
  logs it and moves every date in the tag to the next occurrence, the way
  repeating `@do()` tasks advance; the log notes the original date
  (`rdv: 2026-12-15`). Killing skips that occurrence.

### Open questions

- Warning units have no minutes, because `m` already means *month*.
  Same-day reminders can only be `-1h`, `-2h`, etc. Should minutes get a
  unit (for example `min`)?
- Should task lines accept `*` as well as `-` (`* [ ]`)? Calendar entries
  do. Tada currently reads only `- [ ]`.
- Log files: a line holding only `@event(...)` would read as a log event
  named "event". This only matters if one is ever written by hand.
- `@event` with `+1y` could replace yearly-recurring YAAG entries, which
  were migrated without tasks pending this redesign.

------------------------------------------------------------------------

## Task Logs (Event History)

A task's history lives in its own file,
`<taskLogsDir>/<id>-<slug>.md`. `taskLogsDir` defaults to
`00 Logs/tasklogs/` in the vault (the directory of the first
`agendaFiles` entry, or that file's directory if it is a file) and can be
overridden in config.

- `<id>` is the task's 6-character lowercase hex ID, the `^a3f7b2` at the
  end of the task line, without the caret
- `<slug>` is the task text, with its `#tags`, date markers and `^id`
  removed, lowercased, with every run of non-alphanumeric
  characters turned into one dash, trimmed of dashes at both ends and cut
  to 60 characters. An empty slug gives `<id>.md`
- Renaming a task does not rename its log file; `:TadaRenameTaskLog` does

The source file lists its logged tasks in a section at the bottom:

``` md
- [ ] Write proposal @do(2026-01-05 10:00+08) #work ^a3f7b2

---

::: Tada Logs

^a3f7b2: [[a3f7b2-write-proposal]]
```

The log file, newest entry first:

``` md
# Logs: Write proposal

> Source: <path to source file>
> Task ID: ^a3f7b2
> Created: 2025-12-29

:2026-01-04 16:20:
@done(2026-01-04 16:20+08)
Completed after final review

:2025-12-29 09:00:
@do(2026-01-05 10:00+08)
Scheduled during planning session
```

### Entries

- An entry starts with a `:YYYY-MM-DD HH:MM:` line
- An event is a reserved tag **alone on its own line**: `@do()`, `@due()`,
  `@done()`, `@kill()`, plus `@skipped()` and `@reopened()`. Killing a task
  is logged as `@kill()`
- Every other line is a free-text note. A note that mentions `@do(...)`
  mid-sentence is not an event

### Properties

- Logs are **append-only** (new entries are prepended)
- Each entry is date-scoped
- State transitions are explicit
- Human-readable without tooling
- Event lines use `@`, never `#`, so they are not mistaken for content tags
  by tag-aware tools (Obsidian, Telekasten, SilverBullet)

------------------------------------------------------------------------

## Consistency Rule (Strongly Recommended)

> Every task state change MUST be reflected both: 1. On the task line 2.
> In the task log

This mirrors: - Task line → current truth - Log → historical record

------------------------------------------------------------------------

## Example: Completed Task

``` md
- [/] Write proposal @do(2026-01-05 10:00+08) @due(2026-01-06) @done(2026-01-04) #work ^a3f7b2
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

- Find task lines (`- [ ]`, `- [/]`, `- [X]`)
- Extract `@do()` / `@due()` timestamps, expanding repeaters
- Skip done and killed tasks, and open tasks whose `@kill()` date has passed
- Open tasks with a `@do()` or `@due()` before today are **overdue**
- Add `@bday()` / `@ann()` occurrences and their warning windows
- Place `@meet()` / `@rdv()` in the time grid and `@event()` on each day
  of its range. These are never overdue
- Sort by time

This can be implemented with: - ripgrep - Tree-sitter - Lua (Neovim) -
Go / Python scripts

------------------------------------------------------------------------

## Design Philosophy

- Markdown remains readable as plain text
- Structure is explicit and opt-in
- No magic indentation
- No invisible metadata
- `@` for metadata, `#` for content: one prefix per meaning

This is **Org-like power without Org-mode opacity**.

------------------------------------------------------------------------

## Legacy Syntax

Never written. What is still understood:

- Task logs: legacy `#done()`, `#kill()`, `#killed()` (any `#event()`
  alone on a line) are read as events
- Task lines: `#cancelled()` / `#dead()` still mark a task killed. `#do()`,
  `#due()` and `#done()` are only hidden from the displayed task text and
  are **not** read as dates, so convert them to `@` form

------------------------------------------------------------------------

## Closing Notes

This system is intentionally minimal. It favors explicitness,
auditability, and editor freedom over automation.

It scales from: - A single Markdown file - To a full repository of notes
and tasks

Without breaking Markdown semantics.
