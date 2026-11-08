local M = {}

-- Shared process inputs; task history and interactive terminal slots stay separate.
function M.normalize(spec)
  spec = vim.deepcopy(spec)
  local cmd = spec.cmd
  assert(
    type(cmd) == 'string' or (type(cmd) == 'table' and vim.islist(cmd) and #cmd > 0),
    'cmd must be a string or nonempty argv list'
  )
  if type(cmd) == 'table' then
    for _, value in ipairs(cmd) do
      assert(type(value) == 'string' and not value:find('\0', 1, true), 'argv must contain strings without NUL')
    end
    assert(cmd[1] ~= '', 'executable must not be empty')
  else
    assert(vim.trim(cmd) ~= '' and not cmd:find('\0', 1, true), 'cmd must not be empty or contain NUL')
  end
  spec.cwd = vim.fs.normalize(vim.fn.fnamemodify(spec.cwd or vim.fn.getcwd(), ':p'))
  assert(vim.fn.isdirectory(spec.cwd) == 1, 'directory does not exist: ' .. spec.cwd)
  spec.name = spec.name or (type(cmd) == 'string' and cmd or table.concat(cmd, ' '))
  assert(type(spec.name) == 'string' and spec.name ~= '', 'name must be nonempty')
  assert(spec.env == nil or type(spec.env) == 'table', 'env must be a table')
  spec.env = vim.tbl_extend('force', require('task_tools.config').values.env, spec.env or {})
  for key, value in pairs(spec.env) do
    assert(
      type(key) == 'string' and type(value) == 'string' and not key:find('[=%z]') and not value:find('%z'),
      'env must contain string names and values'
    )
  end
  return spec
end

return M
