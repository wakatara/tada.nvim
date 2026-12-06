-- tests/actions_spec.lua
-- Tests for tada actions (done, kill, reopen) with @bday/@ann handling
-- Run: nvim --headless -l tests/run_tests.lua

-- Add plugin to runtimepath so require works
vim.opt.runtimepath:prepend(vim.fn.getcwd())

local h = require("tests.helpers")
local parser = require("tada.parser")
local common = require("tada.common")
local tasklog = require("tada.tasklog")
local config = require("tada.config")

-- Helper: set up an isolated taskLogsDir for a test.
-- Returns the dir path and a cleanup function.
local function setupLogsDir(srcPath)
	local logsDir = vim.fn.tempname()
	vim.fn.mkdir(logsDir, "p")
	config.initConfig({ agendaFiles = { srcPath }, taskLogsDir = logsDir })
	return logsDir, function()
		for _, f in ipairs(vim.fn.glob(logsDir .. "/*", false, true)) do
			vim.fn.delete(f)
		end
		vim.fn.delete(logsDir, "d")
	end
end

-- Helper: find the single external log file for a task ID under a logsDir.
-- Returns nil if zero or more than one match.
local function findExternalLogFile(logsDir, taskId)
	local matches = vim.fn.glob(logsDir .. "/" .. taskId .. "-*.md", false, true)
	if #matches == 0 then
		-- Try id-only filename (no slug)
		matches = vim.fn.glob(logsDir .. "/" .. taskId .. ".md", false, true)
	end
	if #matches ~= 1 then
		return nil
	end
	return matches[1]
end

-- ============================================================
h.describe("@ann done: date increment logic")
-- ============================================================

h.test("increments year by 1 for +1y repeater", function()
	local content = "2026-02-22 +1y -14d"
	local info = parser.parseBdayAnn(content)
	h.assert_not_nil(info)

	-- Simulate the increment logic from doneTask
	local newYear, newMonth, newDay = info.year, info.month, info.day
	local repeatCount = info.repeater and info.repeater.count or 1
	local repeatUnit = info.repeater and info.repeater.unit or "y"

	if repeatUnit == "y" then
		newYear = newYear + repeatCount
	end

	h.assert_eq(newYear, 2027)
	h.assert_eq(newMonth, 2)
	h.assert_eq(newDay, 22)
end)

h.test("increments year by 2 for +2y repeater", function()
	local info = parser.parseBdayAnn("2026-06-15 +2y -1w")
	local newYear = info.year + (info.repeater.count)
	h.assert_eq(newYear, 2028)
end)

h.test("defaults to +1y when no repeater specified", function()
	local info = parser.parseBdayAnn("2026-01-27")
	local repeatCount = info.repeater and info.repeater.count or 1
	local repeatUnit = info.repeater and info.repeater.unit or "y"
	h.assert_eq(repeatCount, 1)
	h.assert_eq(repeatUnit, "y")
end)

h.test("builds correct new tag content after increment", function()
	local tagContent = "2026-02-22 +1y -14d"
	local info = parser.parseBdayAnn(tagContent)

	local newYear = info.year + 1
	local newDateStr = string.format("%04d-%02d-%02d", newYear, info.month, info.day)
	local rest = tagContent:sub(11) -- everything after YYYY-MM-DD
	local newContent = newDateStr .. rest

	h.assert_eq(newContent, "2027-02-22 +1y -14d")
end)

h.test("preserves tag content when no warning", function()
	local tagContent = "2026-05-25 +1y"
	local info = parser.parseBdayAnn(tagContent)

	local newYear = info.year + 1
	local newDateStr = string.format("%04d-%02d-%02d", newYear, info.month, info.day)
	local rest = tagContent:sub(11)
	local newContent = newDateStr .. rest

	h.assert_eq(newContent, "2027-05-25 +1y")
end)

h.test("preserves day-of-week in tag content", function()
	local tagContent = "2026-12-19 Sat +1y -8w"
	local rest = tagContent:sub(11) -- " Sat +1y -8w"
	h.assert_eq(rest, " Sat +1y -8w")

	-- Check dayAbbrev detection
	local dayAbbrev = rest:match("^%s+(%a%a%a)%s")
	h.assert_eq(dayAbbrev, "Sat")
end)

-- ============================================================
h.describe("@ann done: ordinal calculation with original year")
-- ============================================================

h.test("calculates correct ordinal from original year in text", function()
	local line = "- [ ] Cervinia, Italy Snowboarding - 2009-02-22 @ann(2026-02-22 +1y -14d) ^abc"
	local originalYear = parser.extractOriginalEventYear(line)
	h.assert_eq(originalYear, 2009)

	local currentYear = 2026
	local yearsCount = currentYear - originalYear
	h.assert_eq(yearsCount, 17)
	h.assert_eq(parser.getOrdinal(yearsCount), "17th")
end)

h.test("calculates correct ordinal for birthday", function()
	local line = "- [ ] Mom's Birthday - 1951-06-06 @bday(2026-06-06 +1y -3m)"
	local originalYear = parser.extractOriginalEventYear(line)
	h.assert_eq(originalYear, 1951)

	local currentYear = 2026
	local yearsCount = currentYear - originalYear
	h.assert_eq(yearsCount, 75)
	h.assert_eq(parser.getOrdinal(yearsCount), "75th")
end)

h.test("falls back to tag year when no original date in text", function()
	local line = "- [ ] Anniversary @ann(2026-02-22 +1y -14d)"
	local originalYear = parser.extractOriginalEventYear(line)
	h.assert_nil(originalYear)

	-- Fallback: use info.year from parseBdayAnn
	local info = parser.parseBdayAnn("2026-02-22 +1y -14d")
	local currentYear = 2026
	local yearsCount = currentYear - info.year -- 0 (less accurate but functional)
	h.assert_eq(yearsCount, 0)
end)

-- ============================================================
h.describe("@ann done: full file write flow")
-- ============================================================

h.test("increments @ann date in file and adds log", function()
	-- Source file has task only; external log file format puts log content
	-- in <taskLogsDir>/<id>-<slug>.md, with wikilink in source ::: Tada Logs.
	local fileContent = table.concat({
		"# Milestones",
		"",
		"- [ ] Cervinia, Italy Snowboarding - 2009-02-22 @ann(2026-02-22 +1y -14d) ^a3f7b2",
	}, "\n") .. "\n"

	local path = h.create_temp_file(fileContent)
	local logsDir, cleanupLogs = setupLogsDir(path)

	-- Read the file
	local fileLines = common.readFileLines(path)
	h.assert_not_nil(fileLines)

	-- Get the task line (line 3)
	local line = fileLines[3]
	h.assert_true(parser.isTask(line))

	-- Extract @ann tag
	local annStr = parser.extractAnn(line)
	h.assert_eq(annStr, "2026-02-22 +1y -14d")

	-- Parse the tag
	local info = parser.parseBdayAnn(annStr)
	h.assert_not_nil(info)

	-- Increment the date
	local newYear = info.year + 1
	local newDateStr = string.format("%04d-%02d-%02d", newYear, info.month, info.day)
	local rest = annStr:sub(11)
	local newContent = newDateStr .. rest
	h.assert_eq(newContent, "2027-02-22 +1y -14d")

	-- Update the line
	local newLine = parser.setReservedTag(line, "ann", newContent)
	h.assert_contains(newLine, "@ann(2027-02-22 +1y -14d)")
	h.assert_contains(newLine, "- [ ]") -- stays open
	h.assert_contains(newLine, "^a3f7b2") -- keeps task ID

	-- Write updated line
	fileLines[3] = newLine
	h.assert_true(common.writeFileLines(path, fileLines))

	-- Add log entry — writes to external file + adds wikilink to source
	local taskId = "a3f7b2"
	local logMsg = "State: DONE | Cervinia, Italy Snowboarding - 2009-02-22 | 17th anniversary"
	h.assert_true(tasklog.addLogEntry(path, taskId, "done", "2026-02-14", logMsg))

	-- Source file: task line updated; ::: Tada Logs section with wikilink
	local result = h.read_file(path)
	h.assert_contains(result, "@ann(2027-02-22 +1y -14d)")
	h.assert_contains(result, "::: Tada Logs")
	h.assert_contains(result, "^a3f7b2: [[")

	-- External log file: contains the log entry
	local externalPath = findExternalLogFile(logsDir, taskId)
	h.assert_not_nil(externalPath, "expected external log file for task ^" .. taskId)
	local externalContent = h.read_file(externalPath)
	h.assert_contains(externalContent, "# Logs:")
	h.assert_contains(externalContent, "> Task ID: ^a3f7b2")
	h.assert_contains(externalContent, "@done(2026-02-14)")
	h.assert_contains(externalContent, "State: DONE | Cervinia, Italy Snowboarding - 2009-02-22 | 17th anniversary")

	h.cleanup(path)
	cleanupLogs()
end)

h.test("creates log section for task without existing logs", function()
	local fileContent = table.concat({
		"# Tasks",
		"",
		"- [ ] Some anniversary - 2020-03-15 @ann(2026-03-15 +1y -7d)",
	}, "\n") .. "\n"

	local path = h.create_temp_file(fileContent)
	local logsDir, cleanupLogs = setupLogsDir(path)

	-- Simulate done action: write updated date
	local fileLines = common.readFileLines(path)
	local line = fileLines[3]
	local newLine = parser.setReservedTag(line, "ann", "2027-03-15 +1y -7d")

	-- Add task ID
	local taskId = "b2c4e1"
	newLine = newLine .. " ^" .. taskId

	fileLines[3] = newLine
	common.writeFileLines(path, fileLines)

	-- Add log entry (creates Tada Logs section + external log file)
	tasklog.addLogEntry(path, taskId, "done", "2026-03-15", "State: DONE | Some anniversary - 2020-03-15 | 6th anniversary")

	-- Source file: ::: Tada Logs section with wikilink to external file
	local result = h.read_file(path)
	h.assert_contains(result, "@ann(2027-03-15 +1y -7d)")
	h.assert_contains(result, "^" .. taskId)
	h.assert_contains(result, "::: Tada Logs")
	h.assert_contains(result, "^" .. taskId .. ": [[")

	-- External log file: contains the log entry
	local externalPath = findExternalLogFile(logsDir, taskId)
	h.assert_not_nil(externalPath, "expected external log file for task ^" .. taskId)
	local externalContent = h.read_file(externalPath)
	h.assert_contains(externalContent, "> Task ID: ^" .. taskId)
	h.assert_contains(externalContent, "@done(2026-03-15)")
	h.assert_contains(externalContent, "Some anniversary - 2020-03-15 | 6th anniversary")

	h.cleanup(path)
	cleanupLogs()
end)

h.test("task stays open (no [/] or @done) after @ann done", function()
	local fileContent = "- [ ] Anniversary - 2015-06-20 @ann(2026-06-20 +1y -14d) ^aab1c2\n"
	local path = h.create_temp_file(fileContent)

	local fileLines = common.readFileLines(path)
	local line = fileLines[1]

	-- Increment date
	local newLine = parser.setReservedTag(line, "ann", "2027-06-20 +1y -14d")

	-- Verify task stays open
	h.assert_true(parser.isOpen(newLine), "Task should remain open")
	h.assert_false(parser.isDone(newLine), "Task should NOT be done")
	h.assert_false(parser.isKilled(newLine), "Task should NOT be killed")

	-- Verify no @done tag was added
	h.assert_nil(parser.extractDone(newLine), "Should not have @done tag")

	h.cleanup(path)
end)

-- ============================================================
h.describe("@bday done: date increment logic")
-- ============================================================

h.test("increments @bday date correctly", function()
	local line = "- [ ] Vee's Birthday! - 1998-01-27 @bday(2026-01-27 +1y)"
	local bdayStr = parser.extractBday(line)
	h.assert_eq(bdayStr, "2026-01-27 +1y")

	local info = parser.parseBdayAnn(bdayStr)
	h.assert_not_nil(info)

	local newYear = info.year + 1
	local newDateStr = string.format("%04d-%02d-%02d", newYear, info.month, info.day)
	h.assert_eq(newDateStr, "2027-01-27")

	local rest = bdayStr:sub(11)
	local newContent = newDateStr .. rest
	h.assert_eq(newContent, "2027-01-27 +1y")

	local newLine = parser.setReservedTag(line, "bday", newContent)
	h.assert_contains(newLine, "@bday(2027-01-27 +1y)")
end)

h.test("calculates correct birthday ordinal", function()
	local line = "- [ ] Vee's Birthday! - 1998-01-27 @bday(2026-01-27 +1y)"
	local originalYear = parser.extractOriginalEventYear(line)
	h.assert_eq(originalYear, 1998)

	local currentYear = 2026
	local yearsCount = currentYear - originalYear
	h.assert_eq(yearsCount, 28)
	h.assert_eq(parser.getOrdinal(yearsCount), "28th")
end)

-- ============================================================
h.describe("Edge cases")
-- ============================================================

h.test("@ann date with 4-week warning", function()
	local result = parser.parseBdayAnn("2026-12-12 +1y -4w")
	h.assert_not_nil(result)
	h.assert_eq(result.warning.count, 4)
	h.assert_eq(result.warning.unit, "w")
end)

h.test("@ann date with 28-day warning", function()
	local result = parser.parseBdayAnn("2026-08-18 +1y -28d")
	h.assert_not_nil(result)
	h.assert_eq(result.warning.count, 28)
	h.assert_eq(result.warning.unit, "d")
end)

h.test("multiple @ann entries in file don't interfere", function()
	local fileContent = table.concat({
		"# Milestones",
		"",
		"- [ ] Event A - 2009-02-22 @ann(2026-02-22 +1y -14d) ^aa1b2c",
		"- [ ] Event B - 2010-06-15 @ann(2026-06-15 +1y -7d) ^dd3e4f",
	}, "\n") .. "\n"

	local path = h.create_temp_file(fileContent)
	local fileLines = common.readFileLines(path)

	-- Update only Event A
	local lineA = fileLines[3]
	local newLineA = parser.setReservedTag(lineA, "ann", "2027-02-22 +1y -14d")
	fileLines[3] = newLineA

	common.writeFileLines(path, fileLines)

	-- Verify Event A is updated and Event B is unchanged
	local result = h.read_file(path)
	h.assert_contains(result, "@ann(2027-02-22 +1y -14d)")
	h.assert_contains(result, "@ann(2026-06-15 +1y -7d)")

	h.cleanup(path)
end)

h.test("extractDo does not false-match @done", function()
	local line = "- [/] Task @done(2026-01-15)"
	h.assert_nil(parser.extractDo(line), "@do should not match @done")
end)

-- ============================================================
h.describe("Repeating @due done: date advancement and logging")
-- ============================================================

h.test("advances +3m repeater on @due task and stays open", function()
	-- Simulates: - [ ] Plan trips (Q goals) @due(2026-02-15 +3m) ^20260226221518
	local fileContent = table.concat({
		"# Tasks",
		"",
		"- [ ] Plan trips (Q goals) @due(2026-02-15 +3m) ^d4e5f6",
	}, "\n") .. "\n"

	local path = h.create_temp_file(fileContent)

	-- Read and parse the task
	local fileLines = common.readFileLines(path)
	local line = fileLines[3]
	h.assert_true(parser.isTask(line))

	local task = parser.parseTask(line, 3, path)
	h.assert_not_nil(task)
	h.assert_not_nil(task.due, "Should have @due date")
	h.assert_not_nil(task.due.repeater, "Should have repeater")
	h.assert_eq(task.due.repeater.count, 3)
	h.assert_eq(task.due.repeater.unit, "m")
	h.assert_eq(task.due.repeater.type, "+")

	-- Advance the date (same logic as doneTask)
	local nextDue = parser.getNextRepeat(task.due)
	local newDueStr = parser.generateDateTimestamp(nextDue.year, nextDue.month, nextDue.day)
	newDueStr = newDueStr .. " " .. task.due.repeater.original
	local newLine = parser.setReservedTag(line, "due", newDueStr)

	-- Verify: date advanced by 3 months, task stays open
	h.assert_contains(newLine, "@due(2026-05-15 +3m)")
	h.assert_contains(newLine, "- [ ]") -- stays open
	h.assert_contains(newLine, "^d4e5f6") -- keeps task ID

	-- Write and add log
	fileLines[3] = newLine
	h.assert_true(common.writeFileLines(path, fileLines))

	local logsDir, cleanupLogs = setupLogsDir(path)
	local logMsg = "State: DONE | due: 2026-02-15"
	h.assert_true(tasklog.addLogEntry(path, "d4e5f6", "done", "2026-02-27", logMsg))

	-- Source: task line advanced + ::: Tada Logs wikilink
	local result = h.read_file(path)
	h.assert_contains(result, "@due(2026-05-15 +3m)")
	h.assert_contains(result, "::: Tada Logs")
	h.assert_contains(result, "^d4e5f6: [[")

	-- External log file: contains the log entry
	local externalPath = findExternalLogFile(logsDir, "d4e5f6")
	h.assert_not_nil(externalPath, "expected external log file for task ^d4e5f6")
	local externalContent = h.read_file(externalPath)
	h.assert_contains(externalContent, "State: DONE | due: 2026-02-15")
	h.assert_contains(externalContent, "@done(2026-02-27)")

	h.cleanup(path)
	cleanupLogs()
end)

h.test("advances .+1m from-completion repeater on @due task", function()
	-- .+ repeaters restart from completion date, not from original date
	local fileContent = "- [ ] Get Haircut @due(2026-02-23 .+4w) ^aab1c2\n"
	local path = h.create_temp_file(fileContent)

	local fileLines = common.readFileLines(path)
	local line = fileLines[1]
	local task = parser.parseTask(line, 1, path)

	h.assert_not_nil(task.due.repeater)
	h.assert_eq(task.due.repeater.type, ".+")
	h.assert_eq(task.due.repeater.count, 4)
	h.assert_eq(task.due.repeater.unit, "w")

	-- For .+ repeater, getNextRepeat uses from_date (defaults to os.time())
	local nextDue = parser.getNextRepeat(task.due)

	-- The new date should be ~4 weeks from now (not from 2026-02-23)
	-- Just verify it's in the future relative to the original date
	local newDateUnix = os.time({ year = nextDue.year, month = nextDue.month, day = nextDue.day })
	h.assert_true(newDateUnix > task.due.unixTime, "New date should be after original due date")

	-- Build new tag string
	local newDueStr = parser.generateDateTimestamp(nextDue.year, nextDue.month, nextDue.day)
	newDueStr = newDueStr .. " " .. task.due.repeater.original
	local newLine = parser.setReservedTag(line, "due", newDueStr)

	h.assert_contains(newLine, ".+4w") -- preserves repeater
	h.assert_contains(newLine, "- [ ]") -- stays open

	h.cleanup(path)
end)

h.test("advances +1w repeater on @do task", function()
	local fileContent = "- [ ] Weekly RPP @do(2026-03-01 +1w) ^bbc2d3\n"
	local path = h.create_temp_file(fileContent)

	local fileLines = common.readFileLines(path)
	local line = fileLines[1]
	local task = parser.parseTask(line, 1, path)

	h.assert_not_nil(task.do_)
	h.assert_not_nil(task.do_.repeater)
	h.assert_eq(task.do_.repeater.count, 1)
	h.assert_eq(task.do_.repeater.unit, "w")

	local nextDo = parser.getNextRepeat(task.do_)
	local newDoStr = parser.generateDateTimestamp(nextDo.year, nextDo.month, nextDo.day)
	newDoStr = newDoStr .. " " .. task.do_.repeater.original
	local newLine = parser.setReservedTag(line, "do", newDoStr)

	h.assert_contains(newLine, "@do(2026-03-08 +1w)")
	h.assert_contains(newLine, "- [ ]")

	h.cleanup(path)
end)

h.test("auto-creates taskId when missing on repeating task", function()
	-- Task without ^taskId should get one auto-created
	local line = "- [ ] Monthly OKR Checkpoint @due(2026-03-02 +1m)"
	local task = parser.parseTask(line, 1, "test.md")

	h.assert_nil(task.taskId, "Task should not have taskId initially")

	-- Simulate auto-creation (same as doneTask)
	local taskId = parser.generateTaskId()
	h.assert_not_nil(taskId)
	h.assert_true(#taskId > 0)

	local newLine = line .. " ^" .. taskId
	h.assert_contains(newLine, "^" .. taskId)

	-- Parse again — should now have taskId
	local task2 = parser.parseTask(newLine, 1, "test.md")
	h.assert_eq(task2.taskId, taskId)
end)

h.test("repeating done log includes original due date", function()
	-- Verify the log message format for repeating tasks
	local line = "- [ ] Plan trips @due(2026-02-15 +3m) ^abc"
	local task = parser.parseTask(line, 1, "test.md")

	local originalDueDate = task.due_raw or nil
	h.assert_not_nil(originalDueDate)

	local logMsg = "State: DONE"
	if originalDueDate then
		local origDate = originalDueDate:match("^[%d%-]+")
		logMsg = logMsg .. " | due: " .. origDate
	end

	h.assert_eq(logMsg, "State: DONE | due: 2026-02-15")
end)

h.test("repeating done log includes note text when provided", function()
	local noteText = "Planned summer trip to Japan"
	local logMsg = "State: DONE | due: 2026-02-15"
	if noteText and noteText ~= "" then
		logMsg = logMsg .. "\n" .. noteText
	end
	h.assert_eq(logMsg, "State: DONE | due: 2026-02-15\nPlanned summer trip to Japan")
end)

h.test("full repeating @due done flow: file write + log entry", function()
	local fileContent = table.concat({
		"# Reps",
		"",
		"## Quarterly+",
		"",
		"- [ ] Plan/Check Experiments (Q goal) @due(2026-02-15 +3m) ^cc3d4e",
		"- [ ] Plan trips (Q goals) @due(2026-02-15 +3m) ^ff5a6b",
		"",
	}, "\n") .. "\n"

	local path = h.create_temp_file(fileContent)

	-- Process "Plan trips" (line 6)
	local fileLines = common.readFileLines(path)
	local line = fileLines[6]
	h.assert_contains(line, "Plan trips")

	local task = parser.parseTask(line, 6, path)
	h.assert_not_nil(task)

	-- Advance @due date
	local nextDue = parser.getNextRepeat(task.due)
	local newDueStr = parser.generateDateTimestamp(nextDue.year, nextDue.month, nextDue.day)
	newDueStr = newDueStr .. " " .. task.due.repeater.original
	local newLine = parser.setReservedTag(line, "due", newDueStr)

	-- Write
	fileLines[6] = newLine
	h.assert_true(common.writeFileLines(path, fileLines))

	-- Log
	local logsDir, cleanupLogs = setupLogsDir(path)
	local logMsg = "State: DONE | due: 2026-02-15\nBooked Osaka trip"
	h.assert_true(tasklog.addLogEntry(path, "ff5a6b", "done", "2026-02-27", logMsg))

	-- Source: Plan trips advanced, Plan/Check Experiments untouched, wikilink present
	local result = h.read_file(path)
	h.assert_contains(result, "Plan/Check Experiments (Q goal) @due(2026-02-15 +3m)")
	h.assert_contains(result, "Plan trips (Q goals) @due(2026-05-15 +3m)")
	h.assert_contains(result, "::: Tada Logs")
	h.assert_contains(result, "^ff5a6b: [[")

	-- External log file: contains the log entry (note text included)
	local externalPath = findExternalLogFile(logsDir, "ff5a6b")
	h.assert_not_nil(externalPath, "expected external log file for task ^ff5a6b")
	local externalContent = h.read_file(externalPath)
	h.assert_contains(externalContent, "Booked Osaka trip")
	h.assert_contains(externalContent, "@done(2026-02-27)")

	h.cleanup(path)
	cleanupLogs()
end)

h.describe("task log event markers")

h.test("writes killed as @kill, never a #-marker", function()
	local path = h.create_temp_file(table.concat({
		"# Test",
		"",
		"- [X] Call the clinic @kill(2026-12-01) ^bb89ff",
	}, "\n"))
	local logsDir, cleanupLogs = setupLogsDir(path)
	h.assert_true(tasklog.addLogEntry(path, "bb89ff", "killed", "2026-12-01", "Killed"))
	local content = h.read_file(findExternalLogFile(logsDir, "bb89ff"))
	h.assert_contains(content, "\n@kill(2026-12-01)\n")
	h.assert_false(content:find("#kill", 1, true) ~= nil, "no #kill marker")
	h.assert_false(content:find("#killed", 1, true) ~= nil, "no #killed marker")
	h.cleanup(path)
	cleanupLogs()
end)

h.test("parses @ and legacy # event lines; prose mentions stay notes", function()
	local entries = tasklog.parseLogEntries({
		"# Logs: x",
		"",
		"> Task ID: ^abc123",
		"",
		":2026-12-05 10:00:",
		"@done(2026-12-05 10:00+00)",
		"Moved it @do(2026-12-06) in passing",
		"",
		":2025-01-01 09:00:",
		"#done(2025-01-01)",
		"#killed(2025-01-02)",
	})
	h.assert_eq(#entries, 2)
	h.assert_eq(#entries[1].events, 1)
	h.assert_eq(entries[1].events[1].type, "done")
	h.assert_eq(entries[1].notes[1], "Moved it @do(2026-12-06) in passing")
	h.assert_eq(entries[2].events[1].type, "done")
	h.assert_eq(entries[2].events[2].type, "kill")
	h.assert_eq(entries[2].events[2].timestamp, "2025-01-02")
end)

-- Print summary
return h.summary()
