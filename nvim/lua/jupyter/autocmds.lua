-- BufReadCmd / BufWriteCmd for *.ipynb: transparently round-trip via the
-- jupytext CLI. Keeps the buffer as filetype=python with `# %%` markers.

local M = {}

local function notify_err(msg)
  vim.notify("jupyter: " .. msg, vim.log.levels.ERROR)
end

-- Read .ipynb via `jupytext --to py:percent --output - <path>`.
-- Uses nvim_buf_get_name to get the real path (args.match may be a pattern
-- expansion that drops the directory component on some platforms).
local function on_read(args)
  local path = vim.api.nvim_buf_get_name(args.buf)
  if path == "" then path = args.match end
  -- A missing executable throws before systemlist sets shell_error. Keep
  -- writes disabled until the notebook has been fully loaded.
  vim.b[args.buf].jupyter_read_failed = true
  local ok, result = pcall(vim.fn.systemlist, { "jupytext", "--to", "py:percent", "--output", "-", path })
  if not ok or vim.v.shell_error ~= 0 then
    notify_err("jupytext read failed for " .. path)
    return
  end
  vim.api.nvim_buf_set_lines(args.buf, 0, -1, false, result)
  vim.bo[args.buf].filetype = "python"
  vim.bo[args.buf].modified = false
  vim.b[args.buf].jupyter_read_failed = nil
end

-- Write .ipynb by piping current buffer lines to jupytext.
-- args.match is the write target, which differs from the buffer name for
-- `:w other.ipynb`. --update keeps the outputs already stored in the target.
-- BufWriteCmd replaces the whole write, so fire BufWritePre/BufWritePost
-- ourselves to keep format-on-save, gitsigns and LSP sync working.
local function on_write(args)
  if vim.b[args.buf].jupyter_read_failed then
    notify_err("not saving: this notebook failed to load (:e to retry)")
    return
  end
  local path = vim.fn.fnamemodify(args.match, ":p")
  -- resolve() both sides: <amatch> can keep symlinks (macOS /var) that the
  -- buffer name has already resolved.
  local is_own_file = vim.fn.resolve(path)
    == vim.fn.resolve(vim.fn.fnamemodify(vim.api.nvim_buf_get_name(args.buf), ":p"))
  if is_own_file then
    -- Runs LazyVim/conform format-on-save; read the lines only afterwards.
    vim.api.nvim_exec_autocmds("BufWritePre", { buffer = args.buf, modeline = false })
  end
  local lines = vim.api.nvim_buf_get_lines(args.buf, 0, -1, false)
  local tmp = vim.fn.tempname() .. ".py"
  local ok, rc = pcall(function()
    if vim.fn.writefile(lines, tmp) ~= 0 then
      error("writefile")
    end
    vim.fn.system({ "jupytext", "--update", "--from", "py:percent", "--to", "ipynb",
                    "--output", path, tmp })
    return vim.v.shell_error
  end)
  vim.fn.delete(tmp)
  if not ok then
    notify_err("failed to write temp buffer for " .. path)
    return
  end
  if rc ~= 0 then
    notify_err("jupytext write failed for " .. path)
    return
  end
  -- Like a normal `:w other`, writing a copy leaves the buffer untouched.
  if not is_own_file then
    return
  end
  vim.bo[args.buf].modified = false
  vim.api.nvim_exec_autocmds("BufWritePost", {
    buffer = args.buf,
    modeline = false,
  })
end

function M.setup()
  local group = vim.api.nvim_create_augroup("JupyterIpynb", { clear = true })
  vim.api.nvim_create_autocmd("BufReadCmd", {
    group = group,
    pattern = "*.ipynb",
    callback = on_read,
  })
  vim.api.nvim_create_autocmd("BufWriteCmd", {
    group = group,
    pattern = "*.ipynb",
    callback = on_write,
  })
end

return M
