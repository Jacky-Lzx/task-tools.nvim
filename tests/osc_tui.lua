vim.opt.rtp:prepend(vim.fn.getcwd())
local api = require('task_tools')
local terminal = require('task_tools.terminal')
local root = assert(vim.env.TASK_TOOLS_OSC_TEST_DIR)
local supported = vim.api.nvim_ui_send ~= nil
local enabled = vim.env.TASK_TOOLS_OSC_ENABLED == '1' and supported
local editor_exit = vim.env.TASK_TOOLS_OSC_EXIT == 'editor'

local function fail(err)
  vim.fn.writefile({ tostring(err) }, root .. '/error')
  vim.cmd('cquit 1')
end

local function screen()
  vim.cmd('redraw!')
  local rows = {}
  for row = 1, vim.o.lines do
    local cells = {}
    for col = 1, vim.o.columns do
      cells[#cells + 1] = vim.fn.screenstring(row, col)
    end
    rows[#rows + 1] = table.concat(cells)
  end
  return table.concat(rows, '\n')
end

local function await(ready, action)
  local started = vim.uv.hrtime()
  local function poll()
    local ok, err = xpcall(function()
      if ready() then
        action()
      else
        assert((vim.uv.hrtime() - started) / 1e9 < 5, 'OSC TUI timeout\n' .. screen())
        vim.defer_fn(poll, 10)
      end
    end, debug.traceback)
    if not ok then
      fail(err)
    end
  end
  vim.schedule(poll)
end

local ok, err = xpcall(function()
  if not supported then
    assert(not pcall(api.setup, { forward_osc133 = true }), 'old Neovim must reject forwarding')
  end
  api.setup({ forward_osc133 = enabled })
  local buf = assert(api.terminal({
    key = 'osc-test',
    cmd = {
      'sh',
      '-c',
      [[printf 'READY> '; read a
printf '\033]133;C;cmdline=task-tools-start\033\\'
printf '\033]133;C;cmdline=duplicate\007'
printf '\033]133;A\007\033]133;B\007\033]777;task-tools-private\007'
printf 'RUNNING> '; read b
printf '\033]133;D;7\007'
printf 'COMPLETE> '; read c
printf '\033]133;C;cmdline=task-tools-abort\033\\'
printf 'ABORTING\n'
if [ "$TASK_TOOLS_OSC_EXIT" = editor ]; then read d; fi
exit 9]],
    },
  }))
  await(function()
    return screen():find('READY>') and vim.api.nvim_get_mode().mode == 't'
  end, function()
    assert(#api.list() == 0 and api.status().running == 0, 'shell must not create a task')
    vim.fn.writefile({ 'begin' }, root .. '/stage')
    await(function()
      return screen():find('RUNNING>')
    end, function()
      vim.fn.writefile({ 'finish' }, root .. '/stage')
      await(function()
        return screen():find('COMPLETE>')
      end, function()
        vim.fn.writefile({ 'abort' }, root .. '/stage')
        await(function()
          return (editor_exit or terminal.get(buf).exit_code == 9) and screen():find('ABORTING')
        end, function()
          vim.fn.writefile({ vim.json.encode({ enabled = enabled, supported = supported }) }, root .. '/result')
          vim.cmd('qa!')
        end)
      end)
    end)
  end)
end, debug.traceback)
if not ok then
  fail(err)
end
