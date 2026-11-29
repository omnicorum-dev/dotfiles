-- compile.nvim lives in this config at compile.nvim/. It isn't installed
-- through vim.pack, so put it on the runtimepath by hand.
local dir = vim.fn.stdpath("config") .. "/compile.nvim"
vim.opt.runtimepath:append(dir)

-- Startup has already scanned plugin/ dirs by now, so source this one's ourselves.
for _, file in ipairs(vim.fn.glob(dir .. "/plugin/**/*.{vim,lua}", false, true)) do
	vim.cmd.source(file)
end

local compile = require("compile")
compile.setup({
	default_command = "",

	-- Where the output window opens:
	--   "horizontal"  full-width split along the bottom
	--   "vertical"    full-height split on the right
	--   "auto"        vertical when the editor is at least `auto_columns` wide
	direction = "auto",

	-- Rows (horizontal) or columns (vertical). nil = 15 rows / 40% of the width.
	size = nil,
	auto_columns = 160,

	-- Move the cursor into the output window when a run starts.
	focus = true,
})

local map = vim.keymap.set
map("n", "<leader>cc", "<cmd>Compile<cr>", { desc = "Compile" })
map("n", "<leader>cr", "<cmd>Recompile<cr>", { desc = "Recompile" })
map("n", "<leader>cq", "<cmd>CompileToggle<cr>", { desc = "Toggle compile window" })
map("n", "]e", "<cmd>CompileNext<cr>", { desc = "Next compile error" })
map("n", "[e", "<cmd>CompilePrev<cr>", { desc = "Previous compile error" })
