-- Run from the repo root: nvim --headless -u NONE -l tests/requests_spec.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd())
local renderer = require('render-markdown-mermaid.renderer')
local spawn = renderer.render
-- Stop answering at some point, so that an endless render loop fails a check
-- instead of hanging Neovim.
local MAX_REQUESTS = 20
local requests, failing = 0, false
renderer.render = function(_, _, _, callback)
    requests = requests + 1
    if requests > MAX_REQUESTS then return end
    local result = failing and { ok = false, error = 'failed' } or { ok = true, output = { 'diagram' } }
    vim.schedule(function() callback(result) end)
end
local plugin = require('render-markdown-mermaid')
local display = require('render-markdown-mermaid.display')
local notified = {}
vim.notify_once = function(message) notified[#notified + 1] = message end
local function equal(actual, expected, message)
    assert(vim.deep_equal(actual, expected), message .. ': ' .. vim.inspect(actual))
end
local function shown(buf)
    local mark = vim.api.nvim_buf_get_extmarks(buf, display.ns, 0, -1, { details = true })[1]
    return mark and vim.trim(mark[4].virt_lines[1][1][1]) or nil
end
local function expect(buf, text, message)
    assert(vim.wait(1000, function() return shown(buf) == text end, 5), message .. ': ' .. vim.inspect(shown(buf)))
end
local function setup(opts)
    plugin.setup(vim.tbl_extend('force', { auto_setup_render_markdown = false, debounce = 60000 }, opts or {}))
end
local function set_diagram(buf, edge)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '# Test', '```mermaid', 'graph LR', edge, '```' })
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
cases['failed render'] = function(buf)
    setup()
    set_diagram(buf, 'A --> Retry')
    failing = true
    display.render(buf, plugin.config)
    expect(buf, plugin.config.ui.error, 'it must be shown')
    failing = false
    display.render(buf, plugin.config)
    equal(requests, 1, 'it must not be retried on every pass')
    local now = vim.uv.now
    vim.uv.now = function() return now() + 60000 end
    display.render(buf, plugin.config)
    vim.uv.now = now
    expect(buf, 'diagram', 'it must be retried after the delay')
    equal(requests, 2, 'one retry must be enough')
end
cases['cache=false'] = function(buf)
    setup({ cache = false })
    set_diagram(buf, 'A --> Uncached')
    display.render(buf, plugin.config)
    expect(buf, 'diagram', 'the diagram must be shown')
    vim.wait(200, function() return requests > 1 end, 5)
    display.render(buf, plugin.config)
    equal(requests, 1, 'an unchanged fence must not be rendered again')
    set_diagram(buf, 'A --> Changed')
    display.render(buf, plugin.config)
    equal(requests, 2, 'a changed fence must be rendered')
    set_diagram(buf, 'A --> Uncached')
    display.render(buf, plugin.config)
    equal(requests, 3, 'results of earlier sources must not be kept')
end
cases['cache key'] = function(buf)
    setup()
    set_diagram(buf, 'A --> Key')
    -- Keys that were added and removed earlier change the order of the others.
    for removed = 0, 32 do
        local cli = {}
        for index = 1, removed do cli['removed' .. index] = 1 end
        cli.border_padding, cli.padding_x, cli.padding_y = 1, 1, 1
        for index = 1, removed do cli['removed' .. index] = nil end
        display.render(buf, vim.tbl_extend('force', plugin.config, { cli = cli }))
    end
    equal(requests, 1, 'equal options must share one entry')
end

local failures = {}
local buf = vim.api.nvim_get_current_buf()
vim.bo[buf].filetype = 'markdown'
for name, check in vim.spairs(cases) do
    requests, failing = 0, false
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
