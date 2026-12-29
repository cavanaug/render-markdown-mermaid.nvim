-- Run from the repo root: nvim --headless -u NONE -l tests/source_spec.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd())
local source = nil
package.loaded['render-markdown-mermaid.renderer'] = {
    render = function(_, text, _, callback)
        source = text
        vim.schedule(function() callback({ ok = true, output = { 'diagram' } }) end)
    end,
}
local plugin = require('render-markdown-mermaid')
local display = require('render-markdown-mermaid.display')
local cache = require('render-markdown-mermaid.cache')
local DIAGRAM = 'graph TD\n  A --> B\n\n  B --> C'
local cases = {
    ['a top-level fence'] = { '```mermaid', 'graph TD', '  A --> B', '', '  B --> C', '```' },
    ['a block quote'] = { '> ```mermaid', '> graph TD', '>   A --> B', '>', '>   B --> C', '> ```' },
    ['a nested block quote'] = { '> > ```mermaid', '> > graph TD', '> >   A --> B', '> >', '> >   B --> C', '> > ```' },
    ['a list item'] = { '- item', '', '  ```mermaid', '  graph TD', '    A --> B', '', '    B --> C', '  ```' },
    ['a list item in a block quote'] = {
        '> - item', '>', '>   ```mermaid', '>   graph TD', '>     A --> B', '>', '>     B --> C', '>   ```',
    },
}
local function run()
    local buf = vim.api.nvim_get_current_buf()
    vim.bo[buf].filetype = 'markdown'
    plugin.setup({ auto_setup_render_markdown = false, debounce = 60000 })
    for name, lines in pairs(cases) do
        -- Every case has the same diagram, so a cached one would hide the call.
        cache.values = {}
        source = nil
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.list_extend({ '# Test', '' }, lines))
        display.render(buf, plugin.config)
        assert(source == DIAGRAM, name .. ' must pass only the diagram: ' .. vim.inspect(source))
    end
    print('fence source: all checks passed')
end
local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err .. '\n')
    vim.cmd('cquit 1')
else
    vim.cmd('qa!')
end
