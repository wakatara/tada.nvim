-- tada/calendar.lua
-- Pure Lua floating calendar picker for tada.nvim
-- Also supports optional integration with calendar-vim if installed

local config = require("tada.config")
local parser = require("tada.parser")

local calendar = {}

local vim = vim

-- State
local currentYear = nil
local currentMonth = nil
local currentDay = nil
local selectedYear = nil
local selectedMonth = nil
local selectedDay = nil
local calendarBuf = nil
local calendarWin = nil
local callback = nil
local includeTime = false
local selectedHour = 0
local selectedMin = 0

local weekdays = { "Su", "Mo", "Tu", "We", "Th", "Fr", "Sa" }
local monthNames = {
	"January",
	"February",
	"March",
	"April",
	"May",
	"June",
	"July",
	"August",
	"September",
	"October",
	"November",
	"December",
}

---Get the number of days in a month
---@param year number
---@param month number
---@return number
local function daysInMonth(year, month)
	if month > 12 then
		year = year + math.floor((month - 1) / 12)
		month = ((month - 1) % 12) + 1
	elseif month < 1 then
		year = year + math.floor(month / 12) - 1
		month = 12 + (month % 12)
	end

	local days = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
	if month == 2 then
		if (year % 4 == 0 and year % 100 ~= 0) or (year % 400 == 0) then
			return 29
		end
	end
	return days[month]
end

---Get the weekday of the first day of the month (0 = Sunday)
---@param year number
---@param month number
---@return number
local function firstDayOfMonth(year, month)
	local t = os.time({ year = year, month = month, day = 1 })
	return tonumber(os.date("%w", t))
end

---Check if a date has tasks (for marking in calendar)
---@param year number
---@param month number
---@param day number
---@return boolean
local function dateHasTasks(year, month, day)
	-- Lazy load to avoid circular dependency
	local ok, common = pcall(require, "tada.common")
	if not ok then
		return false
	end

	local dateStr = string.format("%04d-%02d-%02d", year, month, day)
	local tasks = common.getTasksForDate(dateStr)
	return #tasks > 0
end

---Generate calendar grid
---@param year number
---@param month number
---@return table lines, table highlights
local function generateCalendarGrid(year, month)
	local lines = {}
	local highlights = {}

	-- Header with month and year
	local header = string.format("%s %d", monthNames[month], year)
	local padding = string.rep(" ", math.floor((21 - #header) / 2))
	table.insert(lines, padding .. header)
	table.insert(highlights, { line = 1, group = "TadaCalendarHeader" })

	-- Weekday headers
	table.insert(lines, table.concat(weekdays, " "))
	table.insert(highlights, { line = 2, group = "TadaCalendarWeekday" })

	-- Calendar grid
	local numDays = daysInMonth(year, month)
	local startDay = firstDayOfMonth(year, month)

	local dayNum = 1
	local today = os.date("*t")
	local todayYear, todayMonth, todayDay = today.year, today.month, today.day

	for week = 1, 6 do
		local weekLine = ""
		for weekday = 0, 6 do
			local cellIndex = (week - 1) * 7 + weekday
			if cellIndex < startDay or dayNum > numDays then
				weekLine = weekLine .. "   "
			else
				local dayStr = string.format("%2d", dayNum)

				-- Check if this day has tasks
				if dateHasTasks(year, month, dayNum) then
					table.insert(highlights, {
						line = #lines + 1,
						col_start = #weekLine,
						col_end = #weekLine + 2,
						group = "TadaCalendarHasTasks",
					})
				end

				-- Check if this is today
				if year == todayYear and month == todayMonth and dayNum == todayDay then
					table.insert(highlights, {
						line = #lines + 1,
						col_start = #weekLine,
						col_end = #weekLine + 2,
						group = "TadaCalendarToday",
					})
				end

				-- Check if this is the selected/current day
				if year == currentYear and month == currentMonth and dayNum == currentDay then
					table.insert(highlights, {
						line = #lines + 1,
						col_start = #weekLine,
						col_end = #weekLine + 2,
						group = "TadaCalendarSelected",
					})
				end

				weekLine = weekLine .. dayStr .. " "
				dayNum = dayNum + 1
			end
		end

		weekLine = weekLine:gsub("%s+$", "")
		if dayNum > 1 then
			table.insert(lines, weekLine)
		end

		if dayNum > numDays then
			break
		end
	end

	-- Add time selector if needed
	if includeTime then
		table.insert(lines, "")
		local timeStr = string.format("Time: %02d:%02d", selectedHour, selectedMin)
		table.insert(lines, timeStr)
		table.insert(highlights, { line = #lines, group = "TadaCalendarTime" })
	end

	-- Instructions
	table.insert(lines, "")
	table.insert(lines, "hjkl/arrows:day  S-arrows:mo/yr")
	if includeTime then
		table.insert(lines, "+/-:hour  t:toggle  T:today")
	else
		table.insert(lines, "t:add time  T:today")
	end
	table.insert(lines, "<CR>:select  q/<Esc>:cancel")

	return lines, highlights
end

---Setup highlight groups
local function setupHighlights()
	vim.cmd("highlight default TadaCalendarHeader guifg=#f9e2af ctermfg=yellow gui=bold")
	vim.cmd("highlight default TadaCalendarWeekday guifg=#89b4fa ctermfg=blue")
	vim.cmd("highlight default TadaCalendarToday guifg=#a6e3a1 ctermfg=green gui=bold")
	vim.cmd("highlight default TadaCalendarSelected guibg=#45475a ctermbg=darkgray gui=reverse")
	vim.cmd("highlight default TadaCalendarTime guifg=#cba6f7 ctermfg=magenta")
	vim.cmd("highlight default TadaCalendarHasTasks guifg=#fab387 ctermfg=yellow gui=underline")
end

---Render the calendar
local function renderCalendar()
	if not calendarBuf or not vim.api.nvim_buf_is_valid(calendarBuf) then
		return
	end

	local lines, highlights = generateCalendarGrid(currentYear, currentMonth)

	vim.api.nvim_buf_set_option(calendarBuf, "modifiable", true)
	vim.api.nvim_buf_set_lines(calendarBuf, 0, -1, false, lines)
	vim.api.nvim_buf_set_option(calendarBuf, "modifiable", false)

	-- Clear existing highlights
	local ns = vim.api.nvim_create_namespace("tada_calendar")
	vim.api.nvim_buf_clear_namespace(calendarBuf, ns, 0, -1)

	-- Apply highlights
	for _, hl in ipairs(highlights) do
		if hl.col_start then
			vim.api.nvim_buf_add_highlight(calendarBuf, ns, hl.group, hl.line - 1, hl.col_start, hl.col_end)
		else
			vim.api.nvim_buf_add_highlight(calendarBuf, ns, hl.group, hl.line - 1, 0, -1)
		end
	end
end

---Close the calendar
local function closeCalendar()
	if calendarWin and vim.api.nvim_win_is_valid(calendarWin) then
		vim.api.nvim_win_close(calendarWin, true)
	end
	if calendarBuf and vim.api.nvim_buf_is_valid(calendarBuf) then
		vim.api.nvim_buf_delete(calendarBuf, { force = true })
	end
	calendarWin = nil
	calendarBuf = nil
	callback = nil
end

---Move cursor to a specific day
---@param day number
local function moveCursorToDay(day)
	if not calendarBuf or day < 1 then
		return
	end

	local startDay = firstDayOfMonth(currentYear, currentMonth)
	local dayIndex = startDay + day - 1
	local week = math.floor(dayIndex / 7) + 1
	local weekday = dayIndex % 7

	local row = week + 2 -- +2 for header lines
	local col = weekday * 3

	if calendarWin and vim.api.nvim_win_is_valid(calendarWin) then
		vim.api.nvim_win_set_cursor(calendarWin, { row, col })
	end
end

---Select the current day and invoke callback
local function selectDay()
	selectedYear = currentYear
	selectedMonth = currentMonth
	selectedDay = currentDay

	local result
	if includeTime then
		result = parser.generateDateTimeTimestamp(selectedYear, selectedMonth, selectedDay, selectedHour, selectedMin)
	else
		result = parser.generateDateTimestamp(selectedYear, selectedMonth, selectedDay)
	end

	if callback then
		callback(result, {
			year = selectedYear,
			month = selectedMonth,
			day = selectedDay,
			hour = selectedHour,
			min = selectedMin,
			includeTime = includeTime,
		})
	end

	closeCalendar()
end

---Setup keymaps for the calendar buffer
local function setupKeymaps()
	local opts = { buffer = calendarBuf, noremap = true, silent = true }

	-- Day navigation functions
	local function moveLeft()
		currentDay = currentDay - 1
		if currentDay < 1 then
			currentMonth = currentMonth - 1
			if currentMonth < 1 then
				currentMonth = 12
				currentYear = currentYear - 1
			end
			currentDay = daysInMonth(currentYear, currentMonth)
		end
		renderCalendar()
		moveCursorToDay(currentDay)
	end

	local function moveRight()
		local maxDays = daysInMonth(currentYear, currentMonth)
		currentDay = currentDay + 1
		if currentDay > maxDays then
			currentMonth = currentMonth + 1
			if currentMonth > 12 then
				currentMonth = 1
				currentYear = currentYear + 1
			end
			currentDay = 1
		end
		renderCalendar()
		moveCursorToDay(currentDay)
	end

	local function moveUp()
		currentDay = currentDay - 7
		if currentDay < 1 then
			currentMonth = currentMonth - 1
			if currentMonth < 1 then
				currentMonth = 12
				currentYear = currentYear - 1
			end
			local prevMonthDays = daysInMonth(currentYear, currentMonth)
			currentDay = prevMonthDays + currentDay
		end
		renderCalendar()
		moveCursorToDay(currentDay)
	end

	local function moveDown()
		local maxDays = daysInMonth(currentYear, currentMonth)
		currentDay = currentDay + 7
		if currentDay > maxDays then
			currentDay = currentDay - maxDays
			currentMonth = currentMonth + 1
			if currentMonth > 12 then
				currentMonth = 1
				currentYear = currentYear + 1
			end
		end
		renderCalendar()
		moveCursorToDay(currentDay)
	end

	-- Day navigation (hjkl and arrow keys)
	vim.keymap.set("n", "h", moveLeft, opts)
	vim.keymap.set("n", "<Left>", moveLeft, opts)
	vim.keymap.set("n", "l", moveRight, opts)
	vim.keymap.set("n", "<Right>", moveRight, opts)
	vim.keymap.set("n", "k", moveUp, opts)
	vim.keymap.set("n", "<Up>", moveUp, opts)
	vim.keymap.set("n", "j", moveDown, opts)
	vim.keymap.set("n", "<Down>", moveDown, opts)

	-- Month navigation functions
	local function prevMonth()
		currentMonth = currentMonth - 1
		if currentMonth < 1 then
			currentMonth = 12
			currentYear = currentYear - 1
		end
		local maxDays = daysInMonth(currentYear, currentMonth)
		if currentDay > maxDays then
			currentDay = maxDays
		end
		renderCalendar()
		moveCursorToDay(currentDay)
	end

	local function nextMonth()
		currentMonth = currentMonth + 1
		if currentMonth > 12 then
			currentMonth = 1
			currentYear = currentYear + 1
		end
		local maxDays = daysInMonth(currentYear, currentMonth)
		if currentDay > maxDays then
			currentDay = maxDays
		end
		renderCalendar()
		moveCursorToDay(currentDay)
	end

	-- Year navigation functions
	local function prevYear()
		currentYear = currentYear - 1
		local maxDays = daysInMonth(currentYear, currentMonth)
		if currentDay > maxDays then
			currentDay = maxDays
		end
		renderCalendar()
		moveCursorToDay(currentDay)
	end

	local function nextYear()
		currentYear = currentYear + 1
		local maxDays = daysInMonth(currentYear, currentMonth)
		if currentDay > maxDays then
			currentDay = maxDays
		end
		renderCalendar()
		moveCursorToDay(currentDay)
	end

	-- Month navigation (H/L and Shift+Left/Right)
	vim.keymap.set("n", "H", prevMonth, opts)
	vim.keymap.set("n", "<S-Left>", prevMonth, opts)
	vim.keymap.set("n", "L", nextMonth, opts)
	vim.keymap.set("n", "<S-Right>", nextMonth, opts)

	-- Year navigation (Y/y and Shift+Up/Down)
	vim.keymap.set("n", "Y", prevYear, opts)
	vim.keymap.set("n", "<S-Up>", prevYear, opts)
	vim.keymap.set("n", "y", nextYear, opts)
	vim.keymap.set("n", "<S-Down>", nextYear, opts)

	-- Today
	vim.keymap.set("n", "T", function()
		local today = os.date("*t")
		currentYear = today.year
		currentMonth = today.month
		currentDay = today.day
		renderCalendar()
		moveCursorToDay(currentDay)
	end, opts)

	-- Toggle time
	vim.keymap.set("n", "t", function()
		includeTime = not includeTime
		if includeTime then
			local now = os.date("*t")
			selectedHour = now.hour
			selectedMin = now.min
		end
		renderCalendar()
		moveCursorToDay(currentDay)
	end, opts)

	-- Hour adjustments with +/- and </>
	vim.keymap.set("n", "+", function()
		if includeTime then
			selectedHour = selectedHour + 1
			if selectedHour >= 24 then
				selectedHour = 0
			end
			renderCalendar()
		end
	end, opts)

	vim.keymap.set("n", "-", function()
		if includeTime then
			selectedHour = selectedHour - 1
			if selectedHour < 0 then
				selectedHour = 23
			end
			renderCalendar()
		end
	end, opts)

	vim.keymap.set("n", ">", function()
		if includeTime then
			selectedHour = selectedHour + 1
			if selectedHour >= 24 then
				selectedHour = 0
			end
			renderCalendar()
		end
	end, opts)

	vim.keymap.set("n", "<", function()
		if includeTime then
			selectedHour = selectedHour - 1
			if selectedHour < 0 then
				selectedHour = 23
			end
			renderCalendar()
		end
	end, opts)

	-- Selection
	vim.keymap.set("n", "<CR>", selectDay, opts)
	vim.keymap.set("n", "<Space>", selectDay, opts)

	-- Close
	vim.keymap.set("n", "q", closeCalendar, opts)
	vim.keymap.set("n", "<Esc>", closeCalendar, opts)
end

---Open the calendar picker
---@param opts table|nil Options: withTime (boolean), onSelect (function), year, month, day, hour, min
calendar.open = function(opts)
	opts = opts or {}

	-- Initialize state
	local today = os.date("*t")
	currentYear = opts.year or today.year
	currentMonth = opts.month or today.month
	currentDay = opts.day or today.day
	selectedYear = currentYear
	selectedMonth = currentMonth
	selectedDay = currentDay
	includeTime = opts.withTime or false
	selectedHour = opts.hour or today.hour
	selectedMin = opts.min or today.min
	callback = opts.onSelect

	-- Setup highlights
	setupHighlights()

	-- Create buffer
	calendarBuf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_option(calendarBuf, "buftype", "nofile")
	vim.api.nvim_buf_set_option(calendarBuf, "bufhidden", "wipe")
	vim.api.nvim_buf_set_option(calendarBuf, "filetype", "tada-calendar")

	-- Calculate window size and position
	local width = 28
	local height = includeTime and 13 or 11
	local row = math.floor((vim.o.lines - height) / 2)
	local col = math.floor((vim.o.columns - width) / 2)

	-- Create floating window
	calendarWin = vim.api.nvim_open_win(calendarBuf, true, {
		relative = "editor",
		width = width,
		height = height,
		row = row,
		col = col,
		style = "minimal",
		border = "rounded",
		title = " Select Date ",
		title_pos = "center",
	})

	-- Render and setup
	renderCalendar()
	setupKeymaps()
	moveCursorToDay(currentDay)
end

---Open calendar for #do date (with time by default)
---@param cb function Callback receiving the timestamp string
calendar.openForDo = function(cb)
	calendar.open({
		withTime = true,
		onSelect = cb,
	})
end

---Open calendar for #due date (date only)
---@param cb function Callback receiving the timestamp string
calendar.openForDue = function(cb)
	calendar.open({
		withTime = false,
		onSelect = cb,
	})
end

---Show the calendar (standalone, for viewing tasks by date)
calendar.show = function(opts)
	calendar.open({
		withTime = false,
		onSelect = function(timestamp, info)
			-- Show tasks for selected date
			local common = require("tada.common")
			local dateStr = string.format("%04d-%02d-%02d", info.year, info.month, info.day)
			local tasks = common.getTasksForDate(dateStr)

			if #tasks == 0 then
				print("No tasks on " .. dateStr)
			else
				print(string.format("%d task(s) on %s", #tasks, dateStr))
			end
		end,
	})
end

-- No setup needed for floating calendar - it's self-contained
calendar.setup = function(opts)
	-- Optional: could configure highlight colors here
end

return calendar
