-- tada/config.lua
-- Configuration module for tada.nvim

local config = {}

config.config = {}

config.initConfig = function(opts)
	opts = opts or {}

	-- Required: directories/files to scan for tasks
	config.config.agendaFiles = opts.agendaFiles or { "~/Documents/tada" }

	-- Inbox file for quick capture
	config.config.inboxFile = opts.inboxFile or "~/Documents/tada/inbox.md"

	-- Directory names never scanned for tasks. Template files hold literal
	-- placeholder task lines ("- [ ] Submit {{title}} @due(YYYY-MM-DD)") which
	-- are not real tasks and must never reach the agenda.
	config.config.excludeDirs = opts.excludeDirs or { "Templates", "templates" }

	-- Drop tasks whose @do()/@due() is present but empty or unparseable:
	-- "@due()", "@due(YYYY-MM-DD)", "@do({{date:YYYY-MM-DD}})". Without this they
	-- parse as *dateless* and land in Today, which is how template lines leaked
	-- into the agenda.
	config.config.ignorePlaceholderDates = opts.ignorePlaceholderDates
	if config.config.ignorePlaceholderDates == nil then
		config.config.ignorePlaceholderDates = true
	end

	-- External per-task log file location. Each task's logs live in
	-- <taskLogsDir>/<id>-<slug>.md, referenced from source files via wikilink
	-- in the ::: Tada Logs section: ^<id>: [[<id>-<slug>]]
	-- Default: "00 Logs/tasklogs/" inside the dir of agendaFiles[1] (or its parent
	-- if agendaFiles[1] is a file itself).
	if opts.taskLogsDir then
		config.config.taskLogsDir = opts.taskLogsDir
	else
		local firstAgenda = config.config.agendaFiles[1] or "~/Documents/tada"
		local expanded = vim.fn.expand(firstAgenda)
		local stat = vim.loop.fs_stat(expanded)
		local baseDir
		if stat and stat.type == "directory" then
			baseDir = firstAgenda
		else
			baseDir = vim.fn.fnamemodify(firstAgenda, ":h")
		end
		config.config.taskLogsDir = baseDir .. "/00 Logs/tasklogs"
	end

	-- Calendar events file (calendar.txt format)

	-- Peeps directories for @ping() scanning
	config.config.peepsDirs = opts.peepsDirs or nil

	-- Journal entries directory for Morning Pages existence check
	config.config.journalsDir = opts.journalsDir or nil

	-- Agenda view settings
	config.config.agendaViewPageItems = opts.agendaViewPageItems or 10
	-- Agenda float geometry. Fractions of the screen; 1.0 = full.
	config.config.agendaWidth = opts.agendaWidth or 1.0
	config.config.agendaHeight = opts.agendaHeight or 1.0
	config.config.agendaBorder = opts.agendaBorder or "rounded"
	-- Ordered groups for the "Due Soon" window, org-super-agenda style.
	-- First match wins; unmatched items fall to a catch-all section.
	-- Defaults to NO grouping: these are per-user tags, so the grouping belongs
	-- in the user's setup() call, not baked into the plugin.
	config.config.agendaDueSoonGroups = opts.agendaDueSoonGroups or {}
	-- Time grid for the daily view, mirroring `org-agenda-time-grid'. The hours
	-- are org's own defaults. Only entries whose @do/@due carried a real HH:MM
	-- appear in the grid; all-day tasks stay listed above it. Set
	-- agendaShowTimeGrid = false to turn the whole thing off.
	config.config.agendaShowTimeGrid = opts.agendaShowTimeGrid ~= false
	config.config.agendaTimeGrid = opts.agendaTimeGrid or { 8, 10, 12, 14, 16, 18, 20 }
	config.config.agendaTimeGridDots = opts.agendaTimeGridDots or "......"
	config.config.agendaTimeGridRule = opts.agendaTimeGridRule or "----------------"
	config.config.agendaTimeGridNow = opts.agendaTimeGridNow or "now - - - - - - - - - - -"
	config.config.agendaViewSplitOrientation = opts.agendaViewSplitOrientation or "horizontal"

	-- Warning defaults
	config.config.defaultWarningDays = opts.defaultWarningDays or 3

	-- Due Soon section: how many days ahead to show upcoming deadlines
	config.config.dueSoonDays = opts.dueSoonDays or 10

	-- Dashboard settings
	config.config.dashboardSplitOrientation = opts.dashboardSplitOrientation or "horizontal"
	config.config.dashboard = opts.dashboard or {
		{
			"All Open Tasks",
			{
				status = { "open" },
				tags = {},
				due = "",
				do_ = "",
			},
		},
	}

	-- Date/time format preferences
	config.config.dateFormat = opts.dateFormat or "%Y-%m-%d"
	config.config.timeFormat = opts.timeFormat or "%H:%M"
	config.config.defaultTimezone = opts.defaultTimezone or nil -- nil means use system timezone

	-- Colors for content tags (#tags)
	config.config.tagColor = opts.tagColor or "blue"
	config.config.titleColor = opts.titleColor or "yellow"

	-- Task state colors
	config.config.openTaskColor = opts.openTaskColor or "cyan"
	config.config.doneTaskColor = opts.doneTaskColor or "green"
	config.config.killedTaskColor = opts.killedTaskColor or "gray"
	config.config.overdueColor = opts.overdueColor or "red"

	-- Reserved tag colors (@tags)
	config.config.addColor = opts.addColor or "gray"
	config.config.doColor = opts.doColor or "cyan"
	config.config.dueColor = opts.dueColor or "red"
	config.config.doneColor = opts.doneColor or "green"
	config.config.killColor = opts.killColor or "gray"

	-- Date modifier colors
	config.config.repeaterColor = opts.repeaterColor or "magenta"
	config.config.warningColor = opts.warningColor or "orange"

	-- Concealment settings
	config.config.concealReservedTags = opts.concealReservedTags
	if config.config.concealReservedTags == nil then
		config.config.concealReservedTags = true -- enabled by default
	end

	config.config.concealTaskId = opts.concealTaskId
	if config.config.concealTaskId == nil then
		config.config.concealTaskId = true -- enabled by default
	end

	-- Telescope integration
	config.config.useTelescope = opts.useTelescope
	if config.config.useTelescope == nil then
		config.config.useTelescope = true -- enabled by default if available
	end

	-- Calendar integration (requires renerocksai/calendar-vim)
	config.config.plug_into_calendar = opts.plug_into_calendar
	if config.config.plug_into_calendar == nil then
		config.config.plug_into_calendar = true -- enabled by default
	end

	config.config.calendar_opts = opts.calendar_opts or {}
	-- calendar week display mode: 1 = 'WK01', 2 = 'WK 1', 3 = 'KW01', 4 = 'KW 1', 5 = '1'
	config.config.calendar_opts.weeknm = config.config.calendar_opts.weeknm or 4
	-- use monday as first day of week (1 = monday, 0 = sunday)
	config.config.calendar_opts.calendar_monday = config.config.calendar_opts.calendar_monday or 1
	-- calendar mark placement: 'left', 'right', 'left-fit'
	config.config.calendar_opts.calendar_mark = config.config.calendar_opts.calendar_mark or "left-fit"

	-- Legacy aliases
	config.config.deadTaskColor = config.config.killedTaskColor

	return config
end

return config
