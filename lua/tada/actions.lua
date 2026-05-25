-- tada/actions.lua
-- Task actions: done, kill, reopen, add dates, etc.

local common = require("tada.common")
local parser = require("tada.parser")
local calendar = require("tada.calendar")
local tasklog = require("tada.tasklog")
local config = require("tada.config")

local actions = {}

local vim = vim

local wrapText = common.wrapText

---Mark a task as done
---@param filePath string Path to the file
---@param lineNum number Line number of the task
---@param refreshBuf number|nil Buffer to refresh after update
actions.doneTask = function(filePath, lineNum, refreshBuf)
	-- Save any pending changes in the refresh buffer
	if refreshBuf and vim.api.nvim_buf_is_valid(refreshBuf) then
		if vim.api.nvim_buf_get_option(refreshBuf, "modified") then
			vim.cmd("b " .. refreshBuf .. "| w")
		end
	end

	local fileLines = common.readFileLines(filePath)
	if not fileLines then
		print("Could not open file: " .. filePath)
		return
	end

	local line = fileLines[lineNum]
	if not parser.isTask(line) then
		print("Not a task line")
		return
	end

	local task = parser.parseTask(line, lineNum, filePath)
	if not task then
		print("Could not parse task")
		return
	end

	-- Toggle: if already done, reopen it
	if task.status == "done" then
		actions.reopenTask(filePath, lineNum, refreshBuf)
		return
	end

	if task.status == "killed" then
		print("Cannot complete a killed task - reopen it first")
		return
	end

	-- Check if this is a repeating task
	local isRepeating = (task.do_ and task.do_.repeater) or (task.due and task.due.repeater)

	-- Check for birthday/anniversary tags (recurring annual events)
	local bdayStr = parser.extractBday(line)
	local annStr = parser.extractAnn(line)

	local newLine = line

	-- Prompt for a note on completion
	local noteText = vim.fn.input("Done note: ")
	if noteText and noteText ~= "" then
		noteText = wrapText(noteText, 80)
	end

	if isRepeating then
		-- Handle repeating task: advance the date, don't mark done
		local timestamp = parser.generateTimestamp(true)

		-- Capture the original dates before advancing
		local originalDoDate = task.do_raw or nil
		local originalDueDate = task.due_raw or nil

		-- Advance @do() date if it has a repeater
		if task.do_ and task.do_.repeater then
			local nextDo = parser.getNextRepeat(task.do_)
			local newDoStr
			if nextDo.hasTime then
				newDoStr = parser.generateDateTimeTimestamp(
					nextDo.year,
					nextDo.month,
					nextDo.day,
					nextDo.hour,
					nextDo.min,
					nextDo.tz_offset
				)
			else
				newDoStr = parser.generateDateTimestamp(nextDo.year, nextDo.month, nextDo.day)
			end
			-- Preserve repeater and warning in the new date string
			if task.do_.repeater then
				newDoStr = newDoStr .. " " .. task.do_.repeater.original
			end
			if task.do_.warning then
				newDoStr = newDoStr .. " " .. task.do_.warning.original
			end
			newLine = parser.setReservedTag(newLine, "do", newDoStr)
		end

		-- Advance @due() date if it has a repeater
		if task.due and task.due.repeater then
			local nextDue = parser.getNextRepeat(task.due)
			local newDueStr = parser.generateDateTimestamp(nextDue.year, nextDue.month, nextDue.day)
			if task.due.repeater then
				newDueStr = newDueStr .. " " .. task.due.repeater.original
			end
			if task.due.warning then
				newDueStr = newDueStr .. " " .. task.due.warning.original
			end
			newLine = parser.setReservedTag(newLine, "due", newDueStr)
		end

		-- Auto-create taskId if missing (needed for logging)
		local taskId = task.taskId
		if not taskId then
			taskId = parser.generateTaskId()
			newLine = newLine .. " ^" .. taskId
		end

		-- Build org-mode style log message with original vs completion date
		local completedDate = os.date("%Y-%m-%d")
		local logMsg = "State: DONE"
		if originalDoDate then
			local origDate = originalDoDate:match("^[%d%-]+")
			logMsg = logMsg .. " | scheduled: " .. origDate
		end
		if originalDueDate then
			local origDate = originalDueDate:match("^[%d%-]+")
			logMsg = logMsg .. " | due: " .. origDate
		end
		if noteText and noteText ~= "" then
			logMsg = logMsg .. "\n" .. noteText
		end

		-- Write file first (includes new taskId if created)
		fileLines[lineNum] = newLine
		if not common.writeFileLines(filePath, fileLines) then
			print("Could not write file: " .. filePath)
			return
		end

		-- Log the iteration completion
		tasklog.addLogEntry(filePath, taskId, "done", timestamp, logMsg)

		-- Refresh buffer
		if refreshBuf and vim.api.nvim_buf_is_valid(refreshBuf) then
			vim.cmd("checktime " .. tostring(refreshBuf))
		end

		print("Repeating task completed, advanced to next occurrence")
		return
	elseif bdayStr or annStr then
		-- Handle birthday/anniversary: increment date, log task text, optional note, keep open
		-- Org-mode style: date advances to next occurrence, task stays open until killed
		local tagType = bdayStr and "bday" or "ann"
		local tagContent = bdayStr or annStr
		local info = parser.parseBdayAnn(tagContent)

		if not info then
			print("Could not parse " .. tagType .. " tag")
			return
		end

		local timestamp = parser.generateTimestamp(true)

		-- Capture task text before modifying the line (stripped of @tags, checkbox, taskId)
		local taskText = parser.extractTaskText(line)

		-- Calculate ordinal from original event year (e.g., "17th")
		-- The original year is in the text portion (e.g., "- 2009-02-22 @ann(2026-...)")
		-- The @ann year is the NEXT occurrence year, not the original event year
		local currentYear = tonumber(os.date("%Y"))
		local originalYear = parser.extractOriginalEventYear(line)
		local yearsCount
		if originalYear then
			yearsCount = currentYear - originalYear
		else
			-- Fallback: use the tag year (less accurate after date migration)
			yearsCount = currentYear - info.year
		end
		local ordinal = parser.getOrdinal(yearsCount)
		local eventLabel = bdayStr and "birthday" or "anniversary"

		-- Determine repeat amount (default +1y for annual events)
		local repeatCount = info.repeater and info.repeater.count or 1
		local repeatUnit = info.repeater and info.repeater.unit or "y"

		-- Calculate new date
		local newYear, newMonth, newDay = info.year, info.month, info.day
		if repeatUnit == "y" then
			newYear = newYear + repeatCount
		elseif repeatUnit == "m" then
			newMonth = newMonth + repeatCount
			while newMonth > 12 do
				newMonth = newMonth - 12
				newYear = newYear + 1
			end
		else
			-- For d/w/h units, use timestamp arithmetic
			local ts = os.time({ year = newYear, month = newMonth, day = newDay, hour = 12 })
			local seconds = repeatCount * (parser.intervalUnits[repeatUnit] or parser.oneDay)
			ts = ts + seconds
			local dt = os.date("*t", ts)
			newYear, newMonth, newDay = dt.year, dt.month, dt.day
		end

		-- Build new tag content: replace date, preserve rest (day-of-week, repeater, warning)
		local newDateStr = string.format("%04d-%02d-%02d", newYear, newMonth, newDay)
		local rest = tagContent:sub(11) -- everything after YYYY-MM-DD

		-- Update day-of-week abbreviation if present (e.g., "Sat" after date)
		local dayAbbrev = rest:match("^%s+(%a%a%a)%s")
		if dayAbbrev then
			local newTs = os.time({ year = newYear, month = newMonth, day = newDay, hour = 12 })
			local newDow = os.date("%a", newTs)
			rest = rest:gsub("^(%s+)%a%a%a", "%1" .. newDow, 1)
		end

		local newContent = newDateStr .. rest
		newLine = parser.setReservedTag(newLine, tagType, newContent)

		-- Auto-create taskId if missing
		local taskId = task.taskId
		if not taskId then
			taskId = parser.generateTaskId()
			newLine = newLine .. " ^" .. taskId
		end

		-- Write file with updated date (and new taskId if created)
		fileLines[lineNum] = newLine
		if not common.writeFileLines(filePath, fileLines) then
			print("Could not write file: " .. filePath)
			return
		end

		-- Build log message: task text with ordinal context
		local logMsg = "State: DONE | " .. taskText .. " | " .. ordinal .. " " .. eventLabel
		if noteText and noteText ~= "" then
			logMsg = logMsg .. "\n" .. noteText
		end

		-- Log the acknowledgment
		tasklog.addLogEntry(filePath, taskId, "done", timestamp, logMsg)

		-- Refresh buffer BEFORE optional note prompt so user sees changes
		if refreshBuf and vim.api.nvim_buf_is_valid(refreshBuf) then
			vim.cmd("checktime " .. tostring(refreshBuf))
		end

		-- Show confirmation
		local confirmMsg = ordinal .. " " .. eventLabel .. " acknowledged (next: " .. newDateStr .. ")"
		vim.schedule(function()
			vim.notify(confirmMsg, vim.log.levels.INFO)
		end)

		return
	else
		-- Non-repeating task: mark as done
		newLine = parser.setTaskState(newLine, "done")

		-- Add @done() timestamp
		local timestamp = parser.generateTimestamp(false)
		newLine = parser.setReservedTag(newLine, "done", timestamp)

		-- Log the completion with optional note
		if task.taskId then
			local logMsg = nil
			if noteText and noteText ~= "" then
				logMsg = noteText
			end
			tasklog.addLogEntry(filePath, task.taskId, "done", timestamp, logMsg)
		end

		print("Task done")
	end

	fileLines[lineNum] = newLine

	if not common.writeFileLines(filePath, fileLines) then
		print("Could not write file: " .. filePath)
		return
	end

	-- Refresh buffer
	if refreshBuf and vim.api.nvim_buf_is_valid(refreshBuf) then
		vim.cmd("checktime " .. tostring(refreshBuf))
	end
end

-- Legacy alias
actions.completeTask = actions.doneTask

---Mark a task as killed
---@param filePath string Path to the file
---@param lineNum number Line number of the task
---@param refreshBuf number|nil Buffer to refresh after update
actions.killTask = function(filePath, lineNum, refreshBuf)
	-- Save any pending changes
	if refreshBuf and vim.api.nvim_buf_is_valid(refreshBuf) then
		if vim.api.nvim_buf_get_option(refreshBuf, "modified") then
			vim.cmd("b " .. refreshBuf .. "| w")
		end
	end

	local fileLines = common.readFileLines(filePath)
	if not fileLines then
		print("Could not open file: " .. filePath)
		return
	end

	local line = fileLines[lineNum]
	if not parser.isTask(line) then
		print("Not a task line")
		return
	end

	local task = parser.parseTask(line, lineNum, filePath)
	if not task then
		print("Could not parse task")
		return
	end

	-- Toggle: if already killed, reopen it
	if task.status == "killed" then
		actions.reopenTask(filePath, lineNum, refreshBuf)
		return
	end

	if task.status == "done" then
		print("Cannot kill a completed task - reopen it first")
		return
	end

	-- Check if this is a repeating task
	local isRepeating = (task.do_ and task.do_.repeater) or (task.due and task.due.repeater)

	local newLine = line
	local timestamp = parser.generateTimestamp(false)

	if isRepeating then
		-- Handle repeating task: skip this iteration, advance to next
		-- Capture the original dates before advancing
		local originalDoDate = task.do_raw or nil
		local originalDueDate = task.due_raw or nil

		-- Advance @do() date if it has a repeater
		if task.do_ and task.do_.repeater then
			local nextDo = parser.getNextRepeat(task.do_)
			local newDoStr
			if nextDo.hasTime then
				newDoStr = parser.generateDateTimeTimestamp(
					nextDo.year,
					nextDo.month,
					nextDo.day,
					nextDo.hour,
					nextDo.min,
					nextDo.tz_offset
				)
			else
				newDoStr = parser.generateDateTimestamp(nextDo.year, nextDo.month, nextDo.day)
			end
			if task.do_.repeater then
				newDoStr = newDoStr .. " " .. task.do_.repeater.original
			end
			if task.do_.warning then
				newDoStr = newDoStr .. " " .. task.do_.warning.original
			end
			newLine = parser.setReservedTag(newLine, "do", newDoStr)
		end

		-- Advance @due() date if it has a repeater
		if task.due and task.due.repeater then
			local nextDue = parser.getNextRepeat(task.due)
			local newDueStr = parser.generateDateTimestamp(nextDue.year, nextDue.month, nextDue.day)
			if task.due.repeater then
				newDueStr = newDueStr .. " " .. task.due.repeater.original
			end
			if task.due.warning then
				newDueStr = newDueStr .. " " .. task.due.warning.original
			end
			newLine = parser.setReservedTag(newLine, "due", newDueStr)
		end

		-- Auto-create taskId if missing
		local taskId = task.taskId
		if not taskId then
			taskId = parser.generateTaskId()
			newLine = newLine .. " ^" .. taskId
		end

		-- Build org-mode style log message with original vs skip date
		local logMsg = "State: SKIPPED"
		if originalDoDate then
			local origDate = originalDoDate:match("^[%d%-]+")
			logMsg = logMsg .. " | scheduled: " .. origDate
		end
		if originalDueDate then
			local origDate = originalDueDate:match("^[%d%-]+")
			logMsg = logMsg .. " | due: " .. origDate
		end

		fileLines[lineNum] = newLine

		if not common.writeFileLines(filePath, fileLines) then
			print("Could not write file: " .. filePath)
			return
		end

		-- Log the skipped iteration
		tasklog.addLogEntry(filePath, taskId, "skipped", timestamp, logMsg)

		-- Refresh buffer
		if refreshBuf and vim.api.nvim_buf_is_valid(refreshBuf) then
			vim.cmd("checktime " .. tostring(refreshBuf))
		end

		print("Repeating task skipped, advanced to next occurrence")
		return
	end

	-- Non-repeating task: kill permanently
	newLine = parser.setTaskState(line, "killed")
	newLine = parser.setReservedTag(newLine, "kill", timestamp)

	fileLines[lineNum] = newLine

	if not common.writeFileLines(filePath, fileLines) then
		print("Could not write file: " .. filePath)
		return
	end

	-- Add to task log if task has an ID
	if task.taskId then
		tasklog.addLogEntry(filePath, task.taskId, "killed", timestamp)
	end

	-- Refresh buffer
	if refreshBuf and vim.api.nvim_buf_is_valid(refreshBuf) then
		vim.cmd("checktime " .. tostring(refreshBuf))
	end

	print("Task killed")
end

-- Legacy alias
actions.cancelTask = actions.killTask

---Reopen a done or killed task
---@param filePath string Path to the file
---@param lineNum number Line number of the task
---@param refreshBuf number|nil Buffer to refresh after update
actions.reopenTask = function(filePath, lineNum, refreshBuf)
	-- Save any pending changes
	if refreshBuf and vim.api.nvim_buf_is_valid(refreshBuf) then
		if vim.api.nvim_buf_get_option(refreshBuf, "modified") then
			vim.cmd("b " .. refreshBuf .. "| w")
		end
	end

	local fileLines = common.readFileLines(filePath)
	if not fileLines then
		print("Could not open file: " .. filePath)
		return
	end

	local line = fileLines[lineNum]
	if not parser.isTask(line) then
		print("Not a task line")
		return
	end

	local task = parser.parseTask(line, lineNum, filePath)
	if not task then
		print("Could not parse task")
		return
	end

	if task.status == "open" then
		print("Task is already open")
		return
	end

	-- Update the line
	local newLine = parser.setTaskState(line, "open")

	-- Remove @done() and @kill() tags
	newLine = parser.removeReservedTag(newLine, "done")
	newLine = parser.removeReservedTag(newLine, "kill")

	-- Legacy: also remove old syntax
	newLine = newLine:gsub("%s*#done%([^%)]*%)", "")
	newLine = newLine:gsub("%s*#cancelled%([^%)]*%)", "")
	newLine = newLine:gsub("%s*#dead%([^%)]*%)", "")

	-- Clean up extra whitespace
	newLine = newLine:gsub("%s+", " ")
	newLine = newLine:gsub("%s+$", "")

	fileLines[lineNum] = newLine

	if not common.writeFileLines(filePath, fileLines) then
		print("Could not write file: " .. filePath)
		return
	end

	-- Add to task log if task has an ID
	if task.taskId then
		local timestamp = parser.generateTimestamp(false)
		tasklog.addLogEntry(filePath, task.taskId, "reopened", timestamp)
	end

	-- Refresh buffer
	if refreshBuf and vim.api.nvim_buf_is_valid(refreshBuf) then
		vim.cmd("checktime " .. tostring(refreshBuf))
	end

	print("Task reopened")
end

---Add @do() date to the current task
actions.addDoDate = function()
	local currentBuf = vim.api.nvim_get_current_buf()
	local filePath = vim.api.nvim_buf_get_name(currentBuf)
	local lineNum = vim.api.nvim_win_get_cursor(0)[1]
	local line = vim.fn.getline(lineNum)

	if not parser.isTask(line) then
		print("Not a task line")
		return
	end

	calendar.openForDo(function(timestamp)
		local fileLines = common.readFileLines(filePath)
		if not fileLines then
			print("Could not open file")
			return
		end

		local currentLine = fileLines[lineNum]
		local newLine = parser.setReservedTag(currentLine, "do", timestamp)

		-- Clean up extra whitespace
		newLine = newLine:gsub("%s+", " ")
		newLine = newLine:gsub("%s+$", "")

		fileLines[lineNum] = newLine

		if common.writeFileLines(filePath, fileLines) then
			-- Add to task log if task has an ID
			local taskId = parser.extractTaskId(newLine)
			if taskId then
				tasklog.addLogEntry(filePath, taskId, "do", timestamp, "Scheduled")
			end

			vim.cmd("checktime " .. currentBuf)
			print("Added scheduled date: " .. timestamp)
		end
	end)
end

---Add @due() date to the current task
actions.addDueDate = function()
	local currentBuf = vim.api.nvim_get_current_buf()
	local filePath = vim.api.nvim_buf_get_name(currentBuf)
	local lineNum = vim.api.nvim_win_get_cursor(0)[1]
	local line = vim.fn.getline(lineNum)

	if not parser.isTask(line) then
		print("Not a task line")
		return
	end

	calendar.openForDue(function(timestamp)
		local fileLines = common.readFileLines(filePath)
		if not fileLines then
			print("Could not open file")
			return
		end

		local currentLine = fileLines[lineNum]
		local newLine = parser.setReservedTag(currentLine, "due", timestamp)

		-- Clean up
		newLine = newLine:gsub("%s+", " ")
		newLine = newLine:gsub("%s+$", "")

		fileLines[lineNum] = newLine

		if common.writeFileLines(filePath, fileLines) then
			-- Add to task log if task has an ID
			local taskId = parser.extractTaskId(newLine)
			if taskId then
				tasklog.addLogEntry(filePath, taskId, "due", timestamp, "Deadline set")
			end

			vim.cmd("checktime " .. currentBuf)
			print("Added due date: " .. timestamp)
		end
	end)
end

---Create a new task at cursor
---@param text string|nil Optional task text
actions.createTask = function(text)
	local currentBuf = vim.api.nvim_get_current_buf()
	local lineNum = vim.api.nvim_win_get_cursor(0)[1]

	if not text then
		text = vim.fn.input("Task: ")
		if text == "" then
			return
		end
	end

	-- Create task line using parser helper
	local taskLine = parser.createTaskLine(text)

	-- Insert at cursor position
	vim.api.nvim_buf_set_lines(currentBuf, lineNum, lineNum, false, { taskLine })
	vim.api.nvim_win_set_cursor(0, { lineNum + 1, 0 })

	print("Task created")
end

---Toggle task completion at cursor
actions.toggleTask = function()
	local currentBuf = vim.api.nvim_get_current_buf()
	local filePath = vim.api.nvim_buf_get_name(currentBuf)
	local lineNum = vim.api.nvim_win_get_cursor(0)[1]

	-- Save buffer if modified
	if vim.api.nvim_buf_get_option(currentBuf, "modified") then
		vim.cmd("w")
	end

	local fileLines = common.readFileLines(filePath)
	if not fileLines then
		return
	end

	local line = fileLines[lineNum]
	if not parser.isTask(line) then
		return
	end

	local task = parser.parseTask(line, lineNum, filePath)
	if not task then
		return
	end

	if task.status == "open" then
		actions.doneTask(filePath, lineNum, currentBuf)
	elseif task.status == "done" or task.status == "killed" then
		actions.reopenTask(filePath, lineNum, currentBuf)
	end
end

---Perform action on task at cursor
---@param action string "done", "kill", "reopen", or "toggle"
actions.taskAction = function(action)
	local currentBuf = vim.api.nvim_get_current_buf()
	local filePath = vim.api.nvim_buf_get_name(currentBuf)
	local lineNum = vim.api.nvim_win_get_cursor(0)[1]

	if action == "done" or action == "check" then
		actions.doneTask(filePath, lineNum, currentBuf)
	elseif action == "kill" or action == "cancel" then
		actions.killTask(filePath, lineNum, currentBuf)
	elseif action == "reopen" then
		actions.reopenTask(filePath, lineNum, currentBuf)
	elseif action == "toggle" then
		actions.toggleTask()
	end
end

---Add a log entry to a task
---@param filePath string|nil Path to the file (nil = current buffer)
---@param lineNum number|nil Line number of the task (nil = cursor line)
---@param refreshBuf number|nil Buffer to refresh after update
actions.addLog = function(filePath, lineNum, refreshBuf)
	local currentBuf = vim.api.nvim_get_current_buf()
	filePath = filePath or vim.api.nvim_buf_get_name(currentBuf)
	lineNum = lineNum or vim.api.nvim_win_get_cursor(0)[1]

	-- Save any pending changes
	if refreshBuf and vim.api.nvim_buf_is_valid(refreshBuf) then
		if vim.api.nvim_buf_get_option(refreshBuf, "modified") then
			vim.cmd("b " .. refreshBuf .. "| w")
		end
	end

	local fileLines = common.readFileLines(filePath)
	if not fileLines then
		print("Could not open file: " .. filePath)
		return
	end

	local line = fileLines[lineNum]
	if not parser.isTask(line) then
		print("Not a task line")
		return
	end

	local task = parser.parseTask(line, lineNum, filePath)
	if not task then
		print("Could not parse task")
		return
	end

	local taskId = task.taskId

	-- Auto-create task ID if missing
	if not taskId then
		taskId = parser.generateTaskId()
		-- Add the ID to the task line
		local newLine = line .. " ^" .. taskId
		fileLines[lineNum] = newLine
		if not common.writeFileLines(filePath, fileLines) then
			print("Failed to add task ID")
			return
		end
		-- Re-read file after modification
		fileLines = common.readFileLines(filePath)
		if not fileLines then
			print("Could not re-read file")
			return
		end
	end

	-- Prompt for log entry
	local logEntry = vim.fn.input("Log: ")
	if logEntry == "" then
		return
	end
	logEntry = wrapText(logEntry, 80)

	-- Add log entry
	if tasklog.addLog(filePath, taskId, logEntry) then
		print("Log added")
		-- Refresh buffer
		if refreshBuf and vim.api.nvim_buf_is_valid(refreshBuf) then
			vim.cmd("checktime " .. tostring(refreshBuf))
		else
			vim.cmd("checktime " .. tostring(currentBuf))
		end
		-- Refresh the logs pane if it's open for this task
		tasklog.refreshLogsPane(filePath, taskId)
	else
		print("Failed to add log")
	end
end

-- ============================================
-- Date Shifting (Org-mode style S-Arrow)
-- ============================================

---Find date tag at or near cursor position
---@param line string The line content
---@param col number Cursor column (1-indexed)
---@return string|nil tagType ("do" or "due"), number|nil startCol, number|nil endCol, string|nil dateStr
local function findDateTagAtCursor(line, col)
	local patterns = {
		{ pattern = "@do%(([^%)]+)%)", tag = "do" },
		{ pattern = "@due%(([^%)]+)%)", tag = "due" },
	}

	local closest = nil
	local closestDist = math.huge

	for _, p in ipairs(patterns) do
		local searchStart = 1
		while true do
			local matchStart, matchEnd, dateStr = line:find(p.pattern, searchStart)
			if not matchStart then
				break
			end

			-- Check if cursor is within this match
			if col >= matchStart and col <= matchEnd then
				return p.tag, matchStart, matchEnd, dateStr
			end

			-- Track closest match
			local dist = math.min(math.abs(col - matchStart), math.abs(col - matchEnd))
			if dist < closestDist then
				closestDist = dist
				closest = { tag = p.tag, startCol = matchStart, endCol = matchEnd, dateStr = dateStr }
			end

			searchStart = matchEnd + 1
		end
	end

	-- Return closest if within reasonable distance
	if closest and closestDist < 50 then
		return closest.tag, closest.startCol, closest.endCol, closest.dateStr
	end

	return nil
end

---Parse a date string into components
---@param dateStr string Date string like "2026-01-28" or "2026-01-28 10:00"
---@return table|nil Parsed date { year, month, day, hour, min, hasTime, suffix }
local function parseDateComponents(dateStr)
	local year, month, day = dateStr:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)")
	if not year then
		return nil
	end

	local result = {
		year = tonumber(year),
		month = tonumber(month),
		day = tonumber(day),
		hasTime = false,
		suffix = "",
	}

	-- Check for time component (HH:MM)
	local timeStart, timeEnd, hour, min = dateStr:find("(%d%d):(%d%d)", 11)
	if hour then
		result.hour = tonumber(hour)
		result.min = tonumber(min)
		result.hasTime = true
		-- Everything after the time is suffix (timezone, repeater, warning)
		result.suffix = dateStr:sub(timeEnd + 1) or ""
	else
		-- Everything after the date is suffix
		result.suffix = dateStr:sub(11) or ""
	end

	return result
end

---Format date components back to string
---@param dateInfo table Parsed date info
---@return string Formatted date string
local function formatDateComponents(dateInfo)
	local result = string.format("%04d-%02d-%02d", dateInfo.year, dateInfo.month, dateInfo.day)
	if dateInfo.hasTime then
		result = result .. string.format(" %02d:%02d", dateInfo.hour, dateInfo.min)
	end
	if dateInfo.suffix and dateInfo.suffix ~= "" then
		result = result .. dateInfo.suffix
	end
	return result
end

---Shift a date by a number of days
---@param dateInfo table Parsed date info
---@param days number Number of days to shift (can be negative)
---@return table New date info
local function shiftDateByDays(dateInfo, days)
	local timestamp = os.time({
		year = dateInfo.year,
		month = dateInfo.month,
		day = dateInfo.day,
		hour = 12, -- Use noon to avoid DST issues
		min = 0,
	})

	local newTimestamp = timestamp + (days * 24 * 60 * 60)
	local newDate = os.date("*t", newTimestamp)

	return {
		year = newDate.year,
		month = newDate.month,
		day = newDate.day,
		hour = dateInfo.hour,
		min = dateInfo.min,
		hasTime = dateInfo.hasTime,
		suffix = dateInfo.suffix,
	}
end

---Shift date at cursor by specified days (for use in markdown buffers)
---@param days number Days to shift (positive = forward, negative = backward)
---@return boolean success Whether a date was found and shifted
actions.shiftDateAtCursor = function(days)
	local line = vim.fn.getline(".")
	local col = vim.fn.col(".")

	local tagType, startCol, endCol, dateStr = findDateTagAtCursor(line, col)
	if not tagType then
		return false
	end

	local dateInfo = parseDateComponents(dateStr)
	if not dateInfo then
		print("Could not parse date: " .. dateStr)
		return false
	end

	local newDateInfo = shiftDateByDays(dateInfo, days)
	local newDateStr = formatDateComponents(newDateInfo)

	-- Rebuild the tag
	local newTag = "@" .. tagType .. "(" .. newDateStr .. ")"

	-- Replace in line
	local newLine = line:sub(1, startCol - 1) .. newTag .. line:sub(endCol + 1)
	vim.fn.setline(".", newLine)

	-- Show feedback
	local direction = days > 0 and "→" or "←"
	local absdays = math.abs(days)
	local unit = absdays == 1 and "day" or (absdays == 7 and "week" or "days")
	if absdays == 7 then
		absdays = 1
	end
	print(string.format("@%s %s %d %s: %s", tagType, direction, absdays, unit, newDateStr:match("^[%d%-]+")))

	return true
end

---Shift date for a task from the agenda view
---@param filePath string Path to the file
---@param lineNum number Line number of the task in the file
---@param days number Days to shift
---@return boolean success
actions.shiftDateInFile = function(filePath, lineNum, days)
	local fileLines = common.readFileLines(filePath)
	if not fileLines then
		print("Could not open file: " .. filePath)
		return false
	end

	local line = fileLines[lineNum]
	if not line then
		return false
	end

	-- Find @do or @due (prefer @do if both exist)
	local tagType, startCol, endCol, dateStr = nil, nil, nil, nil

	-- Try @do first
	local doStart, doEnd, doDate = line:find("@do%(([^%)]+)%)")
	if doStart then
		tagType, startCol, endCol, dateStr = "do", doStart, doEnd, doDate
	else
		-- Try @due
		local dueStart, dueEnd, dueDate = line:find("@due%(([^%)]+)%)")
		if dueStart then
			tagType, startCol, endCol, dateStr = "due", dueStart, dueEnd, dueDate
		end
	end

	if not tagType then
		print("No @do or @due date found on this task")
		return false
	end

	local dateInfo = parseDateComponents(dateStr)
	if not dateInfo then
		print("Could not parse date: " .. dateStr)
		return false
	end

	local newDateInfo = shiftDateByDays(dateInfo, days)
	local newDateStr = formatDateComponents(newDateInfo)

	-- Rebuild the tag
	local newTag = "@" .. tagType .. "(" .. newDateStr .. ")"

	-- Replace in line
	local newLine = line:sub(1, startCol - 1) .. newTag .. line:sub(endCol + 1)
	fileLines[lineNum] = newLine

	if not common.writeFileLines(filePath, fileLines) then
		print("Could not write file")
		return false
	end

	-- Show feedback
	local direction = days > 0 and "→" or "←"
	print(string.format("@%s %s %s", tagType, direction, newDateStr:match("^[%d%-]+")))

	return true
end

return actions
