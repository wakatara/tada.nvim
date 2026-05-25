-- tada/capture.lua
-- Quick capture to inbox workflow

local parser = require("tada.parser")
local config = require("tada.config")
local common = require("tada.common")

local capture = {}

local vim = vim

-- State for the capture window
local state = {
	buf = nil,
	win = nil,
	callback = nil,
}

---Parse natural language date expressions
---@param text string Input text that may contain date expressions
---@return string, string|nil cleaned text, do_date (if found)
---@return string|nil due_date (if found)
local function parseNaturalDates(text)
	local do_date = nil
	local due_date = nil
	local cleaned = text

	local now = os.date("*t")
	local today = os.time({ year = now.year, month = now.month, day = now.day, hour = 12 })

	-- Helper to format date
	local function formatDate(unix_time)
		local dt = os.date("*t", unix_time)
		return parser.generateDateTimestamp(dt.year, dt.month, dt.day)
	end

	-- Parse @do() with natural language
	local do_content = text:match("@do%(([^%)]+)%)")
	if do_content then
		local parsed_date = nil

		-- Natural language patterns
		if do_content:lower() == "today" then
			parsed_date = formatDate(today)
		elseif do_content:lower() == "tomorrow" then
			parsed_date = formatDate(today + parser.oneDay)
		elseif do_content:lower() == "yesterday" then
			parsed_date = formatDate(today - parser.oneDay)
		elseif do_content:lower():match("^next%s+week$") then
			-- Next Monday
			local days_until_monday = (8 - now.wday) % 7
			if days_until_monday == 0 then
				days_until_monday = 7
			end
			parsed_date = formatDate(today + (days_until_monday * parser.oneDay))
		elseif do_content:lower():match("^next%s+month$") then
			local next_month = os.time({ year = now.year, month = now.month + 1, day = 1, hour = 12 })
			parsed_date = formatDate(next_month)
		elseif do_content:match("^%+(%d+)([hdwmy])$") then
			-- Relative: +3d, +1w, etc.
			local count, unit = do_content:match("^%+(%d+)([hdwmy])$")
			count = tonumber(count)
			if unit == "h" then
				-- Hours - include time
				local future = today + (count * parser.oneHour)
				local dt = os.date("*t", future)
				parsed_date = parser.generateDateTimeTimestamp(dt.year, dt.month, dt.day, dt.hour, dt.min)
			elseif unit == "d" then
				parsed_date = formatDate(today + (count * parser.oneDay))
			elseif unit == "w" then
				parsed_date = formatDate(today + (count * parser.oneWeek))
			elseif unit == "m" then
				local future = os.time({ year = now.year, month = now.month + count, day = now.day, hour = 12 })
				parsed_date = formatDate(future)
			elseif unit == "y" then
				local future = os.time({ year = now.year + count, month = now.month, day = now.day, hour = 12 })
				parsed_date = formatDate(future)
			end
		elseif do_content:match("^%d%d%d%d%-") then
			-- Already a date format, keep as-is
			parsed_date = do_content
		end

		if parsed_date then
			do_date = parsed_date
			cleaned = cleaned:gsub("@do%([^%)]+%)", "@do(" .. parsed_date .. ")")
		end
	end

	-- Parse @due() with natural language (same logic)
	local due_content = text:match("@due%(([^%)]+)%)")
	if due_content then
		local parsed_date = nil

		if due_content:lower() == "today" then
			parsed_date = formatDate(today)
		elseif due_content:lower() == "tomorrow" then
			parsed_date = formatDate(today + parser.oneDay)
		elseif due_content:lower() == "yesterday" then
			parsed_date = formatDate(today - parser.oneDay)
		elseif due_content:lower():match("^next%s+week$") then
			local days_until_monday = (8 - now.wday) % 7
			if days_until_monday == 0 then
				days_until_monday = 7
			end
			parsed_date = formatDate(today + (days_until_monday * parser.oneDay))
		elseif due_content:lower():match("^next%s+month$") then
			local next_month = os.time({ year = now.year, month = now.month + 1, day = 1, hour = 12 })
			parsed_date = formatDate(next_month)
		elseif due_content:match("^%+(%d+)([hdwmy])$") then
			local count, unit = due_content:match("^%+(%d+)([hdwmy])$")
			count = tonumber(count)
			if unit == "d" then
				parsed_date = formatDate(today + (count * parser.oneDay))
			elseif unit == "w" then
				parsed_date = formatDate(today + (count * parser.oneWeek))
			elseif unit == "m" then
				local future = os.time({ year = now.year, month = now.month + count, day = now.day, hour = 12 })
				parsed_date = formatDate(future)
			elseif unit == "y" then
				local future = os.time({ year = now.year + count, month = now.month, day = now.day, hour = 12 })
				parsed_date = formatDate(future)
			end
		elseif due_content:match("^%d%d%d%d%-") then
			parsed_date = due_content
		end

		if parsed_date then
			due_date = parsed_date
			cleaned = cleaned:gsub("@due%([^%)]+%)", "@due(" .. parsed_date .. ")")
		end
	end

	return cleaned, do_date, due_date
end

---Extract tags and task text from input
---@param input string Raw input
---@return string text, table tags, string|nil do_raw, string|nil due_raw
local function parseInput(input)
	-- Parse natural language dates first
	local processed, _, _ = parseNaturalDates(input)

	-- Extract tags
	local tags = {}
	for tag in processed:gmatch("#([%w_-]+)") do
		-- Make sure it's not followed by parenthesis (not a reserved tag)
		local pattern = "#" .. tag .. "%("
		if not processed:match(pattern) then
			table.insert(tags, tag)
		end
	end

	-- Extract @do() and @due() raw values
	local do_raw = processed:match("@do%(([^%)]+)%)")
	local due_raw = processed:match("@due%(([^%)]+)%)")

	-- Clean text: remove @do(), @due(), and #tags for the main text
	local text = processed
	text = text:gsub("@do%([^%)]*%)", "")
	text = text:gsub("@due%([^%)]*%)", "")
	-- Keep #tags in text for now, they'll be separated in createTaskLine

	-- Trim
	text = text:gsub("^%s+", ""):gsub("%s+$", "")
	text = text:gsub("%s+", " ")

	return text, tags, do_raw, due_raw
end

---Close the capture window
local function closeCapture()
	if state.win and vim.api.nvim_win_is_valid(state.win) then
		vim.api.nvim_win_close(state.win, true)
	end
	if state.buf and vim.api.nvim_buf_is_valid(state.buf) then
		vim.api.nvim_buf_delete(state.buf, { force = true })
	end
	state.win = nil
	state.buf = nil
end

---Submit the capture
local function submitCapture()
	if not state.buf or not vim.api.nvim_buf_is_valid(state.buf) then
		return
	end

	local lines = vim.api.nvim_buf_get_lines(state.buf, 0, -1, false)
	local input = table.concat(lines, " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")

	if input == "" then
		closeCapture()
		return
	end

	-- Parse the input
	local text, tags, do_raw, due_raw = parseInput(input)

	-- Build task line
	local task_line = parser.createTaskLine(text, {
		tags = tags,
		do_date = do_raw,
		due_date = due_raw,
	})

	-- Get inbox file path
	local inbox_path = vim.fn.expand(config.config.inboxFile)

	-- Ensure inbox file exists
	local inbox_dir = vim.fn.fnamemodify(inbox_path, ":h")
	if vim.fn.isdirectory(inbox_dir) == 0 then
		vim.fn.mkdir(inbox_dir, "p")
	end

	-- Read existing content or create new
	local existing_lines = {}
	if vim.fn.filereadable(inbox_path) == 1 then
		existing_lines = common.readFileLines(inbox_path) or {}
	end

	-- Append the new task
	table.insert(existing_lines, task_line)

	-- Write back
	if common.writeFileLines(inbox_path, existing_lines) then
		print("Task captured to inbox")
	else
		print("Failed to write to inbox: " .. inbox_path)
	end

	closeCapture()

	-- Call callback if provided
	if state.callback then
		state.callback(task_line)
	end
end

---Open the capture window
---@param callback function|nil Optional callback after capture
capture.open = function(callback)
	state.callback = callback

	-- Create buffer
	state.buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_option(state.buf, "buftype", "nofile")
	vim.api.nvim_buf_set_option(state.buf, "bufhidden", "wipe")
	vim.api.nvim_buf_set_option(state.buf, "filetype", "tada-capture")

	-- Calculate window size and position
	local width = math.min(80, vim.o.columns - 10)
	local height = 1
	local row = math.floor((vim.o.lines - height) / 2) - 5
	local col = math.floor((vim.o.columns - width) / 2)

	-- Create floating window
	state.win = vim.api.nvim_open_win(state.buf, true, {
		relative = "editor",
		width = width,
		height = height,
		row = row,
		col = col,
		style = "minimal",
		border = "rounded",
		title = " Capture Task ",
		title_pos = "center",
	})

	-- Set window options
	vim.api.nvim_win_set_option(state.win, "winblend", 0)
	vim.api.nvim_win_set_option(state.win, "cursorline", false)

	-- Enter insert mode
	vim.cmd("startinsert")

	-- Set up keymaps for the capture buffer
	local opts = { buffer = state.buf, noremap = true, silent = true }

	-- Submit on Enter
	vim.keymap.set("i", "<CR>", function()
		vim.cmd("stopinsert")
		submitCapture()
	end, opts)

	vim.keymap.set("n", "<CR>", function()
		submitCapture()
	end, opts)

	-- Cancel on Escape
	vim.keymap.set("i", "<Esc>", function()
		vim.cmd("stopinsert")
		closeCapture()
	end, opts)

	vim.keymap.set("n", "<Esc>", function()
		closeCapture()
	end, opts)

	vim.keymap.set("n", "q", function()
		closeCapture()
	end, opts)

	-- Ctrl-C to cancel
	vim.keymap.set("i", "<C-c>", function()
		vim.cmd("stopinsert")
		closeCapture()
	end, opts)
end

---Quick capture with prefilled text
---@param prefill string|nil Prefilled text
---@param callback function|nil Optional callback after capture
capture.openWithText = function(prefill, callback)
	capture.open(callback)

	if prefill and state.buf and vim.api.nvim_buf_is_valid(state.buf) then
		vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, { prefill })
		-- Move cursor to end
		vim.api.nvim_win_set_cursor(state.win, { 1, #prefill })
	end
end

---Direct capture without UI (for scripting)
---@param input string Task input
---@return string|nil task_line The created task line, or nil on error
capture.captureDirectly = function(input)
	if not input or input == "" then
		return nil
	end

	local text, tags, do_raw, due_raw = parseInput(input)

	local task_line = parser.createTaskLine(text, {
		tags = tags,
		do_date = do_raw,
		due_date = due_raw,
	})

	local inbox_path = vim.fn.expand(config.config.inboxFile)

	-- Ensure inbox file exists
	local inbox_dir = vim.fn.fnamemodify(inbox_path, ":h")
	if vim.fn.isdirectory(inbox_dir) == 0 then
		vim.fn.mkdir(inbox_dir, "p")
	end

	local existing_lines = {}
	if vim.fn.filereadable(inbox_path) == 1 then
		existing_lines = common.readFileLines(inbox_path) or {}
	end

	table.insert(existing_lines, task_line)

	if common.writeFileLines(inbox_path, existing_lines) then
		return task_line
	end

	return nil
end

return capture
