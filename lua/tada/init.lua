-- tada/init.lua
-- Main entry point for tada.nvim
-- A markdown task management plugin inspired by Org-mode, TaskPaper, and org-agenda

local vim = vim

-- Track concealment state
local concealEnabled = true

local function setup(opts)
	-- Initialize configuration
	local config = require("tada.config").initConfig(opts)

	-- Load modules
	local actions = require("tada.actions")
	local agenda = require("tada.agenda")
	local calendar = require("tada.calendar")
	local capture = require("tada.capture")
	local dashboard = require("tada.dashboard")
	local query = require("tada.query")
	local parser = require("tada.parser")
	local journalcheck = require("tada.journalcheck")

	-- Setup calendar-vim integration if enabled
	if config.config.plug_into_calendar then
		calendar.setup(config.config.calendar_opts)
	end

	-- Setup journal existence check (Morning Pages indicator)
	journalcheck.setup()

	-- Initialize concealment state from config
	concealEnabled = config.config.concealReservedTags

	-- ============================================
	-- User Commands
	-- ============================================

	-- Agenda View
	vim.api.nvim_create_user_command("TadaAgenda", agenda.open, {})
	vim.api.nvim_create_user_command("TadaAgendaWithTags", function(o)
		agenda.openWithTags(o)
	end, { nargs = "*" })
	vim.api.nvim_create_user_command("TadaAgendaWeek", function()
		agenda.openWithMode("w")
	end, {})
	vim.api.nvim_create_user_command("TadaAgendaMonth", function()
		agenda.openWithMode("m")
	end, {})

	-- Dashboard
	vim.api.nvim_create_user_command("TadaDashboard", dashboard.render, {})

	-- Quick Capture
	vim.api.nvim_create_user_command("TadaCapture", function()
		capture.open()
	end, {})

	-- Date Pickers (using new names)
	-- Insert a bare date at the cursor, in any buffer -- org's `C-c .`. Unlike
	-- TadaSchedule/TadaDeadline these do not require a task line.
	vim.api.nvim_create_user_command("TadaDate", function()
		actions.insertDateAtCursor(false)
	end, { desc = "Insert a date at the cursor" })
	vim.api.nvim_create_user_command("TadaDateTime", function()
		actions.insertDateAtCursor(true)
	end, { desc = "Insert a date and time at the cursor" })

	vim.api.nvim_create_user_command("TadaSchedule", actions.addDoDate, {})
	vim.api.nvim_create_user_command("TadaDeadline", actions.addDueDate, {})
	-- Legacy aliases
	vim.api.nvim_create_user_command("TadaScheduled", actions.addDoDate, {})

	-- Date Shifting (Org-mode style)
	vim.api.nvim_create_user_command("TadaDateForward", function()
		actions.shiftDateAtCursor(1)
	end, {})
	vim.api.nvim_create_user_command("TadaDateBackward", function()
		actions.shiftDateAtCursor(-1)
	end, {})
	vim.api.nvim_create_user_command("TadaDateWeekForward", function()
		actions.shiftDateAtCursor(7)
	end, {})
	vim.api.nvim_create_user_command("TadaDateWeekBackward", function()
		actions.shiftDateAtCursor(-7)
	end, {})

	-- Calendar (uses calendar-vim)
	vim.api.nvim_create_user_command("TadaCalendar", function()
		calendar.show({ cmd = "CalendarVR", vertical_resize = 1 })
	end, {})
	vim.api.nvim_create_user_command("TadaCalendarFull", function()
		calendar.show({ cmd = "CalendarT" })
	end, {})

	-- Task Actions (new naming)
	vim.api.nvim_create_user_command("TadaMarkDone", function()
		actions.taskAction("done")
	end, {})
	vim.api.nvim_create_user_command("TadaMarkKill", function()
		actions.taskAction("kill")
	end, {})
	vim.api.nvim_create_user_command("TadaReopen", function()
		actions.taskAction("reopen")
	end, {})
	vim.api.nvim_create_user_command("TadaToggle", function()
		actions.taskAction("toggle")
	end, {})
	vim.api.nvim_create_user_command("TadaNewTask", function()
		actions.createTask()
	end, {})
	vim.api.nvim_create_user_command("TadaAddLog", function()
		actions.addLog()
	end, {})
	vim.api.nvim_create_user_command("TadaViewLogs", function()
		local tasklog = require("tada.tasklog")
		local currentBuf = vim.api.nvim_get_current_buf()
		local filePath = vim.api.nvim_buf_get_name(currentBuf)
		local lineNum = vim.api.nvim_win_get_cursor(0)[1]
		local line = vim.fn.getline(lineNum)
		if not parser.isTask(line) then
			print("Not a task line")
			return
		end
		local task = parser.parseTask(line, lineNum, filePath)
		if not task then
			print("Could not parse task")
			return
		end
		if not task.taskId then
			print("Task has no ID - no logs available")
			return
		end
		local taskText = parser.extractTaskText(line)
		tasklog.showLogsModal(filePath, task.taskId, taskText, lineNum)
	end, {})

	-- Rename the external log file for the task under cursor to match current task text.
	vim.api.nvim_create_user_command("TadaRenameTaskLog", function()
		local tasklog = require("tada.tasklog")
		local currentBuf = vim.api.nvim_get_current_buf()
		local filePath = vim.api.nvim_buf_get_name(currentBuf)
		local lineNum = vim.api.nvim_win_get_cursor(0)[1]
		local line = vim.fn.getline(lineNum)
		if not parser.isTask(line) then
			print("Not a task line")
			return
		end
		local task = parser.parseTask(line, lineNum, filePath)
		if not task or not task.taskId then
			print("Task has no ID")
			return
		end
		local ok, msg = tasklog.renameLogFile(filePath, task.taskId)
		if ok then
			print("TadaRenameTaskLog: " .. (msg or "ok"))
		else
			vim.notify("TadaRenameTaskLog failed: " .. (msg or "unknown"), vim.log.levels.ERROR)
		end
	end, { desc = "Rename external log file to match current task text" })

	-- Legacy aliases
	vim.api.nvim_create_user_command("TadaCheck", function()
		actions.taskAction("done")
	end, {})
	vim.api.nvim_create_user_command("TadaCancel", function()
		actions.taskAction("kill")
	end, {})

	-- Display
	vim.api.nvim_create_user_command("TadaToggleConceal", function()
		concealEnabled = not concealEnabled
		if concealEnabled then
			vim.wo.conceallevel = 2
			print("Concealment enabled")
		else
			vim.wo.conceallevel = 0
			print("Concealment disabled")
		end
	end, {})

	-- Queries (new naming with TadaList prefix)
	vim.api.nvim_create_user_command("TadaSearchTag", query.tagSearchCommand, { nargs = "*" })
	vim.api.nvim_create_user_command("TadaSearchText", function(o)
		query.searchByText(o.args)
	end, { nargs = "*" })
	vim.api.nvim_create_user_command("TadaListOpen", query.searchOpen, {})
	vim.api.nvim_create_user_command("TadaListOverdue", query.searchOverdue, {})
	vim.api.nvim_create_user_command("TadaListDueToday", query.searchDueToday, {})
	vim.api.nvim_create_user_command("TadaListScheduledToday", query.searchScheduledToday, {})
	vim.api.nvim_create_user_command("TadaListDone", query.searchDone, {})
	vim.api.nvim_create_user_command("TadaListKilled", query.searchKilled, {})

	-- Legacy aliases
	vim.api.nvim_create_user_command("TadaOpen", query.searchOpen, {})
	vim.api.nvim_create_user_command("TadaOverdue", query.searchOverdue, {})
	vim.api.nvim_create_user_command("TadaDueToday", query.searchDueToday, {})
	vim.api.nvim_create_user_command("TadaScheduledToday", query.searchScheduledToday, {})
	vim.api.nvim_create_user_command("TadaCompleted", query.searchDone, {})
	vim.api.nvim_create_user_command("TadaCancelled", query.searchKilled, {})

	-- ============================================
	-- Syntax Highlighting Helper
	-- ============================================

	local function setupTadaSyntax()
		local bufNum = vim.api.nvim_get_current_buf()

		-- Buffer-local commands
		vim.api.nvim_buf_create_user_command(bufNum, "DoneTask", function()
			actions.taskAction("done")
		end, {})
		vim.api.nvim_buf_create_user_command(bufNum, "KillTask", function()
			actions.taskAction("kill")
		end, {})
		-- Legacy
		vim.api.nvim_buf_create_user_command(bufNum, "CheckTask", function()
			actions.taskAction("done")
		end, {})
		vim.api.nvim_buf_create_user_command(bufNum, "CancelTask", function()
			actions.taskAction("kill")
		end, {})

		-- ========================================
		-- Date Shifting Keymaps (Org-mode style)
		-- ========================================

		local dateOpts = { buffer = bufNum, noremap = true, silent = true }

		-- S-Right: +1 day
		vim.keymap.set("n", "<S-Right>", function()
			if not actions.shiftDateAtCursor(1) then
				-- Fall back to default behavior if no date found
				vim.cmd("normal! w")
			end
		end, dateOpts)

		-- S-Left: -1 day
		vim.keymap.set("n", "<S-Left>", function()
			if not actions.shiftDateAtCursor(-1) then
				vim.cmd("normal! b")
			end
		end, dateOpts)

		-- S-Up / S-Down: on a date tag, shift it a week; on a list item, move
		-- the item (with its children) among its siblings and renumber an
		-- ordered list; anywhere else, plain cursor motion.
		local listmove = require("tada.listmove")
		vim.keymap.set("n", "<S-Up>", function()
			if not actions.shiftDateAtCursor(-7, true) and not listmove.moveItem(-1) then
				vim.cmd("normal! k")
			end
		end, dateOpts)

		vim.keymap.set("n", "<S-Down>", function()
			if not actions.shiftDateAtCursor(7, true) and not listmove.moveItem(1) then
				vim.cmd("normal! j")
			end
		end, dateOpts)

		-- M-Up / M-Down: move the list item only, never touching dates.
		vim.keymap.set("n", "<M-Up>", function()
			if not listmove.moveItem(-1) then
				vim.cmd("normal! k")
			end
		end, dateOpts)
		vim.keymap.set("n", "<M-Down>", function()
			if not listmove.moveItem(1) then
				vim.cmd("normal! j")
			end
		end, dateOpts)

		-- ========================================
		-- Theme-aware Highlighting (links to existing groups)
		-- ========================================

		-- Task states - link to theme groups
		vim.api.nvim_set_hl(0, "TadaTask", { link = "DiagnosticInfo" })
		vim.api.nvim_set_hl(0, "TadaTaskDone", { link = "Comment", strikethrough = true })
		vim.api.nvim_set_hl(0, "TadaTaskKill", { link = "Comment", strikethrough = true })

		-- Reserved tags - link to theme groups
		vim.api.nvim_set_hl(0, "TadaAdd", { link = "Comment" })
		vim.api.nvim_set_hl(0, "TadaDo", { link = "DiagnosticInfo" })
		vim.api.nvim_set_hl(0, "TadaDue", { link = "DiagnosticWarn" })
		vim.api.nvim_set_hl(0, "TadaDone", { link = "Comment", strikethrough = true })
		vim.api.nvim_set_hl(0, "TadaKill", { link = "Comment", strikethrough = true })
		vim.api.nvim_set_hl(0, "TadaCancelled", { link = "Comment" })

		-- Content tags and task ID
		vim.api.nvim_set_hl(0, "TadaTag", { link = "Identifier" })
		vim.api.nvim_set_hl(0, "TadaTaskId", { link = "Comment" })

		-- Logs section
		vim.api.nvim_set_hl(0, "TadaLogsSection", { link = "Comment", italic = true })

		-- Calendar events in agenda
		vim.api.nvim_set_hl(0, "TadaAgendaCalendar", { link = "String" })

		-- Ping items in agenda
		vim.api.nvim_set_hl(0, "TadaAgendaPing", { link = "DiagnosticInfo" })
		vim.api.nvim_set_hl(0, "TadaAgendaPingOverdue", { link = "DiagnosticError", bold = true })

		-- ========================================
		-- Task State Matching
		-- ========================================

		vim.cmd("call matchadd('TadaTask', '- \\[ \\]')")
		vim.cmd("call matchadd('TadaTaskDone', '- \\[/\\]')")
		vim.cmd("call matchadd('TadaTaskDone', '- \\[x\\]')") -- Legacy
		vim.cmd("call matchadd('TadaTaskKill', '- \\[[X]\\]')")

		-- ========================================
		-- Reserved Tag Matching (@prefix)
		-- ========================================

		vim.cmd("call matchadd('TadaAdd', '@add([^)]*)')")
		vim.cmd("call matchadd('TadaDo', '@do([^)]*)')")
		vim.cmd("call matchadd('TadaDue', '@due([^)]*)')")
		vim.cmd("call matchadd('TadaDone', '@done([^)]*)')")
		vim.cmd("call matchadd('TadaKill', '@kill([^)]*)')")
		-- Appointments and events read like scheduling, so they share @do's colour
		vim.cmd("call matchadd('TadaDo', '@meet([^)]*)')")
		vim.cmd("call matchadd('TadaDo', '@rdv([^)]*)')")
		vim.cmd("call matchadd('TadaDo', '@event([^)]*)')")

		-- Legacy syntax (# prefix)
		vim.cmd("call matchadd('TadaDo', '#do([^)]*)')")
		vim.cmd("call matchadd('TadaDue', '#due([^)]*)')")
		vim.cmd("call matchadd('TadaDone', '#done([^)]*)')")
		vim.cmd("call matchadd('TadaCancelled', '#cancelled([^)]*)')")
		vim.cmd("call matchadd('TadaCancelled', '#dead([^)]*)')")

		-- ========================================
		-- Content Tag Matching (#prefix)
		-- ========================================

		-- Match #tags but not #do(), #due(), etc.
		vim.cmd("call matchadd('TadaTag', '#[a-zA-Z0-9_-]\\+\\ze[^(]')")
		vim.cmd("call matchadd('TadaTag', '#[a-zA-Z0-9_-]\\+$')")

		-- ========================================
		-- Task ID Matching
		-- ========================================

		vim.cmd("call matchadd('TadaTaskId', '\\^[0-9a-f]\\+')")

		-- ========================================
		-- Concealment Setup (only @add, @done, @kill, taskId)
		-- ========================================

		if config.config.concealReservedTags then
			-- Conceal metadata tags (NOT @do and @due - those stay visible)
			vim.cmd([[
				syntax match TadaAddConceal /@add([^)]*)/ conceal
				syntax match TadaDoneConceal /@done([^)]*)/ conceal
				syntax match TadaKillConceal /@kill([^)]*)/ conceal
				syntax match TadaInboxConceal /@inbox\(([^)]*)\)\?/ conceal
				syntax match TadaInConceal /@in\(([^)]*)\)\?\ze\W/ conceal
			]])
		end

		if config.config.concealTaskId then
			vim.cmd([[
				syntax match TadaTaskIdConceal /\^[0-9a-f]\+/ conceal
			]])
		end

		-- Set conceallevel
		if concealEnabled then
			vim.wo.conceallevel = 2
			vim.wo.concealcursor = "" -- Reveal on current line
		end

		-- ========================================
		-- Tada Logs Section Highlighting (folding handled by treesitter)
		-- ========================================

		-- Match both new and legacy section markers
		vim.cmd("call matchadd('TadaLogsSection', '^::: Tada Logs$')")
		vim.cmd("call matchadd('TadaLogsSection', '^::: Tada Notes$')")
	end

	-- ============================================
	-- Autocmds
	-- ============================================

	-- Clear highlights on filetype change
	vim.api.nvim_create_autocmd("FileType", {
		pattern = "*",
		callback = function()
			local highlight_groups = {
				"TadaTask",
				"TadaTaskDone",
				"TadaTaskKill",
				"TadaAdd",
				"TadaDo",
				"TadaDue",
				"TadaDone",
				"TadaKill",
				"TadaCancelled",
				"TadaTag",
				"TadaTaskId",
				"TadaLogsSection",
			}
			for _, m in ipairs(vim.fn.getmatches()) do
				for _, group in ipairs(highlight_groups) do
					if m.group == group then
						vim.fn.matchdelete(m.id)
						break
					end
				end
			end
		end,
	})

	-- Setup highlighting for markdown files
	vim.api.nvim_create_autocmd("FileType", {
		pattern = "markdown",
		callback = setupTadaSyntax,
	})

	-- Global fold functions for Tada Logs (supports both new and legacy markers)
	_G.TadaLogsFoldExpr = function(lnum)
		local line = vim.fn.getline(lnum)
		-- Check if this is the start of the Tada Logs section (or legacy Notes)
		if line:match("^::: Tada Logs") or line:match("^::: Tada Notes") then
			return ">1"
		end
		-- Check if we're after a horizontal rule followed by Tada Logs
		local prevLine = vim.fn.getline(lnum - 1)
		if prevLine:match("^::: Tada Logs") or prevLine:match("^::: Tada Notes") then
			return "1"
		end
		-- Check if we're inside the logs section by looking backwards
		local curLine = lnum
		while curLine > 0 do
			local checkLine = vim.fn.getline(curLine)
			if checkLine:match("^::: Tada Logs") or checkLine:match("^::: Tada Notes") then
				return "1"
			end
			-- If we hit a horizontal rule, stop looking
			if checkLine:match("^%-%-%-$") and curLine < lnum - 1 then
				break
			end
			curLine = curLine - 1
		end
		return "0"
	end

	_G.TadaLogsFoldText = function()
		local line = vim.fn.getline(vim.v.foldstart)
		local lineCount = vim.v.foldend - vim.v.foldstart + 1
		if line:match("^::: Tada Logs") then
			return "::: Tada Logs (" .. lineCount .. " lines) ..."
		elseif line:match("^::: Tada Notes") then
			return "::: Tada Notes (" .. lineCount .. " lines) ..."
		end
		return line .. " ..."
	end
end

return { setup = setup }
