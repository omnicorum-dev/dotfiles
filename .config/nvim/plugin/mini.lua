vim.pack.add({ "https://github.com/nvim-mini/mini.nvim" })

require("mini.ai").setup() -- better text objects: cif, daa, vi(, etc.
require("mini.pairs").setup() -- auto-close brackets and quotes
require("mini.statusline").setup()

-- LazyVim's surround mappings (mini's defaults are sa/sd/sr)
require("mini.surround").setup({
	mappings = {
		add = "gsa",
		delete = "gsd",
		find = "gsf",
		find_left = "gsF",
		highlight = "gsh",
		replace = "gsr",
		update_n_lines = "gsn",
	},
})

-- File explorer you edit like a buffer
require("mini.files").setup()

vim.keymap.set("n", "<leader>e", function()
	local path = vim.api.nvim_buf_get_name(0)
	require("mini.files").open(path ~= "" and path or nil)
end, { desc = "File explorer" })

vim.api.nvim_create_autocmd("User", {
	pattern = "MiniFilesBufferCreate",
	callback = function(args)
		vim.keymap.set("n", "<CR>", function()
			require("mini.files").go_in({ close_on_file = true })
		end, { buffer = args.data.buf_id, desc = "Open and close explorer" })
	end,
})

-- In mini.files: <C-s> applies edits, <C-x> discards them, from normal or insert mode.
-- Both answer mini.files' own confirmation dialog: 1 = Yes (apply), 2 = No (discard).
local function mini_files_sync(answer)
	return function()
		vim.cmd("stopinsert")
		local confirm = vim.fn.confirm
		vim.fn.confirm = function()
			return answer
		end
		local ok, err = pcall(require("mini.files").synchronize)
		vim.fn.confirm = confirm -- always put the real one back
		if not ok then
			error(err)
		end
	end
end

vim.api.nvim_create_autocmd("User", {
	pattern = "MiniFilesBufferCreate",
	callback = function(args)
		local buf = args.data.buf_id
		vim.keymap.set({ "n", "i" }, "<C-s>", mini_files_sync(1), { buffer = buf, desc = "Apply file changes" })
		vim.keymap.set({ "n", "i" }, "<C-x>", mini_files_sync(2), { buffer = buf, desc = "Discard file changes" })
	end,
})
