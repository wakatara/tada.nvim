-- tests/parser_spec.lua
-- Tests for tada parser functions
-- Run: nvim --headless -l tests/run_tests.lua

-- Add plugin to runtimepath so require works
vim.opt.runtimepath:prepend(vim.fn.getcwd())

local h = require("tests.helpers")
local parser = require("tada.parser")

-- ============================================================
h.describe("parser.parseBdayAnn")
-- ============================================================

h.test("parses date with repeater and warning", function()
	local result = parser.parseBdayAnn("2026-02-22 +1y -14d")
	h.assert_not_nil(result)
	h.assert_eq(result.year, 2026)
	h.assert_eq(result.month, 2)
	h.assert_eq(result.day, 22)
	h.assert_not_nil(result.repeater)
	h.assert_eq(result.repeater.count, 1)
	h.assert_eq(result.repeater.unit, "y")
	h.assert_not_nil(result.warning)
	h.assert_eq(result.warning.count, 14)
	h.assert_eq(result.warning.unit, "d")
end)

h.test("parses date with repeater only (no warning)", function()
	local result = parser.parseBdayAnn("2026-05-25 +1y")
	h.assert_not_nil(result)
	h.assert_eq(result.year, 2026)
	h.assert_eq(result.month, 5)
	h.assert_eq(result.day, 25)
	h.assert_not_nil(result.repeater)
	h.assert_eq(result.repeater.count, 1)
	h.assert_eq(result.repeater.unit, "y")
	h.assert_nil(result.warning)
end)

h.test("parses date with week warning", function()
	local result = parser.parseBdayAnn("2026-02-22 +1y -2w")
	h.assert_not_nil(result)
	h.assert_eq(result.warning.count, 2)
	h.assert_eq(result.warning.unit, "w")
end)

h.test("parses date with month warning", function()
	local result = parser.parseBdayAnn("2026-06-06 +1y -3m")
	h.assert_not_nil(result)
	h.assert_eq(result.warning.count, 3)
	h.assert_eq(result.warning.unit, "m")
end)

h.test("parses date with day-of-week abbreviation", function()
	local result = parser.parseBdayAnn("2026-12-19 Sat +1y -8w")
	h.assert_not_nil(result)
	h.assert_eq(result.year, 2026)
	h.assert_eq(result.month, 12)
	h.assert_eq(result.day, 19)
	h.assert_eq(result.repeater.count, 1)
	h.assert_eq(result.repeater.unit, "y")
	h.assert_eq(result.warning.count, 8)
	h.assert_eq(result.warning.unit, "w")
end)

h.test("parses date with Mon day-of-week", function()
	local result = parser.parseBdayAnn("2026-11-23 Mon +1y -21d")
	h.assert_not_nil(result)
	h.assert_eq(result.year, 2026)
	h.assert_eq(result.month, 11)
	h.assert_eq(result.day, 23)
	h.assert_eq(result.warning.count, 21)
	h.assert_eq(result.warning.unit, "d")
end)

h.test("returns nil for invalid content", function()
	h.assert_nil(parser.parseBdayAnn(nil))
	h.assert_nil(parser.parseBdayAnn("not a date"))
	h.assert_nil(parser.parseBdayAnn(""))
end)

h.test("parses bare date without repeater or warning", function()
	local result = parser.parseBdayAnn("1998-01-27")
	h.assert_not_nil(result)
	h.assert_eq(result.year, 1998)
	h.assert_eq(result.month, 1)
	h.assert_eq(result.day, 27)
	h.assert_nil(result.repeater)
	h.assert_nil(result.warning)
end)

-- ============================================================
h.describe("parser.extractOriginalEventYear")
-- ============================================================

h.test("extracts year from text before @ann tag", function()
	local line = "- [ ] Cervinia, Italy Snowboarding - 2009-02-22 @ann(2026-02-22 +1y -14d) ^abc"
	h.assert_eq(parser.extractOriginalEventYear(line), 2009)
end)

h.test("extracts year from text before @bday tag", function()
	local line = "- [ ] Mom's Birthday - 1951-06-06 @bday(2026-06-06 +1y -3m)"
	h.assert_eq(parser.extractOriginalEventYear(line), 1951)
end)

h.test("extracts recent year from text before @ann tag", function()
	local line = "- [ ] Started at Blackpanda - 2023-04-17 @ann(2026-04-17 +1y)"
	h.assert_eq(parser.extractOriginalEventYear(line), 2023)
end)

h.test("returns nil when no original date in text", function()
	local line = "- [ ] Some task @ann(2026-02-22 +1y -14d)"
	h.assert_nil(parser.extractOriginalEventYear(line))
end)

h.test("returns nil for lines without @ann or @bday", function()
	local line = "- [ ] Regular task @do(2026-01-15)"
	h.assert_nil(parser.extractOriginalEventYear(line))
end)

h.test("handles line with date in text but no tag", function()
	local line = "- [ ] Meeting on 2026-03-15 #work"
	h.assert_nil(parser.extractOriginalEventYear(line))
end)

-- ============================================================
h.describe("parser.getOrdinal")
-- ============================================================

h.test("returns correct ordinals for 1st, 2nd, 3rd", function()
	h.assert_eq(parser.getOrdinal(1), "1st")
	h.assert_eq(parser.getOrdinal(2), "2nd")
	h.assert_eq(parser.getOrdinal(3), "3rd")
end)

h.test("returns 'th' for 4-20", function()
	h.assert_eq(parser.getOrdinal(4), "4th")
	h.assert_eq(parser.getOrdinal(10), "10th")
	h.assert_eq(parser.getOrdinal(11), "11th")
	h.assert_eq(parser.getOrdinal(12), "12th")
	h.assert_eq(parser.getOrdinal(13), "13th")
	h.assert_eq(parser.getOrdinal(20), "20th")
end)

h.test("returns correct ordinals for 21st, 22nd, 23rd", function()
	h.assert_eq(parser.getOrdinal(21), "21st")
	h.assert_eq(parser.getOrdinal(22), "22nd")
	h.assert_eq(parser.getOrdinal(23), "23rd")
end)

h.test("returns 'th' for 111, 112, 113", function()
	h.assert_eq(parser.getOrdinal(111), "111th")
	h.assert_eq(parser.getOrdinal(112), "112th")
	h.assert_eq(parser.getOrdinal(113), "113th")
end)

h.test("handles 0", function()
	h.assert_eq(parser.getOrdinal(0), "0th")
end)

-- ============================================================
h.describe("parser.extractTaskText")
-- ============================================================

h.test("strips checkbox, @ann tag, and taskId", function()
	local line = "- [ ] Cervinia, Italy Snowboarding - 2009-02-22 @ann(2026-02-22 +1y -14d) ^a3f7b2"
	local text = parser.extractTaskText(line)
	h.assert_eq(text, "Cervinia, Italy Snowboarding - 2009-02-22")
end)

h.test("strips checkbox and @bday tag", function()
	local line = "- [ ] Mom's Birthday - 1951-06-06 @bday(2026-06-06 +1y -3m)"
	local text = parser.extractTaskText(line)
	h.assert_eq(text, "Mom's Birthday - 1951-06-06")
end)

h.test("strips @do and @due tags", function()
	local line = "- [ ] Buy groceries @do(2026-01-25) @due(2026-01-30) #work"
	local text = parser.extractTaskText(line)
	h.assert_eq(text, "Buy groceries #work")
end)

h.test("strips @done tag from completed task", function()
	local line = "- [/] Completed task @done(2026-01-28) #work"
	local text = parser.extractTaskText(line)
	h.assert_eq(text, "Completed task #work")
end)

-- ============================================================
h.describe("parser.extractBday / parser.extractAnn")
-- ============================================================

h.test("extractBday finds @bday content", function()
	local line = "- [ ] Mom's Birthday - 1951-06-06 @bday(2026-06-06 +1y -3m)"
	h.assert_eq(parser.extractBday(line), "2026-06-06 +1y -3m")
end)

h.test("extractAnn finds @ann content", function()
	local line = "- [ ] Cervinia - 2009-02-22 @ann(2026-02-22 +1y -14d) ^abc"
	h.assert_eq(parser.extractAnn(line), "2026-02-22 +1y -14d")
end)

h.test("extractBday returns nil when no @bday", function()
	local line = "- [ ] Regular task @do(2026-01-15)"
	h.assert_nil(parser.extractBday(line))
end)

h.test("extractAnn returns nil when no @ann", function()
	local line = "- [ ] Regular task @do(2026-01-15)"
	h.assert_nil(parser.extractAnn(line))
end)

h.test("extractAnn does not match @add tag", function()
	local line = "- [ ] Task @add(2026-01-15)"
	h.assert_nil(parser.extractAnn(line))
end)

-- ============================================================
h.describe("parser.setReservedTag")
-- ============================================================

h.test("updates existing @ann tag", function()
	local line = "- [ ] Text @ann(2026-02-22 +1y -14d) ^abc"
	local result = parser.setReservedTag(line, "ann", "2027-02-22 +1y -14d")
	h.assert_eq(result, "- [ ] Text @ann(2027-02-22 +1y -14d) ^abc")
end)

h.test("updates existing @bday tag", function()
	local line = "- [ ] Birthday @bday(2026-01-27 +1y)"
	local result = parser.setReservedTag(line, "bday", "2027-01-27 +1y")
	h.assert_eq(result, "- [ ] Birthday @bday(2027-01-27 +1y)")
end)

h.test("adds new tag before taskId when tag doesn't exist", function()
	local line = "- [ ] Task ^abc"
	local result = parser.setReservedTag(line, "ann", "2026-02-22 +1y")
	h.assert_contains(result, "@ann(2026-02-22 +1y)")
	h.assert_contains(result, "^abc")
end)

h.test("adds new tag at end when no taskId", function()
	local line = "- [ ] Task"
	local result = parser.setReservedTag(line, "ann", "2026-02-22 +1y")
	h.assert_eq(result, "- [ ] Task @ann(2026-02-22 +1y)")
end)

-- ============================================================
h.describe("parser.isTask / parser.getTaskStatus")
-- ============================================================

h.test("recognizes open task", function()
	h.assert_true(parser.isTask("- [ ] Open task"))
	h.assert_eq(parser.getTaskStatus("- [ ] Open task"), "open")
end)

h.test("recognizes done task", function()
	h.assert_true(parser.isTask("- [/] Done task"))
	h.assert_eq(parser.getTaskStatus("- [/] Done task"), "done")
end)

h.test("recognizes killed task", function()
	h.assert_true(parser.isTask("- [X] Killed task"))
	h.assert_eq(parser.getTaskStatus("- [X] Killed task"), "killed")
end)

h.test("does not match non-task lines", function()
	h.assert_false(parser.isTask("# Header"))
	h.assert_false(parser.isTask("Regular paragraph"))
	h.assert_false(parser.isTask("- List item without checkbox"))
end)

-- ============================================================
h.describe("parser.subtractWarningPeriod")
-- ============================================================

h.test("subtracts days", function()
	local result = parser.subtractWarningPeriod(
		{ year = 2026, month = 2, day = 22 },
		{ count = 14, unit = "d" }
	)
	h.assert_eq(result.year, 2026)
	h.assert_eq(result.month, 2)
	h.assert_eq(result.day, 8)
end)

h.test("subtracts weeks", function()
	local result = parser.subtractWarningPeriod(
		{ year = 2026, month = 2, day = 22 },
		{ count = 2, unit = "w" }
	)
	h.assert_eq(result.year, 2026)
	h.assert_eq(result.month, 2)
	h.assert_eq(result.day, 8)
end)

h.test("crosses month boundary", function()
	local result = parser.subtractWarningPeriod(
		{ year = 2026, month = 3, day = 5 },
		{ count = 21, unit = "d" }
	)
	h.assert_eq(result.year, 2026)
	h.assert_eq(result.month, 2)
	h.assert_eq(result.day, 12)
end)

-- ============================================================
h.describe("parser.extractInbox / parser.extractIn / parser.isInbox")
-- ============================================================

h.test("extractInbox finds @inbox(date) content", function()
	local line = "- [ ] Buy groceries @inbox(2026-02-13)"
	h.assert_eq(parser.extractInbox(line), "2026-02-13")
end)

h.test("extractInbox detects bare @inbox", function()
	local line = "- [ ] Buy groceries @inbox"
	h.assert_eq(parser.extractInbox(line), true)
end)

h.test("extractInbox detects bare @inbox mid-line", function()
	local line = "- [ ] Buy groceries @inbox #errands"
	h.assert_eq(parser.extractInbox(line), true)
end)

h.test("extractInbox returns nil when no @inbox", function()
	local line = "- [ ] Regular task @do(2026-01-15)"
	h.assert_nil(parser.extractInbox(line))
end)

h.test("extractIn finds @in(date) content", function()
	local line = "- [ ] Task @in(2026-02-13)"
	h.assert_eq(parser.extractIn(line), "2026-02-13")
end)

h.test("extractIn detects bare @in", function()
	local line = "- [ ] Task @in"
	h.assert_eq(parser.extractIn(line), true)
end)

h.test("extractIn does not match @inbox", function()
	local line = "- [ ] Task @inbox(2026-02-13)"
	h.assert_nil(parser.extractIn(line))
end)

h.test("extractIn does not match @info or similar", function()
	local line = "- [ ] Task @info"
	h.assert_nil(parser.extractIn(line))
end)

h.test("isInbox returns true for @inbox", function()
	h.assert_true(parser.isInbox("- [ ] Task @inbox"))
end)

h.test("isInbox returns true for @in", function()
	h.assert_true(parser.isInbox("- [ ] Task @in"))
end)

h.test("isInbox returns true for @inbox(date)", function()
	h.assert_true(parser.isInbox("- [ ] Task @inbox(2026-02-13)"))
end)

h.test("isInbox returns false for regular task", function()
	h.assert_false(parser.isInbox("- [ ] Regular task @do(2026-01-15)"))
end)

h.test("extractTaskText strips @inbox tag", function()
	local line = "- [ ] Buy groceries @inbox(2026-02-13) #errands"
	local text = parser.extractTaskText(line)
	h.assert_eq(text, "Buy groceries #errands")
end)

h.test("extractTaskText strips bare @inbox", function()
	local line = "- [ ] Buy groceries @inbox #errands"
	local text = parser.extractTaskText(line)
	h.assert_eq(text, "Buy groceries #errands")
end)

h.test("extractTaskText strips bare @in", function()
	local line = "- [ ] Quick task @in"
	local text = parser.extractTaskText(line)
	h.assert_eq(text, "Quick task")
end)

-- ============================================================
h.describe("parser.generateTaskId")
-- ============================================================

h.test("returns a 6-character hex string", function()
	local id = parser.generateTaskId()
	h.assert_eq(#id, 6)
	h.assert_true(id:match("^%x+$") ~= nil, "Should be all hex chars: " .. id)
end)

h.test("generates different IDs on successive calls", function()
	local id1 = parser.generateTaskId()
	local id2 = parser.generateTaskId()
	h.assert_true(id1 ~= id2, "Two generated IDs should differ")
end)

-- ============================================================
h.describe("parser.extractTaskId")
-- ============================================================

h.test("extracts hex taskId", function()
	local line = "- [ ] Task ^a3f7b2"
	h.assert_eq(parser.extractTaskId(line), "a3f7b2")
end)

h.test("extracts legacy numeric taskId", function()
	local line = "- [ ] Task ^20260214080626"
	h.assert_eq(parser.extractTaskId(line), "20260214080626")
end)

-- Print summary
return h.summary()
