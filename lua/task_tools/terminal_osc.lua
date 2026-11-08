local M = {}
local config = require('task_tools.config')
local buffers = {}
local group, owner
local finish = '\027]133;D\027\\'

local function release()
  if owner then
    owner = nil
    -- The child did not report a command status; do not invent one.
    vim.api.nvim_ui_send(finish)
  end
end

function M.detach(buf)
  buffers[buf] = nil
  if owner == buf then
    release()
  end
end

function M.setup()
  if not config.values.forward_osc133 then
    release()
  end
  if group or not next(buffers) then
    return
  end
  group = vim.api.nvim_create_augroup('TaskToolsTerminalOSC', { clear = true })
  vim.api.nvim_create_autocmd('TermRequest', {
    group = group,
    callback = function(event)
      if not buffers[event.buf] or not config.values.forward_osc133 then
        return
      end
      local data = event.data
      local kind, suffix = data.sequence:match('^\027%]133;([CD])(.*)$')
      if not kind or (suffix ~= '' and suffix:sub(1, 1) ~= ';') then
        return
      end
      if kind == 'C' then
        -- One outer terminal cannot represent concurrent inner command states.
        if owner then
          return
        end
        owner = event.buf
      elseif owner == event.buf then
        owner = nil
      else
        return
      end
      vim.api.nvim_ui_send(data.sequence .. (data.terminator or '\027\\'))
    end,
  })
  vim.api.nvim_create_autocmd({ 'TermClose', 'BufWipeout' }, {
    group = group,
    callback = function(event)
      M.detach(event.buf)
    end,
  })
  vim.api.nvim_create_autocmd('VimLeavePre', { group = group, callback = release })
end

function M.attach(buf)
  buffers[buf] = true
  M.setup()
end

function M.dispose()
  release()
  buffers = {}
  if group then
    vim.api.nvim_del_augroup_by_id(group)
    group = nil
  end
end

return M
