-- tada/calparser.lua
-- Calendar event parser for calendar.md (calendar.txt format)
-- Parses daily events, supports date shifting with auto-recalculated week/day

local calparser = {}

local vim = vim
local common = require("tada.common")
local parser = require("tada.parser")

---Parse a single calendar.md line
---@param line string The line to parse
---@param lineNum number Line number in file
---@param filePath string Path to the calendar file
---@return table|nil Parsed event or nil
calparser.parseLine = function(line, lineNum, filePath)
	-- Skip blank lines
	if not line or line:match("^%s*$") then
		return nil
	end

	-- Skip markdown headers
	if line:match("^#") then
		return nil
	end

	-- Skip monthly goals: YYYY-MM  text (but not YYYY-MM-DD)
	if line:match("^%d%d%d%d%-%d%d%s%s") and not line:match("^%d%d%d%d%-%d%d%-%d%d") then
		return nil
	end

	-- Skip weekly goals: YYYY-Www  text
	if line:match("^%d%d%d%d%-W%d%d%s%s") then
		return nil
	end

	local date, eventPart

	-- Try full format: YYYY-MM-DD wWW Aaa  event
	local y, m, d, rest = line:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)%s+w%d%d%s+%a%a%a%s%s(.+)$")
	if y then
		date = string.format("%04d-%02d-%02d", tonumber(y), tonumber(m), tonumber(d))
		eventPart = rest
	else
		-- Fallback to minimal format: YYYY-MM-DD  event (two spaces)
		y, m, d, rest = line:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)%s%s(.+)$")
		if y then
			date = string.format("%04d-%02d-%02d", tonumber(y), tonumber(m), tonumber(d))
			eventPart = rest
		else
			return nil
		end
	end

	local startTime, endTime, text, display

	-- Try time range: HH:MM-HH:MM event
	local st, et, ev = eventPart:match("^(%d%d:%d%d)%-(%d%d:%d%d)%s+(.+)$")
	if st then
		startTime = st
		endTime = et
		text = ev
		display = st .. "-" .. et .. " " .. ev
	else
		-- Try time range without colons: HHMM-HHMM event (e.g. 1530-1800)
		local sh, sm, eh, em, ev_nc = eventPart:match("^(%d%d)(%d%d)%-(%d%d)(%d%d)%s+(.+)$")
		if sh then
			startTime = sh .. ":" .. sm
			endTime = eh .. ":" .. em
			text = ev_nc
			display = startTime .. "-" .. endTime .. " " .. ev_nc
		else
			-- Try short hour range: HH-HH event (e.g. 19-23)
			local h1, h2, ev_hr = eventPart:match("^(%d%d)%-(%d%d)%s+(.+)$")
			if h1 and tonumber(h1) >= 0 and tonumber(h1) <= 23 and tonumber(h2) >= 0 and tonumber(h2) <= 23 then
				startTime = h1 .. ":00"
				endTime = h2 .. ":00"
				text = ev_hr
				display = startTime .. "-" .. endTime .. " " .. ev_hr
			else
				-- Try start time only: HH:MM event
				local t, ev2 = eventPart:match("^(%d%d:%d%d)%s+(.+)$")
				if t then
					startTime = t
					endTime = nil
					text = ev2
					display = t .. " " .. ev2
				else
					-- All-day event
					startTime = nil
					endTime = nil
					text = eventPart
					display = eventPart
				end
			end
		end
	end

	return {
		date = date,
		year = tonumber(date:sub(1, 4)),
		month = tonumber(date:sub(6, 7)),
		day = tonumber(date:sub(9, 10)),
		startTime = startTime,
		endTime = endTime,
		text = text,
		display = display,
		lineNum = lineNum,
		filePath = filePath,
	}
end

---Collect calendar events within a date range
---@param filePath string Path to calendar.md
---@param startDate string Start date YYYY-MM-DD
---@param endDate string End date YYYY-MM-DD
---@return table Array of parsed events
calparser.collectEvents = function(filePath, startDate, endDate)
	local expanded = vim.fn.expand(filePath)
	if vim.fn.filereadable(expanded) ~= 1 then
		return {}
	end

	local lines = vim.fn.readfile(expanded)
	local events = {}

	for lineNum, line in ipairs(lines) do
		local event = calparser.parseLine(line, lineNum, expanded)
		if event and event.date >= startDate and event.date <= endDate then
			table.insert(events, event)
		end
	end

	return events
end

---Build a formatted calendar.md line with auto-computed week/day
---@param year number
---@param month number
---@param day number
---@param startTime string|nil Start time HH:MM
---@param endTime string|nil End time HH:MM
---@param text string Event text
---@return string Formatted line
calparser.buildLine = function(year, month, day, startTime, endTime, text)
	local week = parser.getIsoWeek(year, month, day)
	local dayAbbr = os.date("%a", os.time({ year = year, month = month, day = day, hour = 12 }))

	local timePart = ""
	if startTime and endTime then
		timePart = startTime .. "-" .. endTime .. " "
	elseif startTime then
		timePart = startTime .. " "
	end

	return string.format("%04d-%02d-%02d w%02d %s  %s%s", year, month, day, week, dayAbbr, timePart, text)
end

---Shift a calendar event's date by a number of days
---@param filePath string Path to calendar.md
---@param lineNum number Line number to shift
---@param days number Number of days to shift (positive=forward, negative=backward)
---@return boolean Success
calparser.shiftEventDate = function(filePath, lineNum, days)
	local fileLines = common.readFileLines(filePath)
	if not fileLines then
		return false
	end

	if lineNum > #fileLines then
		return false
	end

	local event = calparser.parseLine(fileLines[lineNum], lineNum, filePath)
	if not event then
		return false
	end

	-- Shift date
	local unix = os.time({ year = event.year, month = event.month, day = event.day, hour = 12 })
	local newUnix = unix + days * 86400
	local newDate = os.date("*t", newUnix)

	-- Rebuild line
	local newLine = calparser.buildLine(newDate.year, newDate.month, newDate.day, event.startTime, event.endTime, event.text)

	fileLines[lineNum] = newLine
	local success = common.writeFileLines(filePath, fileLines)

	if success then
		local dir = days > 0 and "+" or ""
		print("Event " .. dir .. days .. "d: " .. os.date("%Y-%m-%d", newUnix))
	end

	return success
end

return calparser
