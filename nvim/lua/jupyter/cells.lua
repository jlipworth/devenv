-- Pure helpers for # %% cell boundaries. No side effects; every function
-- takes bufnr/line arguments explicitly so the module is unit-testable.
local M = {}

-- Lua pattern. `%%` matches one literal `%`, so `%%%%` matches `%%`.
-- A line like `# %` (single percent) is NOT a cell marker and must not match.
M.MARKER = "^# %%%%"

-- Bounded chunk size for marker scans: minimizes nvim_buf_get_lines FFI
-- round-trips without copying entire large buffers when markers are nearby.
local CHUNK_SIZE = 256

-- Find the next marker line strictly after `line`, or nil.
function M.find_next_marker(bufnr, line)
  local total = vim.api.nvim_buf_line_count(bufnr)
  if line >= total then
    return nil
  end
  local start_idx = math.max(line, 0)
  while start_idx < total do
    local end_idx = math.min(start_idx + CHUNK_SIZE, total)
    local lines = vim.api.nvim_buf_get_lines(bufnr, start_idx, end_idx, false)
    for offset, l in ipairs(lines) do
      if l:match(M.MARKER) then
        return start_idx + offset
      end
    end
    start_idx = end_idx
  end
  return nil
end

-- Find the previous marker line strictly before `line`, or nil.
function M.find_prev_marker(bufnr, line)
  local stop = math.min(line - 1, vim.api.nvim_buf_line_count(bufnr))
  if stop < 1 then
    return nil
  end
  local end_idx = stop
  while end_idx > 0 do
    local start_idx = math.max(end_idx - CHUNK_SIZE, 0)
    local lines = vim.api.nvim_buf_get_lines(bufnr, start_idx, end_idx, false)
    for i = #lines, 1, -1 do
      if lines[i]:match(M.MARKER) then
        return start_idx + i
      end
    end
    end_idx = start_idx
  end
  return nil
end

-- Return the Lua pattern-matched marker start line at or above `line`.
-- If no marker is found, returns 1 (implicit first cell).
function M.cell_start(bufnr, line)
  return M.find_prev_marker(bufnr, line + 1) or 1
end

-- Return the last line of the cell that contains `line`.
-- If no subsequent marker exists, returns the final line of the buffer.
function M.cell_end(bufnr, line)
  local next_marker = M.find_next_marker(bufnr, line)
  if next_marker then
    return next_marker - 1
  end
  return vim.api.nvim_buf_line_count(bufnr)
end

-- Return (start, end) line numbers for the cell containing `line`.
-- Uses current cursor line if `line` is nil.
function M.current_cell_range(bufnr, line)
  line = line or vim.api.nvim_win_get_cursor(0)[1]
  return M.cell_start(bufnr, line), M.cell_end(bufnr, line)
end

-- Convenience: move cursor to next marker (no-op at end).
function M.goto_next_cell()
  local line = vim.api.nvim_win_get_cursor(0)[1]
  local target = M.find_next_marker(0, line)
  if target then
    vim.api.nvim_win_set_cursor(0, { target, 0 })
  end
end

-- Convenience: move cursor to previous marker (no-op at start).
function M.goto_prev_cell()
  local line = vim.api.nvim_win_get_cursor(0)[1]
  local target = M.find_prev_marker(0, line)
  if target then
    vim.api.nvim_win_set_cursor(0, { target, 0 })
  end
end

-- First marker in the buffer, or line 1 if none exist.
function M.goto_first_cell()
  local target = M.find_next_marker(0, 0) or 1
  vim.api.nvim_win_set_cursor(0, { target, 0 })
end

-- Last marker in the buffer, or final line if none exist.
function M.goto_last_cell()
  local total = vim.api.nvim_buf_line_count(0)
  local target = M.find_prev_marker(0, total + 1) or total
  vim.api.nvim_win_set_cursor(0, { target, 0 })
end

return M
