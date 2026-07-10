-- tada/pingparser.lua
-- Ping parser for peeps directories
-- Scans markdown files for @ping(YYYY-Wnn) tags on heading lines
-- and provides operations to shift, set, and log pings

local pingparser = {}

local common = require("tada.common")
local parser = require("tada.parser")

---Extract @ping(YYYY-Wnn) value from a line
---@param line string The line to scan
---@return string|nil The week string inside @ping(), e.g. "2026-W09"
pingparser.extractPing = function(line)
	if not line then
		return nil
	end
	return line:match("@ping%(([^%)]+)%)")
end

---Extract the display name from a heading line like "# Name @ping(...)"
---@param line string The heading line
---@return string|nil The name portion
pingparser.extractName = function(line)
	if not line then
		return nil
	end
	local name = line:match("^#%s+(.-)%s*@ping")
	return name
end

---Compare two ISO week strings (YYYY-Wnn)
---Returns negative if a < b, 0 if equal, positive if a > b
---@param a string Week string like "2026-W09"
---@param b string Week string like "2026-W10"
---@return number
local function compareWeeks(a, b)
	local ay, aw = a:match("(%d+)%-W(%d+)")
	local by, bw = b:match("(%d+)%-W(%d+)")
	if not ay or not by then
		return 0
	end
	ay, aw = tonumber(ay), tonumber(aw)
	by, bw = tonumber(by), tonumber(bw)
	if ay ~= by then
		return ay - by
	end
	return aw - bw
end

---Calculate weeks between two ISO week strings
---@param from string Week string like "2026-W09"
---@param to string Week string like "2026-W12"
---@return number Weeks difference (positive if 'to' is later)
local function weeksBetween(from, to)
	local fy, fw = from:match("(%d+)%-W(%d+)")
	local ty, tw = to:match("(%d+)%-W(%d+)")
	if not fy or not ty then
		return 0
	end
	-- Convert to dates and diff
	local f_y, f_m, f_d = parser.isoWeekToDate(tonumber(fy), tonumber(fw))
	local t_y, t_m, t_d = parser.isoWeekToDate(tonumber(ty), tonumber(tw))
	local f_unix = os.time({ year = f_y, month = f_m, day = f_d, hour = 12 })
	local t_unix = os.time({ year = t_y, month = t_m, day = t_d, hour = 12 })
	-- Round, don't floor: both anchors are ISO-week Mondays so the span is a
	-- whole number of weeks, but a DST transition in between leaves it an hour
	-- short (or long), which math.floor would miscount as one week fewer.
	return math.floor((t_unix - f_unix) / parser.oneWeek + 0.5)
end

---Collect ping items from peeps directories
---@param dirs table Array of directory paths to scan
---@param currentWeekStr string Current ISO week string like "2026-W09"
---@return table Array of ping items sorted by overdue-first then alphabetical
pingparser.collectPings = function(dirs, currentWeekStr)
	local items = {}

	for _, dir in ipairs(dirs) do
		local expanded = vim.fn.expand(dir)
		local files = vim.fn.glob(expanded .. "/*.md", false, true)

		for _, filePath in ipairs(files) do
			-- Read first 30 lines (heading is near top)
			local f = io.open(filePath, "r")
			if f then
				local lineNum = 0
				for line in f:lines() do
					lineNum = lineNum + 1
					if lineNum > 30 then
						break
					end

					local weekStr = pingparser.extractPing(line)
					if weekStr and line:match("^#") then
						local name = pingparser.extractName(line) or vim.fn.fnamemodify(filePath, ":t:r")
						local cmp = compareWeeks(weekStr, currentWeekStr)
						local isOverdue = cmp < 0
						local isCurrent = cmp == 0
						local weeksOver = isOverdue and -weeksBetween(currentWeekStr, weekStr) or 0

						if isOverdue or isCurrent then
							local display
							if isOverdue then
								display = string.format("📞 %s (%dw overdue)", name, weeksOver)
							else
								display = "📞 " .. name
							end

							table.insert(items, {
								filePath = filePath,
								lineNum = lineNum,
								display = display,
								name = name,
								weekStr = weekStr,
								isOverdue = isOverdue,
								weeksOverdue = weeksOver,
								type = "ping",
								sortOrder = isOverdue and 1 or 2,
								task = {
									status = "ping",
									text = name,
									tags = {},
								},
							})
						end

						break -- Only one heading per file
					end
				end
				f:close()
			end
		end
	end

	-- Sort: overdue first (by weeks overdue desc), then current week alphabetical
	table.sort(items, function(a, b)
		if a.sortOrder ~= b.sortOrder then
			return a.sortOrder < b.sortOrder
		end
		if a.isOverdue and b.isOverdue then
			return a.weeksOverdue > b.weeksOverdue
		end
		return a.name < b.name
	end)

	return items
end

---Shift a @ping() week tag by N weeks
---@param filePath string Path to the peeps file
---@param lineNum number Line number of the heading
---@param weeks number Number of weeks to shift (positive=forward, negative=backward)
---@return boolean Success
pingparser.shiftPingWeek = function(filePath, lineNum, weeks)
	local fileLines = common.readFileLines(filePath)
	if not fileLines or lineNum > #fileLines then
		return false
	end

	local line = fileLines[lineNum]
	local weekStr = pingparser.extractPing(line)
	if not weekStr then
		return false
	end

	local wy, ww = weekStr:match("(%d+)%-W(%d+)")
	if not wy then
		return false
	end

	-- Convert to date, shift, convert back
	local y, m, d = parser.isoWeekToDate(tonumber(wy), tonumber(ww))
	local unix = os.time({ year = y, month = m, day = d, hour = 12 })
	local newUnix = unix + weeks * parser.oneWeek
	local newDate = os.date("*t", newUnix)
	local newWeek, newYear = parser.getIsoWeek(newDate.year, newDate.month, newDate.day)
	local newWeekStr = string.format("%04d-W%02d", newYear, newWeek)

	-- Replace in line
	local newLine = line:gsub("@ping%([^%)]+%)", "@ping(" .. newWeekStr .. ")")
	fileLines[lineNum] = newLine
	local success = common.writeFileLines(filePath, fileLines)

	if success then
		local dir = weeks > 0 and "+" or ""
		print("Ping " .. dir .. weeks .. "w → " .. newWeekStr)
	end

	return success
end

---Set a @ping() week tag to a specific value
---@param filePath string Path to the peeps file
---@param lineNum number Line number of the heading
---@param newWeekStr string New week string like "2026-W12"
---@return boolean Success
pingparser.setPingWeek = function(filePath, lineNum, newWeekStr)
	-- Validate format
	if not newWeekStr:match("^%d%d%d%d%-W%d%d$") then
		print("Invalid week format. Use YYYY-Wnn (e.g. 2026-W12)")
		return false
	end

	local fileLines = common.readFileLines(filePath)
	if not fileLines or lineNum > #fileLines then
		return false
	end

	local line = fileLines[lineNum]
	if not pingparser.extractPing(line) then
		return false
	end

	local newLine = line:gsub("@ping%([^%)]+%)", "@ping(" .. newWeekStr .. ")")
	fileLines[lineNum] = newLine
	local success = common.writeFileLines(filePath, fileLines)

	if success then
		print("Ping → " .. newWeekStr)
	end

	return success
end

---Add a log entry to a peeps file's ## Log section
---Prepends entry after the ## Log heading (newest first)
---@param filePath string Path to the peeps file
---@param text string Log text to add
---@return boolean Success
pingparser.addPeepsLog = function(filePath, text)
	if not text or text == "" then
		return false
	end

	local fileLines = common.readFileLines(filePath)
	if not fileLines then
		return false
	end

	local dateStr = os.date("%Y-%m-%d")
	local logEntry = "- " .. dateStr .. ": " .. text

	-- Find ## Log section
	local logLineNum = nil
	for i, line in ipairs(fileLines) do
		if line:match("^## Log") then
			logLineNum = i
			break
		end
	end

	if not logLineNum then
		-- No ## Log section found — append one
		table.insert(fileLines, "")
		table.insert(fileLines, "## Log")
		table.insert(fileLines, "")
		table.insert(fileLines, logEntry)
	else
		-- Insert after ## Log heading, skip any blank line immediately after
		local insertAt = logLineNum + 1
		if insertAt <= #fileLines and fileLines[insertAt]:match("^%s*$") then
			insertAt = insertAt + 1
		end
		table.insert(fileLines, insertAt, logEntry)
	end

	local success = common.writeFileLines(filePath, fileLines)
	if success then
		print("Logged: " .. text)
	end

	return success
end

return pingparser
