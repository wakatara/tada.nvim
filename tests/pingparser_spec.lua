-- tests/pingparser_spec.lua
-- Tests for tada pingparser functions
-- Run: nvim --headless -l tests/pingparser_spec.lua

-- Add plugin to runtimepath so require works
vim.opt.runtimepath:prepend(vim.fn.getcwd())

local h = require("tests.helpers")
local pingparser = require("tada.pingparser")

-- ============================================================
h.describe("pingparser.extractPing")
-- ============================================================

h.test("extracts week from heading with @ping", function()
	h.assert_eq(pingparser.extractPing("# Felicia @ping(2026-W09)"), "2026-W09")
end)

h.test("extracts week from heading with extra text", function()
	h.assert_eq(pingparser.extractPing("# Mom and Dad @ping(2026-W12) some notes"), "2026-W12")
end)

h.test("returns nil for line without @ping", function()
	h.assert_nil(pingparser.extractPing("# Curt"))
end)

h.test("returns nil for nil input", function()
	h.assert_nil(pingparser.extractPing(nil))
end)

h.test("returns nil for empty string", function()
	h.assert_nil(pingparser.extractPing(""))
end)

-- ============================================================
h.describe("pingparser.extractName")
-- ============================================================

h.test("extracts name from heading", function()
	h.assert_eq(pingparser.extractName("# Felicia @ping(2026-W09)"), "Felicia")
end)

h.test("extracts multi-word name", function()
	h.assert_eq(pingparser.extractName("# Mom and Dad @ping(2026-W12)"), "Mom and Dad")
end)

h.test("returns nil without @ping", function()
	h.assert_nil(pingparser.extractName("# Curt"))
end)

-- ============================================================
h.describe("pingparser.collectPings")
-- ============================================================

h.test("collects overdue and current pings", function()
	local dir = vim.fn.tempname()
	vim.fn.mkdir(dir, "p")

	-- Overdue file (W07 < W09)
	local f1 = io.open(dir .. "/Alice.md", "w")
	f1:write("---\ntype: prm\n---\n\n# Alice @ping(2026-W07)\n\n## Log\n")
	f1:close()

	-- Current week file (W09 == W09)
	local f2 = io.open(dir .. "/Bob.md", "w")
	f2:write("---\ntype: prm\n---\n\n# Bob @ping(2026-W09)\n\n## Log\n")
	f2:close()

	-- Future file (W12 > W09) — should NOT appear
	local f3 = io.open(dir .. "/Charlie.md", "w")
	f3:write("---\ntype: prm\n---\n\n# Charlie @ping(2026-W12)\n\n## Log\n")
	f3:close()

	local items = pingparser.collectPings({ dir }, "2026-W09")

	h.assert_eq(#items, 2, "should collect 2 pings (overdue + current)")
	-- Overdue first
	h.assert_eq(items[1].name, "Alice")
	h.assert_true(items[1].isOverdue)
	h.assert_eq(items[1].weeksOverdue, 2)
	-- Current second
	h.assert_eq(items[2].name, "Bob")
	h.assert_false(items[2].isOverdue)

	-- Cleanup
	os.remove(dir .. "/Alice.md")
	os.remove(dir .. "/Bob.md")
	os.remove(dir .. "/Charlie.md")
	vim.fn.delete(dir, "rf")
end)

h.test("skips files without @ping", function()
	local dir = vim.fn.tempname()
	vim.fn.mkdir(dir, "p")

	local f1 = io.open(dir .. "/NoPing.md", "w")
	f1:write("---\ntype: prm\n---\n\n# NoPing\n\n## Log\n")
	f1:close()

	local items = pingparser.collectPings({ dir }, "2026-W09")
	h.assert_eq(#items, 0)

	os.remove(dir .. "/NoPing.md")
	vim.fn.delete(dir, "rf")
end)

-- ============================================================
h.describe("pingparser.shiftPingWeek")
-- ============================================================

h.test("shifts ping forward by 1 week", function()
	local path = h.create_temp_file("---\ntype: prm\n---\n\n# Alice @ping(2026-W09)\n\n## Log\n")

	local ok = pingparser.shiftPingWeek(path, 5, 1)
	h.assert_true(ok)

	local content = h.read_file(path)
	h.assert_contains(content, "@ping(2026-W10)")

	h.cleanup(path)
end)

h.test("shifts ping backward by 2 weeks", function()
	local path = h.create_temp_file("---\ntype: prm\n---\n\n# Alice @ping(2026-W09)\n\n## Log\n")

	local ok = pingparser.shiftPingWeek(path, 5, -2)
	h.assert_true(ok)

	local content = h.read_file(path)
	h.assert_contains(content, "@ping(2026-W07)")

	h.cleanup(path)
end)

h.test("shifts ping forward by 4 weeks across year boundary", function()
	local path = h.create_temp_file("---\ntype: prm\n---\n\n# Alice @ping(2026-W51)\n\n## Log\n")

	local ok = pingparser.shiftPingWeek(path, 5, 4)
	h.assert_true(ok)

	local content = h.read_file(path)
	h.assert_contains(content, "@ping(2027-W")

	h.cleanup(path)
end)

-- ============================================================
h.describe("pingparser.setPingWeek")
-- ============================================================

h.test("sets ping to specific week", function()
	local path = h.create_temp_file("---\ntype: prm\n---\n\n# Alice @ping(2026-W09)\n\n## Log\n")

	local ok = pingparser.setPingWeek(path, 5, "2026-W20")
	h.assert_true(ok)

	local content = h.read_file(path)
	h.assert_contains(content, "@ping(2026-W20)")

	h.cleanup(path)
end)

h.test("rejects invalid week format", function()
	local path = h.create_temp_file("---\ntype: prm\n---\n\n# Alice @ping(2026-W09)\n\n## Log\n")

	local ok = pingparser.setPingWeek(path, 5, "week12")
	h.assert_false(ok)

	h.cleanup(path)
end)

-- ============================================================
h.describe("pingparser.addPeepsLog")
-- ============================================================

h.test("adds log entry after ## Log heading", function()
	local path = h.create_temp_file("---\ntype: prm\n---\n\n# Alice @ping(2026-W09)\n\n## Log\n\n## Deets\n")

	local ok = pingparser.addPeepsLog(path, "Called to catch up")
	h.assert_true(ok)

	local content = h.read_file(path)
	h.assert_contains(content, "Called to catch up")
	h.assert_matches(content, "%d%d%d%d%-%d%d%-%d%d: Called to catch up")
	-- Log should appear before ## Deets
	local logPos = content:find("Called to catch up")
	local deetsPos = content:find("## Deets")
	h.assert_true(logPos < deetsPos, "log entry should be before ## Deets")

	h.cleanup(path)
end)

h.test("prepends new entries (newest first)", function()
	local path = h.create_temp_file("---\ntype: prm\n---\n\n# Alice @ping(2026-W09)\n\n## Log\n\n- 2026-01-01: Old entry\n\n## Deets\n")

	local ok = pingparser.addPeepsLog(path, "New entry")
	h.assert_true(ok)

	local content = h.read_file(path)
	local newPos = content:find("New entry")
	local oldPos = content:find("Old entry")
	h.assert_true(newPos < oldPos, "new entry should be before old entry")

	h.cleanup(path)
end)

h.test("rejects empty text", function()
	local path = h.create_temp_file("# Alice @ping(2026-W09)\n\n## Log\n")
	h.assert_false(pingparser.addPeepsLog(path, ""))
	h.assert_false(pingparser.addPeepsLog(path, nil))
	h.cleanup(path)
end)

return h.summary()
