-- tada/tasklog.lua
-- Task log (event history) support using markdown reference/footnote syntax
--
-- Format:
-- [taskid]:
-- :YYYY-MM-DD:
-- #do(2026-01-05 10:00+08)
-- Note about the event
--
-- :YYYY-MM-DD:
-- #done(2025-01-04)
-- Completed after review

local parser = require("tada.parser")
local common = require("tada.common")

local tasklog = {}

local vim = vim

-- Divider for logs section (markdown extension/directive syntax)
local LOGS_DIVIDER_LINE = "---"
local LOGS_SECTION_START = "::: Tada Logs"

-- Max line width for wrapping
local MAX_LINE_WIDTH = 80

---Find the Tada Logs section, returns the line number after the section header
---@param fileLines table Array of file lines
---@return number|nil Line number where logs section content starts
local function findLogsSection(fileLines)
	-- Look for ::: Tada Logs marker (also support legacy ::: Tada Notes)
	for i, line in ipairs(fileLines) do
		if line:match("^::: Tada Logs") or line:match("^::: Tada Notes") then
			return i + 1
		end
	end
	-- Not found
	return nil
end

---Find the task log section for a given task ID in file lines
---@param fileLines table Array of file lines
---@param taskId string The task ID to find
---@return number|nil startLine, number|nil endLine
tasklog.findLogSection = function(fileLines, taskId)
	local logPattern = "^%[" .. taskId .. "%]:"
	local startLine = nil
	local endLine = nil

	for i, line in ipairs(fileLines) do
		if line:match(logPattern) then
			startLine = i
		elseif startLine and not endLine then
			-- Check if we've hit another log section or end of meaningful content
			if line:match("^%[%d+%]:") then
				endLine = i - 1
				break
			end
		end
	end

	-- If we found a start but no end, the log goes to the end of the file
	if startLine and not endLine then
		-- Find the last non-empty line in the log section
		endLine = #fileLines
		for i = #fileLines, startLine, -1 do
			if fileLines[i]:match("%S") then
				endLine = i
				break
			end
		end
	end

	return startLine, endLine
end

---Parse a task log section into structured entries
---@param fileLines table Array of file lines
---@param startLine number Start line of log section
---@param endLine number End line of log section
---@return table Array of log entries
tasklog.parseLogEntries = function(fileLines, startLine, endLine)
	local entries = {}
	local currentEntry = nil

	for i = startLine + 1, endLine do
		local line = fileLines[i]

		-- Check for date header :YYYY-MM-DD: or :YYYY-MM-DD HH:MM:
		local dateStr = line:match("^:(%d%d%d%d%-%d%d%-%d%d[%s%d:]*):$")
		if dateStr then
			dateStr = dateStr:gsub("%s+$", "") -- trim trailing whitespace
			-- Save previous entry
			if currentEntry then
				table.insert(entries, currentEntry)
			end
			-- Start new entry
			currentEntry = {
				date = dateStr,
				events = {},
				notes = {},
			}
		elseif currentEntry then
			-- Check for state markers (#do, #due, #done, #cancelled, #rescheduled)
			local doTimestamp = line:match("#do%(([^%)]+)%)")
			local dueTimestamp = line:match("#due%(([^%)]+)%)")
			local doneTimestamp = line:match("#done%(([^%)]+)%)")
			local cancelledTimestamp = line:match("#cancelled%(([^%)]+)%)")
			local rescheduledTimestamp = line:match("#rescheduled%(([^%)]+)%)")

			if doTimestamp then
				table.insert(currentEntry.events, { type = "do", timestamp = doTimestamp })
			elseif dueTimestamp then
				table.insert(currentEntry.events, { type = "due", timestamp = dueTimestamp })
			elseif doneTimestamp then
				table.insert(currentEntry.events, { type = "done", timestamp = doneTimestamp })
			elseif cancelledTimestamp then
				table.insert(currentEntry.events, { type = "cancelled", timestamp = cancelledTimestamp })
			elseif rescheduledTimestamp then
				table.insert(currentEntry.events, { type = "rescheduled", timestamp = rescheduledTimestamp })
			elseif line:match("%S") then
				-- Non-empty line that's not an event marker - treat as note
				table.insert(currentEntry.notes, line)
			end
		end
	end

	-- Don't forget the last entry
	if currentEntry then
		table.insert(entries, currentEntry)
	end

	return entries
end

---Get task log entries for a specific task
---@param filePath string Path to the file
---@param taskId string The task ID
---@return table|nil Array of log entries, or nil if not found
tasklog.getLogEntries = function(filePath, taskId)
	local fileLines = common.readFileLines(filePath)
	if not fileLines then
		return nil
	end

	local startLine, endLine = tasklog.findLogSection(fileLines, taskId)
	if not startLine then
		return nil
	end

	return tasklog.parseLogEntries(fileLines, startLine, endLine)
end

---Add a new log entry for a task
---@param filePath string Path to the file
---@param taskId string The task ID
---@param eventType string Event type: "do", "due", "done", "cancelled", "rescheduled", "skipped"
---@param timestamp string The timestamp value
---@param note string|nil Optional note
---@return boolean Success
tasklog.addLogEntry = function(filePath, taskId, eventType, timestamp, note)
	local fileLines = common.readFileLines(filePath)
	if not fileLines then
		return false
	end

	local now = os.date("%Y-%m-%d %H:%M")
	local today = os.date("%Y-%m-%d")

	local startLine, endLine = tasklog.findLogSection(fileLines, taskId)

	if startLine then
		-- Log section exists - add entry at the TOP (after the [taskid]: line)
		-- This keeps logs in descending order (newest first)
		local insertAt = startLine + 1
		table.insert(fileLines, insertAt, ":" .. now .. ":")
		if note then
			table.insert(fileLines, insertAt + 1, note)
		end
	else
		-- No log section exists - check if Tada Logs section exists
		local logsSectionStart = findLogsSection(fileLines)

		if logsSectionStart then
			-- Insert new log section at the start of Tada Logs section
			local insertAt = logsSectionStart
			table.insert(fileLines, insertAt, "")
			table.insert(fileLines, insertAt + 1, "[" .. taskId .. "]:")
			table.insert(fileLines, insertAt + 2, ":" .. now .. ":")
			if note then
				table.insert(fileLines, insertAt + 3, note)
			end
		else
			-- Create Tada Logs section at end of file
			table.insert(fileLines, "")
			table.insert(fileLines, LOGS_DIVIDER_LINE)
			table.insert(fileLines, "")
			table.insert(fileLines, LOGS_SECTION_START)
			table.insert(fileLines, "")
			table.insert(fileLines, "[" .. taskId .. "]:")
			table.insert(fileLines, ":" .. now .. ":")
			if note then
				table.insert(fileLines, note)
			end
		end
	end

	return common.writeFileLines(filePath, fileLines)
end

---Create a new task log section
---@param filePath string Path to the file
---@param taskId string The task ID
---@param initialEvent table|nil Initial event {type, timestamp, note}
---@return boolean Success
tasklog.createLogSection = function(filePath, taskId, initialEvent)
	local fileLines = common.readFileLines(filePath)
	if not fileLines then
		return false
	end

	-- Check if log already exists
	local startLine = tasklog.findLogSection(fileLines, taskId)
	if startLine then
		-- Log already exists
		return true
	end

	local today = os.date("%Y-%m-%d")

	-- Add log section at the end of the file
	table.insert(fileLines, "")
	table.insert(fileLines, "[" .. taskId .. "]:")

	if initialEvent then
		table.insert(fileLines, ":" .. today .. ":")
		table.insert(fileLines, "#" .. initialEvent.type .. "(" .. initialEvent.timestamp .. ")")
		if initialEvent.note then
			table.insert(fileLines, initialEvent.note)
		end
	end

	return common.writeFileLines(filePath, fileLines)
end

---Format task log for display
---@param entries table Array of log entries
---@return table Array of formatted strings
tasklog.formatForDisplay = function(entries)
	local lines = {}

	for _, entry in ipairs(entries) do
		table.insert(lines, ":" .. entry.date .. ":")
		for _, event in ipairs(entry.events) do
			table.insert(lines, "  #" .. event.type .. "(" .. event.timestamp .. ")")
		end
		for _, note in ipairs(entry.notes) do
			table.insert(lines, "  " .. note)
		end
	end

	return lines
end

---Wrap text at specified width
---@param text string The text to wrap
---@param width number Max line width
---@return table Array of wrapped lines
local function wrapText(text, width)
	width = width or MAX_LINE_WIDTH
	local lines = {}
	local currentLine = ""

	for word in text:gmatch("%S+") do
		if currentLine == "" then
			currentLine = word
		elseif #currentLine + 1 + #word <= width then
			currentLine = currentLine .. " " .. word
		else
			table.insert(lines, currentLine)
			currentLine = word
		end
	end

	if currentLine ~= "" then
		table.insert(lines, currentLine)
	end

	return lines
end

---Add a log entry to a task (without an event marker)
---@param filePath string Path to the file
---@param taskId string The task ID
---@param logText string The log entry text
---@return boolean Success
tasklog.addLog = function(filePath, taskId, logText)
	if not logText or logText == "" then
		return false
	end

	local fileLines = common.readFileLines(filePath)
	if not fileLines then
		return false
	end

	local timestamp = os.date("%Y-%m-%d %H:%M")
	local startLine, endLine = tasklog.findLogSection(fileLines, taskId)

	-- Wrap the log text at 80 characters
	local wrappedLines = wrapText(logText, MAX_LINE_WIDTH)

	if startLine then
		-- Log section exists - add new timestamped entry at TOP (after [taskid]:)
		-- This keeps logs in descending order (newest first)
		local insertAt = startLine + 1
		table.insert(fileLines, insertAt, ":" .. timestamp .. ":")
		for i, line in ipairs(wrappedLines) do
			table.insert(fileLines, insertAt + i, line)
		end
	else
		-- No log section exists - create one under Tada Logs section
		local logsSectionStart = findLogsSection(fileLines)

		if logsSectionStart then
			-- Insert new log section at the start of logs section
			local insertAt = logsSectionStart
			table.insert(fileLines, insertAt, "")
			table.insert(fileLines, insertAt + 1, "[" .. taskId .. "]:")
			table.insert(fileLines, insertAt + 2, ":" .. timestamp .. ":")
			for i, line in ipairs(wrappedLines) do
				table.insert(fileLines, insertAt + 2 + i, line)
			end
		else
			-- Create logs section at end of file
			table.insert(fileLines, "")
			table.insert(fileLines, LOGS_DIVIDER_LINE)
			table.insert(fileLines, "")
			table.insert(fileLines, LOGS_SECTION_START)
			table.insert(fileLines, "")
			table.insert(fileLines, "[" .. taskId .. "]:")
			table.insert(fileLines, ":" .. timestamp .. ":")
			for _, line in ipairs(wrappedLines) do
				table.insert(fileLines, line)
			end
		end
	end

	return common.writeFileLines(filePath, fileLines)
end

---Get formatted logs for display in a buffer
---@param filePath string Path to the file
---@param taskId string The task ID
---@return table|nil Array of formatted lines, or nil if no logs
tasklog.getLogsForDisplay = function(filePath, taskId)
	local fileLines = common.readFileLines(filePath)
	if not fileLines then
		return nil
	end

	local startLine, endLine = tasklog.findLogSection(fileLines, taskId)
	if not startLine then
		return nil
	end

	local lines = {}
	table.insert(lines, "Logs for task ^" .. taskId)
	table.insert(lines, string.rep("-", 40))

	for i = startLine + 1, endLine do
		local line = fileLines[i]
		if line:match("%S") then -- non-empty line
			table.insert(lines, line)
		else
			table.insert(lines, "")
		end
	end

	return lines
end

-- Track the current logs pane state
local logsPaneBuf = nil
local logsPaneWin = nil
local logsPaneTaskId = nil
local logsPaneFilePath = nil
local logsPaneTaskText = nil

---Refresh the notes pane if it's showing the given task
---@param filePath string Path to the file
---@param taskId string The task ID
tasklog.refreshLogsPane = function(filePath, taskId)
	if logsPaneBuf and vim.api.nvim_buf_is_valid(logsPaneBuf) and logsPaneTaskId == taskId then
		local lines = tasklog.getLogsForDisplay(filePath, taskId)
		if lines then
			-- Add task text to header if we have it
			if logsPaneTaskText then
				table.insert(lines, 2, "Task: " .. logsPaneTaskText)
				table.insert(lines, 3, "")
			end
			vim.api.nvim_buf_set_option(logsPaneBuf, "modifiable", true)
			vim.api.nvim_buf_set_lines(logsPaneBuf, 0, -1, false, lines)
			vim.api.nvim_buf_set_option(logsPaneBuf, "modifiable", false)
		end
	end
end

---Close the notes pane
local function closeLogsPane()
	if logsPaneBuf and vim.api.nvim_buf_is_valid(logsPaneBuf) then
		vim.cmd("bd " .. logsPaneBuf)
	end
	logsPaneBuf = nil
	logsPaneWin = nil
	logsPaneTaskId = nil
	logsPaneFilePath = nil
	logsPaneTaskText = nil
end

---Check if the notes pane is currently open
---@return boolean
tasklog.isLogsPaneOpen = function()
	return logsPaneBuf ~= nil and vim.api.nvim_buf_is_valid(logsPaneBuf)
end

---Get the current notes pane task ID
---@return string|nil
tasklog.getLogsPaneTaskId = function()
	return logsPaneTaskId
end

---Show notes in a vertical split
---@param filePath string Path to the file
---@param taskId string The task ID
---@param taskText string|nil Optional task text for header
---@param autoUpdate boolean|nil If true, don't print messages and don't focus (for auto-update)
tasklog.showLogs = function(filePath, taskId, taskText, autoUpdate)
	if not taskId then
		if not autoUpdate then
			print("Task has no ID")
		end
		return
	end

	local lines = tasklog.getLogsForDisplay(filePath, taskId)
	local hasLogs = lines and #lines > 2

	-- If no logs, show a placeholder message
	if not hasLogs then
		lines = {
			"Logs for task ^" .. taskId,
			string.rep("-", 40),
		}
		if taskText then
			table.insert(lines, 2, "Task: " .. taskText)
			table.insert(lines, 3, "")
		end
		table.insert(lines, "")
		table.insert(lines, "(No logs yet)")
		table.insert(lines, "Press 'l' in agenda to add a log")
	else
		-- Add task text to header if provided
		if taskText then
			table.insert(lines, 2, "Task: " .. taskText)
			table.insert(lines, 3, "")
		end
	end

	-- Update existing logs pane if it exists
	if logsPaneBuf and vim.api.nvim_buf_is_valid(logsPaneBuf) then
		-- Update the content for the new task
		logsPaneTaskId = taskId
		logsPaneFilePath = filePath
		logsPaneTaskText = taskText
		vim.api.nvim_buf_set_option(logsPaneBuf, "modifiable", true)
		vim.api.nvim_buf_set_lines(logsPaneBuf, 0, -1, false, lines)
		vim.api.nvim_buf_set_option(logsPaneBuf, "modifiable", false)
		-- Only focus if not auto-updating
		if not autoUpdate and logsPaneWin and vim.api.nvim_win_is_valid(logsPaneWin) then
			vim.api.nvim_set_current_win(logsPaneWin)
		end
		return
	end

	-- Create vertical split on right
	vim.cmd("botright vnew")
	logsPaneBuf = vim.api.nvim_get_current_buf()
	logsPaneWin = vim.api.nvim_get_current_win()
	logsPaneTaskId = taskId
	logsPaneFilePath = filePath
	logsPaneTaskText = taskText

	-- Set buffer options
	vim.api.nvim_buf_set_option(logsPaneBuf, "buftype", "nofile")
	vim.api.nvim_buf_set_option(logsPaneBuf, "bufhidden", "wipe")
	vim.api.nvim_buf_set_option(logsPaneBuf, "filetype", "tada-notes")
	vim.api.nvim_buf_set_option(logsPaneBuf, "modifiable", true)
	vim.api.nvim_buf_set_lines(logsPaneBuf, 0, -1, false, lines)
	vim.api.nvim_buf_set_option(logsPaneBuf, "modifiable", false)

	-- Set window width
	vim.api.nvim_win_set_width(logsPaneWin, 50)

	-- Setup keymaps to close
	local opts = { buffer = logsPaneBuf, noremap = true, silent = true }
	vim.keymap.set("n", "q", closeLogsPane, opts)
	vim.keymap.set("n", "<Esc>", closeLogsPane, opts)

	-- Syntax highlighting for logs
	vim.cmd("highlight TadaLogsHeader guifg=#f9e2af gui=bold")
	vim.cmd("syntax match TadaLogsHeader /^Logs for task.*$/")
	vim.cmd("syntax match TadaLogsHeader /^Task:.*$/")
	vim.cmd("highlight TadaLogsTimestamp guifg=#89b4fa")
	vim.cmd("syntax match TadaLogsTimestamp /^:\\d\\{4}-\\d\\{2}-\\d\\{2}.*:$/")
	vim.cmd("highlight TadaLogsPlaceholder guifg=#6c7086 gui=italic")
	vim.cmd("syntax match TadaLogsPlaceholder /^(No logs yet)$/")
	vim.cmd("syntax match TadaLogsPlaceholder /^Press 'l'.*$/")

	-- Return focus to previous window
	vim.cmd("wincmd p")
end

-- ============================================
-- Logs Modal (floating window)
-- ============================================

local logsModalBuf = nil
local logsModalWin = nil
local ns_logs = vim.api.nvim_create_namespace("tada_logs_modal")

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
		-- Match single * not preceded or followed by *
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

---Setup highlight groups for the notes modal
local function setupLogsModalHighlights()
	vim.api.nvim_set_hl(0, "TadaLogsModalHeader", { link = "Title" })
	vim.api.nvim_set_hl(0, "TadaLogsModalSep", { link = "FloatBorder" })
	vim.api.nvim_set_hl(0, "TadaLogsModalDate", { link = "DiagnosticInfo" })
	vim.api.nvim_set_hl(0, "TadaLogsModalHelp", { link = "Comment" })
	vim.api.nvim_set_hl(0, "TadaLogsModalPlaceholder", { link = "Comment", italic = true })
	-- Inline markdown
	vim.api.nvim_set_hl(0, "TadaMarkdownBold", { bold = true })
	vim.api.nvim_set_hl(0, "TadaMarkdownItalic", { italic = true })
	vim.api.nvim_set_hl(0, "TadaMarkdownStrike", { strikethrough = true })
end

---Apply highlights to notes modal buffer
---@param buf number Buffer handle
---@param lines table Array of rendered lines
---@param headerLines number Number of header lines (title + separator)
local function applyLogsModalHighlights(buf, lines, headerLines)
	vim.api.nvim_buf_clear_namespace(buf, ns_logs, 0, -1)

	for i, line in ipairs(lines) do
		local row = i - 1

		if i == 1 then
			-- Title line
			vim.api.nvim_buf_set_extmark(buf, ns_logs, row, 0, {
				end_col = #line,
				hl_group = "TadaLogsModalHeader",
			})
		elseif line:match("^[═─]") then
			-- Separator lines
			vim.api.nvim_buf_set_extmark(buf, ns_logs, row, 0, {
				end_col = #line,
				hl_group = "TadaLogsModalSep",
			})
		elseif line:match("^%d%d%d%d%-%d%d%-%d%d") then
			-- Date lines
			vim.api.nvim_buf_set_extmark(buf, ns_logs, row, 0, {
				end_col = #line,
				hl_group = "TadaLogsModalDate",
			})
		elseif line:match("^q:") or line:match("%(No notes") or line:match("^Press") then
			-- Help/placeholder lines
			vim.api.nvim_buf_set_extmark(buf, ns_logs, row, 0, {
				end_col = #line,
				hl_group = "TadaLogsModalHelp",
			})
		else
			-- Note text - apply inline markdown
			applyInlineMarkdown(buf, ns_logs, row, line)
		end
	end
end

---Close the notes modal
tasklog.closeLogsModal = function()
	if logsModalWin and vim.api.nvim_win_is_valid(logsModalWin) then
		vim.api.nvim_win_close(logsModalWin, true)
	end
	if logsModalBuf and vim.api.nvim_buf_is_valid(logsModalBuf) then
		vim.api.nvim_buf_delete(logsModalBuf, { force = true })
	end
	logsModalWin = nil
	logsModalBuf = nil
end

---Show notes in a floating modal window
---@param filePath string Path to the file
---@param taskId string The task ID
---@param taskText string|nil Optional task text for header
---@param lineNum number|nil Line number of the task in the file (for adding notes)
tasklog.showLogsModal = function(filePath, taskId, taskText, lineNum)
	if not taskId then
		print("Task has no ID - no notes available")
		return
	end

	-- Close existing modal if open
	tasklog.closeLogsModal()

	setupLogsModalHighlights()

	-- Get notes data
	local fileLines = common.readFileLines(filePath)
	if not fileLines then
		print("Could not read file: " .. filePath)
		return
	end

	local startLine, endLine = tasklog.findLogSection(fileLines, taskId)

	-- Build formatted display lines
	local displayLines = {}
	local contentWidth = math.min(66, vim.o.columns - 14) -- inner width

	-- Title
	local title = taskText or ("Task ^" .. taskId)
	if #title > contentWidth then
		title = title:sub(1, contentWidth - 3) .. "..."
	end
	table.insert(displayLines, title)
	table.insert(displayLines, string.rep("═", contentWidth))

	local headerLines = 2

	if not startLine then
		-- No logs
		table.insert(displayLines, "")
		table.insert(displayLines, "(No logs yet)")
		table.insert(displayLines, "Press 'l' in agenda to add a log")
	else
		-- Parse entries
		local entries = tasklog.parseLogEntries(fileLines, startLine, endLine)

		if #entries == 0 then
			table.insert(displayLines, "")
			table.insert(displayLines, "(No logs yet)")
			table.insert(displayLines, "Press 'l' in agenda to add a log")
		else
			for idx, entry in ipairs(entries) do
				-- Date line
				table.insert(displayLines, entry.date)
				table.insert(displayLines, string.rep("─", math.min(#entry.date + 4, contentWidth)))

				-- Events
				for _, event in ipairs(entry.events) do
					table.insert(displayLines, "  " .. event.type .. ": " .. event.timestamp)
				end

				-- Notes
				for _, note in ipairs(entry.notes) do
					table.insert(displayLines, "  " .. note)
				end

				-- Blank line between entries (but not after last)
				if idx < #entries then
					table.insert(displayLines, "")
				end
			end
		end
	end

	-- Footer
	table.insert(displayLines, "")
	table.insert(displayLines, string.rep("─", contentWidth))
	table.insert(displayLines, "q: close   l: add log")

	-- Create floating window
	local width = contentWidth + 4 -- padding
	local height = math.min(#displayLines, math.floor(vim.o.lines * 0.7))
	local row = math.floor((vim.o.lines - height) / 2)
	local col = math.floor((vim.o.columns - width) / 2)

	logsModalBuf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_option(logsModalBuf, "buftype", "nofile")
	vim.api.nvim_buf_set_option(logsModalBuf, "bufhidden", "wipe")

	logsModalWin = vim.api.nvim_open_win(logsModalBuf, true, {
		relative = "editor",
		width = width,
		height = height,
		row = row,
		col = col,
		style = "minimal",
		border = "rounded",
		title = " Logs ",
		title_pos = "center",
		zindex = 60,
	})

	vim.api.nvim_win_set_option(logsModalWin, "winblend", 0)
	vim.api.nvim_win_set_option(logsModalWin, "cursorline", false)
	vim.api.nvim_win_set_option(logsModalWin, "winhighlight", "Normal:Normal,FloatBorder:FloatBorder")
	vim.api.nvim_win_set_option(logsModalWin, "conceallevel", 2)
	vim.api.nvim_win_set_option(logsModalWin, "concealcursor", "nvic")

	-- Set content
	vim.api.nvim_buf_set_option(logsModalBuf, "modifiable", true)
	vim.api.nvim_buf_set_lines(logsModalBuf, 0, -1, false, displayLines)

	-- Apply highlights
	applyLogsModalHighlights(logsModalBuf, displayLines, headerLines)

	-- Lock buffer
	vim.api.nvim_buf_set_option(logsModalBuf, "modifiable", false)
	vim.api.nvim_buf_set_option(logsModalBuf, "readonly", true)
	vim.api.nvim_buf_set_option(logsModalBuf, "modified", false)
	vim.api.nvim_buf_set_option(logsModalBuf, "filetype", "tada-notes-modal")

	-- Keybindings
	local kopts = { buffer = logsModalBuf, noremap = true, silent = true, nowait = true }

	vim.keymap.set("n", "q", function()
		tasklog.closeLogsModal()
	end, kopts)

	vim.keymap.set("n", "<Esc>", function()
		tasklog.closeLogsModal()
	end, kopts)

	vim.keymap.set("n", "l", function()
		tasklog.closeLogsModal()
		-- Schedule the log addition so the modal fully closes first
		vim.schedule(function()
			local actions = require("tada.actions")
			actions.addLog(filePath, lineNum, nil)
			-- Reopen modal after log is added
			vim.schedule(function()
				tasklog.showLogsModal(filePath, taskId, taskText, lineNum)
			end)
		end)
	end, kopts)
end

---Update logs pane for a new task (if pane is open)
---@param filePath string Path to the file
---@param taskId string|nil The task ID (nil to show "no task selected")
---@param taskText string|nil Optional task text for header
tasklog.updateLogsPane = function(filePath, taskId, taskText)
	if not tasklog.isLogsPaneOpen() then
		return
	end

	if not taskId then
		-- Show placeholder for no task selected
		local lines = {
			"Logs",
			string.rep("-", 40),
			"",
			"(No task selected)",
			"Navigate to a task line to see logs",
		}
		vim.api.nvim_buf_set_option(logsPaneBuf, "modifiable", true)
		vim.api.nvim_buf_set_lines(logsPaneBuf, 0, -1, false, lines)
		vim.api.nvim_buf_set_option(logsPaneBuf, "modifiable", false)
		logsPaneTaskId = nil
		logsPaneFilePath = nil
		logsPaneTaskText = nil
		return
	end

	-- Update to the new task
	tasklog.showLogs(filePath, taskId, taskText, true)
end

return tasklog
