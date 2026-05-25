-- tada/query.lua
-- Query and search functionality for tada.nvim

local config = require("tada.config")
local common = require("tada.common")
local parser = require("tada.parser")

local query = {}

local vim = vim

-- State
local queryBuf = nil
local queryWin = nil
local lineItemMap = {}

---Setup syntax highlighting for the query buffer (theme-aware)
local function setupHighlights()
	-- Link to theme-aware highlight groups
	vim.api.nvim_set_hl(0, "TadaQueryHeader", { link = "Title" })
	vim.api.nvim_set_hl(0, "TadaQueryOpen", { link = "DiagnosticInfo" })
	vim.api.nvim_set_hl(0, "TadaQueryDone", { link = "Comment", strikethrough = true })
	vim.api.nvim_set_hl(0, "TadaQueryKilled", { link = "Comment", strikethrough = true })
	vim.api.nvim_set_hl(0, "TadaQueryDo", { link = "DiagnosticInfo" })
	vim.api.nvim_set_hl(0, "TadaQueryDue", { link = "DiagnosticWarn" })
	vim.api.nvim_set_hl(0, "TadaQueryDoneTag", { link = "Comment", strikethrough = true })
	vim.api.nvim_set_hl(0, "TadaQueryKillTag", { link = "Comment", strikethrough = true })
	vim.api.nvim_set_hl(0, "TadaQueryTag", { link = "Identifier" })
	vim.api.nvim_set_hl(0, "TadaQueryFile", { link = "Comment", italic = true })

	-- Syntax matches
	vim.cmd("syntax match TadaQueryHeader /^=.*$/")
	vim.cmd("syntax match TadaQueryOpen /\\[ \\]/")
	vim.cmd("syntax match TadaQueryDone /\\[\\/\\]/")
	vim.cmd("syntax match TadaQueryDone /\\[x\\]/") -- Legacy
	vim.cmd("syntax match TadaQueryKilled /\\[X\\]/")
	vim.cmd("syntax match TadaQueryKilled /KILLED/")
	vim.cmd("syntax match TadaQueryDo /@do([^)]*)/")
	vim.cmd("syntax match TadaQueryDo /#do([^)]*)/") -- Legacy
	vim.cmd("syntax match TadaQueryDue /@due([^)]*)/")
	vim.cmd("syntax match TadaQueryDue /#due([^)]*)/") -- Legacy
	vim.cmd("syntax match TadaQueryDoneTag /@done([^)]*)/")
	vim.cmd("syntax match TadaQueryDoneTag /#done([^)]*)/") -- Legacy
	vim.cmd("syntax match TadaQueryKillTag /@kill([^)]*)/")
	vim.cmd("syntax match TadaQueryKillTag /#cancelled([^)]*)/") -- Legacy
	vim.cmd("syntax match TadaQueryKillTag /#dead([^)]*)/") -- Legacy
	vim.cmd("syntax match TadaQueryTag /#[a-zA-Z0-9_-]\\+/")
	vim.cmd("syntax match TadaQueryFile /  \\[.*\\]$/")
end

---Render query results
---@param tasks table List of tasks
---@param title string Title for the results
local function renderResults(tasks, title)
	local prevBuf = vim.api.nvim_get_current_buf()

	-- Create buffer
	if config.config.agendaViewSplitOrientation == "vertical" then
		vim.cmd("vnew")
	else
		vim.cmd("new")
	end

	queryBuf = vim.api.nvim_get_current_buf()
	queryWin = vim.api.nvim_get_current_win()

	vim.cmd("set cursorline")
	setupHighlights()

	-- Build render lines
	local renderLines = {}
	lineItemMap = {}

	table.insert(renderLines, "= " .. title .. " (" .. #tasks .. " results) =")
	table.insert(renderLines, "")

	local currentLine = 2

	for _, task in ipairs(tasks) do
		currentLine = currentLine + 1
		lineItemMap[currentLine] = {
			filePath = task.filePath,
			lineNum = task.lineNum,
			task = task,
		}

		-- Format display line based on new task states
		local checkbox
		if task.status == "killed" then
			checkbox = "[X]"
		elseif task.status == "done" then
			checkbox = "[/]"
		else
			checkbox = "[ ]"
		end
		local displayLine = checkbox .. " " .. task.text

		-- Add status indicator for killed tasks
		if task.status == "killed" then
			displayLine = displayLine .. " KILLED"
		end

		-- Add dates with @ prefix
		if task.do_raw then
			displayLine = displayLine .. " @do(" .. task.do_raw .. ")"
		end
		if task.due_raw then
			displayLine = displayLine .. " @due(" .. task.due_raw .. ")"
		end
		if task.done_raw then
			displayLine = displayLine .. " @done(" .. task.done_raw .. ")"
		end
		if task.kill_raw then
			displayLine = displayLine .. " @kill(" .. task.kill_raw .. ")"
		end

		-- Add tags
		for _, tag in ipairs(task.tags) do
			displayLine = displayLine .. " #" .. tag
		end

		-- Add file reference
		local shortPath = vim.fn.fnamemodify(task.filePath, ":~:.")
		displayLine = displayLine .. "  [" .. shortPath .. ":" .. task.lineNum .. "]"

		table.insert(renderLines, displayLine)
	end

	-- Add instructions
	table.insert(renderLines, "")
	table.insert(renderLines, "[<CR>] go to task  [q/<Esc>] close")

	-- Set buffer content
	vim.api.nvim_buf_set_option(queryBuf, "modifiable", true)
	vim.api.nvim_buf_set_lines(queryBuf, 0, -1, false, renderLines)
	vim.api.nvim_buf_set_option(queryBuf, "modifiable", false)
	vim.api.nvim_buf_set_option(queryBuf, "readonly", true)
	vim.api.nvim_buf_set_option(queryBuf, "buftype", "nofile")

	-- Setup keymaps
	local opts = { buffer = queryBuf, noremap = true, silent = true }

	vim.keymap.set("n", "<Esc>", function()
		vim.cmd("bd")
	end, opts)

	vim.keymap.set("n", "q", function()
		vim.cmd("bd")
	end, opts)

	vim.keymap.set("n", "<CR>", function()
		local cursorLine = vim.api.nvim_win_get_cursor(0)[1]
		if lineItemMap[cursorLine] then
			vim.cmd("bd")
			vim.cmd("edit " .. lineItemMap[cursorLine].filePath)
			vim.cmd("" .. lineItemMap[cursorLine].lineNum)
		end
	end, opts)

	-- Task actions
	vim.api.nvim_buf_create_user_command(queryBuf, "DoneTask", function()
		local cursorLine = vim.api.nvim_win_get_cursor(0)[1]
		if lineItemMap[cursorLine] then
			local actions = require("tada.actions")
			actions.doneTask(lineItemMap[cursorLine].filePath, lineItemMap[cursorLine].lineNum, prevBuf)
			print("Task done. Re-run query to refresh.")
		end
	end, {})

	vim.api.nvim_buf_create_user_command(queryBuf, "KillTask", function()
		local cursorLine = vim.api.nvim_win_get_cursor(0)[1]
		if lineItemMap[cursorLine] then
			local actions = require("tada.actions")
			actions.killTask(lineItemMap[cursorLine].filePath, lineItemMap[cursorLine].lineNum, prevBuf)
			print("Task killed. Re-run query to refresh.")
		end
	end, {})

	-- Legacy commands
	vim.api.nvim_buf_create_user_command(queryBuf, "CheckTask", function()
		vim.cmd("DoneTask")
	end, {})
	vim.api.nvim_buf_create_user_command(queryBuf, "CancelTask", function()
		vim.cmd("KillTask")
	end, {})
end

---Search for tasks by tag(s)
---@param tags string|table Tag name(s) to search for
---@param includeCompleted boolean|nil Whether to include completed tasks
query.searchByTag = function(tags, includeCompleted)
	if type(tags) == "string" then
		tags = { tags }
	end

	local filterOpts = {
		tags = tags,
		excludeDone = not includeCompleted,
	}

	local tasks = common.getAllTasks(filterOpts)

	-- Sort by due date, then by scheduled date
	table.sort(tasks, function(a, b)
		local aTime = (a.due and a.due.unixTime) or (a.do_ and a.do_.unixTime) or 0
		local bTime = (b.due and b.due.unixTime) or (b.do_ and b.do_.unixTime) or 0
		return aTime < bTime
	end)

	local title = "Tasks with #" .. table.concat(tags, " #")
	renderResults(tasks, title)
end

---Search for all open tasks
query.searchOpen = function()
	local tasks = common.getAllTasks({ status = { "open" } })

	-- Sort by due date urgency
	table.sort(tasks, function(a, b)
		local aTime = (a.due and a.due.unixTime) or (a.do_ and a.do_.unixTime) or math.huge
		local bTime = (b.due and b.due.unixTime) or (b.do_ and b.do_.unixTime) or math.huge
		return aTime < bTime
	end)

	renderResults(tasks, "All Open Tasks")
end

---Search for overdue tasks
query.searchOverdue = function()
	local allTasks = common.getAllTasks({ status = { "open" } })
	local tasks = {}

	for _, task in ipairs(allTasks) do
		if common.isOverdue(task) then
			table.insert(tasks, task)
		end
	end

	-- Sort by how overdue they are
	table.sort(tasks, function(a, b)
		local aTime = a.due and a.due.unixTime or 0
		local bTime = b.due and b.due.unixTime or 0
		return aTime < bTime
	end)

	renderResults(tasks, "Overdue Tasks")
end

---Search for tasks due today
query.searchDueToday = function()
	local currentDateStr = os.date("%Y-%m-%d")
	local tasks = common.getTasksForDate(currentDateStr)

	-- Filter to only show tasks with deadlines today
	local dueTodayTasks = {}
	for _, task in ipairs(tasks) do
		if task.agendaType == "deadline" or task.agendaType == "both" then
			table.insert(dueTodayTasks, task)
		end
	end

	renderResults(dueTodayTasks, "Due Today")
end

---Search for tasks scheduled today
query.searchScheduledToday = function()
	local currentDateStr = os.date("%Y-%m-%d")
	local tasks = common.getTasksForDate(currentDateStr)

	-- Filter to only show scheduled tasks
	local scheduledTasks = {}
	for _, task in ipairs(tasks) do
		if task.agendaType == "scheduled" or task.agendaType == "both" then
			table.insert(scheduledTasks, task)
		end
	end

	renderResults(scheduledTasks, "Scheduled Today")
end

---Search for done tasks
query.searchDone = function()
	local tasks = common.getAllTasks({ status = { "done" }, excludeDone = false })

	-- Sort by completion date (most recent first)
	table.sort(tasks, function(a, b)
		local aTime = a.done and a.done.unixTime or 0
		local bTime = b.done and b.done.unixTime or 0
		return aTime > bTime
	end)

	renderResults(tasks, "Done Tasks")
end

-- Legacy alias
query.searchCompleted = query.searchDone

---Search for killed tasks
query.searchKilled = function()
	local tasks = common.getAllTasks({ status = { "killed" }, excludeDone = false })

	table.sort(tasks, function(a, b)
		local aTime = a.kill and a.kill.unixTime or 0
		local bTime = b.kill and b.kill.unixTime or 0
		return aTime > bTime
	end)

	renderResults(tasks, "Killed Tasks")
end

-- Legacy alias
query.searchCancelled = query.searchKilled

---Interactive tag search with input
query.searchTagPrompt = function()
	local tag = vim.fn.input("Search tag: #")
	if tag == "" then
		return
	end
	query.searchByTag(tag, false)
end

---Search by text in task description
---@param searchText string Text to search for
query.searchByText = function(searchText)
	if not searchText or searchText == "" then
		searchText = vim.fn.input("Search: ")
		if searchText == "" then
			return
		end
	end

	local allTasks = common.getAllTasks({ excludeDone = false })
	local tasks = {}

	local searchLower = searchText:lower()
	for _, task in ipairs(allTasks) do
		if task.text:lower():find(searchLower, 1, true) then
			table.insert(tasks, task)
		end
	end

	renderResults(tasks, "Search: " .. searchText)
end

---Command handler for tag search
---@param opts table Command options
query.tagSearchCommand = function(opts)
	local args = opts.args or ""
	if args == "" then
		query.searchTagPrompt()
	else
		local tags = {}
		for tag in args:gmatch("[%w_-]+") do
			table.insert(tags, tag)
		end
		if #tags > 0 then
			query.searchByTag(tags, false)
		end
	end
end

return query
