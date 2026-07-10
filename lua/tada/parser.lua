-- tada/parser.lua
-- Parser for the markdown task syntax
-- Syntax: - [ ] Task text @do(2026-01-05 10:00+08) @due(2026-01-06) #work ^a3f7b2
--         - [/] Done task @done(2026-01-04) #work ^c4e1d9
--         - [X] Killed task @kill(2026-01-03) #personal ^f0b83a

local parser = {}

local vim = vim

-- Seed RNG for taskId generation
math.randomseed(os.time() + os.clock() * 1000)

-- Constants
parser.oneDay = 24 * 60 * 60 -- seconds in a day
parser.oneHour = 60 * 60
parser.oneWeek = 7 * parser.oneDay

-- Interval units in seconds
parser.intervalUnits = {
	h = parser.oneHour,
	d = parser.oneDay,
	w = parser.oneWeek,
	m = 30 * parser.oneDay, -- approximate
	y = 365 * parser.oneDay, -- approximate
}

---Get the system's current timezone offset in hours
---@return number offset in hours (e.g., -10 for HST, +9 for JST)
parser.getSystemTimezoneOffset = function()
	local now = os.time()
	local utc = os.date("!*t", now)
	local local_time = os.date("*t", now)
	-- os.date returns tables, convert to timestamps for comparison
	local utc_ts = os.time(utc)
	local local_ts = os.time(local_time)
	local offset_seconds = local_ts - utc_ts
	return offset_seconds / 3600
end

---Format timezone offset as string (+08, -10, etc.)
---@param offset number Hours offset
---@return string
parser.formatTimezoneOffset = function(offset)
	if offset >= 0 then
		return string.format("+%02d", offset)
	else
		return string.format("%03d", offset)
	end
end

---Parse a timezone string (+08, -10, +0530, etc.) to hours offset
---@param tz_str string The timezone string
---@return number|nil offset in hours, or nil if invalid
parser.parseTimezone = function(tz_str)
	if not tz_str then
		return nil
	end
	-- Handle formats: +08, -10, +0530, -0530, +05:30
	local sign, hours, minutes = tz_str:match("([+-])(%d%d):?(%d?%d?)")
	if not sign or not hours then
		return nil
	end
	local offset = tonumber(hours)
	if minutes and #minutes > 0 then
		offset = offset + tonumber(minutes) / 60
	end
	if sign == "-" then
		offset = -offset
	end
	return offset
end

---Parse a repeater modifier (+1w, ++2d, .+3m)
---@param repeater_str string The repeater string
---@return table|nil Parsed repeater with type, count, unit
parser.parseRepeater = function(repeater_str)
	if not repeater_str then
		return nil
	end

	-- Match: .+, ++, or + followed by number and unit
	local rtype, count, unit = repeater_str:match("^(%.%+|%+%+|%+)(%d+)([hdwmy])$")
	if not rtype then
		-- Try simpler patterns
		rtype, count, unit = repeater_str:match("^(%.%+)(%d+)([hdwmy])$")
	end
	if not rtype then
		rtype, count, unit = repeater_str:match("^(%+%+)(%d+)([hdwmy])$")
	end
	if not rtype then
		rtype, count, unit = repeater_str:match("^(%+)(%d+)([hdwmy])$")
	end

	if not rtype or not count or not unit then
		return nil
	end

	return {
		type = rtype, -- "+", "++", or ".+"
		count = tonumber(count),
		unit = unit, -- h, d, w, m, y
		original = repeater_str,
	}
end

---Parse a warning modifier (-5d, -1w)
---@param warning_str string The warning string
---@return table|nil Parsed warning with count, unit
parser.parseWarning = function(warning_str)
	if not warning_str then
		return nil
	end

	local count, unit = warning_str:match("^%-(%d+)([hdwmy])$")
	if not count or not unit then
		return nil
	end

	return {
		count = tonumber(count),
		unit = unit,
		original = warning_str,
	}
end

---Get the first Monday of an ISO week
---@param year number The year
---@param week number The week number (1-53)
---@return number, number, number year, month, day of the Monday
parser.isoWeekToDate = function(year, week)
	-- Find January 4th (always in week 1 per ISO 8601)
	local jan4 = os.time({ year = year, month = 1, day = 4, hour = 12 })
	local jan4_weekday = os.date("*t", jan4).wday -- 1=Sunday, 2=Monday, ...

	-- Find the Monday of week 1
	-- wday: 1=Sun, 2=Mon, 3=Tue, 4=Wed, 5=Thu, 6=Fri, 7=Sat
	local days_to_monday = (jan4_weekday - 2) % 7
	local week1_monday = jan4 - (days_to_monday * parser.oneDay)

	-- Calculate target Monday
	local target_monday = week1_monday + ((week - 1) * parser.oneWeek)
	local dt = os.date("*t", target_monday)

	return dt.year, dt.month, dt.day
end

---Parse an ISO week string (2026-W04)
---@param week_str string The week string
---@return table|nil Parsed week info with year, week, startDate (Monday)
parser.parseIsoWeek = function(week_str)
	if not week_str then
		return nil
	end

	local year, week = week_str:match("^(%d%d%d%d)%-W(%d%d)$")
	if not year or not week then
		return nil
	end

	year = tonumber(year)
	week = tonumber(week)

	if week < 1 or week > 53 then
		return nil
	end

	local start_year, start_month, start_day = parser.isoWeekToDate(year, week)

	return {
		year = year,
		week = week,
		startYear = start_year,
		startMonth = start_month,
		startDay = start_day,
		original = week_str,
		isWeek = true,
	}
end

---Parse a @do() or @due() timestamp with optional repeater and warning
---@param timestamp_str string Full timestamp like "2026-01-05 10:00+08 +1w -3d"
---@return table|nil Parsed time info with unixTime, year, month, day, hour, min, tz_offset, repeater, warning
parser.parseTimestamp = function(timestamp_str)
	if not timestamp_str then
		return nil
	end

	local result = {}

	-- First check for ISO week format: 2026-W04
	local iso_week = parser.parseIsoWeek(timestamp_str:match("^(%d%d%d%d%-W%d%d)"))
	if iso_week then
		result.year = iso_week.startYear
		result.month = iso_week.startMonth
		result.day = iso_week.startDay
		result.hour = 0
		result.min = 0
		result.hasTime = false
		result.isWeek = true
		result.isoWeek = iso_week.week
		result.isoYear = iso_week.year
		result.tz_offset = parser.getSystemTimezoneOffset()
		result.tz_str = parser.formatTimezoneOffset(result.tz_offset)

		-- Check for repeater and warning after the week
		local rest = timestamp_str:sub(#iso_week.original + 1)
		local repeater_match = rest:match("%s*(%.?%+%+?%d+[hdwmy])")
		local warning_match = rest:match("%s*(%-+%d+[hdwmy])")

		if repeater_match then
			result.repeater = parser.parseRepeater(repeater_match)
		end
		if warning_match then
			result.warning = parser.parseWarning(warning_match)
		end
	else
		-- Try to match full datetime with timezone: 2026-01-05 10:00+08
		local year, month, day, hour, min, tz =
			timestamp_str:match("(%d%d%d%d)%-(%d%d)%-(%d%d)%s+(%d%d):(%d%d)([+-]%d%d:?%d?%d?)")

		if year and tz then
			result.year = tonumber(year)
			result.month = tonumber(month)
			result.day = tonumber(day)
			result.hour = tonumber(hour)
			result.min = tonumber(min)
			result.tz_offset = parser.parseTimezone(tz)
			result.tz_str = tz
			result.hasTime = true
		else
			-- Try datetime without timezone: 2026-01-05 10:00
			year, month, day, hour, min = timestamp_str:match("(%d%d%d%d)%-(%d%d)%-(%d%d)%s+(%d%d):(%d%d)")
			if year and hour then
				result.year = tonumber(year)
				result.month = tonumber(month)
				result.day = tonumber(day)
				result.hour = tonumber(hour)
				result.min = tonumber(min)
				result.tz_offset = parser.getSystemTimezoneOffset()
				result.tz_str = parser.formatTimezoneOffset(result.tz_offset)
				result.hasTime = true
			else
				-- Try date only: 2026-01-05
				year, month, day = timestamp_str:match("(%d%d%d%d)%-(%d%d)%-(%d%d)")
				if year then
					result.year = tonumber(year)
					result.month = tonumber(month)
					result.day = tonumber(day)
					result.hour = 0
					result.min = 0
					result.tz_offset = parser.getSystemTimezoneOffset()
					result.tz_str = parser.formatTimezoneOffset(result.tz_offset)
					result.hasTime = false
				else
					return nil
				end
			end
		end

		-- Parse repeater (+1w, ++2d, .+3m) - must come before warning
		local repeater_match = timestamp_str:match("%s(%.?%+%+?%d+[hdwmy])")
		if repeater_match then
			result.repeater = parser.parseRepeater(repeater_match)
		end

		-- Parse warning modifier (-5d, -1w) - comes after repeater
		local warning_match = timestamp_str:match("%s(%-+%d+[hdwmy])%s*$")
		if warning_match then
			result.warning = parser.parseWarning(warning_match)
		end
	end

	-- Calculate unix timestamp (in local time)
	result.unixTime = os.time({
		year = result.year,
		month = result.month,
		day = result.day,
		hour = result.hour,
		min = result.min,
		sec = 0,
		isdst = false,
	})

	-- Store original string
	result.original = timestamp_str

	return result
end

---Calculate the next occurrence of a repeating date
---@param timestamp table Parsed timestamp with repeater
---@param from_date number|nil Unix timestamp to calculate from (nil = now)
---@return table New timestamp info
parser.getNextRepeat = function(timestamp, from_date)
	if not timestamp or not timestamp.repeater then
		return timestamp
	end

	from_date = from_date or os.time()
	local repeater = timestamp.repeater
	local count = repeater.count
	local unit = repeater.unit
	local rtype = repeater.type

	local base_time
	if rtype == ".+" then
		-- Restart: from completion date (from_date)
		base_time = from_date
	else
		-- Simple (+) or catch-up (++): from original date
		base_time = timestamp.unixTime
	end

	local new_time
	if unit == "h" then
		new_time = base_time + (count * parser.oneHour)
	elseif unit == "d" then
		new_time = base_time + (count * parser.oneDay)
	elseif unit == "w" then
		new_time = base_time + (count * parser.oneWeek)
	elseif unit == "m" then
		-- Add months properly
		local dt = os.date("*t", base_time)
		dt.month = dt.month + count
		while dt.month > 12 do
			dt.month = dt.month - 12
			dt.year = dt.year + 1
		end
		new_time = os.time(dt)
	elseif unit == "y" then
		local dt = os.date("*t", base_time)
		dt.year = dt.year + count
		new_time = os.time(dt)
	else
		return timestamp
	end

	-- For catch-up (++), keep advancing until in the future
	if rtype == "++" then
		while new_time <= from_date do
			if unit == "h" then
				new_time = new_time + (count * parser.oneHour)
			elseif unit == "d" then
				new_time = new_time + (count * parser.oneDay)
			elseif unit == "w" then
				new_time = new_time + (count * parser.oneWeek)
			elseif unit == "m" then
				local dt = os.date("*t", new_time)
				dt.month = dt.month + count
				while dt.month > 12 do
					dt.month = dt.month - 12
					dt.year = dt.year + 1
				end
				new_time = os.time(dt)
			elseif unit == "y" then
				local dt = os.date("*t", new_time)
				dt.year = dt.year + count
				new_time = os.time(dt)
			end
		end
	end

	-- Build new timestamp result
	local new_dt = os.date("*t", new_time)
	local new_result = {
		year = new_dt.year,
		month = new_dt.month,
		day = new_dt.day,
		hour = timestamp.hasTime and new_dt.hour or 0,
		min = timestamp.hasTime and new_dt.min or 0,
		hasTime = timestamp.hasTime,
		tz_offset = timestamp.tz_offset,
		tz_str = timestamp.tz_str,
		unixTime = new_time,
		repeater = timestamp.repeater,
		warning = timestamp.warning,
	}

	return new_result
end

---Calculate warning date (when to start showing in agenda)
---@param timestamp table Parsed timestamp with optional warning
---@param default_days number Default warning days if no warning specified
---@return number Unix timestamp of warning date
parser.getWarningDate = function(timestamp, default_days)
	if not timestamp then
		return nil
	end

	default_days = default_days or 0
	local target_time = timestamp.unixTime

	if timestamp.warning then
		local count = timestamp.warning.count
		local unit = timestamp.warning.unit
		if unit == "h" then
			return target_time - (count * parser.oneHour)
		elseif unit == "d" then
			return target_time - (count * parser.oneDay)
		elseif unit == "w" then
			return target_time - (count * parser.oneWeek)
		elseif unit == "m" then
			local dt = os.date("*t", target_time)
			dt.month = dt.month - count
			while dt.month < 1 do
				dt.month = dt.month + 12
				dt.year = dt.year - 1
			end
			return os.time(dt)
		elseif unit == "y" then
			local dt = os.date("*t", target_time)
			dt.year = dt.year - count
			return os.time(dt)
		end
	end

	-- Default warning
	if default_days > 0 then
		return target_time - (default_days * parser.oneDay)
	end

	return target_time
end

---Extract @add() timestamp from task line
---@param line string The task line
---@return string|nil The timestamp string inside @add()
parser.extractAdd = function(line)
	return line:match("@add%(([^%)]+)%)")
end

---Extract @do() timestamp from task line
---@param line string The task line
---@return string|nil The timestamp string inside @do()
parser.extractDo = function(line)
	return line:match("@do%(([^%)]+)%)")
end

---Extract @due() timestamp from task line
---@param line string The task line
---@return string|nil The timestamp string inside @due()
parser.extractDue = function(line)
	return line:match("@due%(([^%)]+)%)")
end

---Extract @done() timestamp from task line
---@param line string The task line
---@return string|nil The timestamp string inside @done()
parser.extractDone = function(line)
	return line:match("@done%(([^%)]+)%)")
end

---Extract @kill() timestamp from task line
---@param line string The task line
---@return string|nil The timestamp string inside @kill()
parser.extractKill = function(line)
	return line:match("@kill%(([^%)]+)%)")
end

---Extract @inbox() content or detect bare @inbox tag
---@param line string The task line
---@return string|boolean|nil Content string if @inbox(content), true if bare @inbox, nil if absent
parser.extractInbox = function(line)
	local content = line:match("@inbox%(([^%)]+)%)")
	if content then
		return content
	end
	-- Bare @inbox (not followed by parenthesis, word boundary after "inbox")
	if line:match("@inbox%f[^%w]") or line:match("@inbox$") then
		return true
	end
	return nil
end

---Extract @in() content or detect bare @in tag
---@param line string The task line
---@return string|boolean|nil Content string if @in(content), true if bare @in, nil if absent
parser.extractIn = function(line)
	local content = line:match("@in%(([^%)]+)%)")
	if content then
		return content
	end
	-- Bare @in (must not be followed by word chars to avoid matching @inbox, @info, etc.)
	if line:match("@in%f[^%w]") or line:match("@in$") then
		return true
	end
	return nil
end

---Check if a task line has an inbox marker (@inbox or @in)
---@param line string The task line
---@return boolean
parser.isInbox = function(line)
	return parser.extractInbox(line) ~= nil or parser.extractIn(line) ~= nil
end

---Extract @bday() (birthday) from task line
---@param line string The task line
---@return string|nil The content inside @bday()
parser.extractBday = function(line)
	return line:match("@bday%(([^%)]+)%)")
end

---Extract @ann() (anniversary) from task line
---@param line string The task line
---@return string|nil The content inside @ann()
parser.extractAnn = function(line)
	return line:match("@ann%(([^%)]+)%)")
end

---Parse birthday/anniversary tag content
---Format: YYYY-MM-DD [-Nx] where x is d/w/m (warning period)
---@param content string The content inside @bday() or @ann()
---@return table|nil Parsed info { year, month, day, warning = { count, unit } }
parser.parseBdayAnn = function(content)
	if not content then
		return nil
	end

	-- Parse date part
	local year, month, day = content:match("(%d%d%d%d)-(%d%d)-(%d%d)")
	if not year then
		return nil
	end

	local result = {
		year = tonumber(year),
		month = tonumber(month),
		day = tonumber(day),
		repeater = nil,
		warning = nil,
	}

	-- Parse optional repeater (+1y, +2y, etc.)
	local rep_count, rep_unit = content:match("%+(%d+)([hdwmy])")
	if rep_count then
		result.repeater = {
			count = tonumber(rep_count),
			unit = rep_unit,
		}
	end

	-- Parse optional warning modifier (-3m, -1w, etc.)
	local warn_count, warn_unit = content:match("%-(%d+)([dwmy])")
	if warn_count then
		result.warning = {
			count = tonumber(warn_count),
			unit = warn_unit,
		}
	end

	return result
end

---Extract the original event year from the text portion of a line
---Looks for "- YYYY-MM-DD" pattern before the @ann() or @bday() tag
---This date was placed in the text during data migration to preserve the original event date
---@param line string The full task line
---@return number|nil The original event year, or nil if not found
parser.extractOriginalEventYear = function(line)
	-- Match YYYY-MM-DD that appears before @ann( or @bday(
	local year = line:match("(%d%d%d%d)%-%d%d%-%d%d%s+@ann%(")
	if not year then
		year = line:match("(%d%d%d%d)%-%d%d%-%d%d%s+@bday%(")
	end
	if year then
		return tonumber(year)
	end
	return nil
end

---Calculate the next annual occurrence of a date
---@param origDate table { year, month, day }
---@param refDate table|nil Reference date (defaults to today)
---@return table { year, month, day, yearsCount }
parser.getNextAnnualOccurrence = function(origDate, refDate)
	local ref = refDate
	if not ref then
		local now = os.date("*t")
		ref = { year = now.year, month = now.month, day = now.day }
	end

	-- This year's occurrence
	local thisYear = {
		year = ref.year,
		month = origDate.month,
		day = origDate.day,
	}

	-- Check if this year's occurrence has passed
	local thisYearUnix = os.time({ year = thisYear.year, month = thisYear.month, day = thisYear.day, hour = 23, min = 59 })
	local refUnix = os.time({ year = ref.year, month = ref.month, day = ref.day, hour = 0, min = 0 })

	local targetYear
	if thisYearUnix >= refUnix then
		targetYear = ref.year
	else
		targetYear = ref.year + 1
	end

	return {
		year = targetYear,
		month = origDate.month,
		day = origDate.day,
		yearsCount = targetYear - origDate.year,
	}
end

---Get ordinal suffix for a number (1st, 2nd, 3rd, 4th, etc.)
---@param n number The number
---@return string The number with ordinal suffix
parser.getOrdinal = function(n)
	local lastTwo = n % 100
	if lastTwo >= 11 and lastTwo <= 13 then
		return n .. "th"
	end
	local lastOne = n % 10
	if lastOne == 1 then
		return n .. "st"
	elseif lastOne == 2 then
		return n .. "nd"
	elseif lastOne == 3 then
		return n .. "rd"
	else
		return n .. "th"
	end
end

---Calculate warning date by subtracting period from a date
---@param date table { year, month, day }
---@param warning table { count, unit }
---@return table { year, month, day }
parser.subtractWarningPeriod = function(date, warning)
	local dateUnix = os.time({ year = date.year, month = date.month, day = date.day, hour = 12 })

	local seconds
	if warning.unit == "d" then
		seconds = warning.count * parser.oneDay
	elseif warning.unit == "w" then
		seconds = warning.count * parser.oneWeek
	elseif warning.unit == "m" then
		seconds = warning.count * 30 * parser.oneDay
	elseif warning.unit == "y" then
		seconds = warning.count * 365 * parser.oneDay
	else
		seconds = 0
	end

	local warningUnix = dateUnix - seconds
	local warningDate = os.date("*t", warningUnix)

	return {
		year = warningDate.year,
		month = warningDate.month,
		day = warningDate.day,
	}
end

-- Legacy support: also check for old syntax during transition
---Extract #cancelled() or #dead() timestamp (legacy)
---@param line string The task line
---@return string|nil The timestamp string
parser.extractCancelledLegacy = function(line)
	local cancelled = line:match("#cancelled%(([^%)]+)%)")
	if cancelled then
		return cancelled
	end
	return line:match("#dead%(([^%)]+)%)")
end

---Extract task ID (^a3f7b2 format, also matches legacy numeric IDs)
---@param line string The task line
---@return string|nil The task ID
parser.extractTaskId = function(line)
	return line:match("%^(%x+)")
end

---Extract all #tags from a task line (content tags only, not @ reserved tags)
---@param line string The task line
---@return table List of tag names
parser.extractTags = function(line)
	local tags = {}

	-- Match #tags (content tags) - these are NOT followed by parentheses
	for tag in line:gmatch("#([%w_-]+)") do
		-- Make sure it's not followed by a parenthesis (not a function-like tag)
		local pattern = "#" .. tag .. "%("
		if not line:match(pattern) then
			table.insert(tags, tag)
		end
	end

	return tags
end

---Extract task text (everything except special markers)
---@param line string The task line
---@return string The clean task text
parser.extractTaskText = function(line)
	local text = line
	-- Remove checkbox
	text = text:gsub("^%s*-%s*%[.%]%s*", "")
	-- Remove @add(), @do(), @due(), @done(), @kill(), @bday(), @ann(), @inbox(), @in() with their contents
	text = text:gsub("@add%([^%)]*%)", "")
	text = text:gsub("@do%([^%)]*%)", "")
	text = text:gsub("@due%([^%)]*%)", "")
	text = text:gsub("@done%([^%)]*%)", "")
	text = text:gsub("@kill%([^%)]*%)", "")
	text = text:gsub("@bday%([^%)]*%)", "")
	text = text:gsub("@ann%([^%)]*%)", "")
	text = text:gsub("@inbox%([^%)]*%)", "")
	text = text:gsub("@in%([^%)]*%)", "")
	-- Remove bare @inbox and @in tags
	text = text:gsub("@inbox%f[^%w]", "")
	text = text:gsub("@inbox$", "")
	text = text:gsub("@in%f[^%w]", "")
	text = text:gsub("@in$", "")
	-- Legacy: also remove old # syntax
	text = text:gsub("#do%([^%)]*%)", "")
	text = text:gsub("#due%([^%)]*%)", "")
	text = text:gsub("#done%([^%)]*%)", "")
	text = text:gsub("#cancelled%([^%)]*%)", "")
	text = text:gsub("#dead%([^%)]*%)", "")
	-- Remove task ID
	text = text:gsub("%^%x+", "")
	-- Clean up extra whitespace
	text = text:gsub("%s+", " ")
	text = text:gsub("^%s+", "")
	text = text:gsub("%s+$", "")
	return text
end

---Check if a line is a task (has markdown checkbox)
---@param line string The line to check
---@return boolean
parser.isTask = function(line)
	return line:match("^%s*-%s*%[.%]") ~= nil
end

---Check if a task is open (unchecked: - [ ])
---@param line string The task line
---@return boolean
parser.isOpen = function(line)
	return line:match("^%s*-%s*%[%s%]") ~= nil
end

---Check if a task is done (- [/])
---@param line string The task line
---@return boolean
parser.isDone = function(line)
	return line:match("^%s*-%s*%[/%]") ~= nil
end

---Check if a task is killed (- [X] or - [x])
---@param line string The task line
---@return boolean
parser.isKilled = function(line)
	return line:match("^%s*-%s*%[[xX]%]") ~= nil
end

---Check if a task is completed (done or killed)
---@param line string The task line
---@return boolean
parser.isCompleted = function(line)
	return parser.isDone(line) or parser.isKilled(line)
end

---Get task status: "open", "done", "killed"
---@param line string The task line
---@return string Status string
parser.getTaskStatus = function(line)
	-- Check checkbox state first (primary indicator)
	if parser.isKilled(line) then
		return "killed"
	elseif parser.isDone(line) then
		return "done"
	elseif parser.isOpen(line) then
		return "open"
	end

	-- Fallback: check for @kill() or @done() tags
	if parser.extractKill(line) or parser.extractCancelledLegacy(line) then
		return "killed"
	elseif parser.extractDone(line) then
		return "done"
	end

	return "open"
end

---Parse a complete task line
---@param line string The task line
---@param lineNum number|nil The line number in the file
---@param filePath string|nil The file path
---@return table|nil Parsed task info
parser.parseTask = function(line, lineNum, filePath)
	if not parser.isTask(line) then
		return nil
	end

	local task = {
		line = line,
		lineNum = lineNum,
		filePath = filePath,
		text = parser.extractTaskText(line),
		status = parser.getTaskStatus(line),
		tags = parser.extractTags(line),
		taskId = parser.extractTaskId(line),
		isOpen = parser.isOpen(line),
		isDone = parser.isDone(line),
		isKilled = parser.isKilled(line),
		isCompleted = parser.isCompleted(line),
	}

	-- Check for inbox marker (@inbox or @in)
	local inbox_val = parser.extractInbox(line) or parser.extractIn(line)
	if inbox_val then
		task.inbox = true
		if type(inbox_val) == "string" then
			task.inbox_raw = inbox_val
		end
	end

	-- Parse @add() timestamp
	local add_str = parser.extractAdd(line)
	if add_str then
		task.add = parser.parseTimestamp(add_str)
		task.add_raw = add_str
	end

	-- Parse @do() timestamp
	local do_str = parser.extractDo(line)
	if do_str then
		task.do_ = parser.parseTimestamp(do_str)
		task.do_raw = do_str
	end

	-- Parse @due() timestamp
	local due_str = parser.extractDue(line)
	if due_str then
		task.due = parser.parseTimestamp(due_str)
		task.due_raw = due_str
	end

	-- Parse @done() timestamp
	local done_str = parser.extractDone(line)
	if done_str then
		task.done = parser.parseTimestamp(done_str)
		task.done_raw = done_str
	end

	-- Parse @kill() timestamp
	local kill_str = parser.extractKill(line)
	if kill_str then
		task.kill = parser.parseTimestamp(kill_str)
		task.kill_raw = kill_str
	else
		-- Legacy support
		local cancelled_str = parser.extractCancelledLegacy(line)
		if cancelled_str then
			task.kill = parser.parseTimestamp(cancelled_str)
			task.kill_raw = cancelled_str
		end
	end

	return task
end

---Generate a new task ID as a 6-character random hex string
---@return string The task ID (e.g. "a3f7b2")
parser.generateTaskId = function()
	local chars = {}
	for _ = 1, 6 do
		chars[#chars + 1] = string.format("%x", math.random(0, 15))
	end
	return table.concat(chars)
end

---Generate a timestamp string with timezone
---@param includeTime boolean Whether to include time
---@return string Formatted timestamp
parser.generateTimestamp = function(includeTime)
	local now = os.date("*t")
	local tz_offset = parser.getSystemTimezoneOffset()
	local tz_str = parser.formatTimezoneOffset(tz_offset)

	if includeTime then
		return string.format(
			"%04d-%02d-%02d %02d:%02d%s",
			now.year,
			now.month,
			now.day,
			now.hour,
			now.min,
			tz_str
		)
	else
		return string.format("%04d-%02d-%02d", now.year, now.month, now.day)
	end
end

---Generate a date-only timestamp
---@param year number
---@param month number
---@param day number
---@return string Formatted date
parser.generateDateTimestamp = function(year, month, day)
	return string.format("%04d-%02d-%02d", year, month, day)
end

---Generate a datetime timestamp with timezone
---@param year number
---@param month number
---@param day number
---@param hour number
---@param min number
---@param tz_offset number|nil Timezone offset in hours (nil = system timezone)
---@return string Formatted datetime with timezone
parser.generateDateTimeTimestamp = function(year, month, day, hour, min, tz_offset)
	tz_offset = tz_offset or parser.getSystemTimezoneOffset()
	local tz_str = parser.formatTimezoneOffset(tz_offset)
	return string.format("%04d-%02d-%02d %02d:%02d%s", year, month, day, hour, min, tz_str)
end

---Generate an ISO week string
---@param year number
---@param week number
---@return string Formatted week (YYYY-Www)
parser.generateIsoWeek = function(year, week)
	return string.format("%04d-W%02d", year, week)
end

---Get the ISO week number for a date
---@param year number
---@param month number
---@param day number
---@return number, number week number and year (year may differ for edge cases)
parser.getIsoWeek = function(year, month, day)
	local t = os.time({ year = year, month = month, day = day, hour = 12 })
	local dt = os.date("*t", t)

	-- Day of year. Use os.date's yday field rather than dividing an elapsed
	-- second count by oneDay: across a DST spring-forward, noon-to-noon spans
	-- one hour short of a whole number of days, so math.floor drops a day and
	-- the ISO week comes out one too low for every date after the transition.
	local day_of_year = dt.yday

	-- Weekday (1=Monday, 7=Sunday for ISO)
	local weekday = dt.wday == 1 and 7 or (dt.wday - 1)

	-- Week number
	local week = math.floor((day_of_year - weekday + 10) / 7)

	-- Handle edge cases (week 0 or 53)
	if week == 0 then
		-- Belongs to last week of previous year
		return parser.getIsoWeek(year - 1, 12, 31)
	elseif week == 53 then
		-- Check if it's actually week 1 of next year
		local dec31 = os.time({ year = year, month = 12, day = 31, hour = 12 })
		local dec31_dt = os.date("*t", dec31)
		local dec31_weekday = dec31_dt.wday == 1 and 7 or (dec31_dt.wday - 1)
		if dec31_weekday < 4 then
			return 1, year + 1
		end
	end

	return week, year
end

---Create a new task line
---@param text string Task text
---@param opts table|nil Options: tags, do_date, due_date, add_date, task_id, include_id
---@return string The formatted task line
parser.createTaskLine = function(text, opts)
	opts = opts or {}
	local parts = { "- [ ]", text }

	-- Add @do() if provided
	if opts.do_date then
		table.insert(parts, "@do(" .. opts.do_date .. ")")
	end

	-- Add @due() if provided
	if opts.due_date then
		table.insert(parts, "@due(" .. opts.due_date .. ")")
	end

	-- Add content tags
	if opts.tags and #opts.tags > 0 then
		for _, tag in ipairs(opts.tags) do
			table.insert(parts, "#" .. tag)
		end
	end

	-- Add @add() timestamp (date only)
	local add_date = opts.add_date or parser.generateTimestamp(false)
	table.insert(parts, "@add(" .. add_date .. ")")

	-- Add task ID only if explicitly requested
	if opts.include_id or opts.task_id then
		local task_id = opts.task_id or parser.generateTaskId()
		table.insert(parts, "^" .. task_id)
	end

	return table.concat(parts, " ")
end

---Update task checkbox state
---@param line string The task line
---@param new_state string "open", "done", or "killed"
---@return string The updated line
parser.setTaskState = function(line, new_state)
	local checkbox_pattern = "^(%s*-%s*)%[.%]"

	if new_state == "open" then
		return line:gsub(checkbox_pattern, "%1[ ]")
	elseif new_state == "done" then
		return line:gsub(checkbox_pattern, "%1[/]")
	elseif new_state == "killed" then
		return line:gsub(checkbox_pattern, "%1[X]")
	end

	return line
end

---Add or update a reserved tag on a task line
---@param line string The task line
---@param tag_name string Tag name without @ (e.g., "done", "kill")
---@param value string The value to put inside the parentheses
---@return string The updated line
parser.setReservedTag = function(line, tag_name, value)
	local pattern = "@" .. tag_name .. "%([^%)]*%)"
	local replacement = "@" .. tag_name .. "(" .. value .. ")"

	if line:match(pattern) then
		-- Update existing tag
		return line:gsub(pattern, replacement)
	else
		-- Add new tag before task ID or at end
		local task_id_pattern = "%s*%^%x+"
		if line:match(task_id_pattern) then
			return line:gsub(task_id_pattern, " " .. replacement .. "%0", 1)
		else
			return line .. " " .. replacement
		end
	end
end

---Remove a reserved tag from a task line
---@param line string The task line
---@param tag_name string Tag name without @ (e.g., "done", "kill")
---@return string The updated line
parser.removeReservedTag = function(line, tag_name)
	local pattern = "%s*@" .. tag_name .. "%([^%)]*%)"
	return line:gsub(pattern, "")
end

return parser
