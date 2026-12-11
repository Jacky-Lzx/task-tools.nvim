-- Optional workspace-tools adapter. Requiring this module loads no workspace module.
local M = {}

local group = 'TaskToolsWorkspace'
local handle

local function available()
  local workspace = package.loaded.workspace_tools
  if type(workspace) == 'table' and type(workspace.register_session_provider) == 'function' then
    return workspace
  end
end

local function hide_window(win)
  local tab = vim.api.nvim_win_get_tabpage(win)
  if #vim.api.nvim_tabpage_list_wins(tab) == 1 then
    vim.api.nvim_win_call(win, function()
      vim.cmd('enew')
    end)
  else
    vim.api.nvim_win_close(win, true)
  end
end

local function hide_buffer(buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    hide_window(win)
  end
end

local function snapshot()
  local ui = require('task_tools.ui')
  local core = require('task_tools.core')
  local terminal = require('task_tools.terminal')
  local state = { list = ui.is_open(), outputs = {}, terminals = {} }
  for _, task in ipairs(core.list()) do
    if task.buf and vim.api.nvim_buf_is_valid(task.buf) and #vim.fn.win_findbuf(task.buf) > 0 then
      state.outputs[#state.outputs + 1] = task.id
    end
  end
  for _, entry in ipairs(terminal.list()) do
    if entry.buf and vim.api.nvim_buf_is_valid(entry.buf) and #vim.fn.win_findbuf(entry.buf) > 0 then
      state.terminals[#state.terminals + 1] = entry.buf
    end
  end
  return state
end

local function close(state)
  local ui = require('task_tools.ui')
  local terminal = require('task_tools.terminal')
  if state.list then
    ui.close()
  end
  for _, id in ipairs(state.outputs) do
    local task = require('task_tools.core').get(id)
    if task and task.buf then
      hide_buffer(task.buf)
    end
  end
  for _, buf in ipairs(state.terminals) do
    terminal.hide(buf)
  end
end

local function reopen(state)
  if state.list then
    require('task_tools').open({ focus = false })
  end
  for _, id in ipairs(state.outputs) do
    require('task_tools').show(id, { focus = false })
  end
  for _, buf in ipairs(state.terminals) do
    require('task_tools.terminal').show(buf, { focus = false })
  end
end

local function notify(message)
  vim.notify('task-tools: ' .. tostring(message), vim.log.levels.WARN)
end

local function provider()
  return {
    name = 'task-tools',
    priority = 100,
    before_capture = function(ctx)
      local path = ctx.sidecar and ctx.sidecar('tasks')
      if path then
        local ok, err = pcall(require('task_tools.session').save, path)
        if not ok then
          notify(err)
        end
      end
      local state = snapshot()
      close(state)
      return state
    end,
    after_capture = function(ctx, state)
      if ctx.reason ~= 'exit_save' and state then
        pcall(reopen, state)
      end
    end,
    before_restore = function()
      local state = snapshot()
      close(state)
      return state
    end,
    after_restore = function(ctx)
      local path = ctx.sidecar and ctx.sidecar('tasks')
      if path and vim.fn.filereadable(path) == 1 then
        local ok, err = pcall(require('task_tools.session').load, path)
        if not ok then
          notify(err)
        end
      end
    end,
  }
end

local function deleted(ev)
  local data = ev.data or {}
  if data.sidecar then
    local path = data.sidecar('tasks')
    if path and vim.fn.filereadable(path) == 1 then
      vim.fn.delete(path)
    end
  end
end

function M.setup()
  pcall(vim.api.nvim_del_augroup_by_name, group)
  local augroup = vim.api.nvim_create_augroup(group, { clear = true })
  vim.api.nvim_create_autocmd('User', {
    group = augroup,
    pattern = 'WorkspaceToolsDeleted',
    callback = deleted,
  })

  local workspace = available()
  if workspace then
    if not handle then
      local ok, result = pcall(workspace.register_session_provider, provider())
      if ok then
        handle = result
      end
    end
    return
  end

  vim.api.nvim_create_autocmd('User', {
    group = augroup,
    pattern = 'WorkspaceToolsReady',
    once = true,
    callback = function()
      if handle then
        return
      end
      local loaded = available()
      if loaded then
        local ok, result = pcall(loaded.register_session_provider, provider())
        if ok then
          handle = result
        end
      end
    end,
  })
end

function M.dispose()
  if handle then
    pcall(handle.remove, handle)
    handle = nil
  end
  pcall(vim.api.nvim_del_augroup_by_name, group)
end

return M
