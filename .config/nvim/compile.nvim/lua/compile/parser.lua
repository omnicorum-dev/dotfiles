-- Error-location parsing for compile.nvim.
--
-- A matcher is a table:
--   { pattern = <lua pattern>, file = <capture idx>, line = <capture idx>, col = <capture idx|nil> }
-- Matchers are tried in order; the first one that matches wins.

local M = {}

-- Characters allowed in a file name. Excludes whitespace and the usual
-- punctuation that surrounds paths in compiler output (quotes, brackets...).
local F = "[^%s:\"'`()%[%]{}<>|,;=]+"

M.default_matchers = {
  -- Python tracebacks:   File "foo/bar.py", line 12, in <module>
  { pattern = 'File "([^"]+)", line (%d+)', file = 1, line = 2 },

  -- Windows absolute paths:   C:\src\main.c:12:5: error ...   /  C:/src/main.c:12: ...
  { pattern = "(%a:[\\/][^:\"'<>|]+):(%d+):(%d+)", file = 1, line = 2, col = 3 },
  { pattern = "(%a:[\\/][^:\"'<>|]+):(%d+):", file = 1, line = 2 },

  -- MSVC:   foo.c(12): error C2065   /   foo.c(12,5): warning
  { pattern = "(" .. F .. ")%((%d+),?(%d*)%)%s*:", file = 1, line = 2, col = 3 },

  -- GNU style with column:   src/main.c:12:5: error ...   /   --> src/lib.rs:3:9
  { pattern = "(" .. F .. "):(%d+):(%d+)", file = 1, line = 2, col = 3 },

  -- GNU style without column (trailing colon required, so "localhost:8080" is ignored):
  --   main.go:7: undefined: x     /   grep -n output: init.lua:42:local M = {}
  { pattern = "(" .. F .. "):(%d+):", file = 1, line = 2 },
}

--- Guess a severity from the text of the line.
---@param text string
---@return "error"|"warning"|"info"
function M.severity(text)
  local l = text:lower()
  if l:find("error") or l:find("fatal") or l:find("traceback") then
    return "error"
  elseif l:find("warn") then
    return "warning"
  elseif l:find("note") or l:find("info") or l:find("hint") then
    return "info"
  end
  return "error"
end

--- Parse one line of output.
---@param line string
---@param matchers table|nil
---@return table|nil loc { filename, lnum, col, file_start, file_end, match_end, severity } (byte offsets 1-based, inclusive)
function M.parse_line(line, matchers)
  for _, m in ipairs(matchers or M.default_matchers) do
    local caps = { line:find(m.pattern) }
    local s, e = caps[1], caps[2]
    if s then
      local file = caps[m.file + 2]
      local lnum = tonumber(caps[m.line + 2])
      local col = m.col and tonumber(caps[m.col + 2]) or nil
      -- Ignore things like times (14:35:00) where the "file" is just a number.
      if file and lnum and file:find("%D") then
        local fs = line:find(file, s, true) or s
        return {
          filename = file,
          lnum = lnum,
          col = col,
          file_start = fs,
          file_end = fs + #file - 1,
          match_end = e,
          severity = M.severity(line:sub(e + 1) ~= "" and line:sub(e + 1) or line),
        }
      end
    end
  end
  return nil
end

--- Detect GNU make's directory-change messages.
---@param line string
---@return "enter"|"leave"|nil, string|nil
function M.directory_change(line)
  local dir = line:match("Entering directory [`'\"‘](.-)['\"’]")
  if dir then
    return "enter", dir
  end
  if line:find("Leaving directory [`'\"‘]") then
    return "leave", nil
  end
  return nil
end

--- Remove ANSI escape sequences and carriage-return progress noise.
---@param line string
---@return string
function M.clean(line)
  line = line:gsub("\n", "") -- jobstart represents NUL bytes as \n
  line = line:gsub("\27%[[%d;?]*[%a@]", "") -- CSI sequences (colors, cursor moves)
  line = line:gsub("\27%][^\7\27]*\7", "") -- OSC sequences terminated by BEL
  line = line:gsub("\27%][^\7\27]*\27\\", "") -- OSC sequences terminated by ST
  line = line:gsub("\27[%(%)][%w]", "") -- charset selection
  line = line:gsub("\r+$", "")
  -- A bare \r means "redraw this line": keep only what came last.
  local last = line:match(".*\r(.*)$")
  if last then
    line = last
  end
  return line
end

return M
