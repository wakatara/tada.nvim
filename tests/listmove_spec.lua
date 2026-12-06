-- tests/listmove_spec.lua
-- S-Up/S-Down list item moves: swapping siblings, carrying children,
-- renumbering ordered lists, and staying inside the list.
-- Run: nvim --headless -l tests/run_tests.lua

vim.opt.runtimepath:prepend(vim.fn.getcwd())

local h = require("tests.helpers")
local lm = require("tada.listmove")

local function move(lines, row, dir)
	local out, newRow = lm.moveLines(lines, row, dir)
	if not out then
		return nil
	end
	return table.concat(out, "\n"), newRow
end

h.describe("parseItem")

h.test("recognises bullets, ordinals and tasks", function()
	h.assert_eq(lm.parseItem("- a").bullet, "-")
	h.assert_eq(lm.parseItem("  * a").indent, 2)
	h.assert_eq(lm.parseItem("+ a").bullet, "+")
	h.assert_eq(lm.parseItem("12. a").num, 12)
	h.assert_eq(lm.parseItem("3) a").delim, ")")
	h.assert_eq(lm.parseItem("- [ ] task @do(2030-01-01)").bullet, "-")
	h.assert_nil(lm.parseItem("---"))
	h.assert_nil(lm.parseItem("-not a bullet"))
	h.assert_nil(lm.parseItem("plain text"))
end)

h.describe("bullet lists")

h.test("moves an item up and down", function()
	local l = { "- a", "- b", "- c" }
	local s, r = move(l, 2, -1)
	h.assert_eq(s, "- b\n- a\n- c")
	h.assert_eq(r, 1)
	s, r = move(l, 2, 1)
	h.assert_eq(s, "- a\n- c\n- b")
	h.assert_eq(r, 3)
end)

h.test("stops at the edges of the list", function()
	local l = { "Intro", "- a", "- b", "", "Outro" }
	h.assert_nil(move(l, 2, -1))
	h.assert_nil(move(l, 3, 1))
end)

h.test("children and wrapped lines move with their item", function()
	local l = { "- a", "  - a1", "    more", "- b", "  - b1" }
	local s, r = move(l, 4, -1)
	h.assert_eq(s, "- b\n  - b1\n- a\n  - a1\n    more")
	h.assert_eq(r, 1)
	s, r = move(l, 1, 1)
	h.assert_eq(s, "- b\n  - b1\n- a\n  - a1\n    more")
	h.assert_eq(r, 3)
end)

h.test("a nested item stays under its parent", function()
	local l = { "- a", "  - a1", "  - a2", "- b", "  - b1" }
	h.assert_eq((move(l, 3, -1)), "- a\n  - a2\n  - a1\n- b\n  - b1")
	h.assert_nil(move(l, 3, 1)) -- would leave its parent
	h.assert_nil(move(l, 5, -1))
end)

h.test("different bullet characters are different lists", function()
	h.assert_nil(move({ "- a", "* b" }, 2, -1))
end)

h.test("blank lines between items stay where they are", function()
	local l = { "- a", "", "- b" }
	h.assert_eq((move(l, 3, -1)), "- b\n\n- a")
end)

h.test("task lines move like any bullet", function()
	local l = { "- [ ] one @do(2030-01-01)", "- [/] two @done(2030-01-02)" }
	h.assert_eq((move(l, 2, -1)), "- [/] two @done(2030-01-02)\n- [ ] one @do(2030-01-01)")
end)

h.test("nothing moves inside a fenced code block", function()
	h.assert_nil(move({ "```", "- a", "- b", "```" }, 3, -1))
end)

h.describe("ordered lists")

h.test("moving up swaps numbers and renumbers", function()
	local s, r = move({ "1. a", "2. b", "3. c" }, 3, -1)
	h.assert_eq(s, "1. a\n2. c\n3. b")
	h.assert_eq(r, 2)
end)

h.test("moving down swaps numbers and renumbers", function()
	local s, r = move({ "1. a", "2. b", "3. c" }, 1, 1)
	h.assert_eq(s, "1. b\n2. a\n3. c")
	h.assert_eq(r, 2)
end)

h.test("fixes out-of-order numbers and keeps the starting number", function()
	h.assert_eq((move({ "4. a", "4. b", "9. c" }, 2, 1)), "4. a\n5. c\n6. b")
	h.assert_eq((move({ "1) a", "1) b" }, 2, -1)), "1) b\n2) a")
end)

h.test("nested ordered list renumbers on its own", function()
	local l = { "1. a", "   1. x", "   2. y", "2. b" }
	h.assert_eq((move(l, 3, -1)), "1. a\n   1. y\n   2. x\n2. b")
	h.assert_eq((move(l, 4, -1)), "1. b\n2. a\n   1. x\n   2. y")
end)

h.test("crossing 9 to 10 widens the number", function()
	local l = {}
	for i = 1, 10 do
		l[i] = i .. ". item" .. i
	end
	local s = move(l, 10, -1)
	h.assert_contains(s, "9. item10\n10. item9")
end)

h.describe("in a buffer")

h.test("moveItem edits the buffer, follows the cursor, one undo step", function()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_set_current_buf(buf)
	vim.bo[buf].undolevels = 100
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "1. a", "2. b", "3. c" })
	vim.cmd("let &undolevels = &undolevels") -- close the setup undo block
	vim.api.nvim_win_set_cursor(0, { 3, 3 })
	h.assert_true(lm.moveItem(-1))
	h.assert_eq(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "|"), "1. a|2. c|3. b")
	h.assert_eq(vim.api.nvim_win_get_cursor(0)[1], 2)
	vim.cmd("silent undo")
	h.assert_eq(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "|"), "1. a|2. b|3. c")
	-- not on an item: report false so the key falls back to cursor motion
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "text", "- a" })
	vim.api.nvim_win_set_cursor(0, { 1, 0 })
	h.assert_false(lm.moveItem(1))
	-- on an item at the edge: handled (true), nothing changes
	vim.api.nvim_win_set_cursor(0, { 2, 0 })
	h.assert_true(lm.moveItem(1))
	h.assert_eq(vim.api.nvim_win_get_cursor(0)[1], 2)
	vim.api.nvim_buf_delete(buf, { force = true })
end)

h.test("S-Up/S-Down rule: a date shifts only when the cursor is on its tag", function()
	local actions = require("tada.actions")
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_set_current_buf(buf)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "- [ ] a @do(2030-01-08)", "- [ ] b" })
	vim.api.nvim_win_set_cursor(0, { 1, 2 }) -- on the checkbox, not the date
	h.assert_false(actions.shiftDateAtCursor(-7, true))
	vim.api.nvim_win_set_cursor(0, { 1, 12 }) -- inside @do(...)
	h.assert_true(actions.shiftDateAtCursor(-7, true))
	h.assert_eq(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1], "- [ ] a @do(2030-01-01)")
	vim.api.nvim_buf_delete(buf, { force = true })
end)

return h.summary()
