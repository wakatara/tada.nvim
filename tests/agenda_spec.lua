-- tests/agenda_spec.lua
-- Tests for tada agenda functions (collectBdayAnnForDate, getDailyAgendaTasks)
-- Run: nvim --headless -l tests/run_tests.lua

-- Add plugin to runtimepath so require works
vim.opt.runtimepath:prepend(vim.fn.getcwd())

local h = require("tests.helpers")
local parser = require("tada.parser")

-- Initialize config (required by agenda module)
local config = require("tada.config")
config.initConfig({
	agendaFiles = {},
	dueSoonDays = 10,
})

local agenda = require("tada.agenda")

---Helper: build a mock task from a task line
---@param line string Task line text
---@param lineNum number|nil Line number (defaults to 1)
---@param filePath string|nil File path (defaults to "test.md")
---@return table Parsed task
local function mockTask(line, lineNum, filePath)
	local task = parser.parseTask(line, lineNum or 1, filePath or "test.md")
	assert(task, "Failed to parse mock task: " .. line)
	return task
end

-- ============================================================
h.describe("agenda.collectBdayAnnForDate — date parsing")
-- ============================================================

h.test("targetYear is properly extracted as a number", function()
	local tasks = {
		mockTask("- [ ] Mom's Birthday - 1951-06-06 @bday(2026-06-06 +1y -3m)"),
	}
	-- Should not error (the original bug was targetYear being nil)
	local items = agenda._collectBdayAnnForDate(tasks, "2026-06-06", "2026-02-13")
	h.assert_not_nil(items)
end)

h.test("does not crash with future year in target date", function()
	local tasks = {
		mockTask("- [ ] Wedding Anniversary - 2015-08-20 @ann(2026-08-20 +1y -14d)"),
	}
	local items = agenda._collectBdayAnnForDate(tasks, "2028-08-20", "2028-08-20")
	h.assert_not_nil(items)
end)

-- ============================================================
h.describe("agenda.collectBdayAnnForDate — birthday on target date")
-- ============================================================

h.test("returns birthday item when target date matches occurrence", function()
	local tasks = {
		mockTask("- [ ] Mom's Birthday - 1951-06-06 @bday(2026-06-06 +1y -3m)"),
	}
	local items = agenda._collectBdayAnnForDate(tasks, "2026-06-06", "2026-06-06")
	h.assert_eq(#items, 1)
	h.assert_contains(items[1].display, "Mom's Birthday")
	h.assert_eq(items[1].type, "birthday")
end)

h.test("calculates ordinal from original year in task text", function()
	local tasks = {
		mockTask("- [ ] Mom's Birthday - 1951-06-06 @bday(2026-06-06 +1y -3m)"),
	}
	local items = agenda._collectBdayAnnForDate(tasks, "2026-06-06", "2026-06-06")
	h.assert_eq(#items, 1)
	-- 2026 - 1951 = 75th
	h.assert_contains(items[1].display, "75th")
end)

h.test("returns anniversary item on target date", function()
	local tasks = {
		mockTask("- [ ] Cervinia Snowboarding - 2009-02-22 @ann(2026-02-22 +1y -14d) ^abc"),
	}
	local items = agenda._collectBdayAnnForDate(tasks, "2026-02-22", "2026-02-22")
	h.assert_eq(#items, 1)
	h.assert_contains(items[1].display, "Cervinia")
	h.assert_eq(items[1].type, "anniversary")
	-- 2026 - 2009 = 17th
	h.assert_contains(items[1].display, "17th")
end)

-- ============================================================
h.describe("agenda.collectBdayAnnForDate — year guard")
-- ============================================================

h.test("does not show event for year before info.year", function()
	-- @ann says 2027, looking at 2026 target — should NOT match
	local tasks = {
		mockTask("- [ ] Event @ann(2027-02-22 +1y -14d)"),
	}
	local items = agenda._collectBdayAnnForDate(tasks, "2026-02-22", "2026-02-22")
	h.assert_eq(#items, 0, "Should not show event when targetYear < info.year")
end)

h.test("shows event when targetYear equals info.year", function()
	local tasks = {
		mockTask("- [ ] Event @ann(2026-02-22 +1y)"),
	}
	local items = agenda._collectBdayAnnForDate(tasks, "2026-02-22", "2026-02-22")
	h.assert_eq(#items, 1)
end)

h.test("shows event when targetYear is after info.year", function()
	local tasks = {
		mockTask("- [ ] Event @ann(2025-02-22 +1y)"),
	}
	local items = agenda._collectBdayAnnForDate(tasks, "2026-02-22", "2026-02-22")
	h.assert_eq(#items, 1)
end)

-- ============================================================
h.describe("agenda.collectBdayAnnForDate — warnings")
-- ============================================================

h.test("shows warning when within warning period pinned to today", function()
	-- Birthday on Feb 22 with 14d warning. Today = Feb 13.
	-- Warning start = Feb 8. Today (Feb 13) is within [Feb 8, Feb 22).
	-- Should show when targetDateStr == currentDateStr (pinned to today).
	local tasks = {
		mockTask("- [ ] Friend's Birthday - 1990-02-22 @bday(2026-02-22 +1y -14d)"),
	}
	local items = agenda._collectBdayAnnForDate(tasks, "2026-02-13", "2026-02-13")
	h.assert_eq(#items, 1)
	h.assert_eq(items[1].type, "birthday_warning")
	h.assert_contains(items[1].display, "in ")
end)

h.test("does not show warning when targetYear < info.year (done bug fix)", function()
	-- After marking done, @ann year advances to 2027. Target = 2026.
	-- targetYear (2026) < info.year (2027) — should NOT show warning.
	local tasks = {
		mockTask("- [ ] Cervinia Snowboarding - 2009-02-22 @ann(2027-02-22 +1y -14d)"),
	}
	local items = agenda._collectBdayAnnForDate(tasks, "2026-02-13", "2026-02-13")
	h.assert_eq(#items, 0, "Warning should not appear when event year is in the future")
end)

h.test("warning not shown on wrong date when outside warning period", function()
	-- Birthday on Jun 6 with 3m warning (~90d). Looking at Feb 13.
	-- Warning start ~ Mar 6. Feb 13 is before warning period.
	local tasks = {
		mockTask("- [ ] Mom's Birthday - 1951-06-06 @bday(2026-06-06 +1y -3m)"),
	}
	local items = agenda._collectBdayAnnForDate(tasks, "2026-02-13", "2026-02-13")
	h.assert_eq(#items, 0)
end)

-- ============================================================
h.describe("agenda.collectBdayAnnForDate — edge cases")
-- ============================================================

h.test("skips non-bday/ann tasks", function()
	local tasks = {
		mockTask("- [ ] Buy groceries @do(2026-02-22)"),
	}
	local items = agenda._collectBdayAnnForDate(tasks, "2026-02-22", "2026-02-22")
	h.assert_eq(#items, 0)
end)

h.test("skips tasks with invalid bday content", function()
	local tasks = {
		mockTask("- [ ] Bad task @bday(not a date)"),
	}
	local items = agenda._collectBdayAnnForDate(tasks, "2026-02-22", "2026-02-22")
	h.assert_eq(#items, 0)
end)

h.test("handles bare date without repeater", function()
	local tasks = {
		mockTask("- [ ] One-time event @ann(2026-03-15)"),
	}
	local items = agenda._collectBdayAnnForDate(tasks, "2026-03-15", "2026-03-15")
	h.assert_eq(#items, 1)
	h.assert_eq(items[1].type, "anniversary")
end)

h.test("does not show birthday on non-matching date", function()
	local tasks = {
		mockTask("- [ ] Mom @bday(2026-06-06 +1y)"),
	}
	local items = agenda._collectBdayAnnForDate(tasks, "2026-06-05", "2026-06-05")
	h.assert_eq(#items, 0)
end)

h.test("handles multiple bday/ann tasks", function()
	local tasks = {
		mockTask("- [ ] Mom @bday(2026-06-06 +1y)", 1),
		mockTask("- [ ] Wedding @ann(2026-06-06 +1y)", 2),
	}
	local items = agenda._collectBdayAnnForDate(tasks, "2026-06-06", "2026-06-06")
	h.assert_eq(#items, 2)
end)

-- ============================================================
h.describe("agenda.isExpiredByKill — @kill() expiry on open tasks")
-- ============================================================

h.test("open task with past @kill() date is expired", function()
	local task = mockTask("- [ ] Monthly Stargazing review @do(2025-03-01 .+1m) @kill(2025-03-01)")
	h.assert_eq(agenda._isExpiredByKill(task, "2026-02-26"), true)
end)

h.test("open task with future @kill() date is not expired", function()
	local task = mockTask("- [ ] Invoice Blackpanda @due(2026-03-13 .+1m) @kill(2027-03-13)")
	h.assert_eq(agenda._isExpiredByKill(task, "2026-02-26"), false)
end)

h.test("open task with today's @kill() date is not expired", function()
	local task = mockTask("- [ ] Expiring today @do(2026-02-26) @kill(2026-02-26)")
	h.assert_eq(agenda._isExpiredByKill(task, "2026-02-26"), false)
end)

h.test("open task without @kill() is not expired", function()
	local task = mockTask("- [ ] Normal task @do(2025-03-01 .+1m)")
	h.assert_eq(agenda._isExpiredByKill(task, "2026-02-26"), false)
end)

h.test("killed task (status) with past @kill() is not flagged as expired", function()
	-- Already killed tasks are handled by the status check, not this function
	local task = mockTask("- [X] Cancelled task @kill(2025-01-01)")
	h.assert_eq(agenda._isExpiredByKill(task, "2026-02-26"), false)
end)

h.test("done task with @kill() is not flagged as expired", function()
	local task = mockTask("- [/] Completed task @done(2025-06-01) @kill(2025-01-01)")
	h.assert_eq(agenda._isExpiredByKill(task, "2026-02-26"), false)
end)

-- Print summary
return h.summary()
