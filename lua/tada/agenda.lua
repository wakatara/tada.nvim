-- tada/agenda.lua
-- Agenda view for tada.nvim
-- Shows tasks organized by date, similar to org-agenda

local config = require("tada.config")
local common = require("tada.common")
local parser = require("tada.parser")
local calparser = require("tada.calparser")
local pingparser = require("tada.pingparser")

local agenda = {}

local vim = vim

-- State
local agendaBuf = nil
local agendaWin = nil
local relativePage = 0
local lineItemMap = {} -- Maps line number to task metadata
local sectionLineMap = {} -- Maps line number to section name (for folding)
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
	if timeInfo.hasTime and timeInfo.hour ~= 0 and timeInfo.min ~= 0 then
		return string.format("%02d:%02d", timeInfo.hour, timeInfo.min)
	end
	return ""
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

	-- Get all tasks
	local allTasks = common.getAllTasks({ excludeDone = false })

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
		local hasAnyDate = task.do_ or task.due or task.done or task.kill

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

	-- Process calendar events
	local calendarFile = config.config.calendarFile
	if calendarFile then
		local startDateStr = os.date("%Y-%m-%d", startUnix)
		local endDateStr = os.date("%Y-%m-%d", endUnix)
		local events = calparser.collectEvents(calendarFile, startDateStr, endDateStr)
		for _, event in ipairs(events) do
			if days[event.date] then
				table.insert(days[event.date], {
					filePath = event.filePath,
					lineNum = event.lineNum,
					display = "📅 " .. event.display,
					task = {
						text = event.text,
						tags = {},
						status = "calendar",
						_startTime = event.startTime or "99:99",
					},
					type = "calendar",
					sortOrder = 5,
				})
			end
		end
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
				return timeA < timeB
			end
			return false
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

	-- Collect all tasks once
	local allTasks = common.getAllTasks({ excludeDone = false })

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

		if parser.isInbox(task.line) then
			local key = task.filePath .. ":" .. task.lineNum
			inboxTaskKeys[key] = true
			table.insert(inboxItems, {
				filePath = task.filePath,
				lineNum = task.lineNum,
				display = task.text,
				task = task,
				type = "inbox",
			})
		end

		::continue_inbox::
	end

	-- === PASS 2: Collect "Today" items ===

	-- 2a: Calendar events for target date
	local calendarFile = config.config.calendarFile
	if calendarFile then
		local events = calparser.collectEvents(calendarFile, targetDateStr, targetDateStr)
		for _, event in ipairs(events) do
			table.insert(todayItems, {
				filePath = event.filePath,
				lineNum = event.lineNum,
				display = "📅 " .. event.display,
				task = {
					text = event.text,
					tags = {},
					status = "calendar",
					_startTime = event.startTime or "00:00",
				},
				type = "calendar",
				sortOrder = 5,
			})
		end
	end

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

		local hasAnyDate = task.do_ or task.due or task.done or task.kill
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
				local dayAbbr = common.getShortWeekdayName(task.due.year, task.due.month, task.due.day)
				local prefix = string.format("In %2d d.:  ", daysUntil)
				table.insert(dueSoonItems, {
					filePath = task.filePath,
					lineNum = task.lineNum,
					display = prefix .. dueDateStr .. " " .. dayAbbr .. " Due: " .. task.text,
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
					local dayAbbr = common.getShortWeekdayName(task.do_.year, task.do_.month, task.do_.day)
					local prefix = string.format("In %2d d.:  ", daysUntil)
					table.insert(dueSoonItems, {
						filePath = task.filePath,
						lineNum = task.lineNum,
						display = prefix .. doDateStr .. " " .. dayAbbr .. " Do: " .. task.text,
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

	-- === PASS 3b: Collect upcoming calendar events for Due Soon ===
	if calendarFile then
		-- Collect events from day after target through due-soon end
		local nextDayUnix = targetUnix + common.oneDay
		local nextDayStr = os.date("%Y-%m-%d", nextDayUnix)
		local calEvents = calparser.collectEvents(calendarFile, nextDayStr, dueSoonEndStr)
		for _, event in ipairs(calEvents) do
			local daysUntil = common.daysBetween(targetDateStr, event.date)
			local dayAbbr = common.getShortWeekdayName(event.year, event.month, event.day)
			table.insert(dueSoonItems, {
				filePath = event.filePath,
				lineNum = event.lineNum,
				display = string.format("In %2d d.:  ", daysUntil) .. event.date .. " " .. dayAbbr .. " 📅 " .. event.display,
				task = {
					text = event.text,
					tags = {},
					status = "calendar",
					_startTime = event.startTime or "00:00",
				},
				type = "calendar",
				_dueDateStr = event.date,
				sortOrder = 5,
			})
		end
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
		return timeA < timeB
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
		return false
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
	local todayLabel = isActualToday and ("Today - " .. humanDate) or humanDate
	table.insert(sections, { name = todayLabel, items = todayItems })

	-- Overdue section: separate from Today for clarity
	if #overdueItems > 0 then
		-- Sort overdue items by days ago (most overdue first)
		table.sort(overdueItems, function(a, b)
			local daysA = a._daysAgo or 0
			local daysB = b._daysAgo or 0
			return daysA > daysB
		end)
		table.insert(sections, { name = "Overdue", items = overdueItems })
	end

	if #dueSoonItems > 0 then
		table.insert(sections, {
			name = "Due Soon (next " .. dueSoonDays .. " days)",
			items = dueSoonItems,
		})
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

---Setup highlight groups (theme-aware)
local function setupHighlightGroups()
	-- Date headers: soft, pleasing color for day dividers
	vim.api.nvim_set_hl(0, "TadaAgendaDate", { link = "Function" })
	-- Done/Killed: muted with strikethrough
	vim.api.nvim_set_hl(0, "TadaAgendaDone", { link = "Comment", strikethrough = true })
	vim.api.nvim_set_hl(0, "TadaAgendaKilled", { link = "Comment", strikethrough = true })
	-- Do dates: warning color (scheduled/upcoming)
	vim.api.nvim_set_hl(0, "TadaAgendaDo", { link = "DiagnosticWarn" })
	-- Due dates: alert color (deadline)
	vim.api.nvim_set_hl(0, "TadaAgendaDue", { link = "DiagnosticError" })
	-- Overdue: bold alert
	vim.api.nvim_set_hl(0, "TadaAgendaOverdue", { link = "DiagnosticError", bold = true })
	-- Tags
	vim.api.nvim_set_hl(0, "TadaAgendaTag", { link = "Identifier" })
	-- Wiki-style links [[link]] - uses theme's link color
	if vim.fn.hlexists("@markup.link") == 1 then
		vim.api.nvim_set_hl(0, "TadaAgendaLink", { link = "@markup.link" })
	else
		vim.api.nvim_set_hl(0, "TadaAgendaLink", { link = "Underlined" })
	end
	-- Birthday 🎂 - special highlight with subtle background
	vim.api.nvim_set_hl(0, "TadaAgendaBday", { link = "Special", bold = true })
	-- Anniversary 🎉 - special highlight with subtle background
	vim.api.nvim_set_hl(0, "TadaAgendaAnn", { link = "Special", bold = true })
	-- Birthday/Anniversary warnings (upcoming, not yet due) - muted grey, italic
	vim.api.nvim_set_hl(0, "TadaAgendaBdayWarn", { link = "Comment", italic = true })
	vim.api.nvim_set_hl(0, "TadaAgendaAnnWarn", { link = "Comment", italic = true })
	-- Calendar events 📅
	vim.api.nvim_set_hl(0, "TadaAgendaCalendar", { link = "String" })
	-- Ping items 📞
	vim.api.nvim_set_hl(0, "TadaAgendaPing", { link = "DiagnosticInfo" })
	vim.api.nvim_set_hl(0, "TadaAgendaPingOverdue", { link = "DiagnosticError", bold = true })
	-- Section headers for super-agenda daily view
	vim.api.nvim_set_hl(0, "TadaAgendaSection", { link = "Type", bold = true })
	-- Help line
	vim.api.nvim_set_hl(0, "TadaAgendaHelp", { link = "Comment" })
	-- Header
	vim.api.nvim_set_hl(0, "TadaAgendaHeader", { link = "Title" })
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
local function applyHighlights(buf, lines)
	-- Clear previous highlights
	vim.api.nvim_buf_clear_namespace(buf, ns_id, 0, -1)

	for i, line in ipairs(lines) do
		local row = i - 1 -- 0-indexed

		-- Header line (first line)
		if line:match("^Agenda") then
			vim.api.nvim_buf_set_extmark(buf, ns_id, row, 0, {
				end_col = #line,
				hl_group = "TadaAgendaHeader",
			})
		-- Help line
		elseif line:match("^S%-") or line:match("^h/l:") then
			vim.api.nvim_buf_set_extmark(buf, ns_id, row, 0, {
				end_col = #line,
				hl_group = "TadaAgendaHelp",
			})
		-- Section headers for daily super-agenda: --- Section Name ---
		elseif line:match("^%-%-%- .+ %-%-%-$") then
			vim.api.nvim_buf_set_extmark(buf, ns_id, row, 0, {
				end_col = #line,
				hl_group = "TadaAgendaSection",
			})
		-- Empty section placeholder
		elseif line:match("^  %(empty%)$") then
			vim.api.nvim_buf_set_extmark(buf, ns_id, row, 0, {
				end_col = #line,
				hl_group = "TadaAgendaHelp",
			})
		-- Date divider lines
		elseif line:match("^- ") then
			vim.api.nvim_buf_set_extmark(buf, ns_id, row, 0, {
				end_col = #line,
				hl_group = "TadaAgendaDate",
			})
		-- Birthday 🎂 warning (upcoming, "in Xd") - yellow/warning color
		elseif line:match("^  🎂") and line:match(" in %d+d ") then
			vim.api.nvim_buf_set_extmark(buf, ns_id, row, 0, {
				end_col = #line,
				hl_group = "TadaAgendaBdayWarn",
			})
		-- Birthday 🎂 actual date - special highlight
		elseif line:match("^  🎂") then
			vim.api.nvim_buf_set_extmark(buf, ns_id, row, 0, {
				end_col = #line,
				hl_group = "TadaAgendaBday",
			})
		-- Anniversary 🎉 warning (upcoming, "in Xd") - yellow/warning color
		elseif line:match("^  🎉") and line:match(" in %d+d ") then
			vim.api.nvim_buf_set_extmark(buf, ns_id, row, 0, {
				end_col = #line,
				hl_group = "TadaAgendaAnnWarn",
			})
		-- Anniversary 🎉 actual date - special highlight
		elseif line:match("^  🎉") then
			vim.api.nvim_buf_set_extmark(buf, ns_id, row, 0, {
				end_col = #line,
				hl_group = "TadaAgendaAnn",
			})
		-- Calendar events 📅 - full line green highlight
		elseif line:match("^  📅") then
			vim.api.nvim_buf_set_extmark(buf, ns_id, row, 0, {
				end_col = #line,
				hl_group = "TadaAgendaCalendar",
			})
		-- Ping items 📞 - overdue vs current
		elseif line:match("^  📞") and line:match("overdue") then
			vim.api.nvim_buf_set_extmark(buf, ns_id, row, 0, {
				end_col = #line,
				hl_group = "TadaAgendaPingOverdue",
			})
		elseif line:match("^  📞") then
			vim.api.nvim_buf_set_extmark(buf, ns_id, row, 0, {
				end_col = #line,
				hl_group = "TadaAgendaPing",
			})
		-- Done tasks - full line strikethrough
		elseif line:match("^  DONE:") or line:match("^  Done:") then
			vim.api.nvim_buf_set_extmark(buf, ns_id, row, 0, {
				end_col = #line,
				hl_group = "TadaAgendaDone",
			})
		-- Killed tasks - full line strikethrough
		elseif line:match("^  KILLED:") or line:match("^  Killed:") then
			vim.api.nvim_buf_set_extmark(buf, ns_id, row, 0, {
				end_col = #line,
				hl_group = "TadaAgendaKilled",
			})
		-- Overdue tasks - full line alert (pattern: "X d. ago: " prefix)
		elseif line:match("^  %d+ d%. ago:") then
			vim.api.nvim_buf_set_extmark(buf, ns_id, row, 0, {
				end_col = #line,
				hl_group = "TadaAgendaOverdue",
			})
		-- DO:/Do: tasks - highlight the prefix
		elseif line:match("^  DO:") or line:match("^  %d%d:%d%d") or line:match(" Do: ") then
			local start_col = line:find("DO:") or line:find("Do:")
			if start_col then
				local prefix_len = line:match("^  DO:") and 3 or 3
				vim.api.nvim_buf_set_extmark(buf, ns_id, row, start_col - 1, {
					end_col = start_col - 1 + prefix_len,
					hl_group = "TadaAgendaDo",
				})
			elseif line:match("^  %d%d:%d%d") then
				-- Time prefix for timed @do tasks
				vim.api.nvim_buf_set_extmark(buf, ns_id, row, 2, {
					end_col = 7,
					hl_group = "TadaAgendaDo",
				})
			end
		-- DUE:/Due: tasks - highlight the prefix
		elseif line:match("^  DUE:") or line:match(" Due: ") then
			local start_col = line:find("DUE:") or line:find("Due:")
			if start_col then
				local prefix_len = line:match("^  DUE:") and 4 or 4
				vim.api.nvim_buf_set_extmark(buf, ns_id, row, start_col - 1, {
					end_col = start_col - 1 + prefix_len,
					hl_group = "TadaAgendaDue",
				})
			end
		end

		-- Highlight #tags on any line (except done/killed which are already fully styled)
		if not line:match("^  DONE:") and not line:match("^  Done:") and not line:match("^  KILLED:") and not line:match("^  Killed:") then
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
			not line:match("^  DONE:")
			and not line:match("^  Done:")
			and not line:match("^  KILLED:")
			and not line:match("^  Killed:")
			and not line:match("^  %d+ d%. ago:")
			and not line:match("^Agenda")
			and not line:match("^S%-")
			and not line:match("^- ")
			and line:match("^  ")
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
		local foldIndicator = isCollapsed and "▶" or "▼"
		table.insert(renderLines, "--- " .. foldIndicator .. " " .. section.name .. " ---")
		sectionLineMap[currentLine] = section.name

		if isCollapsed then
			currentLine = currentLine + 1
			table.insert(renderLines, "  (" .. #section.items .. " items)")
		elseif #section.items == 0 then
			currentLine = currentLine + 1
			table.insert(renderLines, "  (empty)")
		else
			for _, taskInfo in ipairs(section.items) do
				currentLine = currentLine + 1
				lineItemMap[currentLine] = {
					filePath = taskInfo.filePath,
					lineNum = taskInfo.lineNum,
					task = taskInfo.task,
					type = taskInfo.type,
				}
				table.insert(renderLines, "  " .. taskInfo.display)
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

	vim.api.nvim_buf_set_option(agendaBuf, "readonly", false)
	vim.api.nvim_buf_set_option(agendaBuf, "modifiable", true)
	vim.api.nvim_buf_set_lines(agendaBuf, 0, -1, false, renderLines)
	applyHighlights(agendaBuf, renderLines)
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

		-- Calculate floating window size (80% of screen, like Telescope)
		local width = math.floor(vim.o.columns * 0.8)
		local height = math.floor(vim.o.lines * 0.8)
		local row = math.floor((vim.o.lines - height) / 2)
		local col = math.floor((vim.o.columns - width) / 2)

		-- Create floating window
		agendaWin = vim.api.nvim_open_win(agendaBuf, true, {
			relative = "editor",
			width = width,
			height = height,
			row = row,
			col = col,
			style = "minimal",
			border = "rounded",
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
		local headerLines = {
			"Agenda (Daily)" .. filterStr,
			"S-←/→:day  +/-:shift  ]/[:week  d:done  l:log  L:logs  r:refresh  gf:link  <CR>:goto  Q:close",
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
		table.insert(renderLines, "Agenda (" .. viewModeStr .. ": " .. numDaysDisplay .. "d) - Page " .. relativePage .. filterStr)
		table.insert(renderLines, "S-←/→:page  +/-:day  ]/[:week  d:done  l:log  L:logs  r:refresh  gf:link  <CR>:goto  Q:close")
		table.insert(renderLines, "")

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

			for _, taskInfo in ipairs(dayTasks[dateStr]) do
				currentLine = currentLine + 1
				lineItemMap[currentLine] = {
					filePath = taskInfo.filePath,
					lineNum = taskInfo.lineNum,
					task = taskInfo.task,
				}
				table.insert(renderLines, "  " .. taskInfo.display)
			end
		end
	end

	-- Set buffer content. Clear readonly first: on a re-render the buffer is
	-- still flagged readonly from the previous pass, and nvim_buf_set_lines
	-- warns with "W10: Changing a readonly file" even though modifiable is on.
	vim.api.nvim_buf_set_option(agendaBuf, "readonly", false)
	vim.api.nvim_buf_set_option(agendaBuf, "modifiable", true)
	vim.api.nvim_buf_set_lines(agendaBuf, 0, -1, false, renderLines)

	-- Apply highlights to the buffer content
	applyHighlights(agendaBuf, renderLines)

	vim.api.nvim_buf_set_option(agendaBuf, "modifiable", false)
	vim.api.nvim_buf_set_option(agendaBuf, "readonly", true)
	vim.api.nvim_buf_set_option(agendaBuf, "modified", false)
	vim.api.nvim_buf_set_option(agendaBuf, "buftype", "nofile")
	vim.api.nvim_buf_set_option(agendaBuf, "filetype", "tada-agenda")

	-- Setup keymaps
	local opts = { buffer = agendaBuf, noremap = true, silent = true, nowait = true }

	-- Page navigation (Shift+Arrow)
	vim.keymap.set("n", "<S-Right>", function()
		relativePage = relativePage + 1
		renderAgenda()
	end, opts)

	vim.keymap.set("n", "<S-Left>", function()
		relativePage = relativePage - 1
		renderAgenda()
	end, opts)

	-- Date shifting on task lines
	local function shiftTaskDate(days)
		local cursorLine = vim.api.nvim_win_get_cursor(0)[1]
		if lineItemMap[cursorLine] then
			local taskInfo = lineItemMap[cursorLine]
			local success = false
			if taskInfo.type == "ping" then
				-- For pings, convert day-based shifts to week-based:
				-- +/- (1 day) -> 1 week, ]/[ (1 week) -> 4 weeks.
				local weeks
				if math.abs(days) >= 7 then
					weeks = days > 0 and 4 or -4
				else
					weeks = days > 0 and 1 or -1
				end
				success = pingparser.shiftPingWeek(taskInfo.filePath, taskInfo.lineNum, weeks)
			elseif taskInfo.task and taskInfo.task.status == "calendar" then
				success = calparser.shiftEventDate(taskInfo.filePath, taskInfo.lineNum, days)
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
				renderAgenda()
				vim.api.nvim_win_set_cursor(0, { cursorLine, 0 })
			end
		else
			print("No task on this line")
		end
	end

	-- +/- for day shifts
	vim.keymap.set("n", "+", function()
		shiftTaskDate(1)
	end, opts)
	vim.keymap.set("n", "-", function()
		shiftTaskDate(-1)
	end, opts)

	-- ]/[ for week shifts
	vim.keymap.set("n", "]", function()
		shiftTaskDate(7)
	end, opts)
	vim.keymap.set("n", "[", function()
		shiftTaskDate(-7)
	end, opts)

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
	if mode == "d" then
		viewMode = "daily"
	else
		viewMode = mode or "daily"
	end
	renderAgenda(true) -- Create new buffer
end

-- Expose internal functions for testing
agenda._collectBdayAnnForDate = collectBdayAnnForDate
agenda._getDailyAgendaTasks = getDailyAgendaTasks
agenda._isExpiredByKill = isExpiredByKill

return agenda
