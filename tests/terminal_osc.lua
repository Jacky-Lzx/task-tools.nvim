vim.opt.rtp:prepend(vim.fn.getcwd())
local api = require('task_tools')
local core = require('task_tools.core')
local config = require('task_tools.config')
local checks = 0
local function check(value, message)
  assert(value, message)
  checks = checks + 1
end
local sent = {}
local original_send = vim.api.nvim_ui_send
local ack, serial = {}, 0
vim.api.nvim_create_autocmd('TermRequest', {
  callback = function(event)
    local value = event.data.sequence:match('^\027%]777;ack=(%d+)$')
    if value then
      ack[event.buf] = tonumber(value)
    end
  end,
})
local function launch()
  local id = assert(api.run({
    mode = 'terminal',
    cmd = { 'sh', '-c', [[stty -echo; printf 'READY\n'; while IFS= read -r line; do printf '%b' "$line"; done]] },
  }, { open = false }))
  assert(
    vim.wait(3000, function()
      return table.concat(api.output(id)):find('READY')
    end),
    'terminal readiness'
  )
  return id
end
local function emit(id, escaped)
  serial = serial + 1
  assert(api.send(id, escaped .. '\\033]777;ack=' .. serial .. '\\007\n'))
  assert(
    vim.wait(3000, function()
      return ack[api.get(id).buf] == serial
    end),
    'OSC acknowledgement'
  )
end
local function stop(id)
  assert(api.stop(id))
  assert(
    vim.wait(3000, function()
      return not core.active(api.get(id))
    end),
    'terminal stop'
  )
end
local function expect(values, message)
  check(vim.deep_equal(sent, values), message .. ': ' .. vim.inspect(sent))
  sent = {}
end
-- 0.11 has no terminator metadata; the stub lets it exercise the state machine.
local C = '\027]133;C' .. (vim.fn.has('nvim-0.12') == 1 and '\007' or '\027\\')
local D = '\027]133;D;7\027\\'
local finish = '\027]133;D\027\\'
local ok, err = xpcall(function()
  api.setup({ open = false })
  check(not config.values.forward_osc133, 'forwarding is opt-in')
  local before = vim.deepcopy(config.values)
  check(not pcall(api.setup, { forward_osc133 = 'yes' }), 'reject non-boolean option')
  check(vim.deep_equal(before, config.values), 'invalid setup preserves configuration')
  vim.api.nvim_ui_send = nil
  check(not pcall(api.setup, { forward_osc133 = true }), 'require host output API when enabled')
  check(vim.deep_equal(before, config.values), 'unsupported setup preserves configuration')
  vim.api.nvim_ui_send = function(value)
    sent[#sent + 1] = value
  end
  local first = launch()
  emit(first, '\\033]133;C\\007\\033]133;D;7\\033\\\\')
  expect({}, 'default consumes inner OSC without forwarding')
  api.setup({ open = false, forward_osc133 = true })
  api.setup({ open = false, forward_osc133 = true })
  local immediate = assert(api.run({
    mode = 'terminal',
    cmd = { 'sh', '-c', [[printf '\033]133;C\007\033]133;D;7\033\\']] },
  }))
  assert(vim.wait(3000, function()
    return not core.active(api.get(immediate))
  end))
  expect({ C, D }, 'immediate launch/exit preserves the final reported status')
  emit(first, '\\033]133;A\\007\\033]133;B\\007\\033]777;private\\007\\033]133;Cat\\007')
  expect({}, 'prompt, unrelated and malformed OSC stay internal')
  emit(first, '\\033]133;D;7\\033\\\\')
  expect({}, 'orphan completion is ignored')
  emit(first, '\\033]133;C\\007\\033]133;C\\007')
  expect({ C }, 'begin attaches to an existing terminal once; duplicates are ignored')
  local second = launch()
  emit(second, '\\033]133;C\\007\\033]133;D;7\\033\\\\')
  expect({}, 'another terminal cannot interrupt the owner')
  emit(first, '\\033]133;D;7\\033\\\\')
  expect({ D }, 'owner completion preserves status and ST terminator')
  emit(second, '\\033]133;C;cmdline=echo%20hello\\033\\\\')
  expect({ '\027]133;C;cmdline=echo%20hello\027\\' }, 'next command preserves parameters')
  api.setup({ open = false })
  expect({ finish }, 'disabling closes an active command without inventing its status')
  emit(second, '\\033]133;D;7\\033\\\\')
  expect({}, 'disabled completion is ignored')
  api.setup({ open = false, forward_osc133 = true })
  emit(first, '\\033]133;C\\007')
  stop(first)
  expect({ C, finish }, 'process exit closes an unfinished command')
  emit(second, '\\033]133;C\\007')
  vim.api.nvim_buf_delete(api.get(second).buf, { force = true })
  expect({ C, finish }, 'wiping releases ownership')
  assert(vim.wait(3000, function()
    return not core.active(api.get(second))
  end))
  local third = launch()
  emit(third, '\\033]133;C\\007')
  api.dispose()
  api.dispose()
  expect({ C, finish }, 'disposal closes exactly once')
  check(vim.fn.exists('#TaskToolsTerminalOSC') == 0, 'disposal removes OSC observers')
  api.setup({ open = false, forward_osc133 = true })
  local fourth = launch()
  emit(fourth, '\\033]133;C\\007\\033]133;D;7\\033\\\\')
  expect({ C, D }, 'new terminals work after disposal')
  -- A foreign :terminal and pipe jobs must never acquire the forwarding slot.
  local foreign = vim.api.nvim_create_buf(false, true)
  local job = vim.api.nvim_buf_call(foreign, function()
    return vim.fn.jobstart({ 'sh', '-c', [[printf '\033]133;C\007\033]133;D;7\007']] }, { term = true })
  end)
  assert(vim.wait(3000, function()
    return vim.fn.jobwait({ job }, 0)[1] ~= -1
  end))
  local pipe = assert(api.run({ cmd = { 'sh', '-c', [[printf '\033]133;C\007\033]133;D;7\007']] } }))
  assert(vim.wait(3000, function()
    return not core.active(api.get(pipe))
  end))
  expect({}, 'foreign terminals and pipe jobs are excluded')
  vim.api.nvim_buf_delete(foreign, { force = true })
  stop(fourth)
end, debug.traceback)
api.dispose()
vim.api.nvim_ui_send = original_send
if not ok then
  io.stderr:write(err .. '\n')
  vim.cmd('cquit 1')
end
print(('PASS terminal OSC: %d checks'):format(checks))
vim.cmd('qa!')
