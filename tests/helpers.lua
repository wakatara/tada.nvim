-- tests/helpers.lua
-- Test helpers and simple assertion framework for tada.nvim tests
-- Run tests with: nvim --headless -l tests/run_tests.lua

local helpers = {}

-- Test tracking
helpers.tests = {}
helpers.passed = 0
helpers.failed = 0
helpers.errors = {}

-- Terminal colors
local RED = "\27[31m"
local GREEN = "\27[32m"
local YELLOW = "\27[33m"
local RESET = "\27[0m"
local BOLD = "\27[1m"

---Register and run a test
---@param name string Test name
---@param fn function Test function
function helpers.test(name, fn)
	table.insert(helpers.tests, name)
	local ok, err = pcall(fn)
	if ok then
		helpers.passed = helpers.passed + 1
		io.write(GREEN .. "  ✓ " .. RESET .. name .. "\n")
	else
		helpers.failed = helpers.failed + 1
		table.insert(helpers.errors, { name = name, err = err })
		io.write(RED .. "  ✗ " .. RESET .. name .. "\n")
		io.write(RED .. "    " .. tostring(err) .. RESET .. "\n")
	end
end

---Print a section header
---@param name string Section name
function helpers.describe(name)
	io.write("\n" .. BOLD .. name .. RESET .. "\n")
end

---Assert equality
---@param actual any
---@param expected any
---@param msg string|nil
function helpers.assert_eq(actual, expected, msg)
	if actual ~= expected then
		local message = string.format(
			"Expected %s but got %s",
			vim.inspect(expected),
			vim.inspect(actual)
		)
		if msg then
			message = msg .. ": " .. message
		end
		error(message, 2)
	end
end

---Assert truthiness
---@param value any
---@param msg string|nil
function helpers.assert_true(value, msg)
	if not value then
		error(msg or "Expected truthy value, got " .. tostring(value), 2)
	end
end

---Assert falsiness
---@param value any
---@param msg string|nil
function helpers.assert_false(value, msg)
	if value then
		error(msg or "Expected falsy value, got " .. tostring(value), 2)
	end
end

---Assert nil
---@param value any
---@param msg string|nil
function helpers.assert_nil(value, msg)
	if value ~= nil then
		error(msg or "Expected nil, got " .. vim.inspect(value), 2)
	end
end

---Assert not nil
---@param value any
---@param msg string|nil
function helpers.assert_not_nil(value, msg)
	if value == nil then
		error(msg or "Expected non-nil value", 2)
	end
end

---Assert string contains substring
---@param str string
---@param substr string
---@param msg string|nil
function helpers.assert_contains(str, substr, msg)
	if not str:find(substr, 1, true) then
		error(msg or string.format("Expected %q to contain %q", str, substr), 2)
	end
end

---Assert string matches pattern
---@param str string
---@param pattern string
---@param msg string|nil
function helpers.assert_matches(str, pattern, msg)
	if not str:match(pattern) then
		error(msg or string.format("Expected %q to match pattern %q", str, pattern), 2)
	end
end

---Create a temp file with given content and return its path
---@param content string File content
---@return string path Temp file path
function helpers.create_temp_file(content)
	local path = os.tmpname()
	local f = io.open(path, "w")
	f:write(content)
	f:close()
	return path
end

---Read a file's content
---@param path string File path
---@return string content
function helpers.read_file(path)
	local f = io.open(path, "r")
	if not f then
		return ""
	end
	local content = f:read("*a")
	f:close()
	return content
end

---Clean up a temp file
---@param path string File path
function helpers.cleanup(path)
	os.remove(path)
end

---Print test summary
function helpers.summary()
	local total = helpers.passed + helpers.failed
	io.write("\n" .. BOLD .. string.rep("─", 50) .. RESET .. "\n")
	io.write(string.format(
		"%s%d passed%s, %s%d failed%s (out of %d)\n",
		GREEN,
		helpers.passed,
		RESET,
		helpers.failed > 0 and RED or GREEN,
		helpers.failed,
		RESET,
		total
	))

	if #helpers.errors > 0 then
		io.write("\n" .. RED .. BOLD .. "Failures:" .. RESET .. "\n")
		for _, e in ipairs(helpers.errors) do
			io.write(RED .. "  " .. e.name .. ": " .. tostring(e.err) .. RESET .. "\n")
		end
	end

	io.write("\n")
	return helpers.failed == 0
end

return helpers
