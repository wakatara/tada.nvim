-- tada/dashboard.lua
-- Dashboard view for tada.nvim
-- Shows tasks grouped by custom filters

local config = require("tada.config")
local common = require("tada.common")
local parser = require("tada.parser")

local dashboard = {}

local vim = vim

-- State
local dashboardBuf = nil
local dashboardWin = nil
local lineItemMap = {}

---Check if a task passes the filter criteria
---@param task table Parsed task
---@param filter table Filter configuration
---@return boolean
local function passesFilter(task, filter)
	-- Status filter
	if filter.status and #filter.status > 0 then
		local statusMatch = false
		for _, s in ipairs(filter.status) do
			if task.status == s then
				statusMatch = true
				break
			end
		end
		if not statusMatch then
			return false
		end
	end

	-- Tag filter (AND logic)
	if filter.tags and filter.tags.AND and #filter.tags.AND > 0 then
		for _, requiredTag in ipairs(filter.tags.AND) do
			local hasTag = false
			for _, taskTag in ipairs(task.tags) do
				if taskTag == requiredTag then
					hasTag = true
					break
				end
			end
			if not hasTag then
				return false
			end
		end
	end

	-- Tag filter (OR logic)
	if filter.tags and filter.tags.OR and #filter.tags.OR > 0 then
		local hasAnyTag = false
		for _, orTag in ipairs(filter.tags.OR) do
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
		if not hasAnyTag then
			return false
		end
	end

	-- Due filter
	if filter.due and filter.due ~= "" then
		local currentTime = os.time()
		local currentDateStr = os.date("%Y-%m-%d", currentTime)

		if filter.due == "none" then
			if task.due then
				return false
			end
		elseif filter.due == "today" then
			if not task.due then
				return false
			end
			local dueDateStr = string.format("%04d-%02d-%02d", task.due.year, task.due.month, task.due.day)
			if dueDateStr ~= currentDateStr then
				return false
			end
		elseif filter.due == "past" then
			if not task.due or task.due.unixTime >= currentTime then
				return false
			end
		elseif filter.due == "nearFuture" then
			if not task.due then
				return false
			end
			local daysUntil = common.daysBetween(currentDateStr, string.format("%04d-%02d-%02d", task.due.year, task.due.month, task.due.day))
			if daysUntil < 0 or daysUntil > config.config.remindDueInDays then
				return false
			end
		elseif filter.due:match("^before%-") then
			local filterDate = filter.due:match("^before%-(.+)$")
			if not task.due then
				return false
			end
			local dueDateStr = string.format("%04d-%02d-%02d", task.due.year, task.due.month, task.due.day)
			if dueDateStr >= filterDate then
				return false
			end
		elseif filter.due:match("^after%-") then
			local filterDate = filter.due:match("^after%-(.+)$")
			if not task.due then
				return false
			end
			local dueDateStr = string.format("%04d-%02d-%02d", task.due.year, task.due.month, task.due.day)
			if dueDateStr <= filterDate then
				return false
			end
		end
	end

	-- Do (scheduled) filter
	if filter.do_ and filter.do_ ~= "" then
		local currentTime = os.time()
		local currentDateStr = os.date("%Y-%m-%d", currentTime)

		if filter.do_ == "none" then
			if task.do_ then
				return false
			end
		elseif filter.do_ == "today" then
			if not task.do_ then
				return false
			end
			local doDateStr = string.format("%04d-%02d-%02d", task.do_.year, task.do_.month, task.do_.day)
			if doDateStr ~= currentDateStr then
				return false
			end
		elseif filter.do_ == "past" then
			if not task.do_ or task.do_.unixTime >= currentTime then
				return false
			end
		elseif filter.do_ == "nearFuture" then
			if not task.do_ then
				return false
			end
			local daysUntil = common.daysBetween(currentDateStr, string.format("%04d-%02d-%02d", task.do_.year, task.do_.month, task.do_.day))
			if daysUntil < 0 or daysUntil > config.config.remindDoInDays then
				return false
			end
		end
	end

	-- Overdue filter: same rule as the agenda's Overdue section -- an open
	-- task whose @do or @due date is before today, not expired by a past @kill
	if filter.overdue then
		if task.status ~= "open" then
			return false
		end
		local todayStr = os.date("%Y-%m-%d")
		local function ds(d)
			return d and string.format("%04d-%02d-%02d", d.year, d.month, d.day)
		end
		local killStr = ds(task.kill)
		if killStr and killStr < todayStr then
			return false
		end
		local doStr, dueStr = ds(task.do_), ds(task.due)
		local late = (doStr and doStr < todayStr) or (dueStr and dueStr < todayStr)
		if not late then
			return false
		end
	end

	return true
end

---Get groups and their tasks based on dashboard config
---@return table
local function getGroupsAndItems()
	local allTasks = common.getAllTasks({ excludeDone = false })
	local currentTime = os.time()
	local currentDateStr = os.date("%Y-%m-%d", currentTime)

	local result = {}

	for _, groupConfig in ipairs(config.config.dashboard) do
		local groupName = groupConfig[1]
		local groupTasks = {}

		for _, task in ipairs(allTasks) do
			-- Check all filters in this group (OR between filters)
			local passesAnyFilter = false
			for i = 2, #groupConfig do
				if passesFilter(task, groupConfig[i]) then
					passesAnyFilter = true
					break
				end
			end

			if passesAnyFilter then
				-- Format display text (task.text already contains tags)
				local displayText = task.text

				-- Add date info
				if task.do_ then
					local doDateStr = string.format("%04d-%02d-%02d", task.do_.year, task.do_.month, task.do_.day)
					if doDateStr == currentDateStr then
						displayText = "Do: " .. displayText
					else
						local days = common.daysBetween(currentDateStr, doDateStr)
						displayText = displayText .. " (Do: " .. common.formatRemainingDays(days) .. ")"
					end
				end

				if task.due then
					local dueDateStr = string.format("%04d-%02d-%02d", task.due.year, task.due.month, task.due.day)
					if dueDateStr == currentDateStr then
						displayText = "Due: " .. displayText
					else
						local days = common.daysBetween(currentDateStr, dueDateStr)
						displayText = displayText .. " (Due: " .. common.formatRemainingDays(days) .. ")"
					end
				end

				table.insert(groupTasks, {
					filePath = task.filePath,
					lineNum = task.lineNum,
					display = displayText,
					task = task,
				})
			end
		end

		table.insert(result, { groupName, groupTasks })
	end

	return result
end

---Setup syntax highlighting
local function setupHighlights()
	vim.cmd("highlight TadaDashboardGroup guifg=" .. config.config.titleColor .. " gui=bold")
	vim.cmd("syntax match TadaDashboardGroup /^- .*$/")

	vim.cmd("highlight TadaDashboardDo guifg=" .. config.config.doColor)
	vim.cmd("syntax match TadaDashboardDo /Do:/")
	vim.cmd("syntax match TadaDashboardDo /(Do: [^)]*)/")

	vim.cmd("highlight TadaDashboardDue guifg=" .. config.config.dueColor)
	vim.cmd("syntax match TadaDashboardDue /Due:/")
	vim.cmd("syntax match TadaDashboardDue /(Due: [^)]*)/")

	vim.cmd("highlight TadaDashboardOverdue guifg=" .. config.config.overdueColor .. " gui=bold")
	vim.cmd("syntax match TadaDashboardOverdue /\\d\\+d ago/")

	vim.cmd("highlight TadaDashboardTag guifg=" .. config.config.tagColor)
	vim.cmd("syntax match TadaDashboardTag /#[a-zA-Z0-9_-]\\+/")
end

---Render the dashboard
dashboard.render = function()
	local prevBuf = vim.api.nvim_get_current_buf()

	-- Create buffer
	if config.config.dashboardSplitOrientation == "vertical" then
		vim.cmd("vnew")
	else
		vim.cmd("new")
	end

	dashboardBuf = vim.api.nvim_get_current_buf()
	dashboardWin = vim.api.nvim_get_current_win()

	vim.cmd("set cursorline")
	setupHighlights()

	-- Build render lines
	local renderLines = {}
	lineItemMap = {}

	table.insert(renderLines, "Agenda Dashboard")

	local currentLine = 1
	local groupsAndItems = getGroupsAndItems()

	for _, group in ipairs(groupsAndItems) do
		local groupName = group[1]
		local items = group[2]

		currentLine = currentLine + 1
		table.insert(renderLines, "- " .. groupName .. " (" .. #items .. ")")

		for _, item in ipairs(items) do
			currentLine = currentLine + 1
			lineItemMap[currentLine] = {
				filePath = item.filePath,
				lineNum = item.lineNum,
				task = item.task,
			}
			table.insert(renderLines, "  " .. item.display)
		end
	end

	-- Set buffer content
	vim.api.nvim_buf_set_option(dashboardBuf, "modifiable", true)
	vim.api.nvim_buf_set_lines(dashboardBuf, 0, -1, false, renderLines)
	vim.api.nvim_buf_set_option(dashboardBuf, "modifiable", false)
	vim.api.nvim_buf_set_option(dashboardBuf, "readonly", true)
	vim.api.nvim_buf_set_option(dashboardBuf, "buftype", "nofile")

	-- Setup keymaps
	local opts = { buffer = dashboardBuf, noremap = true, silent = true }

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
	vim.api.nvim_buf_create_user_command(dashboardBuf, "CheckTask", function()
		local cursorLine = vim.api.nvim_win_get_cursor(0)[1]
		if lineItemMap[cursorLine] then
			local actions = require("tada.actions")
			actions.completeTask(lineItemMap[cursorLine].filePath, lineItemMap[cursorLine].lineNum, prevBuf)
			vim.cmd("bd")
			dashboard.render()
			vim.cmd(tostring(cursorLine))
		end
	end, {})

	vim.api.nvim_buf_create_user_command(dashboardBuf, "CancelTask", function()
		local cursorLine = vim.api.nvim_win_get_cursor(0)[1]
		if lineItemMap[cursorLine] then
			local actions = require("tada.actions")
			actions.cancelTask(lineItemMap[cursorLine].filePath, lineItemMap[cursorLine].lineNum, prevBuf)
			vim.cmd("bd")
			dashboard.render()
			vim.cmd(tostring(cursorLine))
		end
	end, {})
end

return dashboard
