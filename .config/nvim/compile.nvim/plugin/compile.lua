if vim.g.loaded_compile_nvim then
  return
end
vim.g.loaded_compile_nvim = true

local function c()
  return require("compile")
end

local cmd = vim.api.nvim_create_user_command

cmd("Compile", function(opts)
  if opts.args == "" then
    c().prompt()
  else
    c().compile(opts.args)
  end
end, { nargs = "*", complete = "shellcmd", desc = "Run a command and capture its output" })

cmd("Recompile", function()
  c().recompile()
end, { desc = "Re-run the last :Compile command" })

cmd("CompileInterrupt", function()
  c().interrupt()
end, { desc = "Stop the running compilation" })

cmd("CompileOpen", function()
  c().open()
end, { desc = "Show the compilation buffer" })

cmd("CompileClose", function()
  c().close()
end, { desc = "Close the compilation window" })

cmd("CompileToggle", function()
  c().toggle()
end, { desc = "Show or hide the compilation window" })

cmd("CompileNext", function(opts)
  c().next(opts.count)
end, { count = 1, desc = "Jump to the next location in the compilation output" })

cmd("CompilePrev", function(opts)
  c().prev(opts.count)
end, { count = 1, desc = "Jump to the previous location in the compilation output" })

cmd("CompileFirst", function()
  c().first()
end, { desc = "Jump to the first location in the compilation output" })

cmd("CompileQuickfix", function()
  c().to_quickfix()
end, { desc = "Send compilation locations to the quickfix list" })

require("compile").set_highlights()
vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("compile.nvim", { clear = true }),
  callback = function()
    require("compile").set_highlights()
  end,
})
