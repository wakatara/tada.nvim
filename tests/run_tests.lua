-- tests/run_tests.lua
-- Test runner for tada.nvim
-- Usage: cd ~/Code/Projects/tada && nvim --headless -l tests/run_tests.lua

-- Setup: Add plugin dir to rtp
vim.opt.runtimepath:prepend(vim.fn.getcwd())

-- Suppress vim.notify during tests (capture instead)
local notifications = {}
vim.notify = function(msg, level)
	table.insert(notifications, { msg = msg, level = level })
end

io.write("\n══════════════════════════════════════════════════\n")
io.write("  tada.nvim test suite\n")
io.write("══════════════════════════════════════════════════\n")

local all_passed = true

-- Run parser tests
io.write("\n▶ Parser Tests\n")
package.loaded["tests.helpers"] = nil -- Reset helpers state
local parser_ok = dofile("tests/parser_spec.lua")
if not parser_ok then
	all_passed = false
end

-- Run actions tests
io.write("\n▶ Actions Tests\n")
package.loaded["tests.helpers"] = nil -- Reset helpers state
local actions_ok = dofile("tests/actions_spec.lua")
if not actions_ok then
	all_passed = false
end

-- Run agenda tests
io.write("\n▶ Agenda Tests\n")
package.loaded["tests.helpers"] = nil -- Reset helpers state
local agenda_ok = dofile("tests/agenda_spec.lua")
if not agenda_ok then
	all_passed = false
end

-- Run calendar tests
io.write("\n▶ Calendar Tests\n")
package.loaded["tests.helpers"] = nil -- Reset helpers state
local calendar_ok = dofile("tests/calendar_spec.lua")
if not calendar_ok then
	all_passed = false
end

-- Run list move tests
io.write("\n▶ List Move Tests\n")
package.loaded["tests.helpers"] = nil -- Reset helpers state
local listmove_ok = dofile("tests/listmove_spec.lua")
if not listmove_ok then
	all_passed = false
end

-- Run pingparser tests
io.write("\n▶ Pingparser Tests\n")
package.loaded["tests.helpers"] = nil -- Reset helpers state
local pingparser_ok = dofile("tests/pingparser_spec.lua")
if not pingparser_ok then
	all_passed = false
end

-- Final result
io.write("\n══════════════════════════════════════════════════\n")
if all_passed then
	io.write("  \27[32mAll test suites passed!\27[0m\n")
else
	io.write("  \27[31mSome tests failed.\27[0m\n")
end
io.write("══════════════════════════════════════════════════\n\n")

-- Exit with appropriate code
vim.cmd("qa!")
