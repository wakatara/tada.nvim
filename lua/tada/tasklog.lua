-- tada/tasklog.lua
-- Task log (event history) support using external per-task files.
--
-- Source-file format (in ::: Tada Logs section):
--   ::: Tada Logs
--
--   ^a3f7b2: [[a3f7b2-write-the-doc]]
--
-- External file <taskLogsDir>/a3f7b2-write-the-doc.md:
--   # Logs: Write the doc
--
--   > Source: <path-to-source>
--   > Task ID: ^a3f7b2
--   > Created: YYYY-MM-DD
--
--   :2026-05-25 14:30:
--   #do(2026-05-25 10:00+08)
--   Note about the event

local config = require("tada.config")
local parser = require("tada.parser")
local common = require("tada.common")

local tasklog = {}

local vim = vim

-- Markers for the bottom-of-source-file section that lists task→log wikilinks
local LOGS_DIVIDER_LINE = "---"
local LOGS_SECTION_START = "::: Tada Logs"

-- Max line width for wrapping note text
local MAX_LINE_WIDTH = 80

-- Maximum slug length (chars after the <id>- prefix in external log filenames)
local SLUG_MAX_LEN = 60

-- ============================================================================
-- Helpers (slug + filename + task-text extraction)
-- ============================================================================

---Generate a filesystem-safe slug from task text.
---Strips Tada markers, lowercases, replaces non-alphanumeric runs with dashes,
---trims, truncates to SLUG_MAX_LEN.
---@param taskText string|nil
---@return string slug
local function makeSlug(taskText)
	if not taskText or taskText == "" then
		return ""
	end

	local text = taskText

	-- Strip task list prefix
	text = text:gsub("^%s*%-%s*%[[%sxX%/]%]%s*", "")

	-- Strip Tada @-markers and #-event-tags (with parenthesized content)
	text = text:gsub("@do%([^%)]*%)", "")
	text = text:gsub("@due%([^%)]*%)", "")
	text = text:gsub("@done%([^%)]*%)", "")
	text = text:gsub("@add%([^%)]*%)", "")
	text = text:gsub("@kill%([^%)]*%)", "")
	text = text:gsub("@dead%([^%)]*%)", "")
	text = text:gsub("@bday%([^%)]*%)", "")
	text = text:gsub("@ann%([^%)]*%)", "")
	text = text:gsub("#do%([^%)]*%)", "")
	text = text:gsub("#due%([^%)]*%)", "")
	text = text:gsub("#done%([^%)]*%)", "")
	text = text:gsub("#cancelled%([^%)]*%)", "")
	text = text:gsub("#dead%([^%)]*%)", "")
	text = text:gsub("#%w+", "") -- bare content tags
	text = text:gsub("%^%x+", "") -- task IDs

	text = text:lower()
	text = text:gsub("[^%w]+", "-")
	text = text:gsub("^%-+", ""):gsub("%-+$", "")

	if #text > SLUG_MAX_LEN then
		text = text:sub(1, SLUG_MAX_LEN):gsub("%-+$", "")
	end

	return text
end

---Build canonical filename for a task's external log file.
---@param taskId string Task ID (6-char hex)
---@param slug string
---@return string filename "<id>-<slug>.md" or "<id>.md" if slug empty
local function makeFilename(taskId, slug)
	if slug == "" then
		return taskId .. ".md"
	end
	return taskId .. "-" .. slug .. ".md"
end

---Find a task line containing ^<taskId> and return its cleaned text + line num.
---@param fileLines table
---@param taskId string
---@return string|nil taskText
---@return number|nil lineNum
local function extractTaskTextById(fileLines, taskId)
	local idPattern = "%^" .. taskId .. "%f[^%x]"
	for i, line in ipairs(fileLines) do
		if parser.isTask(line) and line:match(idPattern) then
			local text = line
			text = text:gsub("^%s*%-%s*%[[%sxX%/]%]%s*", "")
			text = text:gsub("@%w+%([^%)]*%)", "")
			text = text:gsub("#%w+%([^%)]*%)", "")
			text = text:gsub("#%w+", "")
			text = text:gsub("%^%x+", "")
			text = text:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
			return text, i
		end
	end
	return nil, nil
end

-- ============================================================================
-- Path resolution: task → external log file
-- ============================================================================

---Expand the configured taskLogsDir.
---@return string
local function taskLogsDirExpanded()
	return vim.fn.expand(config.config.taskLogsDir)
end

---Look up the wikilink filename for a task ID in a source file's ::: Tada Logs
---section. Returns nil if no wikilink entry exists.
---@param fileLines table Source file lines
---@param taskId string
---@return string|nil filename Filename (with .md), or nil
local function findWikilinkFilename(fileLines, taskId)
	local sectionFound = false
	for _, line in ipairs(fileLines) do
		if line:match("^::: Tada Logs") or line:match("^::: Tada Notes") then
			sectionFound = true
		elseif sectionFound then
			-- Match: ^<id>: [[<filename-without-extension>]]
			local stem = line:match("^%^" .. taskId .. ":%s*%[%[([^%]]+)%]%]")
			if stem then
				if stem:match("%.md$") then
					return stem
				else
					return stem .. ".md"
				end
			end
		end
	end
	return nil
end

---Get the full path to the external log file for a task in a source file.
---Looks up the wikilink from the source's ::: Tada Logs section.
---@param sourceFilePath string Source file path
---@param taskId string
---@return string|nil fullPath Expanded full path, or nil if not found
tasklog.getLogFilePath = function(sourceFilePath, taskId)
	local fileLines = common.readFileLines(sourceFilePath)
	if not fileLines then
		return nil
	end
	local filename = findWikilinkFilename(fileLines, taskId)
	if not filename then
		return nil
	end
	return taskLogsDirExpanded() .. "/" .. filename
end

---Ensure the taskLogsDir exists.
local function ensureTaskLogsDir()
	local dir = taskLogsDirExpanded()
	if vim.fn.isdirectory(dir) ~= 1 then
		vim.fn.mkdir(dir, "p")
	end
	return dir
end

---Ensure the source file has a ::: Tada Logs section AND a wikilink line for
---the given task ID. Creates section if missing; appends wikilink line if
---missing. Writes the file. Returns the filename used (with .md).
---@param sourceFilePath string
---@param taskId string
---@param taskText string|nil Cleaned task text (for slug derivation)
---@return string filename The external filename associated with this task
local function ensureWikilinkInSource(sourceFilePath, taskId, taskText)
	local fileLines = common.readFileLines(sourceFilePath)
	if not fileLines then
		return makeFilename(taskId, "")
	end

	local existing = findWikilinkFilename(fileLines, taskId)
	if existing then
		return existing
	end

	-- Derive a new filename
	local slug = makeSlug(taskText or "")
	local filename = makeFilename(taskId, slug)
	local stem = filename:gsub("%.md$", "")
	local wikilinkLine = "^" .. taskId .. ": [[" .. stem .. "]]"

	-- Find or create ::: Tada Logs section, insert wikilink at top of section
	local sectionLine = nil
	for i, line in ipairs(fileLines) do
		if line:match("^::: Tada Logs") or line:match("^::: Tada Notes") then
			sectionLine = i
			break
		end
	end

	if sectionLine then
		-- Insert wikilink as the first content line (after a blank line if present)
		local insertAt = sectionLine + 1
		if fileLines[insertAt] and not fileLines[insertAt]:match("%S") then
			insertAt = insertAt + 1
		end
		table.insert(fileLines, insertAt, wikilinkLine)
	else
		-- Create section at end of file
		table.insert(fileLines, "")
		table.insert(fileLines, LOGS_DIVIDER_LINE)
		table.insert(fileLines, "")
		table.insert(fileLines, LOGS_SECTION_START)
		table.insert(fileLines, "")
		table.insert(fileLines, wikilinkLine)
	end

	common.writeFileLines(sourceFilePath, fileLines)
	return filename
end

---Find the task text for a given task ID by scanning the source file.
---@param sourceFilePath string
---@param taskId string
---@return string|nil
local function findTaskTextInSource(sourceFilePath, taskId)
	local fileLines = common.readFileLines(sourceFilePath)
	if not fileLines then
		return nil
	end
	local taskText, _ = extractTaskTextById(fileLines, taskId)
	return taskText
end

---Create the external log file with header if it doesn't exist.
---@param logFilePath string Full path to the external log file
---@param taskText string Cleaned task text
---@param sourceFilePath string
---@param taskId string
local function ensureExternalLogFile(logFilePath, taskText, sourceFilePath, taskId)
	if vim.fn.filereadable(logFilePath) == 1 then
		return
	end
	ensureTaskLogsDir()
	local createdDate = os.date("%Y-%m-%d")
	local lines = {
		"# Logs: " .. (taskText ~= "" and taskText or ("^" .. taskId)),
		"",
		"> Source: " .. sourceFilePath,
		"> Task ID: ^" .. taskId,
		"> Created: " .. createdDate,
		"",
	}
	common.writeFileLines(logFilePath, lines)
end

---Resolve (and create if missing) the external log file for a task.
---@param sourceFilePath string
---@param taskId string
---@return string|nil logFilePath Full path to the external file (created if needed)
local function resolveOrCreateLogFile(sourceFilePath, taskId)
	local logPath = tasklog.getLogFilePath(sourceFilePath, taskId)
	if not logPath then
		local taskText = findTaskTextInSource(sourceFilePath, taskId)
		local filename = ensureWikilinkInSource(sourceFilePath, taskId, taskText)
		logPath = taskLogsDirExpanded() .. "/" .. filename
		ensureExternalLogFile(logPath, taskText or "", sourceFilePath, taskId)
	else
		-- Wikilink exists in source; ensure the external file itself exists
		if vim.fn.filereadable(logPath) ~= 1 then
			local taskText = findTaskTextInSource(sourceFilePath, taskId) or ""
			ensureExternalLogFile(logPath, taskText, sourceFilePath, taskId)
		end
	end
	return logPath
end

-- ============================================================================
-- Parsing log entries (from external files)
-- ============================================================================

---Skip the header lines at the top of an external log file.
---Header is: # Logs: ..., blank, > Source: ..., > Task ID: ..., > Created: ..., blank.
---Returns the line index AFTER the header (1-based, first content line).
---@param fileLines table
---@return number startIdx Line number where log entries begin
local function skipHeader(fileLines)
	local i = 1
	if fileLines[i] and fileLines[i]:match("^#%s+Logs:") then
		i = i + 1
	end
	while fileLines[i] and not fileLines[i]:match("%S") do
		i = i + 1
	end
	while fileLines[i] and fileLines[i]:match("^>%s") do
		i = i + 1
	end
	while fileLines[i] and not fileLines[i]:match("%S") do
		i = i + 1
	end
	return i
end

---Parse log entries from an external log file's lines.
---@param fileLines table External log file lines
---@return table entries Array of { date, events, notes }
tasklog.parseLogEntries = function(fileLines)
	local entries = {}
	local currentEntry = nil
	local startIdx = skipHeader(fileLines)

	for i = startIdx, #fileLines do
		local line = fileLines[i]
		local dateStr = line:match("^:(%d%d%d%d%-%d%d%-%d%d[%s%d:]*):$")
		if dateStr then
			dateStr = dateStr:gsub("%s+$", "")
			if currentEntry then
				table.insert(entries, currentEntry)
			end
			currentEntry = { date = dateStr, events = {}, notes = {} }
		elseif currentEntry then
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
				table.insert(currentEntry.notes, line)
			end
		end
	end

	if currentEntry then
		table.insert(entries, currentEntry)
	end

	return entries
end

---Get parsed log entries for a task.
---@param sourceFilePath string
---@param taskId string
---@return table|nil entries Or nil if no log file exists
tasklog.getLogEntries = function(sourceFilePath, taskId)
	local logPath = tasklog.getLogFilePath(sourceFilePath, taskId)
	if not logPath or vim.fn.filereadable(logPath) ~= 1 then
		return nil
	end
	local fileLines = common.readFileLines(logPath)
	if not fileLines then
		return nil
	end
	return tasklog.parseLogEntries(fileLines)
end

-- ============================================================================
-- Writing log entries (to external files)
-- ============================================================================

---Insert a new dated entry at the top of the log entries area (after header).
---@param fileLines table External log file lines
---@param entryLines table Lines to insert (the new entry)
---@return table newLines
local function prependEntry(fileLines, entryLines)
	local startIdx = skipHeader(fileLines)
	local newLines = {}

	for i = 1, startIdx - 1 do
		table.insert(newLines, fileLines[i])
	end

	for _, l in ipairs(entryLines) do
		table.insert(newLines, l)
	end

	if startIdx <= #fileLines then
		table.insert(newLines, "")
	end

	for i = startIdx, #fileLines do
		table.insert(newLines, fileLines[i])
	end

	return newLines
end

---Add a structured log entry (with an event marker like #do/#due/#done).
---@param sourceFilePath string
---@param taskId string
---@param eventType string "do" | "due" | "done" | "cancelled" | "rescheduled" | "skipped" | "reopened" | "killed"
---@param timestamp string The event timestamp value
---@param note string|nil Optional note text
---@return boolean ok
tasklog.addLogEntry = function(sourceFilePath, taskId, eventType, timestamp, note)
	local logPath = resolveOrCreateLogFile(sourceFilePath, taskId)
	if not logPath then
		return false
	end

	local fileLines = common.readFileLines(logPath) or {}
	local now = os.date("%Y-%m-%d %H:%M")

	local entryLines = { ":" .. now .. ":" }
	if eventType and timestamp then
		table.insert(entryLines, "#" .. eventType .. "(" .. timestamp .. ")")
	end
	if note then
		table.insert(entryLines, note)
	end

	local newLines = prependEntry(fileLines, entryLines)
	return common.writeFileLines(logPath, newLines)
end

---Add a plain-text log entry (no event marker), wrapped at MAX_LINE_WIDTH.
---@param sourceFilePath string
---@param taskId string
---@param logText string
---@return boolean ok
tasklog.addLog = function(sourceFilePath, taskId, logText)
	if not logText or logText == "" then
		return false
	end

	local logPath = resolveOrCreateLogFile(sourceFilePath, taskId)
	if not logPath then
		return false
	end

	local fileLines = common.readFileLines(logPath) or {}
	local timestamp = os.date("%Y-%m-%d %H:%M")

	local wrapped = {}
	local currentLine = ""
	for word in logText:gmatch("%S+") do
		if currentLine == "" then
			currentLine = word
		elseif #currentLine + 1 + #word <= MAX_LINE_WIDTH then
			currentLine = currentLine .. " " .. word
		else
			table.insert(wrapped, currentLine)
			currentLine = word
		end
	end
	if currentLine ~= "" then
		table.insert(wrapped, currentLine)
	end

	local entryLines = { ":" .. timestamp .. ":" }
	for _, l in ipairs(wrapped) do
		table.insert(entryLines, l)
	end

	local newLines = prependEntry(fileLines, entryLines)
	return common.writeFileLines(logPath, newLines)
end

---Create an empty log section (just header) for a task. Idempotent.
---@param sourceFilePath string
---@param taskId string
---@param initialEvent table|nil { type, timestamp, note }
---@return boolean ok
tasklog.createLogSection = function(sourceFilePath, taskId, initialEvent)
	local logPath = resolveOrCreateLogFile(sourceFilePath, taskId)
	if not logPath then
		return false
	end
	if initialEvent then
		return tasklog.addLogEntry(
			sourceFilePath,
			taskId,
			initialEvent.type,
			initialEvent.timestamp,
			initialEvent.note
		)
	end
	return true
end

-- ============================================================================
-- Display helpers
-- ============================================================================

---Format parsed entries into display lines.
---@param entries table Array of { date, events, notes }
---@return table lines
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

---Get formatted lines for display in a buffer/pane.
---@param sourceFilePath string
---@param taskId string
---@return table|nil
tasklog.getLogsForDisplay = function(sourceFilePath, taskId)
	local entries = tasklog.getLogEntries(sourceFilePath, taskId)
	if not entries then
		return nil
	end

	local lines = {}
	table.insert(lines, "Logs for task ^" .. taskId)
	table.insert(lines, string.rep("-", 40))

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

-- ============================================================================
-- Logs pane (vertical split, persistent view)
-- ============================================================================

local logsPaneBuf = nil
local logsPaneWin = nil
local logsPaneTaskId = nil
local logsPaneFilePath = nil
local logsPaneTaskText = nil

---Refresh the logs pane if it's showing the given task.
tasklog.refreshLogsPane = function(filePath, taskId)
	if logsPaneBuf and vim.api.nvim_buf_is_valid(logsPaneBuf) and logsPaneTaskId == taskId then
		local lines = tasklog.getLogsForDisplay(filePath, taskId)
		if lines then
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

tasklog.isLogsPaneOpen = function()
	return logsPaneBuf ~= nil and vim.api.nvim_buf_is_valid(logsPaneBuf)
end

tasklog.getLogsPaneTaskId = function()
	return logsPaneTaskId
end

tasklog.showLogs = function(filePath, taskId, taskText, autoUpdate)
	if not taskId then
		if not autoUpdate then
			print("Task has no ID")
		end
		return
	end

	local lines = tasklog.getLogsForDisplay(filePath, taskId)
	local hasLogs = lines and #lines > 2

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
		if taskText then
			table.insert(lines, 2, "Task: " .. taskText)
			table.insert(lines, 3, "")
		end
	end

	if logsPaneBuf and vim.api.nvim_buf_is_valid(logsPaneBuf) then
		logsPaneTaskId = taskId
		logsPaneFilePath = filePath
		logsPaneTaskText = taskText
		vim.api.nvim_buf_set_option(logsPaneBuf, "modifiable", true)
		vim.api.nvim_buf_set_lines(logsPaneBuf, 0, -1, false, lines)
		vim.api.nvim_buf_set_option(logsPaneBuf, "modifiable", false)
		if not autoUpdate and logsPaneWin and vim.api.nvim_win_is_valid(logsPaneWin) then
			vim.api.nvim_set_current_win(logsPaneWin)
		end
		return
	end

	vim.cmd("botright vnew")
	logsPaneBuf = vim.api.nvim_get_current_buf()
	logsPaneWin = vim.api.nvim_get_current_win()
	logsPaneTaskId = taskId
	logsPaneFilePath = filePath
	logsPaneTaskText = taskText

	vim.api.nvim_buf_set_option(logsPaneBuf, "buftype", "nofile")
	vim.api.nvim_buf_set_option(logsPaneBuf, "bufhidden", "wipe")
	vim.api.nvim_buf_set_option(logsPaneBuf, "filetype", "tada-notes")
	vim.api.nvim_buf_set_option(logsPaneBuf, "modifiable", true)
	vim.api.nvim_buf_set_lines(logsPaneBuf, 0, -1, false, lines)
	vim.api.nvim_buf_set_option(logsPaneBuf, "modifiable", false)

	vim.api.nvim_win_set_width(logsPaneWin, 50)

	local opts = { buffer = logsPaneBuf, noremap = true, silent = true }
	vim.keymap.set("n", "q", closeLogsPane, opts)
	vim.keymap.set("n", "<Esc>", closeLogsPane, opts)

	vim.cmd("highlight TadaLogsHeader guifg=#f9e2af gui=bold")
	vim.cmd("syntax match TadaLogsHeader /^Logs for task.*$/")
	vim.cmd("syntax match TadaLogsHeader /^Task:.*$/")
	vim.cmd("highlight TadaLogsTimestamp guifg=#89b4fa")
	vim.cmd("syntax match TadaLogsTimestamp /^:\\d\\{4}-\\d\\{2}-\\d\\{2}.*:$/")
	vim.cmd("highlight TadaLogsPlaceholder guifg=#6c7086 gui=italic")
	vim.cmd("syntax match TadaLogsPlaceholder /^(No logs yet)$/")
	vim.cmd("syntax match TadaLogsPlaceholder /^Press 'l'.*$/")

	vim.cmd("wincmd p")
end

tasklog.updateLogsPane = function(filePath, taskId, taskText)
	if not tasklog.isLogsPaneOpen() then
		return
	end

	if not taskId then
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

	tasklog.showLogs(filePath, taskId, taskText, true)
end

-- ============================================================================
-- Logs modal (floating window)
-- ============================================================================

local logsModalBuf = nil
local logsModalWin = nil
local ns_logs = vim.api.nvim_create_namespace("tada_logs_modal")

local function applyInlineMarkdown(buf, ns, row, line)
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

	local search_start = 1
	while true do
		local bold_start, bold_end, bold_text = line:find("%*%*(.-)%*%*", search_start)
		if not bold_start or #bold_text == 0 then
			break
		end
		if not isConsumed(bold_start, bold_end) then
			vim.api.nvim_buf_set_extmark(buf, ns, row, bold_start - 1, { end_col = bold_start + 1, conceal = "" })
			vim.api.nvim_buf_set_extmark(buf, ns, row, bold_start + 1, { end_col = bold_end - 2, hl_group = "TadaMarkdownBold" })
			vim.api.nvim_buf_set_extmark(buf, ns, row, bold_end - 2, { end_col = bold_end, conceal = "" })
			markConsumed(bold_start, bold_end)
		end
		search_start = bold_end + 1
	end

	search_start = 1
	while true do
		local ital_start, ital_end = line:find("%*[^%*]", search_start)
		if not ital_start then
			break
		end
		if ital_start > 1 and line:sub(ital_start - 1, ital_start - 1) == "*" then
			search_start = ital_start + 1
		else
			local close_start = nil
			for j = ital_start + 1, #line do
				if line:sub(j, j) == "*" and line:sub(j - 1, j - 1) ~= "*" and (j == #line or line:sub(j + 1, j + 1) ~= "*") then
					close_start = j
					break
				end
			end
			if close_start and not isConsumed(ital_start, close_start) then
				vim.api.nvim_buf_set_extmark(buf, ns, row, ital_start - 1, { end_col = ital_start, conceal = "" })
				vim.api.nvim_buf_set_extmark(buf, ns, row, ital_start, { end_col = close_start - 1, hl_group = "TadaMarkdownItalic" })
				vim.api.nvim_buf_set_extmark(buf, ns, row, close_start - 1, { end_col = close_start, conceal = "" })
				markConsumed(ital_start, close_start)
				search_start = close_start + 1
			else
				search_start = ital_start + 1
			end
		end
	end

	search_start = 1
	while true do
		local strike_start, strike_end, strike_text = line:find("~~(.-)~~", search_start)
		if not strike_start or #strike_text == 0 then
			break
		end
		if not isConsumed(strike_start, strike_end) then
			vim.api.nvim_buf_set_extmark(buf, ns, row, strike_start - 1, { end_col = strike_start + 1, conceal = "" })
			vim.api.nvim_buf_set_extmark(buf, ns, row, strike_start + 1, { end_col = strike_end - 2, hl_group = "TadaMarkdownStrike" })
			vim.api.nvim_buf_set_extmark(buf, ns, row, strike_end - 2, { end_col = strike_end, conceal = "" })
			markConsumed(strike_start, strike_end)
		end
		search_start = strike_end + 1
	end
end

local function setupLogsModalHighlights()
	vim.api.nvim_set_hl(0, "TadaLogsModalHeader", { link = "Title" })
	vim.api.nvim_set_hl(0, "TadaLogsModalSep", { link = "FloatBorder" })
	vim.api.nvim_set_hl(0, "TadaLogsModalDate", { link = "DiagnosticInfo" })
	vim.api.nvim_set_hl(0, "TadaLogsModalHelp", { link = "Comment" })
	vim.api.nvim_set_hl(0, "TadaLogsModalPlaceholder", { link = "Comment", italic = true })
	vim.api.nvim_set_hl(0, "TadaMarkdownBold", { bold = true })
	vim.api.nvim_set_hl(0, "TadaMarkdownItalic", { italic = true })
	vim.api.nvim_set_hl(0, "TadaMarkdownStrike", { strikethrough = true })
end

local function applyLogsModalHighlights(buf, lines, headerLines)
	vim.api.nvim_buf_clear_namespace(buf, ns_logs, 0, -1)
	for i, line in ipairs(lines) do
		local row = i - 1
		if i == 1 then
			vim.api.nvim_buf_set_extmark(buf, ns_logs, row, 0, { end_col = #line, hl_group = "TadaLogsModalHeader" })
		elseif line:match("^[═─]") then
			vim.api.nvim_buf_set_extmark(buf, ns_logs, row, 0, { end_col = #line, hl_group = "TadaLogsModalSep" })
		elseif line:match("^%d%d%d%d%-%d%d%-%d%d") then
			vim.api.nvim_buf_set_extmark(buf, ns_logs, row, 0, { end_col = #line, hl_group = "TadaLogsModalDate" })
		elseif line:match("^q:") or line:match("%(No notes") or line:match("^Press") then
			vim.api.nvim_buf_set_extmark(buf, ns_logs, row, 0, { end_col = #line, hl_group = "TadaLogsModalHelp" })
		else
			applyInlineMarkdown(buf, ns_logs, row, line)
		end
	end
end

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

tasklog.showLogsModal = function(filePath, taskId, taskText, lineNum)
	if not taskId then
		print("Task has no ID - no notes available")
		return
	end

	tasklog.closeLogsModal()
	setupLogsModalHighlights()

	local entries = tasklog.getLogEntries(filePath, taskId)
	local displayLines = {}
	local contentWidth = math.min(66, vim.o.columns - 14)

	local title = taskText or ("Task ^" .. taskId)
	if #title > contentWidth then
		title = title:sub(1, contentWidth - 3) .. "..."
	end
	table.insert(displayLines, title)
	table.insert(displayLines, string.rep("═", contentWidth))

	local headerLines = 2

	if not entries or #entries == 0 then
		table.insert(displayLines, "")
		table.insert(displayLines, "(No logs yet)")
		table.insert(displayLines, "Press 'l' in agenda to add a log")
	else
		for idx, entry in ipairs(entries) do
			table.insert(displayLines, entry.date)
			table.insert(displayLines, string.rep("─", math.min(#entry.date + 4, contentWidth)))

			for _, event in ipairs(entry.events) do
				table.insert(displayLines, "  " .. event.type .. ": " .. event.timestamp)
			end

			for _, note in ipairs(entry.notes) do
				table.insert(displayLines, "  " .. note)
			end

			if idx < #entries then
				table.insert(displayLines, "")
			end
		end
	end

	table.insert(displayLines, "")
	table.insert(displayLines, string.rep("─", contentWidth))
	table.insert(displayLines, "q: close   l: add log")

	local width = contentWidth + 4
	local height = math.min(#displayLines, math.floor(vim.o.lines * 0.7))
	local row = math.floor((vim.o.lines - height) / 2)
	local col = math.floor((vim.o.columns - width) / 2)

	logsModalBuf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_option(logsModalBuf, "buftype", "nofile")
	vim.api.nvim_buf_set_option(logsModalBuf, "bufhidden", "wipe")

	logsModalWin = vim.api.nvim_open_win(logsModalBuf, true, {
		relative = "editor",
		width = width, height = height, row = row, col = col,
		style = "minimal", border = "rounded",
		title = " Logs ", title_pos = "center", zindex = 60,
	})

	vim.api.nvim_win_set_option(logsModalWin, "winblend", 0)
	vim.api.nvim_win_set_option(logsModalWin, "cursorline", false)
	vim.api.nvim_win_set_option(logsModalWin, "winhighlight", "Normal:Normal,FloatBorder:FloatBorder")
	vim.api.nvim_win_set_option(logsModalWin, "conceallevel", 2)
	vim.api.nvim_win_set_option(logsModalWin, "concealcursor", "nvic")

	vim.api.nvim_buf_set_option(logsModalBuf, "modifiable", true)
	vim.api.nvim_buf_set_lines(logsModalBuf, 0, -1, false, displayLines)
	applyLogsModalHighlights(logsModalBuf, displayLines, headerLines)
	vim.api.nvim_buf_set_option(logsModalBuf, "modifiable", false)
	vim.api.nvim_buf_set_option(logsModalBuf, "readonly", true)
	vim.api.nvim_buf_set_option(logsModalBuf, "modified", false)
	vim.api.nvim_buf_set_option(logsModalBuf, "filetype", "tada-notes-modal")

	local kopts = { buffer = logsModalBuf, noremap = true, silent = true, nowait = true }
	vim.keymap.set("n", "q", function() tasklog.closeLogsModal() end, kopts)
	vim.keymap.set("n", "<Esc>", function() tasklog.closeLogsModal() end, kopts)
	vim.keymap.set("n", "l", function()
		tasklog.closeLogsModal()
		vim.schedule(function()
			local actions = require("tada.actions")
			actions.addLog(filePath, lineNum, nil)
			vim.schedule(function()
				tasklog.showLogsModal(filePath, taskId, taskText, lineNum)
			end)
		end)
	end, kopts)
end

-- ============================================================================
-- Maintenance commands
-- ============================================================================

---Rename a task's external log file to match the current task text.
---Updates the wikilink in the source file. Old log file is renamed (mv), so
---history is preserved.
---@param sourceFilePath string
---@param taskId string
---@return boolean ok
---@return string|nil msg Status message
tasklog.renameLogFile = function(sourceFilePath, taskId)
	local fileLines = common.readFileLines(sourceFilePath)
	if not fileLines then
		return false, "could not read source file"
	end

	local oldFilename = findWikilinkFilename(fileLines, taskId)
	if not oldFilename then
		return false, "no existing wikilink for task ^" .. taskId
	end

	local taskText = findTaskTextInSource(sourceFilePath, taskId)
	if not taskText or taskText == "" then
		return false, "could not find task text for ^" .. taskId
	end

	local newSlug = makeSlug(taskText)
	local newFilename = makeFilename(taskId, newSlug)

	if oldFilename == newFilename then
		return true, "no change needed (slug unchanged)"
	end

	local logsDir = taskLogsDirExpanded()
	local oldPath = logsDir .. "/" .. oldFilename
	local newPath = logsDir .. "/" .. newFilename

	if vim.fn.filereadable(oldPath) ~= 1 then
		return false, "old log file not found: " .. oldPath
	end
	if vim.fn.filereadable(newPath) == 1 then
		return false, "new log file already exists: " .. newPath
	end

	local renamed = vim.loop.fs_rename(oldPath, newPath)
	if not renamed then
		return false, "rename failed: " .. oldPath .. " → " .. newPath
	end

	-- Update wikilink line in source file
	local oldStem = oldFilename:gsub("%.md$", "")
	local newStem = newFilename:gsub("%.md$", "")
	local escapedOld = oldStem:gsub("%-", "%%-")
	for i, line in ipairs(fileLines) do
		if line:match("^%^" .. taskId .. ":%s*%[%[" .. escapedOld .. "%]%]") then
			fileLines[i] = "^" .. taskId .. ": [[" .. newStem .. "]]"
			break
		end
	end

	if not common.writeFileLines(sourceFilePath, fileLines) then
		-- Best-effort rollback
		vim.loop.fs_rename(newPath, oldPath)
		return false, "could not update wikilink in source file (renamed back)"
	end

	return true, "renamed: " .. oldFilename .. " → " .. newFilename
end

return tasklog
