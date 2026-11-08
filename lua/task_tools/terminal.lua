local M = {}
local config = require('task_tools.config')
local window = require('task_tools.terminal_window')
local osc = require('task_tools.terminal_osc')
local entries, slots = {}, {}
local group

local function title(entry)
  return (' %s%s '):format(entry.name:gsub('[\r\n\t]', ' '), entry.running and '' or ' [exited]')
end

local function refresh(entry)
  for _, win in ipairs(vim.fn.win_findbuf(entry.buf)) do
    window.title(win, title(entry))
    vim.wo[win].statusline = title(entry):gsub('%%', '%%%%')
  end
end

function M.get(buf)
  local entry = entries[buf]
  if not entry then
    return nil
  end
  local result = {}
  for _, field in ipairs({ 'buf', 'job', 'key', 'name', 'cmd', 'cwd', 'running', 'exit_code' }) do
    result[field] = vim.deepcopy(entry[field])
  end
  return result
end

function M.list()
  local result = {}
  for _, buf in ipairs(vim.tbl_keys(entries)) do
    result[#result + 1] = M.get(buf)
  end
  table.sort(result, function(a, b)
    return a.buf < b.buf
  end)
  return result
end

function M.hide(buf)
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if vim.api.nvim_get_current_win() == win then
      vim.cmd('stopinsert')
    end
    local normal = 0
    for _, other in ipairs(vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(win))) do
      if vim.api.nvim_win_get_config(other).relative == '' then
        normal = normal + 1
      end
    end
    if vim.api.nvim_win_get_config(win).relative ~= '' or normal > 1 then
      vim.api.nvim_win_close(win, false)
    else
      vim.api.nvim_win_call(win, function()
        vim.cmd('enew')
      end)
    end
  end
end

function M.show(buf, opts)
  local entry = entries[buf]
  if not entry or not vim.api.nvim_buf_is_valid(buf) then
    return nil, 'unknown terminal buffer'
  end
  opts = opts or {}
  local valid, err = pcall(config.terminal, opts.window)
  if not valid then
    return nil, tostring(err)
  end
  local previous = vim.api.nvim_get_current_win()
  local win = vim.fn.win_findbuf(buf)[1]
  if not win then
    win = window.open(buf, opts, title(entry))
  elseif opts.focus ~= false then
    vim.api.nvim_set_current_win(win)
  end
  refresh(entry)
  if opts.focus == false and vim.api.nvim_win_is_valid(previous) then
    vim.api.nvim_set_current_win(previous)
  elseif entry.running then
    vim.cmd('startinsert')
  end
  return buf
end

function M.send(buf, data)
  local entry = entries[buf]
  if not entry or not entry.running then
    return false, 'terminal is not running'
  end
  local ok, err = pcall(vim.fn.chansend, entry.job, data)
  return ok, not ok and tostring(err) or nil
end

function M.stop(buf)
  local entry = entries[buf]
  if not entry or not entry.running then
    return false, 'terminal is not running'
  end
  local ok, result = pcall(vim.fn.jobstop, entry.job)
  return ok and result == 1, (not ok or result ~= 1) and 'could not stop terminal' or nil
end

function M.setup()
  if group or not next(entries) then
    return
  end
  group = vim.api.nvim_create_augroup('TaskToolsTerminals', { clear = true })
  vim.api.nvim_create_autocmd('BufWipeout', {
    group = group,
    callback = function(event)
      local entry = entries[event.buf]
      if entry then
        if entry.running then
          M.stop(event.buf)
        end
        if slots[entry.key] == event.buf then
          slots[entry.key] = nil
        end
        entry.disposed = true
        entries[event.buf] = nil
      end
    end,
  })
  vim.api.nvim_create_autocmd('VimLeavePre', {
    group = group,
    callback = function()
      for buf, entry in pairs(entries) do
        if entry.running then
          M.stop(buf)
        end
      end
    end,
  })
end

function M.toggle(opts)
  opts = opts or {}
  -- Validate before touching slots, windows or processes.
  local ok, spec = pcall(function()
    assert(opts.key == nil or (type(opts.key) == 'string' and opts.key ~= ''), 'terminal key must be a nonempty string')
    config.terminal(opts.window)
    return require('task_tools.process').normalize({
      cmd = opts.cmd or config.values.shell or { vim.o.shell },
      name = opts.name or 'Terminal',
      cwd = opts.cwd,
      env = opts.env,
    })
  end)
  if not ok then
    return nil, tostring(spec)
  end
  local key = opts.key or spec.cwd
  local entry = entries[slots[key]]
  if entry and entry.running and vim.api.nvim_buf_is_valid(entry.buf) then
    if #vim.fn.win_findbuf(entry.buf) > 0 then
      M.hide(entry.buf)
      return entry.buf
    end
    return M.show(entry.buf, opts)
  end
  local buf = vim.api.nvim_create_buf(false, true)
  entry = { buf = buf, key = key, name = spec.name, cmd = spec.cmd, cwd = spec.cwd, running = true }
  entries[buf] = entry
  M.setup()
  vim.bo[buf].bufhidden, vim.bo[buf].swapfile = 'hide', false
  vim.bo[buf].scrollback = math.min(config.values.output.max_lines, 100000)
  osc.attach(buf)
  local started, job = pcall(vim.api.nvim_buf_call, buf, function()
    return vim.fn.jobstart(spec.cmd, {
      term = true,
      cwd = spec.cwd,
      env = next(spec.env) and spec.env or nil,
      on_exit = function(_, code)
        if not entry.disposed then
          entry.running, entry.exit_code = false, code
          refresh(entry)
        end
      end,
    })
  end)
  if not started or job <= 0 then
    osc.detach(buf)
    entries[buf] = nil
    vim.api.nvim_buf_delete(buf, { force = true })
    return nil, 'cannot start terminal: ' .. tostring(job)
  end
  entry.job, slots[key] = job, buf
  vim.keymap.set('n', 'q', function()
    M.hide(buf)
  end, { buffer = buf, silent = true, desc = 'Hide terminal' })
  vim.keymap.set('t', '<C-]>', '<C-\\><C-n>', { buffer = buf, desc = 'Terminal normal mode' })
  return M.show(buf, opts)
end

function M.dispose()
  for buf, entry in pairs(entries) do
    if entry.running then
      M.stop(buf)
    end
    entry.disposed = true
    osc.detach(buf)
    M.hide(buf)
  end
  entries, slots = {}, {}
  if group then
    vim.api.nvim_del_augroup_by_id(group)
    group = nil
  end
end

return M
