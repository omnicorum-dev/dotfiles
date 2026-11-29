-- Depends on snacks.nvim, which plugin/snacks.lua loads first (alphabetical).
local dir = vim.fn.stdpath("config") .. "/tatr.nvim"
vim.opt.runtimepath:append(dir)

-- Startup has already scanned plugin/ dirs by now, so source this one's ourselves.
for _, file in ipairs(vim.fn.glob(dir .. "/plugin/**/*.{vim,lua}", false, true)) do
	vim.cmd.source(file)
end

local tatr = require("tatr")

-- Prefer the binary built in the repo (rerun ./nob there to rebuild).
-- If it isn't there, fall back to whatever `tatr` is on $PATH.
local built = vim.fn.expand("~/Development/tsoding/tatr/build/tatr")

tatr.setup({
	cmd = vim.fn.executable(built) == 1 and built or "tatr",
})

local keys = {
	{
		"<leader>ts",
		function()
			tatr.pick()
		end,
		"Search tasks",
	},
	{
		"<leader>tl",
		function()
			tatr.pick({ live = true })
		end,
		"Query tasks (TQL)",
	},
	{
		"<leader>tc",
		function()
			tatr.pick({ closed = true })
		end,
		"Search closed tasks",
	},
	{ "<leader>tn", tatr.new, "New task" },
	{ "<leader>ta", tatr.summary, "Task summary" },
	{ "<leader>tr", tatr.ref, "Task references" },
	{ "<leader>tf", tatr.find, "Find task" },
	{ "<leader>tx", tatr.yank, "Copy task HUID" },
}
for _, k in ipairs(keys) do
	vim.keymap.set("n", k[1], k[2], { desc = k[3] })
end
