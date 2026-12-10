-- tests/calendar_spec.lua
-- Appointments (@meet/@rdv) and multi-day events (@event): parsing, the vault
-- scan, the daily and week agendas, and date actions.
-- Run: nvim --headless -l tests/run_tests.lua

vim.opt.runtimepath:prepend(vim.fn.getcwd())

local h = require("tests.helpers")
local parser = require("tada.parser")
local config = require("tada.config")

-- A small vault in a temp dir. Dates are in 2030 so nothing collides with the
-- real today (dateless tasks and overdue logic key off the real date).
local vault = vim.fn.tempname()
local logsDir = vault .. "/00 Logs/tasklogs"
vim.fn.mkdir(logsDir, "p")

local function write(rel, lines)
	local path = vault .. "/" .. rel
	vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
	vim.fn.writefile(lines, path)
	return path
end

local notePath = write("cal.md", {
	"# Calendar",
	"",
	"- Coffee with Gabe @meet(2030-03-05 14:00-16:00) #perso",
	"* Trip to Galway @event(2030-03-04--2030-03-06)",
	"- Weekly sync @rdv(2030-02-26 10:00 +1w)",
	"- AAS conference @event(2030-03-20--2030-03-22 -3w)",
	"- Far away @meet(2030-04-30 10:00)",
	"- Old appointment @meet(2020-01-01 10:00)",
	"- [ ] Dentist @meet(2030-03-05 09:15) #health",
	"- mail x@event(2030-03-05) is not an entry",
	"",
	"```md",
	"- Example only @meet(2030-03-05 11:00)",
	"```",
})
write("00 Logs/tasklogs/abc123-x.md", { "- noted @meet(2030-03-05 12:00)" })

config.initConfig({ agendaFiles = { vault }, taskLogsDir = logsDir, dueSoonDays = 10 })

local common = require("tada.common")
local agenda = require("tada.agenda")
local actions = require("tada.actions")

local function texts(items)
	local out = {}
	for _, it in ipairs(items or {}) do
		table.insert(out, it.display or "")
	end
	return table.concat(out, "\n")
end

local function section(sections, name)
	for _, s in ipairs(sections) do
		if s.name == name or s.name:find(name, 1, true) then
			return s
		end
	end
end

-- ============================================================
h.describe("calendar: parsing @meet / @rdv")
-- ============================================================

h.test("start, end, timezone, repeater and warning", function()
	local m = parser.parseMeet("2026-12-15 10:00-10:30+10 +1w -1d")
	h.assert_eq(m.start.hour, 10)
	h.assert_eq(m["end"].min, 30)
	h.assert_eq(m.tz_str, "+10")
	h.assert_eq(m.repeater.original, "+1w")
	h.assert_eq(m.warning.original, "-1d")
	h.assert_false(m.overnight)
end)

h.test("end before start crosses midnight", function()
	h.assert_true(parser.parseMeet("2026-12-20 22:00-01:00+00").overnight)
end)

h.test("point-in-time appointment and invalid dates", function()
	h.assert_eq(parser.parseMeet("2027-01-08 09:15")["end"], nil)
	h.assert_eq(parser.parseMeet("2026-13-01 10:00"), nil)
	h.assert_eq(parser.parseMeet("2026-12-13 25:00"), nil)
end)

h.test("@rdv is an alias of @meet; tag must start a word", function()
	local content, name = parser.extractMeet("- Check-in @rdv(2026-12-15 10:00)")
	h.assert_eq(content, "2026-12-15 10:00")
	h.assert_eq(name, "rdv")
	h.assert_eq(parser.extractEvent("- mail x@event(2026-01-01)"), nil)
end)

-- ============================================================
h.describe("calendar: parsing @event")
-- ============================================================

h.test("inclusive date range with warning", function()
	local e = parser.parseEvent("2027-01-10--2027-01-14 -3w")
	h.assert_eq(e.start.day, 10)
	h.assert_eq(e["end"].day, 14)
	h.assert_eq(e.warning.original, "-3w")
end)

h.test("each end keeps its own timezone (flight)", function()
	local e = parser.parseEvent("2027-01-02 22:00+08--2027-01-02 11:00-10")
	h.assert_not_nil(e, "22:00+08 to 11:00-10 lands later in absolute time")
	h.assert_eq(e.start.tz_str, "+08")
	h.assert_eq(e["end"].tz_str, "-10")
end)

h.test("end before start is rejected; a single date is a one-day event", function()
	h.assert_eq(parser.parseEvent("2026-12-28--2026-12-20"), nil)
	local one = parser.parseEvent("2026-12-20")
	h.assert_eq(one["end"].day, 20)
end)

-- ============================================================
h.describe("calendar: occurrences and shifting")
-- ============================================================

h.test("repeating range: occurrences overlapping a window", function()
	local occ = parser.calendarOccurrences(parser.parseEvent("2026-12-30--2027-01-02 +1w"), "2027-01-01", "2027-01-10", true)
	h.assert_eq(#occ, 2)
	h.assert_eq(occ[1].startStr, "2026-12-30")
	h.assert_eq(occ[2].startStr, "2027-01-06")
end)

h.test("without expansion only the written date counts", function()
	local occ = parser.calendarOccurrences(parser.parseMeet("2027-01-01 10:00 +1d"), "2027-01-05", "2027-01-06", false)
	h.assert_eq(#occ, 0)
end)

h.test("shift moves every date and updates a written weekday", function()
	h.assert_eq(parser.shiftCalendarContent("2026-12-13 Sun 14:00-16:00 +1w", 3), "2026-12-16 Wed 14:00-16:00 +1w")
	h.assert_eq(parser.shiftCalendarContent("2026-12-20--2026-12-28 -3w", 1), "2026-12-21--2026-12-29 -3w")
end)

h.test("repeat delta for +, ++ and .+", function()
	h.assert_eq(parser.calendarRepeatDelta(parser.parseMeet("2026-12-13 14:00 +1w"), "2026-12-28"), 7)
	h.assert_eq(parser.calendarRepeatDelta(parser.parseMeet("2026-12-13 14:00 ++1w"), "2026-12-28"), 21)
	h.assert_eq(parser.calendarRepeatDelta(parser.parseMeet("2026-12-13 14:00 .+1w"), "2026-12-28"), 22)
	h.assert_eq(parser.calendarRepeatDelta(parser.parseMeet("2026-12-13 14:00"), "2026-12-28"), nil)
end)

-- ============================================================
h.describe("calendar: vault scan")
-- ============================================================

h.test("plain bullets are entries; tasks stay tasks", function()
	local tasks, entries = common.getAllTasks({ excludeDone = false, withEntries = true })
	h.assert_eq(#tasks, 1, "only the Dentist task line")
	h.assert_eq(tasks[1].text, "Dentist #health")
	h.assert_not_nil(tasks[1].meet)
	local names = {}
	for _, e in ipairs(entries) do
		h.assert_eq(e.status, "calendar")
		table.insert(names, e.text)
	end
	local all = table.concat(names, "|")
	h.assert_contains(all, "Coffee with Gabe")
	h.assert_contains(all, "Trip to Galway")
	h.assert_eq(#entries, 6, "fenced example, task log note and x@event are skipped: " .. all)
end)

h.test("entries are not returned unless asked for", function()
	local tasks, entries = common.getAllTasks({ excludeDone = false })
	h.assert_eq(#tasks, 1)
	h.assert_eq(entries, nil)
end)

-- ============================================================
h.describe("calendar: daily agenda")
-- ============================================================

h.test("Today holds appointments, event days and appointment tasks", function()
	local sections = agenda._getDailyAgendaTasks("2030-03-05")
	local today = sections[1].name == "Inbox" and sections[2] or sections[1]
	local t = texts(today.items)
	h.assert_contains(t, "14:00-16:00 Coffee with Gabe #perso")
	h.assert_contains(t, "EVENT:     Trip to Galway (2/3)")
	h.assert_contains(t, "10:00      Weekly sync")
	h.assert_contains(t, "09:15      Dentist #health")
	h.assert_false(t:find("Example only", 1, true) ~= nil, "fenced example leaked")
	h.assert_false(t:find("noted", 1, true) ~= nil, "task-log note leaked")
end)

h.test("timed items go into the time grid", function()
	local sections = agenda._getDailyAgendaTasks("2030-03-05")
	local found
	for _, it in ipairs(sections[1].items) do
		if it.display and it.display:find("Coffee", 1, true) then
			found = it
		end
	end
	h.assert_eq(agenda._itemTimeMinutes(found), 14 * 60)
end)

h.test("warning window puts an event in Due Soon early; no warning uses dueSoonDays", function()
	local sections = agenda._getDailyAgendaTasks("2030-03-05")
	local soon = section(sections, "Due Soon")
	h.assert_not_nil(soon, "expected a Due Soon section")
	local t = texts(soon.items)
	h.assert_contains(t, "Event: AAS conference (1/3)")
	h.assert_false(t:find("Far away", 1, true) ~= nil, "Far away is beyond dueSoonDays")
	h.assert_false(t:find("Coffee", 1, true) ~= nil, "already in Today")
end)

h.test("a past appointment is never overdue", function()
	local sections = agenda._getDailyAgendaTasks(os.date("%Y-%m-%d"))
	for _, s in ipairs(sections) do
		h.assert_false(texts(s.items):find("Old appointment", 1, true) ~= nil, "showed in " .. s.name)
	end
end)

-- ============================================================
h.describe("calendar: week agenda")
-- ============================================================

h.test("events appear on every day of the range, repeats on each occurrence", function()
	local startUnix = os.time({ year = 2030, month = 3, day = 4, hour = 0 })
	local endUnix = os.time({ year = 2030, month = 3, day = 12, hour = 0 })
	local _, days = agenda._getAgendaTasks(startUnix, endUnix)
	h.assert_contains(texts(days["2030-03-04"]), "Event: Trip to Galway (1/3)")
	h.assert_contains(texts(days["2030-03-06"]), "Event: Trip to Galway (3/3)")
	h.assert_contains(texts(days["2030-03-05"]), "14:00-16:00 | Meet: Coffee with Gabe")
	h.assert_contains(texts(days["2030-03-12"]), "10:00 | Meet: Weekly sync")
end)

-- ============================================================
h.describe("calendar: actions")
-- ============================================================

local function lineOf(path, needle)
	for i, l in ipairs(vim.fn.readfile(path)) do
		if l:find(needle, 1, true) then
			return i, l
		end
	end
end

h.test("shifting an entry moves both ends of the range", function()
	local n = lineOf(notePath, "Trip to Galway")
	h.assert_true(actions.shiftDateInFile(notePath, n, 2))
	local _, l = lineOf(notePath, "Trip to Galway")
	h.assert_contains(l, "@event(2030-03-06--2030-03-08)")
	actions.shiftDateInFile(notePath, n, -2)
end)

h.test("'.' moves an entry's start to today, keeping its length", function()
	local path = write("today.md", { "- Pop-up @event(2030-03-04--2030-03-06)" })
	h.assert_true(actions.setDateInFileToToday(path, 1))
	local l = vim.fn.readfile(path)[1]
	local today = os.date("%Y-%m-%d")
	h.assert_contains(l, "@event(" .. today .. "--")
	vim.fn.delete(path)
end)

h.test("done on a repeating appointment task advances it and logs", function()
	local path = write("rep.md", { "- [ ] Supervisor check-in @rdv(2030-03-05 10:00-10:30+10 +1w -1d) ^c0ffee" })
	local input = vim.fn.input
	vim.fn.input = function()
		return ""
	end
	actions.doneTask(path, 1)
	vim.fn.input = input
	local l = vim.fn.readfile(path)[1]
	h.assert_contains(l, "- [ ] Supervisor check-in @rdv(2030-03-12 10:00-10:30+10 +1w -1d)")
	local logs = vim.fn.glob(logsDir .. "/c0ffee-*.md", false, true)
	h.assert_eq(#logs, 1)
	h.assert_contains(table.concat(vim.fn.readfile(logs[1]), "\n"), "rdv: 2030-03-05")
	vim.fn.delete(path)
end)

h.test("a plain entry cannot be marked done", function()
	local path = write("entry.md", { "- Coffee @meet(2030-03-05 14:00)" })
	actions.doneTask(path, 1)
	h.assert_eq(vim.fn.readfile(path)[1], "- Coffee @meet(2030-03-05 14:00)")
	vim.fn.delete(path)
end)

h.test("tied Today items keep file/line order on every build", function()
	local zz = write("zz-tie.md", { "- [ ] Zed tie @do(2030-03-05)", "- [ ] Zed second @do(2030-03-05)" })
	local aa = write("aa-tie.md", { "- [ ] Alpha tie @due(2030-03-05)" })
	local function order()
		local today = section(agenda._getDailyAgendaTasks("2030-03-05"), "March")
		local out = {}
		for _, it in ipairs(today.items) do
			local t = it.display or ""
			if t:find("tie", 1, true) or t:find("Zed", 1, true) then
				table.insert(out, t:match("(%a+ %a+)%s*$") or t)
			end
		end
		return table.concat(out, ",")
	end
	local first = order()
	h.assert_eq(first, "Alpha tie,Zed tie,Zed second")
	for _ = 1, 5 do
		h.assert_eq(order(), first)
	end
	vim.fn.delete(zz)
	vim.fn.delete(aa)
end)

vim.fn.delete(vault, "rf")

-- Print summary
return h.summary()
