-- Run from the repo root: nvim --headless -u NONE -l tests/width_spec.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd())
local renderer = require('render-markdown-mermaid.renderer')
local widths = {}
renderer.render = function(_, _, width, callback)
    widths[#widths + 1] = width or false
    vim.schedule(function() callback({ ok = true, output = { 'diagram' } }) end)
end
local plugin = require('render-markdown-mermaid')
local display = require('render-markdown-mermaid.display')
local function equal(actual, expected, message)
    assert(vim.deep_equal(actual, expected), message .. ': ' .. vim.inspect(actual))
end
local function setup(opts)
    plugin.setup(vim.tbl_extend('force', {
        auto_setup_render_markdown = false, debounce = 0, cmd = { 'termaid' },
    }, opts or {}))
end
local function text_width(win)
    return vim.api.nvim_win_get_width(win) - vim.fn.getwininfo(win)[1].textoff
end
local function width_argument(command)
    for index, argument in ipairs(command) do
        if argument == '--width' then return command[index + 1] end
    end
end
local function run()
    local buf = vim.api.nvim_get_current_buf()
    vim.bo[buf].filetype = 'markdown'
    vim.wo.number = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '# Test', '```mermaid', 'graph LR', 'A --> B', '```' })

    setup()
    equal(plugin.config.width, 'auto', 'termaid must fit the window by default')
    equal(plugin.config.min_width, 60, 'the default minimum width')
    equal(width_argument(renderer.command(plugin.config, 90, '')), '90', 'termaid must receive the width')
    equal(width_argument(renderer.command(plugin.config, nil, '')), nil, 'no width means no width argument')

    local wide = vim.api.nvim_get_current_win()
    display.render(buf, plugin.config)
    equal(widths[#widths], text_width(wide), 'auto must use the text area of the window')

    vim.cmd('belowright 30vsplit')
    local narrow = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_win(wide)
    assert(text_width(narrow) < text_width(wide), 'the split must leave the other window narrower')
    display.render(buf, plugin.config)
    equal(widths[#widths], 60, 'auto must not go below min_width')
    setup({ min_width = 10 })
    display.render(buf, plugin.config)
    equal(widths[#widths], text_width(narrow), 'auto must fit the narrowest window showing the buffer')

    setup({ width = 25 })
    display.render(buf, plugin.config)
    equal(widths[#widths], 25, 'an explicit width must ignore min_width')
    setup({ width = false })
    display.render(buf, plugin.config)
    equal(widths[#widths], false, 'width=false must disable fitting')
    setup({ cmd = { 'selkie' } })
    equal(plugin.config.width, nil, 'renderers without a width option must not get one')
    setup({ min_width = 'wide' })
    equal(plugin.config.min_width, 60, 'an invalid min_width must fall back to the default')
    print('width fitting: all checks passed')
end
local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err .. '\n')
    vim.cmd('cquit 1')
else
    vim.cmd('qa!')
end
