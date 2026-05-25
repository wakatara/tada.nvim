# tada.nvim

A markdown task management plugin for Neovim inspired by Org-mode, TaskPaper,
and org-agenda — without Org-mode's parser opacity or proprietary format.
Tasks live in plain markdown files. Logs live in external per-task markdown
files linked via wikilinks for telekasten compatibility.

## Features

- **Markdown-native task syntax** — tasks are plain markdown bullets
- **Timezone-aware `@do` timestamps** — schedule with explicit TZ offset
- **Agenda view** — tasks organized by date (Today / Due Soon / etc.)
- **Dashboard** — custom filtered task groups
- **External per-task log files** — clean source files, full history in
  `<taskLogsDir>/<id>-<slug>.md`, navigable via telekasten's `<leader>zl`
- **Recurring events** — `@bday()` / `@ann()` with repeaters and warnings
- **Built-in calendar picker** — visual date selection
- **Tag-based queries** — search by `#tag` content tags
- **No habit tracking** — focused on tasks; use a separate tool for habits
  We recommend [harsh](https://github.com/wakatara/harsh) 😁

## Task Syntax

```markdown
- [ ] Write proposal @do(2026-01-05 10:00+08) @due(2026-01-06) #work ^a3f7b2
- [/] Review code @done(2026-01-04) #work ^c4e1d9
- [X] Old task @kill(2026-01-03) #personal ^f0b83a
```

### Checkbox states

| Marker  | Status   |
| ------- | -------- |
| `- [ ]` | Open     |
| `- [/]` | Done     |
| `- [X]` | Killed (cancelled, expired). `- [x]` is also accepted. |

### Reserved date/time tags (`@`-prefix)

These attach scheduling/lifecycle metadata to a task line::> [!WARNING]
>

| Tag                                | Description                                       |
| ---------------------------------- | ------------------------------------------------- |
| `@do(YYYY-MM-DD HH:MM±TZ)`         | Scheduled time (when to start). Timezone optional |
| `@due(YYYY-MM-DD)`                 | Deadline                                          |
| `@done(YYYY-MM-DD)`                | Completion marker (set when task → done)          |
| `@kill(YYYY-MM-DD)`                | Cancellation/expiry marker (set when task → killed) |
| `@add(YYYY-MM-DD)`                 | Date task was created                             |
| `@bday(YYYY-MM-DD +<n>y[ -<n>d])`  | Recurring birthday with optional warning offset   |
| `@ann(YYYY-MM-DD +<n>y[ -<n>d])`   | Recurring anniversary with optional warning offset |

`@do` / `@due` support repeaters: `+1w`, `+3m`, `+1y`, `.+1m` (from-completion).

### Content tags (`#`-prefix)

Free-form classification: `#work`, `#home`, `#admin`, `#travel`. Used by
agenda/dashboard filters and `:TadaSearchTag`.

### Task ID (`^`-prefix)

6-character hex ID: `^a3f7b2`. Auto-generated on first action that needs it
(complete, kill, log). Stable across edits — the link between a task line and
its external log file.

## Installation

```lua
{
  "wakatara/tada.nvim",
  dependencies = {
    "nvim-telescope/telescope.nvim",
    "renerocksai/calendar-vim",
  },
  ft = { "markdown", "md" },
  opts = {
    -- Directories/files scanned for tasks
    agendaFiles = { "~/Documents/tk" },

    -- Inbox file for quick capture
    inboxFile = "~/Documents/tk/inbox.md",

    -- External per-task log files location
    -- Default: <dir-of-agendaFiles[1]>/tada_tasklogs
    -- taskLogsDir = "~/Documents/tk/tada_tasklogs",

    -- Agenda view tuning
    agendaViewPageItems = 10,
    agendaViewSplitOrientation = "horizontal", -- or "vertical"
    dueSoonDays = 10,
    defaultWarningDays = 3,

    -- Dashboard groups (each: { name, filterTable })
    dashboard = {
      { "All Open Tasks", { status = { "open" } } },
      { "Due Today",      { status = { "open" }, due = "today" } },
      { "Overdue",        { status = { "open" }, overdue = true } },
    },

    -- Concealment (hides @-tags until cursor on line)
    concealReservedTags = true,
    concealTaskId = true,

    -- Calendar integration (requires renerocksai/calendar-vim)
    plug_into_calendar = true,
    useTelescope = true,
  },
  config = function(_, opts)
    require("tada").setup(opts)
  end,
}
```

## External Log Files

Each task with a log history has an external file at
`<taskLogsDir>/<id>-<slug>.md`. The source task file references it via a
wikilink in the `::: Tada Logs` section at the bottom:

**Source file** (`~/Documents/tk/01 Daily/2026-05-26.md`):

```markdown
- [ ] Write the doc @do(2026-05-26 10:00+08) #docs ^a3f7b2

---

::: Tada Logs

^a3f7b2: [[a3f7b2-write-the-doc]]
```

**External log file** (`~/Documents/tk/tada_tasklogs/a3f7b2-write-the-doc.md`):

```markdown
# Logs: Write the doc

> Source: ~/Documents/tk/01 Daily/2026-05-26.md
> Task ID: ^a3f7b2
> Created: 2026-05-26

:2026-05-26 14:30:
#do(2026-05-26 10:00+08)
Started on it.

:2026-05-26 09:15:
#do(2026-05-26)
Scheduled.
```

Properties:

- **Self-contained per task** — full history without cluttering the task file
- **Append-only** — new entries prepended (newest first within each task's file)
- **Telekasten-followable** — `<leader>zl` on the wikilink jumps to the log file
- **Standard markdown** — readable in any renderer, no Tada-specific syntax beyond the wikilink

Slug derivation: task text → lowercase → non-alphanumeric replaced with dashes
→ truncated to 60 chars. Renaming a task doesn't rename the log file; use
`:TadaRenameTaskLog` if you want the filename refreshed.

## Commands

### Views

| Command                  | Description                            |
| ------------------------ | -------------------------------------- |
| `:TadaAgenda`            | Open agenda                            |
| `:TadaAgendaWithTags`    | Agenda filtered by tags (args: tags)   |
| `:TadaAgendaWeek`        | Agenda — 7-day view                    |
| `:TadaAgendaMonth`       | Agenda — 30-day view                   |
| `:TadaDashboard`         | Custom-filtered groups                 |
| `:TadaCalendar`          | Calendar in side pane                  |
| `:TadaCalendarFull`      | Calendar full-screen                   |

### Task actions

| Command          | Description                                  |
| ---------------- | -------------------------------------------- |
| `:TadaNewTask`   | Create new task                              |
| `:TadaMarkDone`  | Mark task under cursor as done               |
| `:TadaMarkKill`  | Mark task under cursor as killed             |
| `:TadaReopen`    | Reopen a done/killed task                    |
| `:TadaToggle`    | Toggle task state                            |
| `:TadaCapture`   | Quick capture to inbox file                  |
| `:TadaSchedule`  | Pick `@do` date via calendar                 |
| `:TadaDeadline`  | Pick `@due` date via calendar                |
| `:TadaDateForward` / `:TadaDateBackward` | Shift cursor date by ±1 day |
| `:TadaDateWeekForward` / `:TadaDateWeekBackward` | Shift by ±7 days     |

### Logs

| Command                | Description                                       |
| ---------------------- | ------------------------------------------------- |
| `:TadaAddLog`          | Add a log entry to the task under cursor          |
| `:TadaViewLogs`        | Show log modal for the task under cursor          |
| `:TadaRenameTaskLog`   | Rename external log file to match current task text |

### Queries

| Command                       | Description                       |
| ----------------------------- | --------------------------------- |
| `:TadaSearchTag <tag>`        | Find tasks tagged `<tag>`         |
| `:TadaSearchText <text>`      | Find tasks containing text        |
| `:TadaListOpen`               | All open tasks                    |
| `:TadaListOverdue`            | Overdue tasks                     |
| `:TadaListDueToday`           | Due today                         |
| `:TadaListScheduledToday`     | Scheduled (`@do`) today           |
| `:TadaListDone`               | Completed tasks                   |
| `:TadaListKilled`             | Killed/cancelled tasks            |

### Display

| Command                 | Description                                  |
| ----------------------- | -------------------------------------------- |
| `:TadaToggleConceal`    | Toggle reserved-tag concealment              |

### Legacy aliases

These older names still work but the canonical commands above are preferred:
`:TadaCheck` → `:TadaMarkDone`, `:TadaCancel` → `:TadaMarkKill`,
`:TadaScheduled` → `:TadaSchedule`, `:TadaOpen` → `:TadaListOpen`,
`:TadaOverdue` → `:TadaListOverdue`, `:TadaDueToday` → `:TadaListDueToday`,
`:TadaScheduledToday` → `:TadaListScheduledToday`,
`:TadaCompleted` → `:TadaListDone`, `:TadaCancelled` → `:TadaListKilled`.

## Agenda buffer keys

Inside the agenda view buffer:

| Key                       | Action                                       |
| ------------------------- | -------------------------------------------- |
| `r`                       | Refresh (re-parse agenda files)              |
| `<S-Right>` / `<S-Left>`  | Next / previous page                         |
| `<Tab>`                   | Cycle view mode                              |
| `<CR>`                    | Jump to task in source file                  |
| `d`                       | Mark task done                               |
| `l`                       | Add log entry to task                        |
| `L`                       | Open logs modal for task                     |
| `<leader>zl` / `gf`       | Follow link under cursor                     |
| `<leader>tl` / `<leader>tL` / `<leader>td` / `<leader>tk` / `<leader>tt` | Alternate bindings (log/view-log/done/kill/toggle) |
| `Q` / `<Esc>`             | Close                                        |

## Calendar picker

Floating calendar for date selection (via `:TadaSchedule`, `:TadaDeadline`,
or anywhere a date prompt appears).

| Key                       | Action                              |
| ------------------------- | ----------------------------------- |
| `h/j/k/l` or arrows       | Navigate days                       |
| `H/L` or Shift+←/→        | Previous / next month               |
| `Y/y` or Shift+↑/↓        | Previous / next year                |
| `T`                       | Jump to today                       |
| `t`                       | Toggle time selection (for `@do`)   |
| `+` / `-`                 | Adjust hours (when time toggled)    |
| `<CR>` / `<Space>`        | Select                              |
| `q` / `<Esc>`             | Cancel                              |

Days with tasks are highlighted.

## Dashboard filters

Each dashboard group is a `{name, filter}` pair. The filter is a table:

```lua
{
  status   = { "open", "done", "killed" },  -- one or more
  tags     = { "work", "important" },        -- AND logic (all required)
  tagsOr   = { "urgent", "blocked" },        -- OR logic (any matches)
  due      = "today",                        -- or "past", "nearFuture",
                                             -- "before-YYYY-MM-DD", etc.
  do_      = "today",                        -- same date predicates as `due`
  overdue  = true,                           -- only overdue tasks
}
```

## Recurring events

Birthdays and anniversaries use the `@bday()` / `@ann()` tags:

```markdown
- [ ] Mom's birthday - 1951-03-20 @bday(2026-03-20 +1y -7d) ^abc123
- [ ] Wedding anniversary - 2015-04-05 @ann(2026-04-05 +1y) ^def456
```

The `+1y` is the repeater (advance by 1 year on completion). The optional
`-Nd` is a warning offset — the event shows up in the agenda N days before
the date. Birthdays and anniversaries are interleaved chronologically in the
agenda (closest event first regardless of type).

When you mark a recurring event done, the date is advanced and the task
stays open. Each completion is logged in the external log file with the
event type and timestamp.

## Requirements

- Neovim 0.9+ (uses `vim.keymap.set`, `vim.api.nvim_buf_*`, `vim.loop.*`)
- [ripgrep](https://github.com/BurntSushi/ripgrep) — file scanning
- [telescope.nvim](https://github.com/nvim-telescope/telescope.nvim) — pickers
- [calendar-vim](https://github.com/renerocksai/calendar-vim) — calendar UI
- Recommended: [telekasten.nvim](https://github.com/renerocksai/telekasten.nvim) — wikilink-based navigation to log files

## Philosophy

- **Markdown stays readable** as plain text
- **Structure is explicit** and opt-in
- **Timezone-safe** scheduling
- **Git-friendly** diffs (per-task log files isolate changes)
- **Editor-agnostic format** — works outside Neovim too
- **Org-like power without Org-mode opacity**

## License

MIT
