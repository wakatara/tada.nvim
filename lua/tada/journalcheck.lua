-- tada/journalcheck.lua
-- Virtual text indicator for Morning Pages journal entries
-- Shows ✅ or ❌ after [[filename | Morning Pages]] links depending on whether
-- the linked file exists in the configured journalsDir.

local config = require("tada.config")
local journalcheck = {}

local vim = vim

local ns = vim.api.nvim_create_namespace("tada_journal_check")

---Scan buffer for Morning Pages links and apply virtual text indicators
---@param buf number Buffer handle
local function check(buf)
	if not vim.api.nvim_buf_is_valid(buf) then
		return
	end

	local journals_dir = config.config.journalsDir
	if not journals_dir then
		return
	end
	journals_dir = vim.fn.expand(journals_dir)

	vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)

	local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	for row, line in ipairs(lines) do
		-- Match [[filename | Morning Pages]] with optional whitespace around pipe
		local filename = line:match("%[%[([^%]|]+)%s*|%s*Morning Pages%]%]")
		if filename then
			filename = filename:match("^%s*(.-)%s*$") -- trim whitespace
			local exists = vim.fn.filereadable(journals_dir .. "/" .. filename .. ".gpg") == 1
					or vim.fn.filereadable(journals_dir .. "/" .. filename) == 1
			vim.api.nvim_buf_set_extmark(buf, ns, row - 1, 0, {
				virt_text = exists
						and { { " ✅", "DiagnosticOk" } }
					or { { " ❌", "DiagnosticError" } },
				virt_text_pos = "eol",
			})
		end
	end
end

---Setup journal check autocmds. No-ops if journalsDir is not configured.
journalcheck.setup = function()
	if not config.config.journalsDir then
		return
	end

	local augroup = vim.api.nvim_create_augroup("TadaJournalCheck", { clear = true })

	vim.api.nvim_create_autocmd({ "BufRead", "BufEnter" }, {
		group = augroup,
		pattern = "*/logs/daily/*.md",
		callback = function(ev)
			check(ev.buf)
		end,
	})

	vim.api.nvim_create_autocmd("BufWritePost", {
		group = augroup,
		pattern = "*/logs/daily/*.md",
		callback = function(ev)
			check(ev.buf)
		end,
	})
end

return journalcheck
