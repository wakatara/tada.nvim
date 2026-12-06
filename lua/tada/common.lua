-- tada/common.lua
-- Common utilities for tada.nvim

local config = require("tada.config")
local parser = require("tada.parser")

local common = {}

local vim = vim

-- Constants
common.oneDay = 24 * 60 * 60 -- seconds in a day

---Check if a path is a directory
---@param path string
---@return boolean
local function isDirectory(path)
	local stat = vim.loop.fs_stat(path)
	return stat and stat.type == "directory"
end

---List all markdown files from configured agenda paths
---@param filesPath table List of file/directory paths
---@return table List of file paths
common.listFiles = function(filesPath)
	local files = {}
	for _, filePath in ipairs(filesPath) do
		filePath = vim.fn.expand(filePath)

		if isDirectory(filePath) then
			-- List form: no shell, so paths containing spaces are safe. The old
			-- string form ("rg ... " .. filePath) split the iCloud vault path at
			-- "Library/Mobile Documents" and rg's error text was then handed to
			-- readfile(), which is what broke TadaAgenda entirely.
			local rgCmd = {
				"rg",
				"--files",
				"--glob",
				"!.*",
				"--glob",
				"*.md",
				"--glob",
				"*.mdx",
			}
			-- Template dirs hold placeholder task lines; never scan them.
			for _, dir in ipairs(config.config.excludeDirs or {}) do
				table.insert(rgCmd, "--glob")
				table.insert(rgCmd, "!**/" .. dir .. "/**")
			end
			table.insert(rgCmd, filePath)
			local fileList = vim.fn.systemlist(rgCmd)
			if vim.v.shell_error ~= 0 then
				vim.notify(
					("tada: rg failed for %s\n%s"):format(filePath, table.concat(fileList, "\n")),
					vim.log.levels.ERROR
				)
			else
				for _, oneFile in ipairs(fileList) do
					table.insert(files, oneFile)
				end
			end
		else
			if vim.fn.filereadable(filePath) == 1 then
				table.insert(files, filePath)
			end
		end
	end

	-- rg --files walks in parallel, so its order changes run to run; sort so
	-- every scan (and every agenda built from it) sees files in one order.
	table.sort(files)
	return files
end

---Is this file inside the task log folder? Calendar entries are never read
---from logs: a log note that mentions "@meet(...)" is history, not a booking.
local function inTaskLogsDir(filePath)
	local dir = config.config.taskLogsDir
	if not dir or dir == "" then
		return false
	end
	dir = vim.fn.expand(dir):gsub("/+$", "") .. "/"
	return filePath:sub(1, #dir) == dir
end

---Get all tasks from configured agenda files
---@param filterOpts table|nil Optional filter options. `withEntries = true`
---  also collects plain-bullet calendar entries (@meet/@rdv/@event) in the
---  same pass and returns them as a second value. Entries are never mixed
---  into the task list, so dashboards and task counts stay tasks-only.
---@return table tasks List of parsed tasks
---@return table|nil entries Calendar entries, when requested
common.getAllTasks = function(filterOpts)
	filterOpts = filterOpts or {}
	local tasks = {}
	local entries = filterOpts.withEntries and {} or nil

	for _, agendaFilePath in ipairs(common.listFiles(config.config.agendaFiles)) do
		local file_content = vim.fn.readfile(agendaFilePath)
		local scanEntries = entries and not inTaskLogsDir(agendaFilePath)
		local inFence = false
		if file_content then
			for lineNum, line in ipairs(file_content) do
				if scanEntries then
					-- Fenced code holds examples, not bookings.
					if line:match("^%s*```") or line:match("^%s*~~~") then
						inFence = not inFence
					elseif not inFence and parser.isCalendarEntry(line) then
						local entry = parser.parseCalendarEntry(line, lineNum, agendaFilePath)
						if entry then
							table.insert(entries, entry)
						end
					end
				end
				if parser.isTask(line) then
					local task = parser.parseTask(line, lineNum, agendaFilePath)
					if task and task.hasPlaceholderDate and config.config.ignorePlaceholderDates then
						task = nil
					end
					if task then
						-- Apply filters
						local include = true

						-- Status filter
						if filterOpts.status and #filterOpts.status > 0 then
							local statusMatch = false
							for _, s in ipairs(filterOpts.status) do
								if task.status == s then
									statusMatch = true
									break
								end
							end
							include = include and statusMatch
						end

						-- Tag filter (AND logic - must have all tags)
						if filterOpts.tags and #filterOpts.tags > 0 then
							for _, requiredTag in ipairs(filterOpts.tags) do
								local hasTag = false
								for _, taskTag in ipairs(task.tags) do
									if taskTag == requiredTag then
										hasTag = true
										break
									end
								end
								if not hasTag then
									include = false
									break
								end
							end
						end

						-- Tag filter (OR logic)
						if filterOpts.tagsOr and #filterOpts.tagsOr > 0 then
							local hasAnyTag = false
							for _, orTag in ipairs(filterOpts.tagsOr) do
								for _, taskTag in ipairs(task.tags) do
									if taskTag == orTag then
										hasAnyTag = true
										break
									end
								end
								if hasAnyTag then
									break
								end
							end
							include = include and hasAnyTag
						end

						-- Exclude done/killed unless explicitly included
						if filterOpts.excludeDone ~= false then
							if task.status == "done" or task.status == "killed" then
								include = false
							end
						end

						if include then
							table.insert(tasks, task)
						end
					end
				end
			end
		end
	end

	return tasks, entries
end

---Get tasks scheduled for a specific date
---@param dateStr string Date in YYYY-MM-DD format
---@return table List of tasks
common.getTasksForDate = function(dateStr)
	local tasks = {}
	local allTasks = common.getAllTasks({ excludeDone = false })

	local year, month, day = dateStr:match("(%d%d%d%d)-(%d%d)-(%d%d)")
	local targetUnix = os.time({ year = tonumber(year), month = tonumber(month), day = tonumber(day) })
	local targetDayStart = targetUnix
	local targetDayEnd = targetUnix + common.oneDay

	for _, task in ipairs(allTasks) do
		local includeTask = false
		local taskType = nil

		-- Check #do date
		if task.do_ then
			local doUnix = task.do_.unixTime
			if doUnix >= targetDayStart and doUnix < targetDayEnd then
				includeTask = true
				taskType = "scheduled"
			end
		end

		-- Check #due date
		if task.due then
			local dueUnix = task.due.unixTime
			if dueUnix >= targetDayStart and dueUnix < targetDayEnd then
				includeTask = true
				taskType = taskType == "scheduled" and "both" or "deadline"
			end
		end

		-- Check #done date
		if task.done then
			local doneUnix = task.done.unixTime
			if doneUnix >= targetDayStart and doneUnix < targetDayEnd then
				includeTask = true
				taskType = "completed"
			end
		end

		if includeTask then
			task.agendaType = taskType
			table.insert(tasks, task)
		end
	end

	return tasks
end

---Calculate remaining days from a date string
---@param fromDateStr string From date (YYYY-MM-DD)
---@param toDateStr string To date (YYYY-MM-DD)
---@return number Days remaining (negative if past)
common.daysBetween = function(fromDateStr, toDateStr)
	local fYear, fMonth, fDay = fromDateStr:match("(%d%d%d%d)-(%d%d)-(%d%d)")
	local fUnix = os.time({ year = tonumber(fYear), month = tonumber(fMonth), day = tonumber(fDay) })

	local tYear, tMonth, tDay = toDateStr:match("(%d%d%d%d)-(%d%d)-(%d%d)")
	local tUnix = os.time({ year = tonumber(tYear), month = tonumber(tMonth), day = tonumber(tDay) })

	-- Round, don't floor: both anchors are midnight calendar dates so the span
	-- is a whole number of days, but a DST transition in between leaves it an
	-- hour short (or long), which math.floor would miscount as one day fewer.
	return math.floor((tUnix - fUnix) / common.oneDay + 0.5)
end

---Format remaining days as human-readable string
---@param days number Days remaining
---@return string Formatted string
common.formatRemainingDays = function(days)
	if days == 0 then
		return "today"
	elseif days == 1 then
		return "tomorrow"
	elseif days == -1 then
		return "yesterday"
	elseif days < 0 then
		return math.abs(days) .. "d ago"
	else
		return days .. "d left"
	end
end

---Get weekday name from a date
---@param year number
---@param month number
---@param day number
---@return string Weekday name
common.getWeekdayName = function(year, month, day)
	local unixTime = os.time({ year = year, month = month, day = day })
	return os.date("%A", unixTime)
end

---Get short weekday name from a date
---@param year number
---@param month number
---@param day number
---@return string Short weekday name
common.getShortWeekdayName = function(year, month, day)
	local unixTime = os.time({ year = year, month = month, day = day })
	return os.date("%a", unixTime)
end

---Check if a task is overdue
---@param task table Parsed task
---@return boolean
common.isOverdue = function(task)
	if task.status == "done" or task.status == "killed" then
		return false
	end

	local now = os.time()

	if task.due then
		return task.due.unixTime < now
	end

	return false
end

---Update a task line in a file
---@param filePath string Path to the file
---@param lineNum number Line number to update
---@param newLine string New line content
---@return boolean Success
common.updateTaskLine = function(filePath, lineNum, newLine)
	local readFile = io.open(filePath, "r")
	if not readFile then
		return false
	end

	local fileLines = {}
	for line in readFile:lines() do
		table.insert(fileLines, line)
	end
	readFile:close()

	if lineNum > #fileLines then
		return false
	end

	fileLines[lineNum] = newLine

	-- atomic replace (see writeFileLines): a truncate-in-place here would
	-- generate iCloud conflict copies exactly the same way
	if not common.writeFileLines(filePath, fileLines) then
		return false
	end

	return true
end

---Read file lines into a table
---@param filePath string
---@return table|nil
common.readFileLines = function(filePath)
	local readFile = io.open(filePath, "r")
	if not readFile then
		return nil
	end

	local fileLines = {}
	for line in readFile:lines() do
		table.insert(fileLines, line)
	end
	readFile:close()

	return fileLines
end

---Write lines to a file
---@param filePath string
---@param lines table
---@return boolean
---Write lines to a file by ATOMIC REPLACE.
---
---Do NOT go back to io.open(path, "w"). That truncates the file to zero and
---refills it. Inside an iCloud Drive folder (this vault lives in
---~/Library/Mobile Documents/...) iCloud sees the file emptied and then grown
---again, treats it as a conflicting edit, and drops a "name 2.md" / "name 3.md"
---copy next to it. Every task done / killed / date-shifted was spawning one,
---and they then show up as duplicate agenda rows.
---
---Writing a sibling temp file and renaming over the original is a single atomic
---replacement, which iCloud reconciles cleanly. The temp is a dotfile so that
---neither Obsidian nor tada's own `rg --files --glob '!.*'` scan picks it up
---mid-write.
---@param filePath string
---@param lines string[]
---@return boolean success
common.writeFileLines = function(filePath, lines)
	local dir = filePath:match("^(.*)/[^/]*$") or "."
	local base = filePath:match("([^/]*)$")
	local tmp = dir .. "/." .. base .. ".tada-tmp"

	local writeFile = io.open(tmp, "w")
	if not writeFile then
		return false
	end
	local ok = pcall(function()
		writeFile:write(table.concat(lines, "\n") .. "\n")
	end)
	writeFile:close()
	if not ok then
		os.remove(tmp)
		return false
	end

	-- keep the original's permissions rather than the temp file's
	local perm = vim.fn.getfperm(filePath)

	local renamed, err = os.rename(tmp, filePath)
	if not renamed then
		os.remove(tmp)
		vim.notify(("tada: could not replace %s (%s)"):format(filePath, tostring(err)), vim.log.levels.ERROR)
		return false
	end
	if perm and perm ~= "" then
		pcall(vim.fn.setfperm, filePath, perm)
	end
	return true
end

---Wrap text at a given width, preserving words
---@param text string The text to wrap
---@param width number Maximum line width (default 80)
---@return string The wrapped text with newlines
common.wrapText = function(text, width)
	width = width or 80
	if #text <= width then
		return text
	end
	local lines = {}
	local remaining = text
	while #remaining > width do
		local breakAt = remaining:sub(1, width + 1):match(".*()%s")
		if not breakAt or breakAt <= 1 then
			breakAt = width
			table.insert(lines, remaining:sub(1, breakAt))
			remaining = remaining:sub(breakAt + 1)
		else
			table.insert(lines, remaining:sub(1, breakAt - 1))
			remaining = remaining:sub(breakAt + 1)
		end
	end
	if #remaining > 0 then
		table.insert(lines, remaining)
	end
	return table.concat(lines, "\n")
end

return common
