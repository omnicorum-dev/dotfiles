-- compile.nvim: an Emacs `M-x compile` for Neovim.
--
-- Runs a shell command, streams its output into a `*compilation*` buffer,
-- and turns every `file:line:col:` / `file:line:` it finds into a location
-- you can jump to.

local parser = require("compile.parser")

local M = {}

local api = vim.api
local uv = vim.uv or vim.loop
local ns = api.nvim_create_namespace("compile.nvim")
local ns_cur = api.nvim_create_namespace("compile.nvim.current")

---------------------------------------------------------------------------
-- Configuration
---------------------------------------------------------------------------

M.defaults = {
	-- Suggested command the first time you run :Compile with no arguments.
	default_command = "make -k ",
	-- Where the compilation window opens when it isn't already visible:
	--   "horizontal"  below everything, full width
	--   "vertical"    on the right, full height
	--   "auto"        vertical if the editor is at least `auto_columns` wide
	direction = "horizontal",
	-- Height (horizontal) or width (vertical) of the window. nil means
	-- 15 rows for horizontal, 40% of the editor width for vertical.
	size = nil,
	auto_columns = 160,
	-- Full control: an Ex command used to open the window, e.g. "tab split".
	-- Overrides `direction` and `size` when set.
	split = nil,
	-- Move the cursor into the compilation window when a run starts.
	focus = true,
	-- Keep the window scrolled to the bottom while output arrives, as long as
	-- the cursor is on the last line. Move the cursor up to stop following.
	follow = true,
	-- When jumping to a file that is already shown in a window on another
	-- tab page, switch to that tab instead of opening it here.
	search_all_tabs = true,
	-- Show a notification when a run finishes and the window isn't visible.
	notify = true,
	-- Extra environment variables for the command, e.g. { TERM = "dumb" }.
	env = nil,
	-- Merge stderr into stdout so their lines stay in order (POSIX shells).
	merge_stderr = true,
	-- Your own matchers, tried before the built-in ones. See parser.lua.
	extra_matchers = {},
	-- Replace the built-in matchers entirely (nil = use the defaults).
	matchers = nil,
	-- Keymaps inside the compilation buffer. Set any to false to disable.
	keymaps = {
		jump = "<CR>",
		next = "]e", -- move to next location (without jumping)
		prev = "[e", -- move to previous location (without jumping)
		recompile = "r",
		interrupt = "<C-c>",
		quickfix = "Q",
		close = "q",
	},
}

M.config = vim.deepcopy(M.defaults)

function M.setup(opts)
	opts = opts or {}
	local matchers = opts.matchers
	local extra = opts.extra_matchers
	opts.matchers, opts.extra_matchers = nil, nil
	M.config = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts)
	M.config.matchers = matchers
	M.config.extra_matchers = extra or {}
end

local function matchers()
	local list = {}
	vim.list_extend(list, M.config.extra_matchers or {})
	vim.list_extend(list, M.config.matchers or parser.default_matchers)
	return list
end

---------------------------------------------------------------------------
-- State
---------------------------------------------------------------------------

local state = {
	bufnr = nil,
	job = nil,
	run_id = 0,
	cmd = nil,
	cwd = nil,
	locs = {}, -- [row (0-based)] = loc
	errors = {}, -- sorted list of rows that hold a location
	current = nil, -- index into `errors` of the last visited location
	dir_stack = {},
	partial = { stdout = "", stderr = "" },
	counts = { error = 0, warning = 0, info = 0 },
	start = 0,
	interrupted = false,
}

M._state = state -- exposed for tests / statuslines

---------------------------------------------------------------------------
-- Buffer & window helpers
---------------------------------------------------------------------------

local function buf_valid()
	return state.bufnr ~= nil and api.nvim_buf_is_valid(state.bufnr)
end

local function set_lines(s, e, lines)
	local buf = state.bufnr
	vim.bo[buf].modifiable = true
	api.nvim_buf_set_lines(buf, s, e, false, lines)
	vim.bo[buf].modifiable = false
end

local function hl_line(row, group)
	local text = api.nvim_buf_get_lines(state.bufnr, row, row + 1, false)[1] or ""
	api.nvim_buf_set_extmark(state.bufnr, ns, row, 0, { end_col = #text, hl_group = group })
end

--- Find a window showing `buf`, current tab page first.
local function find_win(buf, all_tabs)
	for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
		if api.nvim_win_get_buf(w) == buf then
			return w
		end
	end
	if all_tabs then
		for _, w in ipairs(api.nvim_list_wins()) do
			if api.nvim_win_get_buf(w) == buf and api.nvim_win_get_config(w).relative == "" then
				return w
			end
		end
	end
end

local function compile_wins()
	local wins = {}
	if not buf_valid() then
		return wins
	end
	for _, w in ipairs(api.nvim_list_wins()) do
		if api.nvim_win_get_buf(w) == state.bufnr then
			table.insert(wins, w)
		end
	end
	return wins
end

local set_keymaps, build_argv -- defined below

local function ensure_buffer()
	if buf_valid() then
		return state.bufnr
	end
	local buf = api.nvim_create_buf(false, true)
	pcall(api.nvim_buf_set_name, buf, "*compilation*")
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "hide"
	vim.bo[buf].swapfile = false
	vim.bo[buf].modifiable = false
	vim.bo[buf].filetype = "compilation"
	state.bufnr = buf
	set_keymaps(buf)
	return buf
end

--- Work out how to open the window: returns an Ex command and whether
--- the split is vertical.
local function split_cmd()
	local c = M.config
	if c.split then
		return c.split, c.split:find("vert") ~= nil
	end
	local dir = c.direction
	if dir == "auto" then
		dir = vim.o.columns >= (c.auto_columns or 160) and "vertical" or "horizontal"
	end
	if dir == "vertical" then
		return ("botright %dvsplit"):format(c.size or math.floor(vim.o.columns * 0.4)), true
	end
	return ("botright %dsplit"):format(c.size or 15), false
end

--- Make sure the compilation buffer is visible; returns its window.
local function show(focus)
	local buf = ensure_buffer()
	local win = find_win(buf, false)
	if not win then
		local cur = api.nvim_get_current_win()
		local cmd, vertical = split_cmd()
		vim.cmd(cmd)
		win = api.nvim_get_current_win()
		api.nvim_win_set_buf(win, buf)
		vim.wo[win].number = false
		vim.wo[win].relativenumber = false
		vim.wo[win].signcolumn = "no"
		vim.wo[win].spell = false
		if vertical then
			vim.wo[win].winfixwidth = true
		else
			vim.wo[win].winfixheight = true
		end
		if not focus and api.nvim_win_is_valid(cur) then
			api.nvim_set_current_win(cur)
		end
	elseif focus then
		api.nvim_set_current_win(win)
	end
	return win
end

---------------------------------------------------------------------------
-- Output handling
---------------------------------------------------------------------------

local severity_hl = {
	error = "CompileError",
	warning = "CompileWarning",
	info = "CompileInfo",
}

local function is_abs(path)
	return path:sub(1, 1) == "/" or path:sub(1, 1) == "~" or path:match("^%a:[\\/]") ~= nil
end

local function process_line(row, text)
	local kind, dir = parser.directory_change(text)
	if kind == "enter" then
		local base = state.dir_stack[#state.dir_stack] or state.cwd
		table.insert(state.dir_stack, is_abs(dir) and dir or (base .. "/" .. dir))
	elseif kind == "leave" then
		table.remove(state.dir_stack)
	end

	local loc = parser.parse_line(text, matchers())
	if not loc then
		return
	end
	loc.dir = state.dir_stack[#state.dir_stack] or state.cwd
	loc.row = row
	table.insert(state.errors, row)
	loc.idx = #state.errors
	state.locs[row] = loc
	state.counts[loc.severity] = state.counts[loc.severity] + 1

	api.nvim_buf_set_extmark(state.bufnr, ns, row, loc.file_start - 1, {
		end_col = loc.file_end,
		hl_group = severity_hl[loc.severity],
	})
	if loc.match_end > loc.file_end then
		api.nvim_buf_set_extmark(state.bufnr, ns, row, loc.file_end, {
			end_col = loc.match_end,
			hl_group = "CompileLineNr",
		})
	end
end

local function append(lines, parse)
	if not buf_valid() then
		return
	end
	local buf = state.bufnr
	local last = api.nvim_buf_line_count(buf)

	local followers = {}
	if M.config.follow then
		for _, w in ipairs(compile_wins()) do
			if api.nvim_win_get_cursor(w)[1] >= last then
				table.insert(followers, w)
			end
		end
	end

	set_lines(-1, -1, lines)
	if parse then
		for i, l in ipairs(lines) do
			process_line(last + i - 1, l)
		end
	end

	local new_last = api.nvim_buf_line_count(buf)
	for _, w in ipairs(followers) do
		api.nvim_win_set_cursor(w, { new_last, 0 })
	end
end

local function on_data(id, stream)
	return function(_, data)
		if id ~= state.run_id or not data then
			return
		end
		-- jobstart hands us lines; the first continues the previous partial
		-- line, and the last is incomplete (or "" at a newline boundary).
		data[1] = state.partial[stream] .. data[1]
		state.partial[stream] = table.remove(data)
		if #data > 0 then
			for i, l in ipairs(data) do
				data[i] = parser.clean(l)
			end
			append(data, true)
		end
	end
end

local function fmt_duration()
	return string.format("%.2f s", (uv.hrtime() - state.start) / 1e9)
end

local function summary()
	local c = state.counts
	local parts = {}
	if c.error > 0 then
		table.insert(parts, c.error .. (c.error == 1 and " error" or " errors"))
	end
	if c.warning > 0 then
		table.insert(parts, c.warning .. (c.warning == 1 and " warning" or " warnings"))
	end
	if c.info > 0 then
		table.insert(parts, c.info .. " info")
	end
	return #parts > 0 and (" (" .. table.concat(parts, ", ") .. ")") or ""
end

local function finish(code)
	-- Flush whatever didn't end with a newline.
	local rest = {}
	for _, stream in ipairs({ "stdout", "stderr" }) do
		if state.partial[stream] ~= "" then
			table.insert(rest, parser.clean(state.partial[stream]))
			state.partial[stream] = ""
		end
	end
	if #rest > 0 then
		append(rest, true)
	end

	state.job = nil
	local now = os.date("%a %b %d %H:%M:%S")
	local msg, group, level
	if state.interrupted then
		msg = ("Compilation interrupted at %s, duration %s"):format(now, fmt_duration())
		group, level = "CompileFailure", vim.log.levels.WARN
	elseif code == 0 then
		msg = ("Compilation finished at %s, duration %s"):format(now, fmt_duration())
		group, level = "CompileSuccess", vim.log.levels.INFO
	else
		msg = ("Compilation exited abnormally with code %d at %s, duration %s"):format(code, now, fmt_duration())
		group, level = "CompileFailure", vim.log.levels.ERROR
	end

	if not buf_valid() then
		return
	end
	append({ "", msg }, false)
	hl_line(api.nvim_buf_line_count(state.bufnr) - 1, group)

	if M.config.notify and not find_win(state.bufnr, false) then
		local status = state.interrupted and "interrupted"
			or (code == 0 and "finished" or ("exited with code " .. code))
		vim.notify(("`%s` %s%s"):format(state.cmd, status, summary()), level, { title = "compile.nvim" })
	end
end

---------------------------------------------------------------------------
-- Running
---------------------------------------------------------------------------

--- Build what we hand to jobstart(). On POSIX shells we merge stderr into
--- stdout (`exec 2>&1`) so the two streams keep their relative order, which
--- matters for things like make's "Entering directory" tracking.
function build_argv(cmd)
	if not M.config.merge_stderr or vim.fn.has("win32") == 1 then
		return cmd -- a string: jobstart runs it through 'shell'
	end
	local shell = vim.fn.fnamemodify(vim.o.shell, ":t")
	if not vim.tbl_contains({ "sh", "bash", "zsh", "dash", "ksh", "mksh", "ash" }, shell) then
		shell = "sh" -- e.g. fish/nu: fall back to POSIX sh
	else
		shell = vim.o.shell
	end
	return { shell, "-c", "exec 2>&1\n" .. cmd }
end

--- Run `cmd` and show its output in the compilation buffer.
---@param cmd string
---@param opts? { cwd?: string }
function M.compile(cmd, opts)
	opts = opts or {}
	cmd = vim.trim(cmd or "")
	if cmd == "" then
		return
	end
	local cwd = opts.cwd or vim.fn.getcwd()

	-- Bumping run_id makes callbacks from an older, still-running job no-ops.
	state.run_id = state.run_id + 1
	local id = state.run_id
	if state.job then
		pcall(vim.fn.jobstop, state.job)
		state.job = nil
	end

	state.cmd, state.cwd = cmd, cwd
	state.locs, state.errors, state.current = {}, {}, nil
	state.dir_stack = {}
	state.partial = { stdout = "", stderr = "" }
	state.counts = { error = 0, warning = 0, info = 0 }
	state.interrupted = false

	ensure_buffer()
	api.nvim_buf_clear_namespace(state.bufnr, ns, 0, -1)
	api.nvim_buf_clear_namespace(state.bufnr, ns_cur, 0, -1)
	set_lines(0, -1, {
		('-*- mode: compilation; default-directory: "%s/" -*-'):format(vim.fn.fnamemodify(cwd, ":~")),
		"Compilation started at " .. os.date("%a %b %d %H:%M:%S"),
		"",
		cmd,
	})
	hl_line(0, "CompileHeader")
	hl_line(1, "CompileHeader")
	hl_line(3, "CompileCommand")

	show(M.config.focus)
	for _, w in ipairs(compile_wins()) do
		api.nvim_win_set_cursor(w, { api.nvim_buf_line_count(state.bufnr), 0 })
	end

	state.start = uv.hrtime()
	local ok, job = pcall(vim.fn.jobstart, build_argv(cmd), {
		cwd = cwd,
		env = M.config.env,
		stdin = "null",
		on_stdout = on_data(id, "stdout"),
		on_stderr = on_data(id, "stderr"),
		on_exit = function(_, code)
			if id == state.run_id then
				finish(code)
			end
		end,
	})
	if not ok or job <= 0 then
		append({ "", "Failed to start: " .. (ok and ("jobstart returned " .. job) or tostring(job)) }, false)
		hl_line(api.nvim_buf_line_count(state.bufnr) - 1, "CompileFailure")
		return
	end
	state.job = job
end

--- Prompt for a command (pre-filled with the last one) and run it.
function M.prompt()
	vim.ui.input({
		prompt = "Compile command: ",
		default = state.cmd or M.config.default_command,
		completion = "shellcmd",
	}, function(cmd)
		if cmd then
			M.compile(cmd)
		end
	end)
end

--- Re-run the last command in the directory it originally ran in.
function M.recompile()
	if not state.cmd then
		return M.prompt()
	end
	M.compile(state.cmd, { cwd = state.cwd })
end

function M.interrupt()
	if state.job then
		state.interrupted = true
		vim.fn.jobstop(state.job)
	else
		vim.notify("No compilation running", vim.log.levels.INFO, { title = "compile.nvim" })
	end
end

function M.open()
	if not buf_valid() then
		vim.notify("No compilation buffer yet", vim.log.levels.INFO, { title = "compile.nvim" })
		return
	end
	show(true)
end

--- Close every window on this tab showing the compilation buffer. The
--- buffer (and any running command) keeps going in the background.
function M.close()
	if not buf_valid() then
		return
	end
	for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
		if api.nvim_win_is_valid(w) and api.nvim_win_get_buf(w) == state.bufnr then
			if #api.nvim_tabpage_list_wins(0) > 1 then
				api.nvim_win_close(w, false)
			else
				-- Last window on the tab: show the previous buffer instead.
				api.nvim_win_call(w, function()
					if not pcall(vim.cmd, "buffer #") then
						vim.cmd("enew")
					end
				end)
			end
		end
	end
end

--- Show the compilation window if it's hidden, close it if it's visible.
function M.toggle()
	if buf_valid() and find_win(state.bufnr, false) then
		M.close()
	else
		M.open()
	end
end

---------------------------------------------------------------------------
-- Jumping
---------------------------------------------------------------------------

local function resolve(loc)
	local f = loc.filename
	local path
	if is_abs(f) then
		path = vim.fn.expand(f)
	else
		path = (loc.dir or state.cwd) .. "/" .. f
	end
	path = vim.fn.simplify(vim.fn.expand(path))
	if vim.fn.filereadable(path) == 0 and not is_abs(f) then
		-- Fall back to Neovim's own working directory.
		local alt = vim.fn.fnamemodify(f, ":p")
		if vim.fn.filereadable(alt) == 1 then
			path = alt
		end
	end
	return path
end

local function is_normal_win(w)
	if w == 0 or not api.nvim_win_is_valid(w) then
		return false
	end
	if api.nvim_win_get_config(w).relative ~= "" then
		return false
	end
	local b = api.nvim_win_get_buf(w)
	return b ~= state.bufnr and vim.bo[b].buftype == ""
end

--- Pick the window a newly opened file should appear in.
local function target_window()
	local cur = api.nvim_get_current_win()
	if is_normal_win(cur) then
		return cur
	end
	local prev = vim.fn.win_getid(vim.fn.winnr("#"))
	if is_normal_win(prev) then
		return prev
	end
	for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
		if is_normal_win(w) then
			return w
		end
	end
	vim.cmd("aboveleft split")
	return api.nvim_get_current_win()
end

local function mark_current(row)
	api.nvim_buf_clear_namespace(state.bufnr, ns_cur, 0, -1)
	api.nvim_buf_set_extmark(state.bufnr, ns_cur, row, 0, { line_hl_group = "CompileCurrent", priority = 50 })
	for _, w in ipairs(compile_wins()) do
		api.nvim_win_set_cursor(w, { row + 1, 0 })
	end
end

--- Jump to the idx-th location found in the output.
function M.goto_location(idx)
	local row = state.errors[idx]
	local loc = row and state.locs[row]
	if not loc then
		return
	end
	state.current = idx
	mark_current(row)

	local path = resolve(loc)
	if vim.fn.filereadable(path) == 0 then
		vim.notify("File not found: " .. path, vim.log.levels.WARN, { title = "compile.nvim" })
		return
	end

	-- bufadd() returns the existing buffer if the file is already loaded.
	local buf = vim.fn.bufadd(path)
	local win = find_win(buf, M.config.search_all_tabs) or target_window()

	api.nvim_set_current_win(win) -- also switches tab page if needed
	vim.cmd("normal! m'") -- so <C-o> takes you back
	if api.nvim_win_get_buf(win) ~= buf then
		vim.bo[buf].buflisted = true
		local ok, err = pcall(api.nvim_win_set_buf, win, buf)
		if not ok then
			vim.notify(tostring(err), vim.log.levels.ERROR, { title = "compile.nvim" })
			return
		end
	end

	local lnum = math.max(1, math.min(loc.lnum, api.nvim_buf_line_count(buf)))
	local col = 0
	if loc.col and loc.col > 0 then
		local text = api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ""
		col = math.max(0, math.min(loc.col - 1, #text - 1))
	end
	api.nvim_win_set_cursor(win, { lnum, col })
	vim.cmd("normal! zv")
end

--- Jump to the location on the cursor line of the compilation buffer.
function M.jump_at_cursor()
	local row = api.nvim_win_get_cursor(0)[1] - 1
	local loc = state.locs[row]
	if not loc then
		vim.notify("No location on this line", vim.log.levels.INFO, { title = "compile.nvim" })
		return
	end
	M.goto_location(loc.idx)
end

--- Visit the next (or, with a negative count, previous) location, like
--- Emacs' `next-error`. Works from any window.
function M.next(count)
	count = count or 1
	if #state.errors == 0 then
		vim.notify("No locations found", vim.log.levels.INFO, { title = "compile.nvim" })
		return
	end
	local idx = (state.current or (count > 0 and 0 or #state.errors + 1)) + count
	if idx < 1 or idx > #state.errors then
		vim.notify(count > 0 and "No more locations" or "No previous locations", vim.log.levels.INFO, {
			title = "compile.nvim",
		})
		return
	end
	M.goto_location(idx)
end

function M.prev(count)
	M.next(-(count or 1))
end

function M.first()
	state.current = nil
	M.next(1)
end

--- Move the cursor (inside the compilation buffer) to the next/prev
--- location line without opening the file.
local function move_cursor(dir, count)
	local row = api.nvim_win_get_cursor(0)[1] - 1
	local target
	for _ = 1, math.max(count, 1) do
		target = nil
		if dir > 0 then
			for _, r in ipairs(state.errors) do
				if r > row then
					target = r
					break
				end
			end
		else
			for i = #state.errors, 1, -1 do
				if state.errors[i] < row then
					target = state.errors[i]
					break
				end
			end
		end
		if not target then
			break
		end
		row = target
	end
	if row ~= api.nvim_win_get_cursor(0)[1] - 1 then
		api.nvim_win_set_cursor(0, { row + 1, 0 })
	end
end

--- Send all locations to the quickfix list and open it.
function M.to_quickfix()
	local items = {}
	for _, row in ipairs(state.errors) do
		local loc = state.locs[row]
		table.insert(items, {
			filename = resolve(loc),
			lnum = loc.lnum,
			col = loc.col or 0,
			text = vim.trim(api.nvim_buf_get_lines(state.bufnr, row, row + 1, false)[1] or ""),
			type = loc.severity:sub(1, 1):upper(),
		})
	end
	vim.fn.setqflist({}, " ", { title = "Compile: " .. (state.cmd or ""), items = items })
	vim.cmd("copen")
end

---------------------------------------------------------------------------
-- Keymaps
---------------------------------------------------------------------------

function set_keymaps(buf)
	local km = M.config.keymaps or {}
	local function map(lhs, fn, desc)
		if lhs then
			vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, silent = true, desc = desc })
		end
	end
	map(km.jump, M.jump_at_cursor, "Jump to location")
	map(km.next, function()
		move_cursor(1, vim.v.count1)
	end, "Next location")
	map(km.prev, function()
		move_cursor(-1, vim.v.count1)
	end, "Previous location")
	map(km.recompile, M.recompile, "Recompile")
	map(km.interrupt, M.interrupt, "Interrupt compilation")
	map(km.quickfix, M.to_quickfix, "Send locations to quickfix")
	map(km.close, M.close, "Close compilation window")
	map("<2-LeftMouse>", M.jump_at_cursor, "Jump to location")
end

---------------------------------------------------------------------------
-- Highlights
---------------------------------------------------------------------------

function M.set_highlights()
	local links = {
		CompileError = "DiagnosticError",
		CompileWarning = "DiagnosticWarn",
		CompileInfo = "DiagnosticInfo",
		CompileLineNr = "Number",
		CompileHeader = "Comment",
		CompileCommand = "Title",
		CompileSuccess = "DiagnosticOk",
		CompileFailure = "DiagnosticError",
		CompileCurrent = "QuickFixLine",
	}
	for group, link in pairs(links) do
		api.nvim_set_hl(0, group, { link = link, default = true })
	end
end

return M
