-- tada/journal.lua
--
-- Encrypted annual journal.
--
-- One file per year: <vault>/00 Logs/journals/YYYY.md.gpg
--
-- Headings and the metrics block stay PLAINTEXT; only the prose under
-- "### <emoji> Journal" is encrypted, as a self-contained ASCII-armoured PGP
-- message. gpg reads concatenated armoured blocks in one file as separate
-- messages, so an entry can be appended without touching the rest of the year.
-- Encryption needs only the public key, so *appending never prompts for a
-- passphrase*; only reading an entry back does.
--
-- The metrics are deliberately plaintext: every field in them (location,
-- weather, sleep, weight, state) already sits unencrypted in that day's daily
-- note, so encrypting this copy buys no privacy and costs greppability. It
-- also means `has_entry()` is a plain grep -- no gpg, no pinentry popup --
-- which is what makes the daily-note checkmark cheap.
--
-- IMPORTANT: the annual file is never opened with :edit. gpg.lua's *.gpg
-- autocmds run `gpg --decrypt` over the whole buffer, which discards every
-- plaintext heading and stops at the first message, reducing the year to a
-- single entry's body. All I/O here is plain io.open/io.write.

local M = {}

M.config = {
  vault = "~/Library/Mobile Documents/iCloud~md~obsidian/Documents/Vault",
  journal_subdir = "00 Logs/journals",
  dailies_subdir = "00 Logs/daily",
  daily_format = "%Y-%m-%d %a",
  template = "03 Refs/Templates/Journal Entry (tada).md",
  gpg_recipient = "DFDF30439314A7EF5ED61C6A3F20A0153E1D7043",
  backup_dir = "~/.local/share/nvim/tada-journal-backups",
  prose_heading = "### 🧠 Journal",
  -- Fields lifted from the daily note's frontmatter, in emitted order.
  metrics = { "location", "weather", "sleep", "weight", "state" },
  -- Heading in the daily whose body becomes the "Memorable" sub-bullets.
  memorable_heading = "### %[%[Memorable%-Grateful%]%]",
}

local function expand(p)
  return vim.fn.expand(p)
end

local function vault()
  return expand(M.config.vault)
end

---@param year integer|?
---@return string
function M.annual_path(year)
  year = year or tonumber(os.date("%Y"))
  return vault() .. "/" .. M.config.journal_subdir .. "/" .. year .. ".md.gpg"
end

---@param time integer|?
---@return string
function M.daily_path(time)
  return vault() .. "/" .. M.config.dailies_subdir .. "/" .. os.date(M.config.daily_format, time) .. ".md"
end

local function read_file(path)
  local f = io.open(path, "r")
  if not f then
    return nil
  end
  local content = f:read("*all")
  f:close()
  return content
end

local function write_file(path, content)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  local f, err = io.open(path, "w")
  if not f then
    return false, err
  end
  f:write(content)
  f:close()
  return true
end

--- Timestamped copy of the annual file before any write.
local function backup(path)
  if vim.fn.filereadable(path) ~= 1 then
    return nil
  end
  local dir = expand(M.config.backup_dir)
  vim.fn.mkdir(dir, "p")
  local dest = dir .. "/" .. vim.fn.fnamemodify(path, ":t") .. "." .. os.date("%Y%m%d-%H%M%S") .. ".bak"
  -- List form: no shell, so the vault's spaces need no escaping.
  vim.fn.system({ "cp", path, dest })
  return dest
end

--- Encrypt to an ASCII-armoured message. Public key only -- no passphrase.
---@param plaintext string
---@return string|nil armour, string|nil err
function M.encrypt(plaintext)
  local out = vim.fn.system(
    { "gpg", "--batch", "--yes", "--quiet", "-r", M.config.gpg_recipient, "--armor", "--encrypt" },
    plaintext
  )
  if vim.v.shell_error ~= 0 then
    return nil, out
  end
  if not out:match("BEGIN PGP MESSAGE") then
    return nil, "gpg produced no armoured output"
  end
  return out
end

--- Decrypt one armoured message. Needs the secret key, so this is what
--- triggers pinentry when the agent's cache (default 600s) has expired.
---@param armour string
---@return string|nil plaintext, string|nil err
function M.decrypt(armour)
  -- No --batch: batch mode forbids prompting, so a cold agent would just fail
  -- with "Bad passphrase" instead of letting pinentry ask.
  local out = vim.fn.system({ "gpg", "--quiet", "--decrypt" }, armour)
  if vim.v.shell_error ~= 0 then
    return nil, out
  end
  return out
end

--- Parse `key: value` pairs out of a markdown file's YAML frontmatter.
---@param path string
---@return table<string,string>
function M.read_frontmatter(path)
  local content = read_file(path)
  if not content then
    return {}
  end
  local fm = {}
  local in_fm, first = false, true
  for line in content:gmatch("([^\n]*)\n?") do
    if line == "---" then
      if first then
        in_fm, first = true, false
      elseif in_fm then
        break
      end
    elseif in_fm then
      local k, v = line:match("^([%w_%-]+):%s*(.*)$")
      if k then
        fm[k:lower()] = vim.trim(v or "")
      end
    elseif first and line ~= "" then
      -- No frontmatter at all.
      break
    end
  end
  return fm
end

--- Body lines under the daily's "Memorable" heading, up to the next heading.
---@param path string
---@return string[]
function M.read_memorable(path)
  local content = read_file(path)
  if not content then
    return {}
  end
  local lines, collecting, out = vim.split(content, "\n"), false, {}
  for _, line in ipairs(lines) do
    if collecting then
      if line:match("^#+%s") then
        break
      end
      local t = vim.trim(line)
      if t ~= "" then
        out[#out + 1] = (t:gsub("^%-%s*", ""))
      end
    elseif line:match(M.config.memorable_heading) then
      collecting = true
    end
  end
  return out
end

--- Has this date been journalled? Reads the daily note's `journalled:`
--- frontmatter key, NOT the journal -- so it never decrypts, never prompts.
---@param time integer|?
---@return boolean
function M.has_entry(time)
  local fm = M.read_frontmatter(M.daily_path(time))
  return fm.journalled ~= nil and fm.journalled ~= ""
end

--- Dates journalled, gathered from the daily notes' frontmatter.
---@return table<string,boolean>
function M.entry_dates()
  local dates = {}
  local dir = vault() .. "/" .. M.config.dailies_subdir
  for _, path in ipairs(vim.fn.glob(dir .. "/*.md", false, true)) do
    local fm = M.read_frontmatter(path)
    if fm.journalled and fm.journalled ~= "" then
      dates[fm.journalled] = true
    end
  end
  return dates
end

----------------------------------------------------------------------
-- Capture
----------------------------------------------------------------------

--- Render the plaintext header for an entry (heading + metrics block).
--- The prose is NOT part of this -- it gets encrypted separately.
---@param time integer
---@param title string
---@return string
function M.render_header(time, title)
  local tpl_path = vault() .. "/" .. M.config.template
  local tpl = read_file(tpl_path)
  if not tpl then
    error("journal template not found: " .. tpl_path)
  end

  local daily = M.daily_path(time)
  local fm = M.read_frontmatter(daily)

  local memorable = M.read_memorable(daily)
  local mem_lines = {}
  for _, line in ipairs(memorable) do
    mem_lines[#mem_lines + 1] = "  - " .. line
  end
  if #mem_lines == 0 then
    mem_lines[1] = "  - ???"
  end

  local vars = {
    daily = os.date(M.config.daily_format, time),
    time = os.date("%H:%M", time),
    title = title,
    memorable = table.concat(mem_lines, "\n"),
  }
  for _, k in ipairs(M.config.metrics) do
    local v = fm[k]
    vars[k] = (v == nil or v == "") and "???" or v
  end

  -- Strip the trailing prose heading; it is re-emitted around the armour.
  local out = tpl:gsub("{{(%w+)}}", function(k)
    return vars[k] or ("{{" .. k .. "}}")
  end)
  out = out:gsub("%s*" .. vim.pesc(M.config.prose_heading) .. "%s*$", "")
  return vim.trim(out)
end

--- Append a complete entry to the annual file, newest first.
---@param entry string
---@param time integer
---@return boolean ok, string|nil err_or_backup
function M.append_entry(entry, time)
  local path = M.annual_path(tonumber(os.date("%Y", time)))
  local bak = backup(path)
  local existing = read_file(path)

  local body
  if existing and vim.trim(existing) ~= "" then
    -- Keep the "# YYYY" banner (if any) at the top, newest entry beneath it.
    local banner, rest = existing:match("^(#%s+%d%d%d%d%s*\n)(.*)$")
    if banner then
      body = banner .. "\n" .. entry .. "\n\n" .. vim.trim(rest) .. "\n"
    else
      body = entry .. "\n\n" .. vim.trim(existing) .. "\n"
    end
  else
    body = "# " .. os.date("%Y", time) .. "\n\n" .. entry .. "\n"
  end

  local ok, err = write_file(path, body)
  if not ok then
    return false, err
  end
  return true, bak
end

--- Stamp the daily note: frontmatter `journalled: YYYY-MM-DD` plus flipping the
--- body's Journalled ❌ marker. Write-once and idempotent -- an entry never
--- becomes un-journalled, so there is nothing to recompute and no overlay.
---@param time integer
---@return boolean
function M.stamp_daily(time)
  local path = M.daily_path(time)
  local content = read_file(path)
  if not content then
    return false
  end
  local date = os.date("%Y-%m-%d", time)
  local lines = vim.split(content, "\n")

  local changed = false
  local fm_end
  if lines[1] == "---" then
    for i = 2, #lines do
      if lines[i] == "---" then
        fm_end = i
        break
      end
    end
  end

  local has_key = false
  if fm_end then
    for i = 2, fm_end - 1 do
      if lines[i]:match("^journalled:") then
        if lines[i] ~= "journalled: " .. date then
          lines[i] = "journalled: " .. date
          changed = true
        end
        has_key = true
        break
      end
    end
    if not has_key then
      table.insert(lines, fm_end, "journalled: " .. date)
      changed = true
      fm_end = fm_end + 1
    end
  end

  -- Flip every ❌ on a line mentioning "Journalled" to ✅. Deliberately generic
  -- rather than matching one fixed shape: the marker has lived as both
  -- "Journalled: ❌" under Daily Intent and "### Journalled ❌" under Perso, and
  -- this way it keeps working wherever it is moved to. Requires a capital J and
  -- an actual ❌, so the lowercase `journalled:` frontmatter key is never hit.
  -- No `break`: if both forms are present, both flip.
  for i = (fm_end or 1), #lines do
    if lines[i]:find("Journalled", 1, true) and lines[i]:find("❌", 1, true) then
      lines[i] = lines[i]:gsub("❌", "✅")
      changed = true
    end
  end

  if not changed then
    return true
  end
  return (write_file(path, table.concat(lines, "\n")))
end

--- Prompt for a title, open the (decrypted) annual journal, and insert a new
--- entry skeleton at the top. gpg.lua handles decrypt-on-open and
--- encrypt-on-write for the whole file.
function M.new_entry()
  local time = os.time()

  -- Entries are time-stamped, so several per day are expected. Note it and
  -- carry on rather than putting a confirm in the way.
  if M.has_entry(time) then
    vim.notify("tada: today already has an entry -- adding another", vim.log.levels.INFO)
  end

  vim.ui.input({ prompt = "Journal entry title: " }, function(title)
    if not title or vim.trim(title) == "" then
      vim.notify("tada: journal entry cancelled", vim.log.levels.INFO)
      return
    end

    local ok, header = pcall(M.render_header, time, vim.trim(title))
    if not ok then
      vim.notify("tada: " .. tostring(header), vim.log.levels.ERROR)
      return
    end

    local path = M.annual_path()
    vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")

    -- Opening the .gpg decrypts the whole file into the buffer via gpg.lua
    -- (pinentry prompts here if the agent cache has lapsed); :w re-encrypts the
    -- whole buffer. tada never calls gpg for this path itself.
    vim.cmd("edit " .. vim.fn.fnameescape(path))

    -- Deferred so gpg.lua's BufReadPost decrypt has populated the buffer first.
    vim.defer_fn(function()
      local buf_lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)

      -- Insert below the "# YYYY" banner if there is one, else at the top.
      local insert_at = 0
      for i, line in ipairs(buf_lines) do
        if line:match("^#%s+%d%d%d%d%s*$") then
          insert_at = i
          break
        end
      end

      local block = {}
      if insert_at == 0 then
        block[#block + 1] = "# " .. os.date("%Y", time)
        block[#block + 1] = ""
      end
      for _, l in ipairs(vim.split(header, "\n")) do
        block[#block + 1] = l
      end
      block[#block + 1] = ""
      block[#block + 1] = M.config.prose_heading
      block[#block + 1] = ""
      block[#block + 1] = ""

      vim.api.nvim_buf_set_lines(0, insert_at, insert_at, false, block)
      vim.api.nvim_win_set_cursor(0, { insert_at + #block, 0 })
      vim.bo.modified = true

      M.stamp_daily(time)
      vim.cmd("startinsert")
      vim.notify("tada: write your entry, then :w -- the whole file re-encrypts", vim.log.levels.INFO)
    end, 200)
  end)
end


--- One-shot repair for files written by the earlier mixed-format version
--- (plaintext headings + one armoured block per entry). Decrypts each armoured
--- block back into place, then encrypts the WHOLE file. Idempotent: a file that
--- already starts with PGP armour is left alone.
---@return boolean ok, string msg
function M.repair()
  local path = M.annual_path()
  local content = read_file(path)
  if not content then
    return false, "no journal at " .. path
  end
  if content:match("^%s*%-%-%-%-%-BEGIN PGP MESSAGE") then
    return true, "already whole-file encrypted; nothing to do"
  end
  if not content:find("BEGIN PGP MESSAGE", 1, true) then
    return false, "no armoured block found -- not the mixed format"
  end

  local bak = backup(path)

  local failed
  local plain = content:gsub(
    "%-%-%-%-%-BEGIN PGP MESSAGE%-%-%-%-%-.-%-%-%-%-%-END PGP MESSAGE%-%-%-%-%-",
    function(block)
      if failed then
        return block
      end
      local text, err = M.decrypt(block)
      if not text then
        failed = err
        return block
      end
      return vim.trim(text)
    end
  )
  if failed then
    return false, "decrypt failed (file untouched): " .. tostring(failed)
  end

  local armour, err = M.encrypt(plain)
  if not armour then
    return false, "re-encrypt failed (file untouched): " .. tostring(err)
  end

  local ok, werr = write_file(path, armour)
  if not ok then
    return false, "write failed: " .. tostring(werr)
  end
  return true, "repaired; whole file now encrypted" .. (bak and ("  (backup: " .. bak .. ")") or "")
end

----------------------------------------------------------------------
-- Legacy import
----------------------------------------------------------------------

M.config.legacy_dir = "~/Documents/tk/logs/journals"
--- Time stamped on migrated entries, which have no time of their own.
M.config.legacy_time = "09:00"

--- Pull the body under a `## Heading` (to the next heading of any level).
---@param content string
---@param pattern string Lua pattern matched against the heading line
---@return string[]
local function section_body(content, pattern)
  local out, collecting, own_level = {}, false, nil
  for _, line in ipairs(vim.split(content, "\n")) do
    local hashes = line:match("^(#+)%s")
    if collecting then
      -- Stop only at a heading of the SAME or HIGHER level. Sub-headings are
      -- part of this section's body: 2026-06-13 kept its whole 7k entry under a
      -- "### ..." inside "## 🧠 Morning Pages", and stopping at any heading
      -- silently discarded all of it.
      if hashes and #hashes <= own_level then
        break
      end
      out[#out + 1] = line
    elseif hashes and line:match(pattern) then
      collecting = true
      own_level = #hashes
    end
  end
  while #out > 0 and vim.trim(out[1]) == "" do
    table.remove(out, 1)
  end
  while #out > 0 and vim.trim(out[#out]) == "" do
    table.remove(out)
  end
  return out
end

--- Parse one decrypted legacy journal file into the pieces an entry needs.
---@param content string
---@param date string YYYY-MM-DD
---@return table
local function parse_legacy(content, date)
  local fm = {}
  local inside, first = false, true
  for _, line in ipairs(vim.split(content, "\n")) do
    if line == "---" then
      if first then
        inside, first = true, false
      elseif inside then
        break
      end
    elseif inside then
      local k, v = line:match("^([%w_%-]+):%s*(.*)$")
      if k then
        fm[k:lower()] = vim.trim(v or "")
      end
    elseif first then
      break
    end
  end

  -- The legacy template used "## Memorable Moment" and "## 🧠 Morning Pages".
  -- Match loosely: some entries were hand-edited.
  local memorable = section_body(content, "[Mm]emorable")
  local prose = section_body(content, "[Mm]orning%s*[Pp]ages")
  if #prose == 0 then
    prose = section_body(content, "[Jj]ournal")
  end

  local headings = {}
  for _, line in ipairs(vim.split(content, "\n")) do
    if line:match("^#+%s") then
      headings[#headings + 1] = line
    end
  end

  return {
    date = date,
    fm = fm,
    memorable = memorable,
    prose = prose,
    raw_len = #content,
    headings = headings,
  }
end

--- True when a legacy file holds nothing the user actually wrote: no prose, and
--- no memorable content beyond "???" placeholders. Such entries were opened
--- from the template and abandoned; importing them would create entries that
--- say nothing and would wrongly mark their day as journalled.
---@param p table
---@return boolean
local function is_empty_entry(p)
  if #p.prose > 0 then
    return false
  end
  for _, line in ipairs(p.memorable) do
    local t = vim.trim(line):gsub("^%-%s*", "")
    if t ~= "" and t ~= "???" and not t:match("^%?+$") then
      return false
    end
  end
  return true
end

--- Build a new-format entry from a parsed legacy file.
---@param p table
---@param title string
---@return string
local function legacy_entry(p, title)
  local y, m, d = p.date:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
  local t = os.time { year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12 }
  local daily = os.date(M.config.daily_format, t)

  local lines = {}
  lines[#lines + 1] = ("## [[%s]] %s — %s"):format(daily, M.config.legacy_time, title)
  lines[#lines + 1] = ""
  lines[#lines + 1] = "---"
  for _, k in ipairs(M.config.metrics) do
    local v = p.fm[k]
    if v == nil or v == "" or v == "???" then
      v = "???"
    end
    lines[#lines + 1] = ("- **%s:** %s"):format(k:sub(1, 1):upper() .. k:sub(2), v)
  end
  lines[#lines + 1] = "- **Memorable:**"
  if #p.memorable == 0 then
    lines[#lines + 1] = "  - ???"
  else
    for _, l in ipairs(p.memorable) do
      local t2 = vim.trim(l):gsub("^%-%s*", "")
      if t2 ~= "" then
        lines[#lines + 1] = "  - " .. t2
      end
    end
  end
  lines[#lines + 1] = "---"
  lines[#lines + 1] = ""
  lines[#lines + 1] = M.config.prose_heading
  lines[#lines + 1] = ""
  for _, l in ipairs(p.prose) do
    lines[#lines + 1] = l
  end
  return table.concat(lines, "\n")
end

--- Import the legacy per-day .md.gpg journals into the encrypted annual file.
---
--- Decrypts each legacy file (one pinentry prompt, then the agent caches),
--- converts it to the current entry format and merges everything into
--- <vault>/00 Logs/journals/YYYY.md.gpg, newest first.
---
--- opts.dry_run = true reports what it found and writes NOTHING. The report
--- deliberately contains no journal text -- only field presence and lengths --
--- so it is safe to leave on disk.
---
---@param opts { dry_run?: boolean, title?: string, report?: string }|?
---@return boolean ok, string msg
function M.import_legacy(opts)
  opts = opts or {}
  local dir = expand(M.config.legacy_dir)
  if vim.fn.isdirectory(dir) ~= 1 then
    return false, "legacy dir not found: " .. dir
  end

  local files = vim.fn.glob(dir .. "/*.md.gpg", false, true)
  table.sort(files)
  if #files == 0 then
    return false, "no .md.gpg files in " .. dir
  end

  local parsed, failures = {}, {}
  for _, path in ipairs(files) do
    local name = vim.fn.fnamemodify(path, ":t")
    local date = name:match("^(%d%d%d%d%-%d%d%-%d%d)")
    if not date then
      failures[#failures + 1] = name .. ": filename is not a date"
    else
      local armour = read_file(path)
      local text, err = armour and M.decrypt(armour)
      if not text then
        failures[#failures + 1] = name .. ": decrypt failed (" .. tostring(err):gsub("\n.*", "") .. ")"
      else
        parsed[#parsed + 1] = parse_legacy(text, date)
      end
    end
  end

  -- Report: structure only, never content.
  local report = {
    ("legacy import report  %d files"):format(#files),
    ("decrypted ok : %d"):format(#parsed),
    ("failed       : %d"):format(#failures),
    "",
  }
  for _, f in ipairs(failures) do
    report[#report + 1] = "FAIL " .. f
  end
  local missing = {}
  for _, k in ipairs(M.config.metrics) do
    missing[k] = 0
  end
  local no_mem, no_prose = 0, 0
  for _, p in ipairs(parsed) do
    for _, k in ipairs(M.config.metrics) do
      local v = p.fm[k]
      if v == nil or v == "" or v == "???" then
        missing[k] = missing[k] + 1
      end
    end
    if #p.memorable == 0 then
      no_mem = no_mem + 1
    end
    if #p.prose == 0 then
      no_prose = no_prose + 1
    end
  end
  report[#report + 1] = ""
  report[#report + 1] = "entries missing each metric (of " .. #parsed .. "):"
  for _, k in ipairs(M.config.metrics) do
    report[#report + 1] = ("  %-9s %d"):format(k, missing[k])
  end
  report[#report + 1] = ("  memorable empty  %d"):format(no_mem)
  report[#report + 1] = ("  PROSE EMPTY      %d   <- these would import as empty entries"):format(no_prose)

  -- Diagnose the empty-prose ones: is the file genuinely blank, or did the
  -- section parser miss a heading it does not recognise? Reports the decrypted
  -- size and the heading LINES only (never body text), which is enough to tell
  -- an unwritten template apart from content we would silently drop.
  if no_prose > 0 then
    report[#report + 1] = ""
    report[#report + 1] = "EMPTY-PROSE DIAGNOSIS (headings only, no body text):"
    for _, p2 in ipairs(parsed) do
      if #p2.prose == 0 then
        report[#report + 1] = ("  %s  decrypted=%d chars  memorable_lines=%d"):format(p2.date, p2.raw_len or -1, #p2.memorable)
        for _, h in ipairs(p2.headings or {}) do
          report[#report + 1] = "      " .. h
        end
      end
    end
    report[#report + 1] = ""
    report[#report + 1] = "  Reading: a small char count with only template headings = never written."
    report[#report + 1] = "  A large char count = real content the parser failed to capture. STOP if so."
  end

  -- Prose size distribution, to catch silent truncation elsewhere.
  local buckets = { ["0"] = 0, ["1-200"] = 0, ["201-1000"] = 0, ["1001+"] = 0 }
  for _, p2 in ipairs(parsed) do
    local n = #table.concat(p2.prose, "\n")
    if n == 0 then
      buckets["0"] = buckets["0"] + 1
    elseif n <= 200 then
      buckets["1-200"] = buckets["1-200"] + 1
    elseif n <= 1000 then
      buckets["201-1000"] = buckets["201-1000"] + 1
    else
      buckets["1001+"] = buckets["1001+"] + 1
    end
  end
  local skipped = {}
  for _, p2 in ipairs(parsed) do
    if is_empty_entry(p2) then
      skipped[#skipped + 1] = p2.date
    end
  end
  report[#report + 1] = ""
  report[#report + 1] = ("WILL BE SKIPPED (nothing written): %d"):format(#skipped)
  for _, d in ipairs(skipped) do
    report[#report + 1] = "  " .. d
  end
  report[#report + 1] = ""
  report[#report + 1] = ("WILL BE IMPORTED: %d"):format(#parsed - #skipped)

  local total_prose = 0
  for _, p2 in ipairs(parsed) do
    total_prose = total_prose + #table.concat(p2.prose, "\n")
  end
  report[#report + 1] = ""
  report[#report + 1] = ("TOTAL PROSE CAPTURED: %d chars  <- compare against previous run"):format(total_prose)
  report[#report + 1] = ""
  report[#report + 1] = "prose length distribution:"
  for _, k in ipairs({ "0", "1-200", "201-1000", "1001+" }) do
    report[#report + 1] = ("  %-10s %d"):format(k, buckets[k])
  end

  local report_path = opts.report or (expand("~/Documents/tada-journal-rescue") .. "/legacy-import-report.txt")
  vim.fn.mkdir(vim.fn.fnamemodify(report_path, ":h"), "p")
  write_file(report_path, table.concat(report, "\n") .. "\n")

  if opts.dry_run then
    return true, ("DRY RUN -- nothing written. %d/%d decrypted. Report: %s"):format(#parsed, #files, report_path)
  end

  if #failures > 0 then
    return false, ("%d file(s) failed to decrypt -- aborting so nothing is half-migrated. See %s"):format(#failures, report_path)
  end

  -- Build entries newest-first.
  table.sort(parsed, function(a, b)
    return a.date > b.date
  end)
  local blocks, imported_dates, skipped_dates = {}, {}, {}
  for _, p in ipairs(parsed) do
    if is_empty_entry(p) then
      skipped_dates[#skipped_dates + 1] = p.date
    else
      local title = opts.title or "Morning Pages"
      blocks[#blocks + 1] = legacy_entry(p, title)
      imported_dates[#imported_dates + 1] = p.date
    end
  end
  if #blocks == 0 then
    return false, "every legacy file was empty -- nothing to import"
  end

  -- Merge into the existing annual file, which must be decrypted first.
  local path = M.annual_path(tonumber(parsed[1].date:sub(1, 4)))
  local bak = backup(path)
  local existing_plain = ""
  local existing = read_file(path)
  if existing and existing:match("BEGIN PGP MESSAGE") then
    local dec, derr = M.decrypt(existing)
    if not dec then
      return false, "could not decrypt existing journal (nothing written): " .. tostring(derr)
    end
    existing_plain = dec
  elseif existing then
    existing_plain = existing
  end

  local banner = "# " .. parsed[1].date:sub(1, 4)
  local body = existing_plain:gsub("^%s*" .. banner .. "%s*\n", "")
  local merged = banner .. "\n\n" .. vim.trim(body) .. "\n\n" .. table.concat(blocks, "\n\n") .. "\n"
  merged = merged:gsub("\n\n\n+", "\n\n")

  local armour, eerr = M.encrypt(merged)
  if not armour then
    return false, "re-encrypt failed (nothing written): " .. tostring(eerr)
  end
  local wok, werr = write_file(path, armour)
  if not wok then
    return false, "write failed: " .. tostring(werr)
  end

  -- Mark only the days that actually got an entry. Skipped days stay unmarked,
  -- which is the point: they were never journalled.
  local stamped = 0
  for _, d in ipairs(imported_dates) do
    local y2, m2, d2 = d:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    local t2 = os.time { year = tonumber(y2), month = tonumber(m2), day = tonumber(d2), hour = 12 }
    if M.stamp_daily(t2) then
      stamped = stamped + 1
    end
  end

  return true,
    ("imported %d entries (skipped %d empty), stamped %d dailies -> %s  (backup: %s)"):format(
      #blocks,
      #skipped_dates,
      stamped,
      vim.fn.fnamemodify(path, ":t"),
      tostring(bak)
    )
end

return M
