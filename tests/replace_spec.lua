-- Run from the repo root: nvim --headless -u NONE -l tests/replace_spec.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd())
package.loaded['render-markdown-mermaid.renderer'] = {
    render = function(_, _, _, callback)
        vim.schedule(function() callback({ ok = true, output = { 'diagram' } }) end)
    end,
}
local plugin = require('render-markdown-mermaid')
local display = require('render-markdown-mermaid.display')
local FENCE = { '```mermaid', 'graph TD', '  A --> B', '```' }
local cases = {
    ['text after the fence'] = { before = { '# Test', '' }, after = { 'text', 'more text' } },
    ['a blank line after the fence'] = { before = { '# Test', '' }, after = { '', 'text' } },
    ['a fence at the start'] = { before = {}, after = { 'text', 'more text' } },
    ['a fence at the end'] = { before = { '# Test', '' }, after = {} },
}
local function hidden_rows()
    local hidden = {}
    for row = 0, vim.api.nvim_buf_line_count(0) - 1 do
        local height = vim.api.nvim_win_text_height(0, { start_row = row, end_row = row })
        if height.all - height.fill == 0 then hidden[#hidden + 1] = row + 1 end
    end
    return hidden
end
local function run()
    local buf = vim.api.nvim_get_current_buf()
    vim.bo[buf].filetype = 'markdown'
    vim.wo.conceallevel = 2
    plugin.setup({ auto_setup_render_markdown = false, debounce = 60000, replace = true })
    for name, case in pairs(cases) do
        local lines = vim.list_extend(vim.list_extend(vim.deepcopy(case.before), FENCE), case.after)
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
        vim.api.nvim_win_set_cursor(0, { #case.before > 0 and 1 or #lines, 0 })
        display.render(buf, plugin.config)
        local expected = {}
        for row = 1, #FENCE do expected[row] = #case.before + row end
        vim.wait(1000, function() return #hidden_rows() > 0 end, 5)
        assert(vim.deep_equal(hidden_rows(), expected),
            name .. ': only the fence must be hidden: ' .. vim.inspect(hidden_rows()))
    end
    print('replaced rows: all checks passed')
end
local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err .. '\n')
    vim.cmd('cquit 1')
else
    vim.cmd('qa!')
end
