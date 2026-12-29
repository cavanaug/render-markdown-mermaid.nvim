-- Run from the repo root: nvim --headless -u NONE -l tests/requests_spec.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd())
local renderer = require('render-markdown-mermaid.renderer')
local spawn = renderer.render
local plugin = require('render-markdown-mermaid')
local notified = {}
vim.notify_once = function(message) notified[#notified + 1] = message end
local function equal(actual, expected, message)
    assert(vim.deep_equal(actual, expected), message .. ': ' .. vim.inspect(actual))
end
local function setup(opts)
    plugin.setup(vim.tbl_extend('force', { auto_setup_render_markdown = false, debounce = 60000 }, opts or {}))
end

local cases = {}
cases['missing executable'] = function()
    setup()
    local result = nil
    spawn(vim.tbl_extend('force', plugin.config, { cmd = { 'no-such-renderer' } }), 'graph LR', nil,
        function(value) result = value end)
    assert(vim.wait(1000, function() return result ~= nil end, 5), 'the callback must run')
    equal(result.ok, false, 'it must be a failed render')
    equal(#notified, 1, 'it must be reported')
    assert(notified[1]:find('no-such-renderer', 1, true), 'the report must name the executable: ' .. notified[1])
end

local failures = {}
local buf = vim.api.nvim_get_current_buf()
vim.bo[buf].filetype = 'markdown'
for name, check in vim.spairs(cases) do
    local ok, err = xpcall(function() check(buf) end, debug.traceback)
    if not ok then failures[#failures + 1] = name .. ': ' .. err end
end
if #failures > 0 then
    io.stderr:write(table.concat(failures, '\n') .. '\n')
    vim.cmd('cquit 1')
else
    print('render requests: all checks passed')
    vim.cmd('qa!')
end
