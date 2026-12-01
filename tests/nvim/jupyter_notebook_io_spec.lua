-- Drive the real notebook autocmds with a disposable file and converter.
local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
local path = dir .. "/notebook.ipynb"
local contents = [[{"cells":[{"cell_type":"code","source":["print(1)"],"outputs":[{"text":["1"]}]}]}]]
vim.fn.writefile({ contents }, path)
local original_path = vim.env.PATH
local notifications = {}
vim.notify = function(msg) table.insert(notifications, msg) end
require("jupyter.autocmds").setup()

local ok, err = pcall(function()
  -- Shadow even a locally installed jupytext to exercise the missing binary.
  vim.env.PATH = dir
  vim.cmd.edit(vim.fn.fnameescape(path))
  assert(vim.b.jupyter_read_failed, "a missing converter must disable writes")

  local converter = dir .. "/jupytext"
  vim.fn.writefile({
    "#!/bin/sh",
    'if [ "$1" = "--update" ]; then',
    '  printf "%s\\n" saved > "$7"',
    "else",
    '  printf "%s\\n" "# %%" "print(1)"',
    "fi",
  }, converter)
  assert(vim.fn.setfperm(converter, "rwx------") == 1)
  vim.cmd.write()
  assert(vim.fn.readfile(path)[1] == contents, "a failed read must preserve the original notebook")
  assert(notifications[#notifications]:match("not saving"), "the refused write should explain how to retry")

  vim.cmd.edit()
  assert(not vim.b.jupyter_read_failed and vim.bo.filetype == "python")
  assert(vim.api.nvim_buf_get_lines(0, 1, 2, false)[1] == "print(1)")
  vim.cmd.write()
  assert(vim.fn.readfile(path)[1] == "saved", "reloading successfully must re-enable the converter")
end)
vim.env.PATH = original_path
vim.fn.delete(dir, "rf")
assert(ok, err)
print("Notebook failed-read protection and retry passed")
