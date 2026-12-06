-- lua/tada/listmove.lua
-- Org-style list item moves for markdown buffers: swap the item under the
-- cursor (with everything indented beneath it) with its previous/next sibling,
-- then renumber the list if it is an ordered one.
--
-- An item is a line starting with a bullet (-, *, +) or an ordinal (1. / 1)),
-- task checkboxes included. Its block is the item line plus every following
-- line indented deeper than it; blank lines belong to the block only when more
-- of the block follows. Siblings share indent and list kind: the same bullet
-- character, or the same ordinal delimiter. Moves never cross the edge of the
-- list or leave the item's level.

local listmove = {}

---@class ListItem
---@field indent number display width of the leading whitespace
---@field bullet string|nil "-", "*" or "+"
---@field num number|nil ordinal value
---@field delim string|nil "." or ")"

---Parse a list item line.
---@param line string
---@return ListItem|nil
listmove.parseItem = function(line)
	local ws, bullet = line:match("^(%s*)([-*+])%s")
	if not ws then
		ws, bullet = line:match("^(%s*)([-*+])$")
	end
	if ws then
		return { indent = vim.fn.strdisplaywidth(ws), bullet = bullet }
	end
	local ws2, num, delim = line:match("^(%s*)(%d+)([.)])%s")
	if not ws2 then
		ws2, num, delim = line:match("^(%s*)(%d+)([.)])$")
	end
	if ws2 and #num <= 9 then
		return { indent = vim.fn.strdisplaywidth(ws2), num = tonumber(num), delim = delim }
	end
	return nil
end

local function indentOf(line)
	return vim.fn.strdisplaywidth(line:match("^%s*"))
end

local function isBlank(line)
	return line:match("^%s*$") ~= nil
end

local function sameKind(a, b)
	if not a or not b or a.indent ~= b.indent then
		return false
	end
	if a.bullet or b.bullet then
		return a.bullet == b.bullet
	end
	return a.delim == b.delim
end

---Last line of the block that starts at `start` (1-based).
local function blockEnd(lines, start)
	local base = indentOf(lines[start])
	local last = start
	local i = start + 1
	while i <= #lines do
		local l = lines[i]
		if isBlank(l) then
			i = i + 1
		elseif indentOf(l) > base then
			last = i
			i = i + 1
		else
			break
		end
	end
	return last
end

---Start line of the sibling before the item at `start`, if any.
local function prevSibling(lines, start, item)
	local i = start - 1
	while i >= 1 do
		local l = lines[i]
		if not isBlank(l) then
			if indentOf(l) <= item.indent then
				return sameKind(listmove.parseItem(l), item) and i or nil
			end
		end
		i = i - 1
	end
	return nil
end

---Start line of the sibling after the block ending at `last`, if any.
local function nextSibling(lines, last, item)
	local i = last + 1
	while i <= #lines and isBlank(lines[i]) do
		i = i + 1
	end
	if i <= #lines and sameKind(listmove.parseItem(lines[i]), item) then
		return i
	end
	return nil
end

---Is line `n` inside a fenced code block?
local function inFence(lines, n)
	local open = false
	for i = 1, n - 1 do
		if lines[i]:match("^%s*```") or lines[i]:match("^%s*~~~") then
			open = not open
		end
	end
	return open
end

---Renumber the ordered list containing the item at `start`, from its first
---sibling's original number. Edits `lines` in place.
local function renumber(lines, start, item, firstNum)
	local first = start
	while true do
		local p = prevSibling(lines, first, item)
		if not p then
			break
		end
		first = p
	end
	local n = firstNum
	local i = first
	while i do
		lines[i] = lines[i]:gsub("^(%s*)%d+", "%1" .. n, 1)
		n = n + 1
		i = nextSibling(lines, blockEnd(lines, i), item)
	end
end

---First number of the ordered list containing the item at `start`.
local function firstNumber(lines, start, item)
	local first = start
	while true do
		local p = prevSibling(lines, first, item)
		if not p then
			break
		end
		first = p
	end
	return listmove.parseItem(lines[first]).num
end

---Move the item at line `row` (1-based) of `lines` up (dir=-1) or down (1).
---Pure: returns the new lines and the item's new row, or nil if no move.
---@param lines string[]
---@param row number
---@param dir number -1 or 1
---@return string[]|nil newLines, number|nil newRow
listmove.moveLines = function(lines, row, dir)
	local item = listmove.parseItem(lines[row] or "")
	if not item or inFence(lines, row) then
		return nil
	end
	local curEnd = blockEnd(lines, row)
	local aStart, aEnd, bStart, bEnd -- a is the upper block, b the lower
	if dir < 0 then
		local p = prevSibling(lines, row, item)
		if not p then
			return nil
		end
		aStart, aEnd, bStart, bEnd = p, blockEnd(lines, p), row, curEnd
	else
		local n = nextSibling(lines, curEnd, item)
		if not n then
			return nil
		end
		aStart, aEnd, bStart, bEnd = row, curEnd, n, blockEnd(lines, n)
	end

	local firstNum = item.num and firstNumber(lines, row, item)

	local out = {}
	for i = 1, aStart - 1 do
		out[#out + 1] = lines[i]
	end
	local newRow
	-- lower block, then the gap between the blocks, then upper block
	for i = bStart, bEnd do
		out[#out + 1] = lines[i]
	end
	for i = aEnd + 1, bStart - 1 do
		out[#out + 1] = lines[i]
	end
	local upperAt = #out + 1
	for i = aStart, aEnd do
		out[#out + 1] = lines[i]
	end
	for i = bEnd + 1, #lines do
		out[#out + 1] = lines[i]
	end

	if dir < 0 then
		newRow = aStart -- the moved (lower) block now starts where the upper did
	else
		newRow = upperAt -- the moved (upper) block now sits after the other
	end
	if firstNum then
		renumber(out, newRow, item, firstNum)
	end
	return out, newRow
end

---Move the list item under the cursor. Returns false when the cursor is not on
---a movable item (so the caller can fall back to plain cursor motion).
---@param dir number -1 (up) or 1 (down)
---@return boolean moved
listmove.moveItem = function(dir)
	local buf = vim.api.nvim_get_current_buf()
	local row, col = unpack(vim.api.nvim_win_get_cursor(0))
	local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	if not listmove.parseItem(lines[row] or "") then
		return false
	end
	local out, newRow = listmove.moveLines(lines, row, dir)
	if not out then
		return true -- on an item but at the list edge: stay put, don't wander
	end
	-- Write back only the changed span, as one undo step.
	local first, last = 1, #lines
	while first <= #lines and lines[first] == out[first] do
		first = first + 1
	end
	while last >= first and lines[last] == out[last] do
		last = last - 1
	end
	if first <= last then
		local repl = {}
		for i = first, last do
			repl[#repl + 1] = out[i]
		end
		vim.api.nvim_buf_set_lines(buf, first - 1, last, false, repl)
	end
	-- Keep the cursor on the same character of the item text; a renumbered
	-- ordinal can change the line length, so clamp.
	local newLine = out[newRow] or ""
	local delta = #newLine - #lines[row]
	vim.api.nvim_win_set_cursor(0, { newRow, math.max(0, math.min(col + delta, #newLine - 1)) })
	return true
end

return listmove
