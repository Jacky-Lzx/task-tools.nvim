vim.opt.rtp:prepend(vim.fn.getcwd())
local task_tools = require('task_tools')
local integration = require('task_tools.integrations.workspace')
local temp = vim.fn.tempname()
vim.fn.mkdir(temp, 'p')

local registered, removed = nil, false
local fake = {
  register_session_provider = function(provider)
    registered = provider
    return {
      remove = function()
        removed = true
      end,
    }
  end,
}

package.loaded.workspace_tools = fake
integration.dispose()
task_tools.setup({})
assert(registered and registered.name == 'task-tools', 'workspace provider was not registered')
assert(type(registered.before_capture) == 'function' and type(registered.after_capture) == 'function')
assert(type(registered.before_restore) == 'function' and type(registered.after_restore) == 'function')

local sidecar = temp .. '/tasks.json'
local function context(reason)
  return {
    reason = reason,
    sidecar = function(name)
      assert(name == 'tasks')
      return sidecar
    end,
  }
end

task_tools.open({ focus = false })
assert(require('task_tools.ui').is_open(), 'task list did not open')
local state = registered.before_capture(context('manual_save'))
assert(vim.fn.filereadable(sidecar) == 1, 'task sidecar was not written')
assert(not require('task_tools.ui').is_open(), 'task list was not hidden before capture')
registered.after_capture(context('manual_save'), state)
assert(require('task_tools.ui').is_open(), 'task list was not restored after manual save')
registered.before_restore(context('manual_restore'))
assert(not require('task_tools.ui').is_open(), 'task list was not hidden before restore')
task_tools.close()

vim.fn.writefile({
  vim.json.encode({
    version = 1,
    tasks = {
      { name = 'fixture', cmd = { 'sh', '-c', 'true' }, cwd = temp, mode = 'pipe' },
    },
  }),
}, sidecar)
registered.after_restore(context('manual_restore'))
local definitions = require('task_tools.session').definitions()
assert(#definitions == 1 and definitions[1].name == 'fixture', 'task sidecar was not loaded')

vim.api.nvim_exec_autocmds('User', {
  pattern = 'WorkspaceToolsDeleted',
  data = {
    sidecar = function()
      return sidecar
    end,
  },
})
assert(vim.fn.filereadable(sidecar) == 0, 'deleted workspace did not remove the task sidecar')

integration.dispose()
assert(removed, 'workspace provider handle was not removed')
assert(vim.fn.exists('#TaskToolsWorkspace') == 0, 'workspace integration augroup leaked')

-- Load-order handshake: workspace-tools may load after task-tools.
package.loaded.workspace_tools = nil
registered, removed = nil, false
integration.setup()
assert(vim.fn.exists('#TaskToolsWorkspace') == 1, 'workspace ready listener was not installed')
package.loaded.workspace_tools = fake
vim.api.nvim_exec_autocmds('User', { pattern = 'WorkspaceToolsReady' })
assert(registered and registered.name == 'task-tools', 'WorkspaceToolsReady did not register the provider')
integration.dispose()
assert(removed, 'workspace ready provider was not removed')

-- task_tools.setup owns the integration lifecycle.
package.loaded.workspace_tools = fake
registered, removed = nil, false
task_tools.setup({})
assert(registered and registered.name == 'task-tools', 'task_tools.setup did not register the provider')
task_tools.dispose()
assert(removed, 'task_tools.dispose did not remove the provider')

package.loaded.workspace_tools = nil
print('task-tools.nvim: optional workspace task provider lifecycle passed')
vim.cmd('qa!')
