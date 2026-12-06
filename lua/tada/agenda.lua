-- tada/agenda.lua
-- Agenda view for tada.nvim
-- Shows tasks organized by date, similar to org-agenda

local config = require("tada.config")
local common = require("tada.common")
local parser = require("tada.parser")
local pingparser = require("tada.pingparser")

local agenda = {}

local vim = vim

-- State
local agendaBuf = nil
local agendaWin = nil
local relativePage = 0
local lineItemMap = {} -- Maps line number to task metadata
local sectionLineMap = {} -- Maps line number to section name (for folding)

---Format a day the way org-agenda-format-date-aligned does: weekday padded to
---a fixed column, then day-of-month, month name and year -- e.g.
---  "Sunday      30 August 2026"
---The %e (space-padded day) keeps single-digit days from shifting the month.
---@param unixTime number
---@return string
local function formatAgendaDate(unixTime)
	local d = os.date("*t", unixTime)
	return string.format(
		"%-11s%2d %s %d",
		os.date("%A", unixTime),
		d.day,
		os.date("%B", unixTime),
		d.year
	)
end

-- Width of the category column, matching org-agenda-prefix-format's %-16:c in
-- ~/.config/emacs/init.el. The 16 is load-bearing: daily logs are named
-- "2026-08-20-thu" (14 chars, 15 with the colon org appends), so 16 seats the
-- longest common category with a single trailing space and nothing overruns.
local CATEGORY_WIDTH = 16
-- Width of the relative-date column ("In  2 d.:", "16 d. ago:", "(today)").
-- LEFT-aligned and padded right: the labels start flush and the task text lands
-- at a fixed column. Right-aligning these to line the colons up was tried on
-- 2026-08-31 and reverted -- it left a ragged gap in front of every short label.
local RELATIVE_DATE_WIDTH = 11
local CATEGORY_PAD = "  " .. string.rep(" ", CATEGORY_WIDTH)

---The org "category" column: the source file a task came from.
---Org derives this from `org-get-category', which falls back to the file
---basename; tada has no category property, so the basename IS the category.
---@param filePath string|nil
---@return string padded column, always CATEGORY_WIDTH wide
local function categoryColumn(filePath)
	if not filePath or filePath == "" then
		return string.rep(" ", CATEGORY_WIDTH)
	end
	local name = (filePath:match("([^/]+)$") or filePath):gsub("%.md$", "")
	-- Truncate to leave room for the colon AND at least one separating space,
	-- so a long basename cannot butt up against the next column. Trailing
	-- spaces are trimmed first, otherwise a cut lands as "2026-08-26 L01 :".
	local maxName = CATEGORY_WIDTH - 2
	if #name > maxName then
		name = name:sub(1, maxName):gsub("%s+$", "")
	end
	name = name .. ":"
	return name .. string.rep(" ", CATEGORY_WIDTH - #name)
end

local filterTags = {}
local viewMode = "daily" -- "daily", "page", "week", "month", "quarter"
local collapsedSections = {} -- Set of section names that are folded
local cachedSections = nil -- Cached sections data for fold-only re-renders
local cachedViewState = nil -- Cached view state (mode, header info) for fold-only re-renders
local viewDays = {
	daily = 1,
	page = 10, -- configurable via agendaViewPageItems
	week = 7,
	month = 30,
	quarter = 90,
}

---Format time string for display
---@param timeInfo table Parsed timestamp info
---@return string
local function formatTimeForDisplay(timeInfo)
	if not timeInfo then
		return ""
	end
	-- `and timeInfo.min ~= 0` used to be part of this test, which silently threw
	-- away every on-the-hour time: 22:00 has min == 0, so "Weekly RPP @do(... 22:00)"
	-- rendered with no time at all. The intent was to hide bare midnight, which is
	-- what an all-day timestamp parses to -- so test for exactly that instead.
	if timeInfo.hasTime and not (timeInfo.hour == 0 and timeInfo.min == 0) then
		return string.format("%02d:%02d", timeInfo.hour, timeInfo.min)
	end
	return ""
end

---Minutes past midnight for an agenda item, or nil when it has no real clock
---time. Only @do/@due timestamps that actually carried HH:MM count -- an
---all-day task parses to 00:00 with hasTime false and stays out of the grid.
---@param item table
---@return number|nil
local function itemTimeMinutes(item)
	-- Calendar items (@meet/@rdv/@event) carry their own clock time: the start
	-- on the first day, nothing on continuation days.
	if item and item.timeMinutes then
		return item.timeMinutes
	end
	local task = item and item.task
	if not task then
		return nil
	end
	-- NOT ipairs({ task.do_, task.due }): a task with only @due leaves index 1
	-- nil, and ipairs stops dead there -- every due-only entry silently lost its
	-- time and fell out of the grid.
	for _, ts in ipairs({ task.do_ or false, task.due or false }) do
		if ts and ts.hasTime and not (ts.hour == 0 and ts.min == 0) then
			return ts.hour * 60 + ts.min
		end
	end
	return nil
end

---Build org's time grid for a day, interleaving timed items between the grid
---rows in clock order.
---
---Mirrors `org-agenda-time-grid', whose default is
---  ((daily today require-timed) (800 1000 ... 2000) "......" "----------------")
---so: fixed hourly rules, a "now" marker on today only, and -- per
---`require-timed' -- no grid at all unless the day actually has a timed entry.
---Untimed entries are left ahead of the grid, exactly as org lists them.
---@param items table sorted agenda items for the day
---@param isToday boolean whether the day being rendered is the real today
---@return table items with grid rows spliced in
---Final tie-break for every agenda sort: file, then line, then display text.
---Lua's table.sort is not stable and the vault scan order can vary, so
---without this, items that compare equal swap places between refreshes.
local function stableOrder(a, b)
	local ta, tb = a.task or {}, b.task or {}
	local fa, fb = ta.filePath or "", tb.filePath or ""
	if fa ~= fb then
		return fa < fb
	end
	local la, lb = ta.lineNum or 0, tb.lineNum or 0
	if la ~= lb then
		return la < lb
	end
	return (a.display or "") < (b.display or "")
end

local function withTimeGrid(items, isToday)
	local cfg = config.config
	if cfg.agendaShowTimeGrid == false then
		return items
	end

	local untimed, timed = {}, {}
	for _, item in ipairs(items) do
		local mins = itemTimeMinutes(item)
		if mins then
			item._gridMinutes = mins
			table.insert(timed, item)
		else
			table.insert(untimed, item)
		end
	end

	-- org's `require-timed': no timed entries, no grid.
	if #timed == 0 then
		return items
	end

	table.sort(timed, function(a, b)
		if a._gridMinutes ~= b._gridMinutes then
			return a._gridMinutes < b._gridMinutes
		end
		return stableOrder(a, b)
	end)

	-- Grid rows, plus the "now" rule when this really is today.
	local rows = {}
	for _, hour in ipairs(cfg.agendaTimeGrid or {}) do
		table.insert(rows, {
			_gridMinutes = hour * 60,
			isGrid = true,
			display = string.format("%2d:00%s %s", hour, cfg.agendaTimeGridDots, cfg.agendaTimeGridRule),
		})
	end
	if isToday then
		local now = os.date("*t")
		table.insert(rows, {
			_gridMinutes = now.hour * 60 + now.min,
			isGrid = true,
			isNow = true,
			display = string.format("%2d:%02d%s %s", now.hour, now.min, cfg.agendaTimeGridDots, cfg.agendaTimeGridNow),
		})
	end

	for _, item in ipairs(timed) do
		table.insert(rows, item)
	end
	-- Stable within a minute: grid rule first, then "now", then entries, so a
	-- task at exactly 16:00 reads as sitting below the 16:00 rule.
	table.sort(rows, function(a, b)
		if a._gridMinutes ~= b._gridMinutes then
			return a._gridMinutes < b._gridMinutes
		end
		local function rank(x)
			return (x.isGrid and not x.isNow) and 0 or (x.isNow and 1 or 2)
		end
		if rank(a) ~= rank(b) then
			return rank(a) < rank(b)
		end
		return stableOrder(a, b)
	end)

	local out = {}
	for _, item in ipairs(untimed) do
		table.insert(out, item)
	end
	for _, item in ipairs(rows) do
		table.insert(out, item)
	end
	return out
end

---The relative-date column: how far off a date is, in words, padded so every
---section's text starts at the same column.
---
---The absolute date is deliberately NOT included. "In  2 d.:" already fixes the
---day relative to the agenda date being viewed, so printing "2026-09-01 Tue"
---next to it repeated the same fact and pushed the task text right.
---@param targetDateStr string the day being viewed, YYYY-MM-DD
---@param dateStr string the task's date, YYYY-MM-DD
---@return string padded label
local function relativeDateLabel(targetDateStr, dateStr)
	local label
	if dateStr == targetDateStr then
		label = "(today)"
	else
		local days = common.daysBetween(targetDateStr, dateStr)
		if days > 0 then
			label = string.format("In %2d d.:", days)
		else
			label = string.format("%2d d. ago:", -days)
		end
	end
	return label .. string.rep(" ", math.max(1, RELATIVE_DATE_WIDTH - #label))
end

---Is this file the configured inbox?
---
---Capture drops tasks into inboxFile without tagging them, so file location has
---to count as inbox on its own -- otherwise a captured task falls straight
---through to Today (or Due Soon) and the Inbox section only ever shows the
---explicitly @in/@inbox-tagged ones.
---
---Compared as resolved absolute paths: the config value is a "~/..." string
---while task.filePath is absolute, and either side may be a symlink.
---@param filePath string|nil
---@return boolean
local function isInboxFile(filePath)
	if not filePath or not config.config.inboxFile then
		return false
	end
	local function canonical(path)
		local expanded = vim.fn.expand(path)
		return vim.fn.resolve(vim.fn.fnamemodify(expanded, ":p"))
	end
	local ok, result = pcall(function()
		return canonical(filePath) == canonical(config.config.inboxFile)
	end)
	return ok and result or false
end

---Check if a task should be included based on tag filters
---@param task table Parsed task
---@return boolean
local function passesTagFilter(task)
	if #filterTags == 0 then
		return true
	end

	-- All filter tags must be present (AND logic)
	for _, filterTag in ipairs(filterTags) do
		local hasTag = false
		for _, taskTag in ipairs(task.tags) do
			if taskTag == filterTag then
				hasTag = true
				break
			end
		end
		if not hasTag then
			return false
		end
	end

	return true
end

---Check if an open task has expired via a past @kill() date
---@param task table Parsed task
---@param referenceDateStr string Reference date in YYYY-MM-DD format
---@return boolean true if the task is expired and should be hidden
local function isExpiredByKill(task, referenceDateStr)
	if task.status ~= "open" then
		return false
	end
	if not task.kill then
		return false
	end
	local killDateStr = string.format("%04d-%02d-%02d", task.kill.year, task.kill.month, task.kill.day)
	return killDateStr < referenceDateStr
end

-- ============================================================================
-- Calendar items: @meet()/@rdv() appointments and @event() ranges
-- ============================================================================

---YYYY-MM-DD plus n days (calendar arithmetic, DST-safe).
local function addDaysStr(dateStr, n)
	local y, m, d = dateStr:match("(%d+)-(%d+)-(%d+)")
	return os.date("%Y-%m-%d", os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(d) + n, hour = 12 }))
end

local function hhmm(t)
	return string.format("%02d:%02d", t.hour, t.min)
end

---Label, clock time and text for one day of a calendar occurrence.
---@param src table task or entry carrying .meet or .event
---@param idx number day of the occurrence, 1-based
---@param n number days the occurrence spans
---@return string label ("14:00-16:00", "-01:00", "MEET:", "EVENT:"), number|nil minutes, string text
local function calendarParts(src, idx, n)
	local spec = src.meet or src.event
	local label, minutes, tz
	if spec.kind == "meet" then
		local s, e = spec.start, spec["end"]
		if not s then
			label = "MEET:"
		elseif idx == 1 then
			label = hhmm(s) .. (e and ("-" .. hhmm(e)) or "")
			minutes = s.hour * 60 + s.min
		else
			label = "-" .. hhmm(e) -- second day of an overnight appointment
		end
		tz = spec.tz_str
	else
		local s, e = spec.start, spec["end"]
		if idx == 1 and s.hasTime then
			label = hhmm(s) .. ((n == 1 and e.hasTime) and ("-" .. hhmm(e)) or "")
			minutes = s.hour * 60 + s.min
			tz = s.tz_str
			if n == 1 and e.tz_str and e.tz_str ~= s.tz_str then
				tz = (s.tz_str or "") .. "→" .. e.tz_str
			end
		elseif idx == n and e.hasTime then
			label = "-" .. hhmm(e)
			tz = e.tz_str
		else
			label = "EVENT:"
		end
	end
	local text = src.text
	if n > 1 then
		text = text .. string.format(" (%d/%d)", idx, n)
	end
	if tz then
		text = text .. " (" .. tz .. ")"
	end
	return label, minutes, text
end

---Calendar items for every day in [fromStr, toStr], keyed by date.
---Open tasks carrying a calendar tag show the date as written (marking them
---done advances a repeater); plain calendar entries show every repeater
---occurrence. Neither is ever overdue: a past occurrence stays on its day.
---@param tasks table parsed tasks
---@param entries table|nil parsed calendar entries
---@param fromStr string
---@param toStr string
---@param currentDateStr string real today, for @kill expiry
---@param skipKeys table|nil "file:line" keys to leave out (inbox items)
---@return table byDay { [dateStr] = { item, ... } }
local function collectCalendarItems(tasks, entries, fromStr, toStr, currentDateStr, skipKeys)
	local byDay = {}
	local function add(src, expandRepeats)
		local spec = src.meet or src.event
		if not spec or not passesTagFilter(src) then
			return
		end
		if skipKeys and skipKeys[src.filePath .. ":" .. src.lineNum] then
			return
		end
		for _, occ in ipairs(parser.calendarOccurrences(spec, fromStr, toStr, expandRepeats)) do
			local n = occ.lengthDays + 1
			for i = 0, occ.lengthDays do
				local dayStr = addDaysStr(occ.startStr, i)
				if dayStr >= fromStr and dayStr <= toStr then
					local label, minutes, text = calendarParts(src, i + 1, n)
					byDay[dayStr] = byDay[dayStr] or {}
					table.insert(byDay[dayStr], {
						filePath = src.filePath,
						lineNum = src.lineNum,
						task = src,
						type = "calendar",
						sortOrder = 5,
						timeMinutes = minutes,
						label = label,
						text = text,
						kindWord = spec.kind == "meet" and "Meet: " or "Event: ",
					})
				end
			end
		end
	end
	for _, task in ipairs(tasks) do
		if (task.meet or task.event) and task.status == "open" and not isExpiredByKill(task, currentDateStr) then
			add(task, false)
		end
	end
	for _, entry in ipairs(entries or {}) do
		add(entry, true)
	end
	return byDay
end

---Get tasks for the agenda view
---@param startUnix number Start timestamp
---@param endUnix number End timestamp
---@return table sortedDates, table dayTasks
local function getAgendaTasks(startUnix, endUnix)
	local currentTime = os.time()
	local currentDateTable = os.date("*t", currentTime)
	local currentDateStr = string.format(
		"%04d-%02d-%02d",
		currentDateTable.year,
		currentDateTable.month,
		currentDateTable.day
	)

	-- Initialize days
	local sortedDates = {}
	local days = {}

	local i = 0
	while true do
		local dayUnix = startUnix + (i * common.oneDay)
		if dayUnix > endUnix then
			break
		end

		local dateStr = os.date("%Y-%m-%d", dayUnix)
		days[dateStr] = {}
		table.insert(sortedDates, dateStr)
		i = i + 1
	end

	-- Get all tasks (and plain-bullet calendar entries, same pass)
	local allTasks, allEntries = common.getAllTasks({ excludeDone = false, withEntries = true })

	for _, task in ipairs(allTasks) do
		if not passesTagFilter(task) then
			goto continue
		end

		-- Skip tasks with @bday or @ann - they're processed separately below
		local hasBday = parser.extractBday(task.line)
		local hasAnn = parser.extractAnn(task.line)
		if hasBday or hasAnn then
			goto continue
		end

		-- Determine which dates this task appears on
		local taskDates = {}

		-- Track if this task has any date
		local hasAnyDate = task.do_ or task.due or task.done or task.kill or task.meet or task.event

		-- Done/Killed tasks only appear on their completion/kill date (state machine)
		-- They should NOT appear on @do/@due dates
		if task.status == "done" or task.status == "killed" then
			-- @done (completion) date
			if task.done then
				local doneDateStr = string.format("%04d-%02d-%02d", task.done.year, task.done.month, task.done.day)
				if days[doneDateStr] then
					table.insert(days[doneDateStr], {
						filePath = task.filePath,
						lineNum = task.lineNum,
						display = "Done: " .. task.text,
						task = task,
						type = "done",
					})
				end
			end

			-- @kill (cancellation) date
			if task.kill then
				local killDateStr = string.format("%04d-%02d-%02d", task.kill.year, task.kill.month, task.kill.day)
				if days[killDateStr] then
					table.insert(days[killDateStr], {
						filePath = task.filePath,
						lineNum = task.lineNum,
						display = "Killed: " .. task.text,
						task = task,
						type = "killed",
					})
				end
			end

			-- Skip to next task - don't process @do/@due for done/killed tasks
			goto continue
		end

		-- Below this point: only OPEN tasks

		-- Skip open tasks with a past @kill() expiry date
		if isExpiredByKill(task, currentDateStr) then
			goto continue
		end

		-- #do (scheduled) date - show on the scheduled date
		if task.do_ then
			local doDateStr = string.format("%04d-%02d-%02d", task.do_.year, task.do_.month, task.do_.day)
			if days[doDateStr] then
				local timeStr = formatTimeForDisplay(task.do_)
				local displayStr = ""
				if timeStr ~= "" then
					displayStr = timeStr .. " | "
				end
				displayStr = displayStr .. "Do: " .. task.text
				table.insert(days[doDateStr], {
					filePath = task.filePath,
					lineNum = task.lineNum,
					display = displayStr,
					task = task,
					type = "scheduled",
				})
				taskDates[doDateStr] = true
			end

			-- Show overdue #do tasks on today
			if doDateStr < currentDateStr then
				if days[currentDateStr] and not taskDates[currentDateStr] then
					local daysAgo = common.daysBetween(doDateStr, currentDateStr)
					local displayStr = "OD: " .. task.text .. " (Do: " .. daysAgo .. "d ago)"
					table.insert(days[currentDateStr], {
						filePath = task.filePath,
						lineNum = task.lineNum,
						display = displayStr,
						task = task,
						type = "overdue",
					})
					taskDates[currentDateStr] = true
				end
			end
		end

		-- #due (deadline) date - show on the due date
		if task.due then
			local dueDateStr = string.format("%04d-%02d-%02d", task.due.year, task.due.month, task.due.day)
			if days[dueDateStr] then
				local timeStr = formatTimeForDisplay(task.due)
				local displayStr = ""
				if timeStr ~= "" then
					displayStr = timeStr .. " | "
				end
				displayStr = displayStr .. "Due: " .. task.text
				table.insert(days[dueDateStr], {
					filePath = task.filePath,
					lineNum = task.lineNum,
					display = displayStr,
					task = task,
					type = "deadline",
				})
				taskDates[dueDateStr] = true
			end

			-- Show overdue #due tasks on today
			if dueDateStr < currentDateStr then
				if days[currentDateStr] and not taskDates[currentDateStr] then
					local daysAgo = common.daysBetween(dueDateStr, currentDateStr)
					local displayStr = "OD: " .. task.text .. " (Due: " .. daysAgo .. "d ago)"
					table.insert(days[currentDateStr], {
						filePath = task.filePath,
						lineNum = task.lineNum,
						display = displayStr,
						task = task,
						type = "overdue",
					})
					taskDates[currentDateStr] = true
				end
			end
		end

		-- Dateless tasks - show on today only
		if not hasAnyDate then
			if days[currentDateStr] then
				table.insert(days[currentDateStr], {
					filePath = task.filePath,
					lineNum = task.lineNum,
					display = task.text,
					task = task,
					type = "dateless",
				})
			end
		end

		::continue::
	end

	-- Appointments and multi-day events (@meet/@rdv/@event)
	if #sortedDates > 0 then
		local calByDay =
			collectCalendarItems(allTasks, allEntries, sortedDates[1], sortedDates[#sortedDates], currentDateStr)
		for dateStr, items in pairs(calByDay) do
			for _, item in ipairs(items) do
				if item.label:match("^%-?%d") then
					item.display = item.label .. " | " .. item.kindWord .. item.text
				else
					item.display = item.kindWord .. item.text
				end
				table.insert(days[dateStr], item)
			end
		end
	end

	-- Process @bday and @ann items (birthdays and anniversaries)
	-- These are virtual recurring events calculated for ALL years in view range
	local startDate = os.date("*t", startUnix)
	local endDate = os.date("*t", endUnix)
	local todayUnix = os.time({
		year = currentDateTable.year,
		month = currentDateTable.month,
		day = currentDateTable.day,
		hour = 0,
	})

	---Add occurrences for a recurring annual event across all years in view
	---@param task table The parsed task
	---@param info table Parsed bday/ann info { year, month, day, warning }
	---@param emoji string "🎂" or "🎉"
	---@param eventType string "birthday" or "anniversary"
	local function addAnnualEvent(task, info, emoji, eventType, bdaySortOrder)
		-- Check each year that could have an occurrence in the view range
		-- Include an extra year on each side for warnings
		for year = startDate.year - 1, endDate.year + 1 do
			-- Skip years before the event date (the tag year itself is a valid occurrence)
			if year < info.year then
				goto continue_year
			end

			-- Use original event year from the text (e.g., "- 2009-02-22 @ann(2026-...)")
			-- for accurate ordinal, since the @ann year is the next occurrence
			local originalYear = parser.extractOriginalEventYear(task.line)
			local yearsCount
			if originalYear then
				yearsCount = year - originalYear
			else
				yearsCount = year - info.year
			end
			local ordinalSuffix = ""
			if yearsCount > 0 then
				ordinalSuffix = " (" .. parser.getOrdinal(yearsCount) .. ")"
			end
			local occurrenceDateStr = string.format("%04d-%02d-%02d", year, info.month, info.day)
			local occurrenceUnix = os.time({ year = year, month = info.month, day = info.day, hour = 0 })

			-- Add the event on its actual date if in view
			if days[occurrenceDateStr] then
				table.insert(days[occurrenceDateStr], {
					filePath = task.filePath,
					lineNum = task.lineNum,
					display = emoji .. " " .. task.text .. ordinalSuffix,
					task = task,
					type = eventType,
					sortOrder = bdaySortOrder,
					daysUntil = 0,
				})
			end

			-- Handle overdue: occurrence passed but task still open — pin to today
			if occurrenceUnix < todayUnix and task.status ~= "done" and task.status ~= "killed" then
				if days[currentDateStr] then
					local daysAgo = common.daysBetween(occurrenceDateStr, currentDateStr)
					local prefix = string.format("%2d d. ago: ", daysAgo)
					table.insert(days[currentDateStr], {
						filePath = task.filePath,
						lineNum = task.lineNum,
						display = prefix .. emoji .. " " .. task.text .. ordinalSuffix,
						task = task,
						type = "overdue",
						sortOrder = 3,
						_daysAgo = daysAgo,
					})
				end
			end

			-- Handle warning
			if info.warning then
				local warningStart = parser.subtractWarningPeriod(
					{ year = year, month = info.month, day = info.day },
					info.warning
				)
				local warningStartUnix = os.time({
					year = warningStart.year,
					month = warningStart.month,
					day = warningStart.day,
					hour = 0,
				})

				-- Determine where to show the warning
				local warningShowDate
				if todayUnix >= warningStartUnix and todayUnix < occurrenceUnix then
					-- We're in the warning period: pin to today
					warningShowDate = currentDateStr
				else
					-- Not in warning period: show on warning start date
					warningShowDate = string.format(
						"%04d-%02d-%02d",
						warningStart.year,
						warningStart.month,
						warningStart.day
					)
				end

				if days[warningShowDate] and warningShowDate ~= occurrenceDateStr then
					local showUnix = os.time({
						year = tonumber(warningShowDate:sub(1, 4)),
						month = tonumber(warningShowDate:sub(6, 7)),
						day = tonumber(warningShowDate:sub(9, 10)),
						hour = 0,
					})
					local daysUntil = math.floor((occurrenceUnix - showUnix) / common.oneDay)
					local monthName = os.date("%b", occurrenceUnix)
					local warningOrdinal = ""
					if yearsCount > 0 then
						warningOrdinal = parser.getOrdinal(yearsCount) .. " on "
					end
					table.insert(days[warningShowDate], {
						filePath = task.filePath,
						lineNum = task.lineNum,
						display = emoji
							.. " "
							.. task.text
							.. " in "
							.. daysUntil
							.. "d ("
							.. warningOrdinal
							.. monthName
							.. " "
							.. info.day
							.. ")",
						task = task,
						type = eventType .. "_warning",
						sortOrder = bdaySortOrder,
						daysUntil = daysUntil,
					})
				end
			end

			::continue_year::
		end
	end

	for _, task in ipairs(allTasks) do
		if not passesTagFilter(task) then
			goto continue_bday
		end

		local bdayStr = parser.extractBday(task.line)
		if bdayStr then
			local bdayInfo = parser.parseBdayAnn(bdayStr)
			if bdayInfo then
				-- Same sortOrder as anniversaries so they interleave by date
				addAnnualEvent(task, bdayInfo, "🎂", "birthday", 1)
			end
		end

		local annStr = parser.extractAnn(task.line)
		if annStr then
			local annInfo = parser.parseBdayAnn(annStr)
			if annInfo then
				-- Same sortOrder as birthdays so they interleave by date
				addAnnualEvent(task, annInfo, "🎉", "anniversary", 1)
			end
		end

		::continue_bday::
	end

	-- Sort each day's items: bday/ann (sortOrder=1, interleaved by daysUntil),
	-- then calendar events (sortOrder=5), then tasks (sortOrder=10).
	for _, dateStr in ipairs(sortedDates) do
		table.sort(days[dateStr], function(a, b)
			local orderA = a.sortOrder or 10
			local orderB = b.sortOrder or 10
			if orderA ~= orderB then
				return orderA < orderB
			end
			-- For birthday/anniversary items, sort by days until event (closest first)
			if a.daysUntil and b.daysUntil then
				if a.daysUntil ~= b.daysUntil then
					return a.daysUntil < b.daysUntil
				end
			end
			-- Within same sortOrder, sort calendar events by time
			if a.type == "calendar" and b.type == "calendar" then
				local timeA = a.task and a.task._startTime or "99:99"
				local timeB = b.task and b.task._startTime or "99:99"
				if timeA ~= timeB then
					return timeA < timeB
				end
			end
			return stableOrder(a, b)
		end)
	end

	return sortedDates, days
end

---Collect birthday and anniversary items for a single target date
---@param allTasks table All parsed tasks
---@param targetDateStr string Target date "YYYY-MM-DD"
---@param currentDateStr string Actual today "YYYY-MM-DD"
---@return table Array of agenda items
local function collectBdayAnnForDate(allTasks, targetDateStr, currentDateStr)
	local items = {}
	local tY, tM, tD = targetDateStr:match("(%d+)-(%d+)-(%d+)")
	local targetYear = tonumber(tY)
	local targetMonth = tonumber(tM)
	local targetDay = tonumber(tD)
	local targetUnix = os.time({ year = targetYear, month = targetMonth, day = targetDay, hour = 0 })
	local todayUnix = os.time({
		year = tonumber(currentDateStr:sub(1, 4)),
		month = tonumber(currentDateStr:sub(6, 7)),
		day = tonumber(currentDateStr:sub(9, 10)),
		hour = 0,
	})

	for _, task in ipairs(allTasks) do
		if not passesTagFilter(task) then
			goto continue_bday
		end

		local bdayStr = parser.extractBday(task.line)
		local annStr = parser.extractAnn(task.line)
		if not bdayStr and not annStr then
			goto continue_bday
		end

		local tagStr = bdayStr or annStr
		local info = parser.parseBdayAnn(tagStr)
		if not info then
			goto continue_bday
		end

		local emoji = bdayStr and "🎂" or "🎉"
		local eventType = bdayStr and "birthday" or "anniversary"
		-- Same sortOrder for both so they interleave by date in agenda sort sites
		local bdaySortOrder = 1

		-- Check if this year's occurrence falls on the target date
		if info.month == targetMonth and info.day == targetDay and targetYear >= info.year then
			local originalYear = parser.extractOriginalEventYear(task.line)
			local yearsCount = originalYear and (targetYear - originalYear) or (targetYear - info.year)
			local ordinalSuffix = yearsCount > 0 and (" (" .. parser.getOrdinal(yearsCount) .. ")") or ""

			table.insert(items, {
				filePath = task.filePath,
				lineNum = task.lineNum,
				display = emoji .. " " .. task.text .. ordinalSuffix,
				task = task,
				type = eventType,
				sortOrder = bdaySortOrder,
				daysUntil = 0,
			})
		end

		-- Check if this year's occurrence is overdue (date has passed, task still open)
		if targetYear >= info.year and task.status ~= "done" and task.status ~= "killed" then
			local occurrenceDateStr = string.format("%04d-%02d-%02d", targetYear, info.month, info.day)
			if occurrenceDateStr < targetDateStr and targetDateStr == currentDateStr then
				local originalYear = parser.extractOriginalEventYear(task.line)
				local yearsCount = originalYear and (targetYear - originalYear) or (targetYear - info.year)
				local ordinalSuffix = yearsCount > 0 and (" (" .. parser.getOrdinal(yearsCount) .. ")") or ""
				local daysAgo = common.daysBetween(occurrenceDateStr, targetDateStr)

				table.insert(items, {
					filePath = task.filePath,
					lineNum = task.lineNum,
					display = emoji .. " " .. task.text .. ordinalSuffix,
					task = task,
					type = eventType .. "_overdue",
					sortOrder = bdaySortOrder,
					daysUntil = 0,
					_daysAgo = daysAgo,
				})
			end
		end

		-- Check if a warning should show on the target date
		-- Only for occurrences at or after info.year (the next scheduled occurrence)
		if info.warning and targetYear >= info.year then
			local occurrenceUnix = os.time({ year = targetYear, month = info.month, day = info.day, hour = 0 })

			-- Only show warnings before the event
			if targetUnix < occurrenceUnix then
				local warningStart = parser.subtractWarningPeriod(
					{ year = targetYear, month = info.month, day = info.day },
					info.warning
				)
				local warningStartUnix = os.time({
					year = warningStart.year,
					month = warningStart.month,
					day = warningStart.day,
					hour = 0,
				})

				-- Determine where to show the warning
				local shouldShow = false
				if todayUnix >= warningStartUnix and todayUnix < occurrenceUnix then
					-- We're in the warning period: pin to today
					shouldShow = (targetDateStr == currentDateStr)
				else
					-- Not in warning period: show on warning start date
					local warningDateStr = string.format(
						"%04d-%02d-%02d",
						warningStart.year,
						warningStart.month,
						warningStart.day
					)
					shouldShow = (targetDateStr == warningDateStr)
				end

				if shouldShow then
					local originalYear = parser.extractOriginalEventYear(task.line)
					local yearsCount = originalYear and (targetYear - originalYear) or (targetYear - info.year)
					local daysUntil = math.floor((occurrenceUnix - targetUnix) / common.oneDay)
					local monthName = os.date("%b", occurrenceUnix)
					local warningOrdinal = yearsCount > 0 and (parser.getOrdinal(yearsCount) .. " on ") or ""

					table.insert(items, {
						filePath = task.filePath,
						lineNum = task.lineNum,
						display = emoji
							.. " "
							.. task.text
							.. " in "
							.. daysUntil
							.. "d ("
							.. warningOrdinal
							.. monthName
							.. " "
							.. info.day
							.. ")",
						task = task,
						type = eventType .. "_warning",
						sortOrder = bdaySortOrder,
						daysUntil = daysUntil,
					})
				end
			end
		end

		::continue_bday::
	end

	return items
end

---Get tasks organized by semantic sections for the daily super-agenda
---@param targetDateStr string Target date in "YYYY-MM-DD" format
---@return table sections Array of { name, items[] }
local function getDailyAgendaTasks(targetDateStr)
	local currentTime = os.time()
	local currentDateTable = os.date("*t", currentTime)
	local currentDateStr = string.format(
		"%04d-%02d-%02d",
		currentDateTable.year,
		currentDateTable.month,
		currentDateTable.day
	)

	local isActualToday = (targetDateStr == currentDateStr)

	-- Parse target date
	local tY, tM, tD = targetDateStr:match("(%d+)-(%d+)-(%d+)")
	local targetYear = tonumber(tY)
	local targetUnix = os.time({ year = targetYear, month = tonumber(tM), day = tonumber(tD), hour = 0 })

	-- Compute "due soon" end date
	local dueSoonDays = config.config.dueSoonDays
	local dueSoonEndUnix = targetUnix + (dueSoonDays * common.oneDay)
	local dueSoonEndStr = os.date("%Y-%m-%d", dueSoonEndUnix)

	-- Collect all tasks once (and plain-bullet calendar entries, same pass)
	local allTasks, allEntries = common.getAllTasks({ excludeDone = false, withEntries = true })

	-- Accumulators for each section
	local inboxItems = {}
	local todayItems = {}
	local overdueItems = {}
	local dueSoonItems = {}

	-- Track tasks placed in each section to avoid duplication
	local inboxTaskKeys = {} -- keyed by filePath..":"..lineNum
	local todayTaskKeys = {}

	-- === PASS 1: Collect inbox items ===
	for _, task in ipairs(allTasks) do
		if not passesTagFilter(task) then
			goto continue_inbox
		end
		if task.status == "done" or task.status == "killed" then
			goto continue_inbox
		end
		if isExpiredByKill(task, currentDateStr) then
			goto continue_inbox
		end

		-- Tagged @in/@inbox, OR simply living in inbox.md.
		if parser.isInbox(task.line) or isInboxFile(task.filePath) then
			local key = task.filePath .. ":" .. task.lineNum
			inboxTaskKeys[key] = true
			-- An inbox item can still carry @do/@due -- capture from Raycast often
			-- sets one. Show it in the same relative-date column the other sections
			-- use, so a captured task that is due today reads as due today rather
			-- than as an undated note. @do wins over @due, as everywhere else.
			local stamp, kind
			if task.do_ then
				stamp, kind = task.do_, "Do: "
			elseif task.due then
				stamp, kind = task.due, "Due: "
			end

			local display = task.text
			if stamp then
				local stampStr = string.format("%04d-%02d-%02d", stamp.year, stamp.month, stamp.day)
				-- Relative to the day being VIEWED, not the real today: every other
				-- section labels against targetDateStr, and Inbox showing a different
				-- frame of reference while paging would read as a bug.
				display = relativeDateLabel(targetDateStr, stampStr) .. kind .. task.text
			end

			table.insert(inboxItems, {
				filePath = task.filePath,
				lineNum = task.lineNum,
				display = display,
				task = task,
				type = "inbox",
			})
		end

		::continue_inbox::
	end

	-- === PASS 2: Collect "Today" items ===

	-- 2b: Birthday/anniversary items (overdue ones go to overdueItems)
	local bdayAnnItems = collectBdayAnnForDate(allTasks, targetDateStr, currentDateStr)
	for _, item in ipairs(bdayAnnItems) do
		if item.type == "birthday_overdue" or item.type == "anniversary_overdue" then
			local daysAgo = item._daysAgo or 0
			item.display = string.format("%2d d. ago: ", daysAgo) .. item.display
			item.type = "overdue"
			item.sortOrder = 3
			table.insert(overdueItems, item)
		else
			table.insert(todayItems, item)
		end
	end

	-- 2c: Scheduled (@do), due (@due), overdue, done/killed, dateless tasks
	for _, task in ipairs(allTasks) do
		if not passesTagFilter(task) then
			goto continue_today
		end
		local key = task.filePath .. ":" .. task.lineNum
		if inboxTaskKeys[key] then
			goto continue_today
		end

		-- Skip bday/ann items (handled above)
		if parser.extractBday(task.line) or parser.extractAnn(task.line) then
			goto continue_today
		end

		-- Done/Killed: only show on their completion/kill date
		if task.status == "done" or task.status == "killed" then
			if task.done then
				local doneDateStr = string.format("%04d-%02d-%02d", task.done.year, task.done.month, task.done.day)
				if doneDateStr == targetDateStr then
					todayTaskKeys[key] = true
					table.insert(todayItems, {
						filePath = task.filePath,
						lineNum = task.lineNum,
						display = "DONE:      " .. task.text,
						task = task,
						type = "done",
						sortOrder = 20,
					})
				end
			end
			if task.kill then
				local killDateStr = string.format("%04d-%02d-%02d", task.kill.year, task.kill.month, task.kill.day)
				if killDateStr == targetDateStr then
					todayTaskKeys[key] = true
					table.insert(todayItems, {
						filePath = task.filePath,
						lineNum = task.lineNum,
						display = "KILLED:    " .. task.text,
						task = task,
						type = "killed",
						sortOrder = 20,
					})
				end
			end
			goto continue_today
		end

		-- Open tasks only below this point

		-- Skip open tasks with a past @kill() expiry date
		if isExpiredByKill(task, currentDateStr) then
			goto continue_today
		end

		local hasAnyDate = task.do_ or task.due or task.done or task.kill or task.meet or task.event
		local placedInToday = false

		-- @do() scheduled for target date
		if task.do_ then
			local doDateStr = string.format("%04d-%02d-%02d", task.do_.year, task.do_.month, task.do_.day)
			if doDateStr == targetDateStr then
				local timeStr = formatTimeForDisplay(task.do_)
				local prefix
				if timeStr ~= "" then
					prefix = string.format("%-11s", timeStr)
				else
					prefix = "DO:        "
				end
				todayTaskKeys[key] = true
				table.insert(todayItems, {
					filePath = task.filePath,
					lineNum = task.lineNum,
					display = prefix .. task.text,
					task = task,
					type = "scheduled",
					sortOrder = 10,
				})
				placedInToday = true
			end

			-- Overdue @do
			if doDateStr < targetDateStr and not placedInToday then
				local daysAgo = common.daysBetween(doDateStr, targetDateStr)
				local prefix = string.format("%2d d. ago: ", daysAgo)
				todayTaskKeys[key] = true
				table.insert(overdueItems, {
					filePath = task.filePath,
					lineNum = task.lineNum,
					display = prefix .. task.text,
					task = task,
					type = "overdue",
					sortOrder = 3,
					_daysAgo = daysAgo,
				})
				placedInToday = true
			end
		end

		-- @due() deadline on target date
		if task.due then
			local dueDateStr = string.format("%04d-%02d-%02d", task.due.year, task.due.month, task.due.day)
			if dueDateStr == targetDateStr and not placedInToday then
				local timeStr = formatTimeForDisplay(task.due)
				local prefix
				if timeStr ~= "" then
					prefix = string.format("%-11s", timeStr)
				else
					prefix = "DUE:       "
				end
				todayTaskKeys[key] = true
				table.insert(todayItems, {
					filePath = task.filePath,
					lineNum = task.lineNum,
					display = prefix .. task.text,
					task = task,
					type = "deadline",
					sortOrder = 10,
				})
				placedInToday = true
			end

			-- Overdue @due
			if dueDateStr < targetDateStr and not placedInToday then
				local daysAgo = common.daysBetween(dueDateStr, targetDateStr)
				local prefix = string.format("%2d d. ago: ", daysAgo)
				todayTaskKeys[key] = true
				table.insert(overdueItems, {
					filePath = task.filePath,
					lineNum = task.lineNum,
					display = prefix .. task.text,
					task = task,
					type = "overdue",
					sortOrder = 3,
					_daysAgo = daysAgo,
				})
				placedInToday = true
			end
		end

		-- Dateless tasks: only show on actual today
		if not hasAnyDate and isActualToday then
			todayTaskKeys[key] = true
			table.insert(todayItems, {
				filePath = task.filePath,
				lineNum = task.lineNum,
				display = task.text,
				task = task,
				type = "dateless",
				sortOrder = 15,
			})
		end

		::continue_today::
	end

	-- 2d: Appointments and multi-day events (@meet/@rdv/@event) on this day.
	-- Never overdue; inbox items stay in Inbox until refiled.
	local calToday = collectCalendarItems(allTasks, allEntries, targetDateStr, targetDateStr, currentDateStr, inboxTaskKeys)
	for _, item in ipairs(calToday[targetDateStr] or {}) do
		-- Same 11-wide column as "DO:"/"DUE:"; a full "HH:MM-HH:MM" range
		-- fills it, so it still gets one space before the text.
		item.display = (#item.label >= 11 and (item.label .. " ") or string.format("%-11s", item.label)) .. item.text
		todayTaskKeys[item.filePath .. ":" .. item.lineNum] = true
		table.insert(todayItems, item)
	end

	-- === PASS 3: Collect "Due Soon" items ===
	-- Track which bday/ann tasks are already shown in Today or Overdue
	local bdayAnnShownKeys = {}
	for _, item in ipairs(todayItems) do
		if item.type == "birthday" or item.type == "anniversary"
			or item.type == "birthday_warning" or item.type == "anniversary_warning" then
			bdayAnnShownKeys[item.filePath .. ":" .. item.lineNum] = true
		end
	end
	for _, item in ipairs(overdueItems) do
		local key = item.filePath .. ":" .. item.lineNum
		bdayAnnShownKeys[key] = true
	end

	for _, task in ipairs(allTasks) do
		if not passesTagFilter(task) then
			goto continue_soon
		end
		if task.status == "done" or task.status == "killed" then
			goto continue_soon
		end
		if isExpiredByKill(task, currentDateStr) then
			goto continue_soon
		end
		local key = task.filePath .. ":" .. task.lineNum
		if inboxTaskKeys[key] or todayTaskKeys[key] then
			goto continue_soon
		end

		-- Check for upcoming bday/ann events within the due-soon window
		local bdayStr = parser.extractBday(task.line)
		local annStr = parser.extractAnn(task.line)
		if bdayStr or annStr then
			-- Skip if already showing in Today section
			if bdayAnnShownKeys[key] then
				goto continue_soon
			end
			local tagStr = bdayStr or annStr
			local info = parser.parseBdayAnn(tagStr)
			if info and targetYear >= info.year then
				local occurrenceDateStr = string.format("%04d-%02d-%02d", targetYear, info.month, info.day)
				if occurrenceDateStr > targetDateStr and occurrenceDateStr <= dueSoonEndStr then
					local emoji = bdayStr and "🎂" or "🎉"
					local originalYear = parser.extractOriginalEventYear(task.line)
					local yearsCount = originalYear and (targetYear - originalYear) or (targetYear - info.year)
					local ordinalSuffix = yearsCount > 0 and (" " .. parser.getOrdinal(yearsCount)) or ""
					local daysUntil = common.daysBetween(targetDateStr, occurrenceDateStr)
					local dayAbbr = common.getShortWeekdayName(targetYear, info.month, info.day)
					table.insert(dueSoonItems, {
						filePath = task.filePath,
						lineNum = task.lineNum,
						display = string.format("In %2d d.:  ", daysUntil) .. occurrenceDateStr .. " " .. dayAbbr .. " " .. emoji .. " " .. task.text .. " (" .. ordinalSuffix .. ")",
						task = task,
						type = bdayStr and "birthday_warning" or "anniversary_warning",
						_dueDateStr = occurrenceDateStr,
						sortOrder = 5,
					})
				end
			end
			goto continue_soon
		end

		-- Upcoming @due() items
		if task.due then
			local dueDateStr = string.format("%04d-%02d-%02d", task.due.year, task.due.month, task.due.day)
			if dueDateStr > targetDateStr and dueDateStr <= dueSoonEndStr then
				local daysUntil = common.daysBetween(targetDateStr, dueDateStr)
				local prefix = relativeDateLabel(targetDateStr, dueDateStr)
				table.insert(dueSoonItems, {
					filePath = task.filePath,
					lineNum = task.lineNum,
					display = prefix .. "Due: " .. task.text,
					task = task,
					type = "due_soon",
					_dueDateStr = dueDateStr,
					sortOrder = 10,
				})
			end
		end

		-- Upcoming @do() items
		if task.do_ then
			local doDateStr = string.format("%04d-%02d-%02d", task.do_.year, task.do_.month, task.do_.day)
			if doDateStr > targetDateStr and doDateStr <= dueSoonEndStr then
				-- Don't duplicate if already showing via @due
				local alreadyAdded = false
				for _, item in ipairs(dueSoonItems) do
					if item.filePath == task.filePath and item.lineNum == task.lineNum then
						alreadyAdded = true
						break
					end
				end
				if not alreadyAdded then
					local daysUntil = common.daysBetween(targetDateStr, doDateStr)
					local prefix = relativeDateLabel(targetDateStr, doDateStr)
					table.insert(dueSoonItems, {
						filePath = task.filePath,
						lineNum = task.lineNum,
						display = prefix .. "Do: " .. task.text,
						task = task,
						type = "due_soon",
						_dueDateStr = doDateStr,
						sortOrder = 10,
					})
				end
			end
		end

		::continue_soon::
	end

	-- Upcoming appointments/events. With a warning (-Nx) they show from the
	-- warning start; without one, inside the usual Due Soon window.
	local function addCalendarSoon(src, expandRepeats)
		local spec = src.meet or src.event
		if not spec or not passesTagFilter(src) then
			return
		end
		local key = src.filePath .. ":" .. src.lineNum
		if inboxTaskKeys[key] or todayTaskKeys[key] then
			return
		end
		local nextOcc
		for _, occ in ipairs(parser.calendarOccurrences(spec, addDaysStr(targetDateStr, 1), addDaysStr(targetDateStr, 800), expandRepeats)) do
			if occ.startStr > targetDateStr then
				nextOcc = occ
				break
			end
		end
		if not nextOcc then
			return
		end
		local visible
		if spec.warning then
			local y, m, d = nextOcc.startStr:match("(%d+)-(%d+)-(%d+)")
			local ws = parser.subtractWarningPeriod({ year = tonumber(y), month = tonumber(m), day = tonumber(d) }, spec.warning)
			visible = string.format("%04d-%02d-%02d", ws.year, ws.month, ws.day) <= targetDateStr
		else
			visible = nextOcc.startStr <= dueSoonEndStr
		end
		if not visible then
			return
		end
		local label, _, text = calendarParts(src, 1, nextOcc.lengthDays + 1)
		local when = label:match("^%d") and (label .. " ") or ""
		table.insert(dueSoonItems, {
			filePath = src.filePath,
			lineNum = src.lineNum,
			display = relativeDateLabel(targetDateStr, nextOcc.startStr)
				.. (spec.kind == "meet" and "Meet: " or "Event: ")
				.. when
				.. text,
			task = src,
			type = "calendar",
			_dueDateStr = nextOcc.startStr,
			sortOrder = 5,
		})
	end
	for _, task in ipairs(allTasks) do
		if (task.meet or task.event) and task.status == "open" and not isExpiredByKill(task, currentDateStr) then
			addCalendarSoon(task, false)
		end
	end
	for _, entry in ipairs(allEntries or {}) do
		addCalendarSoon(entry, true)
	end

	-- Sort Due Soon by due date, then calendar/bday before tasks, then by start time
	table.sort(dueSoonItems, function(a, b)
		local dateA = a._dueDateStr or ""
		local dateB = b._dueDateStr or ""
		if dateA ~= dateB then
			return dateA < dateB
		end
		-- Same date: calendar events (sortOrder=5) before tasks (sortOrder=10)
		local orderA = a.sortOrder or 10
		local orderB = b.sortOrder or 10
		if orderA ~= orderB then
			return orderA < orderB
		end
		-- Same type: sort by start time
		local timeA = a.task and a.task._startTime or "00:00"
		local timeB = b.task and b.task._startTime or "00:00"
		if timeA ~= timeB then
			return timeA < timeB
		end
		return stableOrder(a, b)
	end)

	-- Sort Today items by sortOrder, then by daysUntil (for bday/ann), then by start time
	-- Birthdays and anniversaries share sortOrder=1 → interleaved by daysUntil (closest first)
	-- Calendar events sortOrder=5; tasks default sortOrder=10
	-- All-day calendar events ("00:00") sort before timed events
	table.sort(todayItems, function(a, b)
		local orderA = a.sortOrder or 10
		local orderB = b.sortOrder or 10
		if orderA ~= orderB then
			return orderA < orderB
		end
		-- For birthday/anniversary items, sort by days until event (closest first)
		if a.daysUntil and b.daysUntil then
			if a.daysUntil ~= b.daysUntil then
				return a.daysUntil < b.daysUntil
			end
		end
		local timeA = a.task and a.task._startTime or "99:99"
		local timeB = b.task and b.task._startTime or "99:99"
		if timeA ~= timeB then
			return timeA < timeB
		end
		return stableOrder(a, b)
	end)

	-- Build sections array
	local sections = {}

	if #inboxItems > 0 then
		table.insert(sections, { name = "Inbox", items = inboxItems })
	end

	-- Always show Today section
	local year, month, day = targetDateStr:match("(%d+)-(%d+)-(%d+)")
	local dayUnix = os.time({ year = tonumber(year), month = tonumber(month), day = tonumber(day) })
	local humanDate = os.date("%d %B %Y - %A", dayUnix)
	-- Bare "Today", as org-super-agenda shows it: the date line rendered
	-- directly above the groups already carries the date, so repeating it here
	-- was pure duplication. Non-today pages still name their date, since for
	-- those the header date and the page date differ.
	local todayLabel = isActualToday and "Today" or humanDate
	table.insert(sections, { name = todayLabel, items = withTimeGrid(todayItems, isActualToday) })

	-- Overdue section: separate from Today for clarity
	if #overdueItems > 0 then
		-- Sort overdue items by days ago (most overdue first)
		table.sort(overdueItems, function(a, b)
			local daysA = a._daysAgo or 0
			local daysB = b._daysAgo or 0
			if daysA ~= daysB then
				return daysA > daysB
			end
			return stableOrder(a, b)
		end)
		table.insert(sections, { name = "Overdue", items = overdueItems })
	end

	if #dueSoonItems > 0 then
		-- org-super-agenda style grouping of the Due Soon window.
		-- Groups are ORDERED and FIRST MATCH WINS: a task tagged both #uh and
		-- #phd lands in UH only, so each item appears exactly once. Anything
		-- unclaimed falls through to the catch-all section at the bottom.
		-- Configure via agendaDueSoonGroups in setup(); set it to {} to get the
		-- old single "Due Soon" section back.
		local groups = config.config.agendaDueSoonGroups or {}
		local claimed = {}

		for _, group in ipairs(groups) do
			local bucket = {}
			for idx, item in ipairs(dueSoonItems) do
				if not claimed[idx] then
					for _, tag in ipairs((item.task and item.task.tags) or {}) do
						if tag:lower() == tostring(group.tag):lower() then
							table.insert(bucket, item)
							claimed[idx] = true
							break
						end
					end
				end
			end
			if #bucket > 0 then
				table.insert(sections, { name = group.name, items = bucket })
			end
		end

		local rest = {}
		for idx, item in ipairs(dueSoonItems) do
			if not claimed[idx] then
				table.insert(rest, item)
			end
		end
		if #rest > 0 then
			table.insert(sections, {
				name = "Due Soon (next " .. dueSoonDays .. " days)",
				items = rest,
			})
		end
	end

	-- Pings section: collect from peeps directories (after Due Soon)
	if config.config.peepsDirs then
		local currentWeek, currentWeekYear = parser.getIsoWeek(
			currentDateTable.year,
			currentDateTable.month,
			currentDateTable.day
		)
		local currentWeekStr = string.format("%04d-W%02d", currentWeekYear, currentWeek)
		local pingItems = pingparser.collectPings(config.config.peepsDirs, currentWeekStr)
		if #pingItems > 0 then
			table.insert(sections, { name = "Pings " .. currentWeekStr, items = pingItems })
		end
	end

	return sections
end

---Setup highlight groups.
---
--- Colours are lifted from the org-super-agenda view in ~/.config/emacs, read
--- off the live faces rather than eyeballed, so the two agendas match:
---
---   org-super-agenda-header / org-agenda-structure  #fab387 bold   (peach)
---   org-agenda-date / org-scheduled-today           #f9e2af        (yellow)
---   org-agenda-date-weekend / -done / org-time-grid #a6adc8        (subtext0)
---   org-warning / org-tag                           #89b4fa        (blue)
---   org-agenda-current-time                         #fab387 bold   (peach)
---   default                                         #cdd6f4        (text)
---
--- These are catppuccin-mocha values, matching the nano-theme-set-catppuccin-mocha
--- call in init.el. They are set with `default = true` so an explicit
--- `:highlight TadaAgenda*` in user config still wins.
local function setupHighlightGroups()
	local function hl(name, spec)
		vim.api.nvim_set_hl(0, name, vim.tbl_extend("keep", spec, { default = true }))
	end

	-- Palette (catppuccin mocha), named so the mapping above stays readable.
	local peach, yellow, subtext0, blue, text = "#fab387", "#f9e2af", "#a6adc8", "#89b4fa", "#cdd6f4"

	-- Block titles ("Day-agenda (W35):", "ToDos Week 35") -- org-agenda-structure.
	hl("TadaAgendaHeader", { fg = peach, bold = true })
	-- Group headers ("Today", "Overdue") -- org-super-agenda-header, same face.
	hl("TadaAgendaSection", { fg = peach, bold = true })
	-- Date line ("Sunday  30 August 2026") -- org-agenda-date. Not bold: the live
	-- face reports weight=light, which is why the date reads quieter than the
	-- block title above it.
	hl("TadaAgendaDate", { fg = yellow })
	-- The category column (source file basename) -- org keeps this at default fg.
	hl("TadaAgendaCategory", { fg = text })
	-- Done/Killed -- org-agenda-done is plain subtext0; the strikethrough is
	-- tada's own addition and is kept, org has no equivalent.
	hl("TadaAgendaDone", { fg = subtext0, strikethrough = true })
	hl("TadaAgendaKilled", { fg = subtext0, strikethrough = true })
	-- Scheduled today -- org-scheduled-today.
	hl("TadaAgendaDo", { fg = yellow })
	-- Deadlines and overdue -- org-warning is #89b4fa in this theme, NOT red.
	-- That is deliberate upstream: "Get Haircut"/"Dental checkup" render blue in
	-- the org agenda, so matching means blue here too.
	hl("TadaAgendaDue", { fg = blue })
	hl("TadaAgendaOverdue", { fg = blue, bold = true })
	-- Tags, right-aligned -- org-tag.
	hl("TadaAgendaTag", { fg = blue })
	-- Time grid rules and the "now" line -- org-time-grid / org-agenda-current-time.
	hl("TadaAgendaTimeGrid", { fg = subtext0 })
	hl("TadaAgendaNow", { fg = peach, bold = true })
	-- Wiki-style links [[link]] - uses theme's link color
	if vim.fn.hlexists("@markup.link") == 1 then
		hl("TadaAgendaLink", { link = "@markup.link" })
	else
		hl("TadaAgendaLink", { link = "Underlined" })
	end
	-- Birthdays / anniversaries. Org shows these as ordinary entries; the emoji
	-- carries the signal, so they take default fg rather than a Special colour.
	hl("TadaAgendaBday", { fg = text })
	hl("TadaAgendaAnn", { fg = text })
	hl("TadaAgendaBdayWarn", { fg = subtext0, italic = true })
	hl("TadaAgendaAnnWarn", { fg = subtext0, italic = true })
	-- Calendar events
	hl("TadaAgendaCalendar", { fg = text })
	-- Ping items
	hl("TadaAgendaPing", { fg = blue })
	hl("TadaAgendaPingOverdue", { fg = blue, bold = true })
	-- Collapsed-section counts and "(empty)" -- quiet, like org's own filler.
	hl("TadaAgendaHelp", { fg = subtext0 })
	-- Inline markdown
	vim.api.nvim_set_hl(0, "TadaMarkdownBold", { bold = true })
	vim.api.nvim_set_hl(0, "TadaMarkdownItalic", { italic = true })
	vim.api.nvim_set_hl(0, "TadaMarkdownStrike", { strikethrough = true })
end

-- Namespace for extmarks
local ns_id = vim.api.nvim_create_namespace("tada_agenda")

---Apply inline markdown highlighting (bold, italic, strikethrough)
---@param buf number Buffer handle
---@param ns number Namespace ID
---@param row number 0-indexed row
---@param line string Line content
local function applyInlineMarkdown(buf, ns, row, line)
	-- Track consumed byte ranges to prevent overlaps
	local consumed = {}

	local function isConsumed(s, e)
		for _, range in ipairs(consumed) do
			if s < range[2] and e > range[1] then
				return true
			end
		end
		return false
	end

	local function markConsumed(s, e)
		table.insert(consumed, { s, e })
	end

	-- Bold: **text**
	local search_start = 1
	while true do
		local bold_start, bold_end, bold_text = line:find("%*%*(.-)%*%*", search_start)
		if not bold_start or #bold_text == 0 then
			break
		end
		if not isConsumed(bold_start, bold_end) then
			-- Conceal opening **
			vim.api.nvim_buf_set_extmark(buf, ns, row, bold_start - 1, {
				end_col = bold_start + 1,
				conceal = "",
			})
			-- Apply bold to inner text
			vim.api.nvim_buf_set_extmark(buf, ns, row, bold_start + 1, {
				end_col = bold_end - 2,
				hl_group = "TadaMarkdownBold",
			})
			-- Conceal closing **
			vim.api.nvim_buf_set_extmark(buf, ns, row, bold_end - 2, {
				end_col = bold_end,
				conceal = "",
			})
			markConsumed(bold_start, bold_end)
		end
		search_start = bold_end + 1
	end

	-- Italic: *text* (single asterisks not part of bold)
	search_start = 1
	while true do
		local ital_start, ital_end = line:find("%*[^%*]", search_start)
		if not ital_start then
			break
		end
		-- Check it's not preceded by *
		if ital_start > 1 and line:sub(ital_start - 1, ital_start - 1) == "*" then
			search_start = ital_start + 1
		else
			-- Find closing single *
			local close_start = nil
			for j = ital_start + 1, #line do
				if line:sub(j, j) == "*" and line:sub(j - 1, j - 1) ~= "*" and (j == #line or line:sub(j + 1, j + 1) ~= "*") then
					close_start = j
					break
				end
			end
			if close_start and not isConsumed(ital_start, close_start) then
				-- Conceal opening *
				vim.api.nvim_buf_set_extmark(buf, ns, row, ital_start - 1, {
					end_col = ital_start,
					conceal = "",
				})
				-- Apply italic to inner text
				vim.api.nvim_buf_set_extmark(buf, ns, row, ital_start, {
					end_col = close_start - 1,
					hl_group = "TadaMarkdownItalic",
				})
				-- Conceal closing *
				vim.api.nvim_buf_set_extmark(buf, ns, row, close_start - 1, {
					end_col = close_start,
					conceal = "",
				})
				markConsumed(ital_start, close_start)
				search_start = close_start + 1
			else
				search_start = ital_start + 1
			end
		end
	end

	-- Strikethrough: ~~text~~
	search_start = 1
	while true do
		local strike_start, strike_end, strike_text = line:find("~~(.-)~~", search_start)
		if not strike_start or #strike_text == 0 then
			break
		end
		if not isConsumed(strike_start, strike_end) then
			-- Conceal opening ~~
			vim.api.nvim_buf_set_extmark(buf, ns, row, strike_start - 1, {
				end_col = strike_start + 1,
				conceal = "",
			})
			-- Apply strikethrough to inner text
			vim.api.nvim_buf_set_extmark(buf, ns, row, strike_start + 1, {
				end_col = strike_end - 2,
				hl_group = "TadaMarkdownStrike",
			})
			-- Conceal closing ~~
			vim.api.nvim_buf_set_extmark(buf, ns, row, strike_end - 2, {
				end_col = strike_end,
				conceal = "",
			})
			markConsumed(strike_start, strike_end)
		end
		search_start = strike_end + 1
	end
end

---Apply highlights to buffer content using extmarks
---@param buf number Buffer handle
---@param lines table Array of rendered lines
-- Right-flush tag column, org-super-agenda style -----------------------------
-- Tags are pulled out of the item text and shown flush right, sorted, as
-- :tag1:tag2:. Rendered as right_align virtual text rather than by padding the
-- line, so it stays glued to the window edge when the float is resized and does
-- not disturb the highlight offsets applyHighlights() computes.
local tagNs = vim.api.nvim_create_namespace("tada_agenda_tags")

---Strip inline #tags from rendered lines; collect them per line.
---MUTATES `lines`. Returns { [lnum] = ":a:b:" }.
local function extractTagColumn(lines, itemMap)
	local byLine = {}
	for lnum, info in pairs(itemMap or {}) do
		local tags = info and info.task and info.task.tags
		if tags and #tags > 0 and lines[lnum] then
			local sorted = {}
			for _, t in ipairs(tags) do
				table.insert(sorted, t)
			end
			table.sort(sorted)
			local text = lines[lnum]
			for _, t in ipairs(sorted) do
				text = text:gsub("%s*#" .. vim.pesc(t) .. "%f[%W]", "")
			end
			lines[lnum] = (text:gsub("%s+$", ""))
			byLine[lnum] = ":" .. table.concat(sorted, ":") .. ":"
		end
	end
	return byLine
end

local function renderTagColumn(buf, byLine)
	vim.api.nvim_buf_clear_namespace(buf, tagNs, 0, -1)
	for lnum, str in pairs(byLine) do
		pcall(vim.api.nvim_buf_set_extmark, buf, tagNs, lnum - 1, 0, {
			virt_text = { { str, "TadaAgendaTag" } },
			virt_text_pos = "right_align",
		})
	end
end

local function applyHighlights(buf, lines)
	-- Clear previous highlights
	vim.api.nvim_buf_clear_namespace(buf, ns_id, 0, -1)

	for i, line in ipairs(lines) do
		local row = i - 1 -- 0-indexed

		-- Item lines render as: two-space indent, a CATEGORY_WIDTH-wide category
		-- column, then the display text. The patterns below are written against
		-- the display text, so match on `body` -- otherwise adding the category
		-- column silently kills every "^  <glyph>" pattern in this dispatcher.
		-- `bodyStart` is also where colour begins: org leaves the category at
		-- default fg and colours only the entry itself.
		local isItem = lineItemMap[i] ~= nil
		local bodyStart = isItem and (2 + CATEGORY_WIDTH) or 0
		local body = isItem and ("  " .. line:sub(bodyStart + 1)) or line

		local function mark(group)
			vim.api.nvim_buf_set_extmark(buf, ns_id, row, bodyStart, {
				end_col = #line,
				hl_group = group,
			})
			if isItem then
				vim.api.nvim_buf_set_extmark(buf, ns_id, row, 2, {
					end_col = bodyStart,
					hl_group = "TadaAgendaCategory",
				})
			end
		end

		-- Block title: "Day-agenda (W35):" / "Week-agenda (7d), page 0"
		if body:match("^%a[%w%-]*%-agenda") then
			mark("TadaAgendaHeader")
		-- Date line under the block title: "Sunday      30 August 2026"
		elseif row == 1 and body:match("^%a+%s+%d+ %a+ %d%d%d%d$") then
			mark("TadaAgendaDate")
		-- Group header: two-space indent, bare name (org-super-agenda-header).
		-- Matched via sectionLineMap rather than by shape -- a group called
		-- "Due Soon" is indistinguishable from a wrapped task line by regex.
		elseif sectionLineMap[i] then
			-- collapsed header: the trailing "(N items)" stays quiet, like org filler
			local countAt = line:find("   %(%d+ items?%)$")
			if countAt then
				vim.api.nvim_buf_set_extmark(buf, ns_id, row, 0, { end_col = countAt - 1, hl_group = "TadaAgendaSection" })
				vim.api.nvim_buf_set_extmark(buf, ns_id, row, countAt - 1, { end_col = #line, hl_group = "TadaAgendaHelp" })
			else
				mark("TadaAgendaSection")
			end
		-- Time grid: the "now" rule, then the plain hourly rules. Matched before
		-- the entry patterns because a grid row has no category and would
		-- otherwise fall through to the generic branches.
		elseif body:match("^%s*%d+:%d%d%.%.%.%.%.%. now") then
			mark("TadaAgendaNow")
		elseif body:match("^%s*%d+:%d%d%.%.%.%.%.%. %-%-%-") then
			mark("TadaAgendaTimeGrid")
		-- Collapsed-section count / empty placeholder
		elseif body:match("^%s*%(%d+ items%)$") or body:match("^%s*%(empty%)$") then
			mark("TadaAgendaHelp")
		-- Date divider lines
		elseif body:match("^- ") then
			mark("TadaAgendaDate")
		-- Birthday 🎂 warning (upcoming, "in Xd") - yellow/warning color
		elseif body:match("^  🎂") and body:match(" in %d+d ") then
			mark("TadaAgendaBdayWarn")
		-- Birthday 🎂 actual date - special highlight
		elseif body:match("^  🎂") then
			mark("TadaAgendaBday")
		-- Anniversary 🎉 warning (upcoming, "in Xd") - yellow/warning color
		elseif body:match("^  🎉") and body:match(" in %d+d ") then
			mark("TadaAgendaAnnWarn")
		-- Anniversary 🎉 actual date - special highlight
		elseif body:match("^  🎉") then
			mark("TadaAgendaAnn")
		-- Calendar events 📅 - full line green highlight
		elseif body:match("^  📅") then
			mark("TadaAgendaCalendar")
		-- Ping items 📞 - overdue vs current
		elseif body:match("^  📞") and body:match("overdue") then
			mark("TadaAgendaPingOverdue")
		elseif body:match("^  📞") then
			mark("TadaAgendaPing")
		-- Done tasks - full line strikethrough
		elseif body:match("^  DONE:") or body:match("^  Done:") then
			mark("TadaAgendaDone")
		-- Killed tasks - full line strikethrough
		elseif body:match("^  KILLED:") or body:match("^  Killed:") then
			mark("TadaAgendaKilled")
		-- Overdue tasks - full line alert. The date column is right-aligned, so
		-- the prefix carries a variable number of leading spaces (" 5 d. ago:" vs
		-- "16 d. ago:") -- anchoring on "^  " silently dropped single-digit days.
		elseif body:match("^%s*%d+ d%. ago:") then
			mark("TadaAgendaOverdue")
		-- DO:/Do: tasks - highlight the prefix
		elseif body:match("^%s*DO:") or body:match("^%s*%d%d:%d%d") or body:match(" Do: ") then
			local start_col = line:find("DO:") or line:find("Do:")
			if start_col then
				local prefix_len = body:match("^  DO:") and 3 or 3
				vim.api.nvim_buf_set_extmark(buf, ns_id, row, start_col - 1, {
					end_col = start_col - 1 + prefix_len,
					hl_group = "TadaAgendaDo",
				})
			elseif body:match("^  %d%d:%d%d") then
				-- Time prefix for timed @do tasks
				vim.api.nvim_buf_set_extmark(buf, ns_id, row, 2, {
					end_col = 7,
					hl_group = "TadaAgendaDo",
				})
			end
		-- DUE:/Due: tasks - highlight the prefix
		elseif body:match("^%s*DUE:") or body:match(" Due: ") then
			local start_col = line:find("DUE:") or line:find("Due:")
			if start_col then
				local prefix_len = body:match("^  DUE:") and 4 or 4
				vim.api.nvim_buf_set_extmark(buf, ns_id, row, start_col - 1, {
					end_col = start_col - 1 + prefix_len,
					hl_group = "TadaAgendaDue",
				})
			end
		end

		-- Highlight #tags on any line (except done/killed which are already fully styled)
		if not body:match("^  DONE:") and not body:match("^  Done:") and not body:match("^  KILLED:") and not body:match("^  Killed:") then
			for tag_match in line:gmatch("#[%w_-]+") do
				local start_col = line:find(tag_match, 1, true)
				if start_col then
					vim.api.nvim_buf_set_extmark(buf, ns_id, row, start_col - 1, {
						end_col = start_col - 1 + #tag_match,
						hl_group = "TadaAgendaTag",
					})
				end
			end
		end

		-- Highlight [[wiki-style links]] on any line - conceal brackets, show link text
		local search_start = 1
		while true do
			local link_start, link_end = line:find("%[%[[^%]]+%]%]", search_start)
			if not link_start then
				break
			end
			-- Conceal opening [[
			vim.api.nvim_buf_set_extmark(buf, ns_id, row, link_start - 1, {
				end_col = link_start + 1,
				conceal = "",
			})
			-- Highlight the link text (between the brackets)
			vim.api.nvim_buf_set_extmark(buf, ns_id, row, link_start + 1, {
				end_col = link_end - 2,
				hl_group = "TadaAgendaLink",
			})
			-- Conceal closing ]]
			vim.api.nvim_buf_set_extmark(buf, ns_id, row, link_end - 2, {
				end_col = link_end,
				conceal = "",
			})
			search_start = link_end + 1
		end

		-- Apply inline markdown (bold, italic, strikethrough) on task lines
		-- Skip fully-styled lines (done, killed, overdue, headers, help)
		if
			not body:match("^  DONE:")
			and not body:match("^  Done:")
			and not body:match("^  KILLED:")
			and not body:match("^  Killed:")
			and not body:match("^  %d+ d%. ago:")
			and not body:match("^Agenda")
			and not body:match("^S%-")
			and not body:match("^- ")
			and body:match("^  ")
		then
			applyInlineMarkdown(buf, ns_id, row, line)
		end
	end
end

-- Track the buffer we came from for navigation
local prevBuf = nil

---Close the agenda floating window
local function closeAgenda()
	if agendaWin and vim.api.nvim_win_is_valid(agendaWin) then
		vim.api.nvim_win_close(agendaWin, true)
	end
	if agendaBuf and vim.api.nvim_buf_is_valid(agendaBuf) then
		vim.api.nvim_buf_delete(agendaBuf, { force = true })
	end
	agendaWin = nil
	agendaBuf = nil
end

---Render sections into lines, building lineItemMap and sectionLineMap
---@param sections table Array of section tables
---@param headerLines table Array of header lines (title, help, blank)
---@return table renderLines
local function renderFromSections(sections, headerLines)
	local renderLines = {}
	lineItemMap = {}
	sectionLineMap = {}

	for _, hl in ipairs(headerLines) do
		table.insert(renderLines, hl)
	end

	local currentLine = #headerLines
	local isFirstSection = true

	for _, section in ipairs(sections) do
		if not isFirstSection then
			currentLine = currentLine + 1
			table.insert(renderLines, "")
		end
		isFirstSection = false

		currentLine = currentLine + 1
		local isCollapsed = collapsedSections[section.name]
		-- Org draws group headers as a bare indented name -- no rule, no glyph
		-- (org-agenda-block-separator is "" in init.el). The fold arrow appears
		-- only when collapsed, so the expanded view matches org exactly while the
		-- fold state stays discoverable. <Tab> still folds either way.
		-- A collapsed section carries its count on the header line itself, so a
		-- fold costs one line rather than two.
		local n = #section.items
		table.insert(renderLines, isCollapsed
			and ("  ▶ " .. section.name .. "   (" .. n .. (n == 1 and " item)" or " items)"))
			or ("  " .. section.name))
		sectionLineMap[currentLine] = section.name

		if isCollapsed then
			-- count already on the header line
		elseif #section.items == 0 then
			currentLine = currentLine + 1
			table.insert(renderLines, CATEGORY_PAD .. "(empty)")
		else
			for _, taskInfo in ipairs(section.items) do
				currentLine = currentLine + 1
				-- Time-grid rules are scenery, not entries: leaving them out of
				-- lineItemMap keeps <CR>, gf and the task actions from firing on them.
				if not taskInfo.isGrid then
					lineItemMap[currentLine] = {
						filePath = taskInfo.filePath,
						lineNum = taskInfo.lineNum,
						task = taskInfo.task,
						type = taskInfo.type,
					}
				end
				table.insert(renderLines, "  " .. categoryColumn(taskInfo.filePath) .. taskInfo.display)
			end
		end
	end

	return renderLines
end

---Re-render from cached sections (fold toggle only, no data refetch)
---@return boolean true if cache was available and re-render succeeded
local function rerenderFromCache()
	if not cachedSections or not cachedViewState then
		return false
	end
	if not agendaBuf or not vim.api.nvim_buf_is_valid(agendaBuf) then
		return false
	end

	local renderLines = renderFromSections(cachedSections, cachedViewState.headerLines)

	local tagColumn = extractTagColumn(renderLines, lineItemMap)

	vim.api.nvim_buf_set_option(agendaBuf, "readonly", false)
	vim.api.nvim_buf_set_option(agendaBuf, "modifiable", true)
	vim.api.nvim_buf_set_lines(agendaBuf, 0, -1, false, renderLines)
	applyHighlights(agendaBuf, renderLines)
	renderTagColumn(agendaBuf, tagColumn)
	vim.api.nvim_buf_set_option(agendaBuf, "modifiable", false)
	vim.api.nvim_buf_set_option(agendaBuf, "readonly", true)
	vim.api.nvim_buf_set_option(agendaBuf, "modified", false)

	return true
end

---Render the agenda view
---@param createNew boolean|nil If true, always create a new buffer
local function renderAgenda(createNew)
	-- Create new buffer if needed, or reuse existing
	local needsNewBuffer = createNew or not agendaBuf or not vim.api.nvim_buf_is_valid(agendaBuf)

	if needsNewBuffer then
		-- Save the current buffer before opening agenda
		prevBuf = vim.api.nvim_get_current_buf()

		-- Create buffer
		agendaBuf = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_set_option(agendaBuf, "buftype", "nofile")
		vim.api.nvim_buf_set_option(agendaBuf, "bufhidden", "wipe")

		-- Geometry. Defaults to (near) full screen: org-agenda takes the whole
		-- window, and the old 80%x80% float wasted a lot of room. Tunable from
		-- setup() via agendaWidth / agendaHeight (fractions of the screen) and
		-- agendaBorder. At 1.0 this runs from the top row down to just above the
		-- statusline, leaving the cmdline clear.
		local wfrac = config.config.agendaWidth or 1.0
		local hfrac = config.config.agendaHeight or 1.0
		local border = config.config.agendaBorder or "rounded"
		local borderRows = border ~= "none" and 2 or 0
		local borderCols = border ~= "none" and 2 or 0

		-- Rows the float may use: everything except the cmdline and the statusline.
		local availRows = vim.o.lines - vim.o.cmdheight - 1
		local height = math.max(1, math.floor(availRows * hfrac) - borderRows)
		local width = math.max(20, math.floor(vim.o.columns * wfrac) - borderCols)
		local row = math.max(0, math.floor((availRows - (height + borderRows)) / 2))
		local col = math.max(0, math.floor((vim.o.columns - (width + borderCols)) / 2))

		-- Create floating window
		agendaWin = vim.api.nvim_open_win(agendaBuf, true, {
			relative = "editor",
			width = width,
			height = height,
			row = row,
			col = col,
			style = "minimal",
			border = border,
			title = " Agenda ",
			title_pos = "center",
		})

		-- Set window options
		vim.api.nvim_win_set_option(agendaWin, "winblend", 0)
		vim.api.nvim_win_set_option(agendaWin, "cursorline", true)
		vim.api.nvim_win_set_option(agendaWin, "winhighlight", "Normal:Normal,FloatBorder:FloatBorder")
		-- Enable concealment for [[links]]
		vim.api.nvim_win_set_option(agendaWin, "conceallevel", 2)
		vim.api.nvim_win_set_option(agendaWin, "concealcursor", "nvic")
	end

	-- Setup highlight groups
	setupHighlightGroups()

	-- Calculate date range based on view mode
	local currentTime = os.time()
	local currentDateTable = os.date("*t", currentTime)
	currentDateTable.hour, currentDateTable.min, currentDateTable.sec = 0, 0, 0
	local currentDayStart = os.time(currentDateTable)

	-- Build render lines
	local renderLines = {}
	lineItemMap = {}
	sectionLineMap = {}

	local currentDateStr = string.format(
		"%04d-%02d-%02d",
		currentDateTable.year,
		currentDateTable.month,
		currentDateTable.day
	)

	-- Header
	local filterStr = ""
	if #filterTags > 0 then
		filterStr = " [" .. table.concat(filterTags, ", ") .. "]"
	end

	if viewMode == "daily" then
		-- === Daily super-agenda mode ===
		local targetUnix = currentDayStart + common.oneDay * relativePage
		local targetDateStr = os.date("%Y-%m-%d", targetUnix)

		local sections = getDailyAgendaTasks(targetDateStr)
		-- Org's header: a block title, then a left-aligned date line, then a blank.
		-- No keybinding cheat-sheet -- org shows none, and it was the single
		-- biggest visual difference from the org-super-agenda view. The keys are
		-- unchanged and still listed by `g?`/which-key.
		local headerLines = {
			os.date("Day-agenda (W%V):", targetUnix) .. filterStr,
			formatAgendaDate(targetUnix),
			"",
		}

		-- Cache for fold-only re-renders
		cachedSections = sections
		cachedViewState = { headerLines = headerLines }

		renderLines = renderFromSections(sections, headerLines)
	else
		-- === Chronological mode (page/week/month/quarter) ===
		cachedSections = nil
		cachedViewState = nil
		local numDays = viewDays[viewMode] or config.config.agendaViewPageItems
		if viewMode == "page" then
			numDays = config.config.agendaViewPageItems
		end

		local pageStart = currentDayStart + common.oneDay * numDays * relativePage
		local pageEnd = pageStart + common.oneDay * (numDays - 1)

		local sortedDates, dayTasks = getAgendaTasks(pageStart, pageEnd)

		local viewModeStr = viewMode:sub(1, 1):upper() .. viewMode:sub(2)
		local numDaysDisplay = viewDays[viewMode] or config.config.agendaViewPageItems
		if viewMode == "page" then
			numDaysDisplay = config.config.agendaViewPageItems
		end
		table.insert(
			renderLines,
			viewModeStr .. "-agenda (" .. numDaysDisplay .. "d), page " .. relativePage .. filterStr
		)
		table.insert(renderLines, "")

		-- Was missing entirely, so `currentLine` resolved to a nil GLOBAL and the
		-- first `currentLine + 1` below threw -- TadaAgendaWeek/Month/Page were
		-- dead. The daily path has the equivalent (local currentLine =
		-- #headerLines) inside renderFromSections. Three header lines are pushed
		-- above, so start from #renderLines.
		local currentLine = #renderLines

		local isFirstDate = true
		for _, dateStr in ipairs(sortedDates) do
			local year, month, day = dateStr:match("(%d+)-(%d+)-(%d+)")
			local dayUnix = os.time({ year = tonumber(year), month = tonumber(month), day = tonumber(day) })
			local humanDate = os.date("%d %B %Y - %A", dayUnix)

			if not isFirstDate then
				currentLine = currentLine + 1
				table.insert(renderLines, "")
			end
			isFirstDate = false

			currentLine = currentLine + 1
			if dateStr == currentDateStr then
				table.insert(renderLines, "- (Today) " .. humanDate)
			else
				table.insert(renderLines, "- " .. humanDate)
			end

			-- Same time grid as the day view, per day. `require-timed` still
			-- applies, so days with nothing clocked stay a plain list and a month
			-- view does not turn into 30 screens of empty rules.
			for _, taskInfo in ipairs(withTimeGrid(dayTasks[dateStr], dateStr == currentDateStr)) do
				currentLine = currentLine + 1
				if not taskInfo.isGrid then
					lineItemMap[currentLine] = {
						filePath = taskInfo.filePath,
						lineNum = taskInfo.lineNum,
						task = taskInfo.task,
					}
				end
				table.insert(renderLines, "  " .. categoryColumn(taskInfo.filePath) .. taskInfo.display)
			end
		end
	end

	-- Set buffer content. Clear readonly first: on a re-render the buffer is
	-- still flagged readonly from the previous pass, and nvim_buf_set_lines
	-- warns with "W10: Changing a readonly file" even though modifiable is on.
	-- Pull tags out of the text before writing, so highlight offsets are
	-- computed against the final (tag-free) lines.
	local tagColumn = extractTagColumn(renderLines, lineItemMap)

	vim.api.nvim_buf_set_option(agendaBuf, "readonly", false)
	vim.api.nvim_buf_set_option(agendaBuf, "modifiable", true)
	vim.api.nvim_buf_set_lines(agendaBuf, 0, -1, false, renderLines)

	-- Apply highlights to the buffer content
	applyHighlights(agendaBuf, renderLines)
	renderTagColumn(agendaBuf, tagColumn)

	vim.api.nvim_buf_set_option(agendaBuf, "modifiable", false)
	vim.api.nvim_buf_set_option(agendaBuf, "readonly", true)
	vim.api.nvim_buf_set_option(agendaBuf, "modified", false)
	vim.api.nvim_buf_set_option(agendaBuf, "buftype", "nofile")
	vim.api.nvim_buf_set_option(agendaBuf, "filetype", "tada-agenda")

	-- Setup keymaps
	local opts = { buffer = agendaBuf, noremap = true, silent = true, nowait = true }


	-- Date shifting on task lines
	-- Org-style live date overlay -------------------------------------------
	-- After +/- over an agenda item we do NOT re-render immediately.
	-- The item stays where it is and the new date is shown as virtual text,
	-- exactly like org-agenda's "=> <2026-08-25 Tue +1y -8d>". The agenda is
	-- re-sorted only once the cursor leaves the line.
	local shiftNs = vim.api.nvim_create_namespace("tada_agenda_shift")
	local shiftLine = nil

	---Read back the @do()/@due() now stored on the source line.
	---@return string|nil display text, e.g. "=> @due(2026-08-25 +1y -8d)  Tue"
	local function shiftOverlayText(filePath, lineNum)
		local fileLines = common.readFileLines(filePath)
		local line = fileLines and fileLines[lineNum]
		if not line then
			return nil
		end
		local kind, content = "do", line:match("@do%(([^%)]+)%)")
		if not content then
			kind, content = "due", line:match("@due%(([^%)]+)%)")
		end
		if not content then
			return nil
		end
		local y, m, d = content:match("^(%d%d%d%d)-(%d%d)-(%d%d)")
		local weekday = ""
		if y then
			weekday = "  "
				.. os.date("%a", os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12 }))
		end
		return string.format("=> @%s(%s)%s", kind, content, weekday)
	end

	local function clearShiftOverlay()
		if agendaBuf and vim.api.nvim_buf_is_valid(agendaBuf) then
			vim.api.nvim_buf_clear_namespace(agendaBuf, shiftNs, 0, -1)
		end
		shiftLine = nil
	end

	local function showShiftOverlay(lnum, filePath, lineNum)
		local text = shiftOverlayText(filePath, lineNum)
		if not text then
			return
		end
		vim.api.nvim_buf_clear_namespace(agendaBuf, shiftNs, 0, -1)
		vim.api.nvim_buf_set_extmark(agendaBuf, shiftNs, lnum - 1, 0, {
			virt_text = { { "   " .. text, "DiagnosticHint" } },
			virt_text_pos = "eol",
		})
		shiftLine = lnum
	end

	local function shiftTaskDate(days)
		local cursorLine = vim.api.nvim_win_get_cursor(0)[1]
		if lineItemMap[cursorLine] then
			local taskInfo = lineItemMap[cursorLine]
			local success = false
			if taskInfo.type == "ping" then
				-- Pings move in weeks, not days: +/- is one week.
				local weeks
				if math.abs(days) >= 7 then
					weeks = days > 0 and 4 or -4
				else
					weeks = days > 0 and 1 or -1
				end
				success = pingparser.shiftPingWeek(taskInfo.filePath, taskInfo.lineNum, weeks)
			else
				local taskActions = require("tada.actions")
				success = taskActions.shiftDateInFile(taskInfo.filePath, taskInfo.lineNum, days)
			end
			if success then
				-- Reload the file buffer if open
				local bufnr = vim.fn.bufnr(taskInfo.filePath)
				if bufnr ~= -1 and vim.api.nvim_buf_is_loaded(bufnr) then
					vim.fn.bufload(bufnr)
					vim.api.nvim_buf_call(bufnr, function()
						vim.cmd("edit!")
					end)
				end
				-- Deliberately NOT re-rendering here. org-agenda leaves the item
				-- in place and shows the new stamp as an overlay; the list is
				-- re-sorted only when you leave the line (see CursorMoved below).
				showShiftOverlay(cursorLine, taskInfo.filePath, taskInfo.lineNum)
				vim.api.nvim_win_set_cursor(0, { cursorLine, 0 })
			end
		else
			-- Not on an agenda item: page the view instead. relativePage is
			-- multiplied by the view's own span, so this is +/- one day in daily
			-- view, one week in week view, one month in month view.
			clearShiftOverlay()
			relativePage = relativePage + (days > 0 and 1 or -1)
			renderAgenda()
		end
	end

	-- Movement and date editing are split by key shape, which is the ergonomic
	-- half of this: the unshifted pair pages the view, the shifted pair edits the
	-- thing under the cursor. (These were the other way round until 2026-08-30.)
	--
	-- -/+ : page the view back / forward by one unit -- a day in daily view, a
	--       week in week view, a month in month view.
	local function pageBy(units)
		clearShiftOverlay()
		relativePage = relativePage + units
		renderAgenda()
	end
	vim.keymap.set("n", "-", function()
		pageBy(-1)
	end, opts)
	vim.keymap.set("n", "+", function()
		pageBy(1)
	end, opts)

	-- S-Left / S-Right : nudge the date on the item under the cursor, with the
	-- live overlay. Off an item they still page, so the keys never feel dead.
	vim.keymap.set("n", "<S-Left>", function()
		shiftTaskDate(-1)
	end, opts)
	vim.keymap.set("n", "<S-Right>", function()
		shiftTaskDate(1)
	end, opts)

	-- "." : move the item under the cursor to today, as org's `org-agenda-goto-today'
	-- shorthand does for the view. Time, timezone, repeater and warning survive.
	vim.keymap.set("n", ".", function()
		local cursorLine = vim.api.nvim_win_get_cursor(0)[1]
		local taskInfo = lineItemMap[cursorLine]
		if not taskInfo then
			-- Off an item "." means org's other sense: jump the view back to today.
			clearShiftOverlay()
			relativePage = 0
			renderAgenda()
			return
		end
		if taskInfo.type == "ping" then
			print("Ping items move in weeks -- use <leader>tt to set the week")
			return
		end
		if require("tada.actions").setDateInFileToToday(taskInfo.filePath, taskInfo.lineNum) then
			local bufnr = vim.fn.bufnr(taskInfo.filePath)
			if bufnr ~= -1 and vim.api.nvim_buf_is_loaded(bufnr) then
				vim.fn.bufload(bufnr)
				vim.api.nvim_buf_call(bufnr, function()
					vim.cmd("edit!")
				end)
			end
			showShiftOverlay(cursorLine, taskInfo.filePath, taskInfo.lineNum)
			vim.api.nvim_win_set_cursor(0, { cursorLine, 0 })
		end
	end, opts)

	-- ]/[ (task +/- 7 days) removed 2026-08-24 -- org has no such binding and
	-- the week-jump belongs to view paging, not to item editing.

	-- Leaving the line commits the visual state: drop the overlay and re-sort.
	vim.api.nvim_create_autocmd("CursorMoved", {
		buffer = agendaBuf,
		callback = function()
			if not shiftLine then
				return
			end
			if vim.api.nvim_win_get_cursor(0)[1] ~= shiftLine then
				clearShiftOverlay()
				renderAgenda()
			end
		end,
	})

	-- Refresh
	vim.keymap.set("n", "r", function()
		renderAgenda()
	end, opts)

	-- Toggle section fold with Tab (fast path: no data refetch)
	vim.keymap.set("n", "<Tab>", function()
		local cursorLine = vim.api.nvim_win_get_cursor(0)[1]
		local sectionName = sectionLineMap[cursorLine]
		if sectionName then
			if collapsedSections[sectionName] then
				collapsedSections[sectionName] = nil
			else
				collapsedSections[sectionName] = true
			end
			if not rerenderFromCache() then
				renderAgenda()
			end
			vim.api.nvim_win_set_cursor(0, { math.min(cursorLine, vim.api.nvim_buf_line_count(agendaBuf)), 0 })
		end
	end, opts)

	-- Close
	vim.keymap.set("n", "<Esc>", function()
		closeAgenda()
	end, opts)

	vim.keymap.set("n", "Q", function()
		closeAgenda()
	end, opts)

	-- Follow [[wiki-style link]] under cursor
	local function followLink()
		local cursor = vim.api.nvim_win_get_cursor(0)
		local row = cursor[1]
		local col = cursor[2]
		local line = vim.api.nvim_buf_get_lines(agendaBuf, row - 1, row, false)[1]

		-- Find [[link]] at cursor position
		local search_start = 1
		while true do
			local link_start, link_end = line:find("%[%[([^%]]+)%]%]", search_start)
			if not link_start then
				break
			end
			-- Check if cursor is within this link (col is 0-indexed)
			if col >= link_start - 1 and col <= link_end - 1 then
				-- Extract link text (without brackets)
				local link_text = line:sub(link_start + 2, link_end - 2)
				closeAgenda()
				-- Try to find and open the file in the vault
				local vault_path = vim.fn.expand(config.config.agendaFiles[1])
				local file_path = vault_path .. "/" .. link_text .. ".md"
				if vim.fn.filereadable(file_path) == 1 then
					vim.cmd("edit " .. file_path)
				else
					-- Try without .md extension (might already have it)
					file_path = vault_path .. "/" .. link_text
					if vim.fn.filereadable(file_path) == 1 then
						vim.cmd("edit " .. file_path)
					else
						print("File not found: " .. link_text)
					end
				end
				return
			end
			search_start = link_end + 1
		end
		print("No link under cursor")
	end

	-- Telekasten compatible: <leader>zl
	vim.keymap.set("n", "<leader>zl", followLink, opts)
	-- Also support gf for following links
	vim.keymap.set("n", "gf", followLink, opts)

	-- Add log entry to task
	local function addLogToTask()
		local cursorLine = vim.api.nvim_win_get_cursor(0)[1]
		if lineItemMap[cursorLine] then
			local taskInfo = lineItemMap[cursorLine]
			if taskInfo.task and taskInfo.task.status == "calendar" then
				print("Calendar events don't support logs")
				return
			end
			if taskInfo.type == "ping" then
				local text = vim.fn.input("Note: ")
				if text and text ~= "" then
					text = common.wrapText(text, 80)
					pingparser.addPeepsLog(taskInfo.filePath, text)
					renderAgenda()
					vim.api.nvim_win_set_cursor(0, { cursorLine, 0 })
				end
				return
			end
			local taskActions = require("tada.actions")
			taskActions.addLog(taskInfo.filePath, taskInfo.lineNum, prevBuf)
		else
			print("No task on this line")
		end
	end

	vim.keymap.set("n", "l", addLogToTask, opts)
	vim.keymap.set("n", "<leader>tl", addLogToTask, opts)

	-- View logs modal (floating popup)
	local function viewLogsModal()
		local cursorLine = vim.api.nvim_win_get_cursor(0)[1]
		if lineItemMap[cursorLine] then
			local taskInfo = lineItemMap[cursorLine]
			if taskInfo.task and taskInfo.task.status == "calendar" then
				print("Calendar events don't support logs")
				return
			end
			local tasklogMod = require("tada.tasklog")
			local taskId = taskInfo.task.taskId
			if taskId then
				tasklogMod.showLogsModal(taskInfo.filePath, taskId, taskInfo.task.text, taskInfo.lineNum)
			else
				print("Task has no logs (no task ID)")
			end
		else
			print("No task on this line")
		end
	end

	vim.keymap.set("n", "L", viewLogsModal, opts)
	vim.keymap.set("n", "<leader>tL", viewLogsModal, opts)

	-- Go to task
	vim.keymap.set("n", "<CR>", function()
		local cursorLine = vim.api.nvim_win_get_cursor(0)[1]
		if lineItemMap[cursorLine] then
			local filePath = lineItemMap[cursorLine].filePath
			local lineNum = lineItemMap[cursorLine].lineNum
			closeAgenda()
			vim.cmd("edit " .. vim.fn.fnameescape(filePath))
			vim.cmd("" .. lineNum)
		end
	end, opts)

	-- Helper to mark task and refresh
	local function markTaskDone()
		local cursorLine = vim.api.nvim_win_get_cursor(0)[1]
		if lineItemMap[cursorLine] then
			local taskInfo = lineItemMap[cursorLine]
			if taskInfo.task and taskInfo.task.status == "calendar" then
				print("Cannot mark calendar event as done")
				return
			end
			-- Ping items: log contact + advance ping week
			if taskInfo.type == "ping" then
				local text = vim.fn.input("Ping log: ")
				if text and text ~= "" then
					text = common.wrapText(text, 80)
					pingparser.addPeepsLog(taskInfo.filePath, text)
					pingparser.shiftPingWeek(taskInfo.filePath, taskInfo.lineNum, 4)
					-- Reload buffer if open
					local bufnr = vim.fn.bufnr(taskInfo.filePath)
					if bufnr ~= -1 and vim.api.nvim_buf_is_loaded(bufnr) then
						vim.fn.bufload(bufnr)
						vim.api.nvim_buf_call(bufnr, function()
							vim.cmd("edit!")
						end)
					end
					renderAgenda()
					vim.api.nvim_win_set_cursor(0, { math.min(cursorLine, vim.api.nvim_buf_line_count(agendaBuf)), 0 })
				end
				return
			end
			local taskActions = require("tada.actions")
			taskActions.doneTask(taskInfo.filePath, taskInfo.lineNum, prevBuf)
			-- Reload the file buffer if it's open to sync changes
			local bufnr = vim.fn.bufnr(taskInfo.filePath)
			if bufnr ~= -1 and vim.api.nvim_buf_is_loaded(bufnr) then
				vim.fn.bufload(bufnr)
				vim.api.nvim_buf_call(bufnr, function()
					vim.cmd("edit!")
				end)
			end
			renderAgenda()
			vim.api.nvim_win_set_cursor(0, { math.min(cursorLine, vim.api.nvim_buf_line_count(agendaBuf)), 0 })
		else
			print("No task on this line")
		end
	end

	local function markTaskKill()
		local cursorLine = vim.api.nvim_win_get_cursor(0)[1]
		if lineItemMap[cursorLine] then
			local taskInfo = lineItemMap[cursorLine]
			if taskInfo.task and taskInfo.task.status == "calendar" then
				print("Cannot kill calendar event")
				return
			end
			local taskActions = require("tada.actions")
			taskActions.killTask(taskInfo.filePath, taskInfo.lineNum, prevBuf)
			-- Reload the file buffer if it's open to sync changes
			local bufnr = vim.fn.bufnr(taskInfo.filePath)
			if bufnr ~= -1 and vim.api.nvim_buf_is_loaded(bufnr) then
				vim.fn.bufload(bufnr)
				vim.api.nvim_buf_call(bufnr, function()
					vim.cmd("edit!")
				end)
			end
			renderAgenda()
			vim.api.nvim_win_set_cursor(0, { math.min(cursorLine, vim.api.nvim_buf_line_count(agendaBuf)), 0 })
		else
			print("No task on this line")
		end
	end

	-- Set ping week directly
	vim.keymap.set("n", "<leader>tt", function()
		local cursorLine = vim.api.nvim_win_get_cursor(0)[1]
		if lineItemMap[cursorLine] then
			local taskInfo = lineItemMap[cursorLine]
			if taskInfo.type == "ping" then
				local newWeek = vim.fn.input("New ping week (e.g. 2026-W12): ")
				if newWeek and newWeek ~= "" then
					if pingparser.setPingWeek(taskInfo.filePath, taskInfo.lineNum, newWeek) then
						local bufnr = vim.fn.bufnr(taskInfo.filePath)
						if bufnr ~= -1 and vim.api.nvim_buf_is_loaded(bufnr) then
							vim.fn.bufload(bufnr)
							vim.api.nvim_buf_call(bufnr, function()
								vim.cmd("edit!")
							end)
						end
						renderAgenda()
						vim.api.nvim_win_set_cursor(0, { math.min(cursorLine, vim.api.nvim_buf_line_count(agendaBuf)), 0 })
					end
				end
			else
				print("Not a ping item")
			end
		else
			print("No task on this line")
		end
	end, opts)

	-- Keybindings for done/kill
	-- View switching. `d` is long-taken by "done", so daily gets `D` plus org's
	-- `v` prefix (v d / v w / v m). Without one of these there was no way back to
	-- the day view once `w` or `m` had been pressed.
	vim.keymap.set("n", "D", function()
		agenda.openWithMode("daily")
	end, vim.tbl_extend("force", opts, { desc = "Tada: day view" }))
	vim.keymap.set("n", "vd", function()
		agenda.openWithMode("daily")
	end, vim.tbl_extend("force", opts, { desc = "Tada: day view" }))
	vim.keymap.set("n", "vw", function()
		agenda.openWithMode("week")
	end, vim.tbl_extend("force", opts, { desc = "Tada: week view" }))
	vim.keymap.set("n", "vm", function()
		agenda.openWithMode("month")
	end, vim.tbl_extend("force", opts, { desc = "Tada: month view" }))

	-- Key help. The agenda used to carry a cheat-sheet line under its title;
	-- that was dropped to match org's header, so the keys live behind `?` now --
	-- which is also where org-agenda puts them.
	local function showKeyHelp()
		-- ONLY keys this plugin binds in the agenda buffer. Deliberately does not
		-- list n/p, w/m, ., x/k or t: those come from a user's own config layering
		-- org-style names over these maps, so documenting them here would be wrong
		-- for anyone without that config.
		local lines = {
			" Tada agenda keys",
			"",
			" views    D  day       v d / v w / v m   day / week / month",
			" move     - / +              page the view back / forward",
			" dates    S-Left / S-Right   shift the date on the item under the cursor",
			"          .                  move that item to today (view to today if off an item)",
			" task     d  done            <leader>td  done      <leader>tk  cancel",
			" ping     <leader>tt         set ping week (ping items only)",
			" notes    l  add log         L  view logs",
			" open     <CR>  goto         gf  follow link       <leader>zl  follow link",
			" view     <Tab>  fold section          r  refresh",
			" close    Q  or  <Esc>",
			"",
			" (q / <Esc> closes this help)",
		}
		local width = 0
		for _, l in ipairs(lines) do
			width = math.max(width, vim.fn.strdisplaywidth(l))
		end
		local hbuf = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_set_lines(hbuf, 0, -1, false, lines)
		vim.bo[hbuf].modifiable = false
		local hwin = vim.api.nvim_open_win(hbuf, true, {
			relative = "editor",
			width = width + 2,
			height = #lines,
			row = math.max(0, math.floor((vim.o.lines - #lines) / 2) - 1),
			col = math.max(0, math.floor((vim.o.columns - width) / 2)),
			style = "minimal",
			border = "rounded",
			title = " Keys ",
			title_pos = "center",
		})
		for _, key in ipairs({ "q", "<Esc>", "?" }) do
			vim.keymap.set("n", key, function()
				if vim.api.nvim_win_is_valid(hwin) then
					vim.api.nvim_win_close(hwin, true)
				end
			end, { buffer = hbuf, nowait = true, silent = true })
		end
	end
	vim.keymap.set("n", "?", showKeyHelp, vim.tbl_extend("force", opts, { desc = "Tada: key help" }))
	vim.keymap.set("n", "g?", showKeyHelp, vim.tbl_extend("force", opts, { desc = "Tada: key help" }))

	vim.keymap.set("n", "d", markTaskDone, opts)
	vim.keymap.set("n", "<leader>td", markTaskDone, opts)
	vim.keymap.set("n", "<leader>tk", markTaskKill, opts)

	-- Done task command
	vim.api.nvim_buf_create_user_command(agendaBuf, "DoneTask", markTaskDone, {})

	-- Kill task command
	vim.api.nvim_buf_create_user_command(agendaBuf, "KillTask", markTaskKill, {})

	-- Legacy commands
	vim.api.nvim_buf_create_user_command(agendaBuf, "CheckTask", function()
		vim.cmd("DoneTask")
	end, {})
	vim.api.nvim_buf_create_user_command(agendaBuf, "CancelTask", function()
		vim.cmd("KillTask")
	end, {})

	-- Track last task for cursor movement updates
	local lastTaskId = nil

	-- Auto-update notes pane when cursor moves to a different task
	vim.api.nvim_create_autocmd("CursorMoved", {
		buffer = agendaBuf,
		callback = function()
			local tasklogMod = require("tada.tasklog")
			if not tasklogMod.isLogsPaneOpen() then
				return
			end

			local cursorLine = vim.api.nvim_win_get_cursor(0)[1]
			local taskInfo = lineItemMap[cursorLine]

			if taskInfo then
				local taskId = taskInfo.task.taskId
				-- Only update if task changed
				if taskId ~= lastTaskId then
					lastTaskId = taskId
					if taskId then
						tasklogMod.updateLogsPane(taskInfo.filePath, taskId, taskInfo.task.text)
					else
						tasklogMod.updateLogsPane(nil, nil, nil)
					end
				end
			else
				-- Not on a task line
				if lastTaskId ~= nil then
					lastTaskId = nil
					tasklogMod.updateLogsPane(nil, nil, nil)
				end
			end
		end,
	})
end

---Open the agenda view
agenda.open = function()
	filterTags = {}
	relativePage = 0
	viewMode = "daily"
	renderAgenda(true) -- Create new buffer
end

---Open the agenda view with tag filters
---@param opts table Command options with args
agenda.openWithTags = function(opts)
	filterTags = {}
	for tag in opts.args:gmatch("[%w_-]+") do
		table.insert(filterTags, tag)
	end
	relativePage = 0
	viewMode = "daily"
	renderAgenda(true) -- Create new buffer
end

---Open the agenda view with a specific mode
---@param mode string View mode: "daily", "page", "week", "month", "quarter"
agenda.openWithMode = function(mode)
	filterTags = {}
	relativePage = 0
	-- The commands pass single letters ("w", "m"), but viewDays is keyed by the
	-- full names (week = 7, month = 30). Only "d" was being translated, so "w"
	-- and "m" fell through to agendaViewPageItems and BOTH rendered 14 days.
	local MODES = { d = "daily", w = "week", m = "month", q = "quarter", p = "page" }
	viewMode = MODES[mode] or mode or "daily"
	renderAgenda(true) -- Create new buffer
end

-- Expose internal functions for testing
agenda._withTimeGrid = withTimeGrid
agenda._itemTimeMinutes = itemTimeMinutes
agenda._collectBdayAnnForDate = collectBdayAnnForDate
agenda._getDailyAgendaTasks = getDailyAgendaTasks
agenda._getAgendaTasks = getAgendaTasks
agenda._collectCalendarItems = collectCalendarItems
agenda._isExpiredByKill = isExpiredByKill

return agenda
