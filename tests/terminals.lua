vim.opt.rtp:prepend(vim.fn.getcwd())
local api = require('task_tools')
local terminal = require('task_tools.terminal')
local checks = 0
local function check(value, message)
  assert(value, message)
  checks = checks + 1
end
local function text(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
end
local function wait(predicate)
  assert(vim.wait(3000, predicate), 'terminal state timeout')
end
local root = vim.fn.tempname()
vim.fn.mkdir(root, 'p')
local options = {
  key = 'independent',
  cwd = root,
  name = 'Shell 100%',
  cmd = { 'sh', '-c', [[printf 'ENV:%s
' "$TERMINAL_TEST"; read a; printf 'ANSWER:%s
' "$a"; read b; exit 7]] },
}
local ok, err = xpcall(function()
  api.setup({ open = false, env = { TERMINAL_TEST = 'shared' } })
  local task = assert(api.run({ name = 'Real task', cmd = { 'printf', 'build' } }))
  wait(function()
    return api.get(task).status == 'success'
  end)
  local before, counts = api.list(), api.status()
  local events = {}
  local unsubscribe = api.subscribe(function(snapshot)
    events[#events + 1] = snapshot.id
  end)
  local layout = vim.fn.winlayout()
  local buf = assert(api.terminal(options))
  local entry = terminal.get(buf)
  wait(function()
    return text(buf):find('ENV:shared')
  end)
  check(entry.buf == buf and entry.running and entry.key == options.key, 'toggle returns a terminal buffer')
  check(vim.deep_equal(layout, vim.fn.winlayout()), 'standalone float preserves split layout')
  local win = vim.fn.win_findbuf(buf)[1]
  check(vim.api.nvim_win_get_config(win).title[1][1]:find('Shell 100%%'), 'title uses shell name')
  check(not vim.wo[win].statusline:find('Task #', 1, true), 'shell has no task statusline')
  local snapshot = terminal.get(buf)
  snapshot.cmd[1] = 'changed'
  check(terminal.get(buf).cmd[1] == 'sh', 'terminal snapshots are isolated')
  check(terminal.send(buf, 'hello\n'), 'independent terminal accepts input')
  wait(function()
    return text(buf):find('ANSWER:hello')
  end)
  check(vim.deep_equal(before, api.list()) and vim.deep_equal(counts, api.status()), 'shell never enters task state')
  check(not vim.tbl_contains(events, task + 1), 'shell emits no task progress events')
  check(api.terminal(options) == buf and #vim.fn.win_findbuf(buf) == 0, 'toggle hides without stopping')
  check(terminal.get(buf).running, 'hidden shell remains alive')
  check(api.terminal(options) == buf and terminal.get(buf).job == entry.job, 'toggle reuses original PTY')
  terminal.hide(buf)
  check(terminal.show(buf, { focus = false, window = { position = 'right', width = 30 } }) == buf, 'split view')
  check(vim.api.nvim_win_get_config(vim.fn.win_findbuf(buf)[1]).relative == '', 'standalone split supported')
  terminal.hide(buf)
  api.quickfix(nil, { open = false })
  check(vim.fn.getqflist({ context = 0 }).context.id == task, 'latest task action ignores shell')
  local bundle = root .. '/tasks.json'
  check(api.save(bundle) == 1, 'session contains only task definitions')
  local saved = vim.json.decode(table.concat(vim.fn.readfile(bundle), '\n'))
  check(#saved.tasks == 1 and saved.tasks[1].name == 'Real task', 'shell is absent from saved tasks')
  api.setup({ open = false, history = 1 })
  check(terminal.get(buf).running, 'reconfiguration preserves shell')
  local second = assert(terminal.toggle({ key = 'second', cmd = { 'sleep', '10' }, focus = false }))
  check(#terminal.list() == 2 and #api.list() == 1, 'independent terminal slots do not consume task history')
  check(terminal.send(buf, 'finish\n'), 'finish shell')
  wait(function()
    return terminal.get(buf).exit_code == 7
  end)
  check(not terminal.get(buf).running and not terminal.send(buf, 'late\n'), 'finished terminal rejects input')
  local replacement = assert(api.terminal(options))
  check(replacement ~= buf and terminal.get(replacement).running, 'finished slot starts a fresh shell')
  wait(function()
    return text(replacement):find('ENV:', 1, true)
  end)
  local job = terminal.get(second).job
  vim.api.nvim_buf_delete(second, { force = true })
  wait(function()
    return vim.fn.jobwait({ job }, 0)[1] ~= -1
  end)
  check(not terminal.get(second), 'wiping removes terminal and stops its process')
  local size = #terminal.list()
  local invalid, invalid_error = terminal.toggle({ cmd = { '/no-task-tools-terminal' } })
  check(not invalid and invalid_error:find('cannot start terminal'), 'failed launch returns an error')
  check(#terminal.list() == size and #api.list() == 1, 'failed launch leaks no terminal or task')
  check(not terminal.toggle({ window = { width = 0 } }), 'invalid window rejected before launch')
  check(not terminal.toggle({ key = {} }) and #terminal.list() == size, 'invalid slot key rejected before launch')
  terminal.hide(replacement)
  local source = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(source, replacement)
  local unrelated = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, {
    relative = 'editor',
    row = 0,
    col = 0,
    width = 10,
    height = 2,
  })
  terminal.hide(replacement)
  check(
    vim.api.nvim_win_is_valid(unrelated) and #vim.fn.win_findbuf(replacement) == 0 and terminal.get(replacement).running,
    'hide replaces the last normal window while preserving unrelated floats'
  )
  vim.api.nvim_win_close(unrelated, true)
  job = terminal.get(replacement).job
  api.dispose()
  api.dispose()
  wait(function()
    return vim.fn.jobwait({ job }, 0)[1] ~= -1
  end)
  check(#terminal.list() == 0 and vim.fn.exists('#TaskToolsTerminals') == 0, 'disposal releases standalone terminals')
  check(
    vim.api.nvim_buf_is_valid(replacement) and text(replacement):find('ENV:', 1, true),
    'disposal preserves output buffers'
  )
  api.setup({ open = false })
  local restarted = assert(terminal.toggle({ cmd = { 'sleep', '10' }, focus = false }))
  check(terminal.get(restarted).running, 'terminal manager rebuilds after disposal')
  check(terminal.stop(restarted), 'terminal stop is independent of TaskStop')
  wait(function()
    return not terminal.get(restarted).running
  end)
  unsubscribe()
end, debug.traceback)
api.dispose()
vim.fn.delete(root, 'rf')
if not ok then
  io.stderr:write(err .. '\n')
  vim.cmd('cquit 1')
end
print(('PASS independent terminals: %d checks'):format(checks))
vim.cmd('qa!')
