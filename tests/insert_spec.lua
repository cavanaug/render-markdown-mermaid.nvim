-- Run from the repo root: nvim --headless -u NONE -l tests/insert_spec.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd())
package.loaded['render-markdown-mermaid.renderer'] = {
    render = function(_, _, _, callback)
        vim.schedule(function() callback({ ok = true, output = { 'diagram' } }) end)
    end,
}
local plugin = require('render-markdown-mermaid')
local display = require('render-markdown-mermaid.display')
-- A script never reaches the main loop, so it cannot enter Insert mode.
local mode = 'n'
local real_get_mode = vim.api.nvim_get_mode
local function fake_get_mode() return { mode = mode, blocking = false } end
vim.api.nvim_get_mode = fake_get_mode
local function marks(buf)
    return #vim.api.nvim_buf_get_extmarks(buf, display.ns, 0, -1, {})
end
local function switch(buf, event, new_mode)
    mode = new_mode
    vim.api.nvim_exec_autocmds(event, { buffer = buf })
end
local function run()
    local buf = vim.api.nvim_get_current_buf()
    vim.bo[buf].filetype = 'markdown'
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '# Test', '```mermaid', 'graph LR', 'A --> B', '```' })

    plugin.setup({ auto_setup_render_markdown = false, debounce = 60000 })
    display.render(buf, plugin.config)
    assert(vim.wait(1000, function() return marks(buf) == 1 end, 5), 'diagram never rendered by default')
    for _, editing in ipairs({ 'i', 'R', 'v', 'V', '\22', 's' }) do
        mode = editing
        display.render(buf, plugin.config)
        assert(marks(buf) == 1, 'mode ' .. editing .. ' must keep the diagram by default')
    end

    -- A replaced fence has a second mark, which conceals the source.
    mode = 'n'
    plugin.setup({ auto_setup_render_markdown = false, debounce = 60000, replace = true })
    display.render(buf, plugin.config)
    assert(marks(buf) == 2, 'replace must conceal the source in normal mode')
    mode = 'i'
    display.render(buf, plugin.config)
    assert(marks(buf) == 1, 'replace must reveal the source and keep the diagram in insert mode by default')
    mode = 'n'

    for _, replace in ipairs({ false, true }) do
        local label = ' (replace=' .. tostring(replace) .. ')'
        -- The long debounce proves that a mode change repaints without it.
        plugin.setup({ auto_setup_render_markdown = false, debounce = 60000, replace = replace, hide_while_editing = true })
        display.render(buf, plugin.config)
        local expected = replace and 2 or 1
        assert(vim.wait(1000, function() return marks(buf) == expected end, 5), 'diagram never rendered' .. label)

        switch(buf, 'InsertEnter', 'i')
        assert(vim.wait(1000, function() return marks(buf) == 0 end, 5), 'insert mode must show the plain source' .. label)
        for _, editing in ipairs({ 'i', 'ic', 'R', 'niI' }) do
            mode = editing
            display.render(buf, plugin.config)
            assert(marks(buf) == 0, 'mode ' .. editing .. ' must show the plain source' .. label)
        end

        switch(buf, 'InsertLeave', 'n')
        assert(vim.wait(1000, function() return marks(buf) == expected end, 5), 'leaving insert mode must restore the diagram' .. label)

        -- Visual and Select mode work in a script, so use the real ones.
        vim.api.nvim_get_mode = real_get_mode
        for name, keys in pairs({ charwise = 'v', linewise = 'V', blockwise = '\22', select = 'gh' }) do
            vim.cmd('normal! ' .. keys)
            assert(vim.wait(1000, function() return marks(buf) == 0 end, 5), name .. ' selection must show the plain source' .. label)
            vim.cmd('normal! \27')
            assert(vim.wait(1000, function() return marks(buf) == expected end, 5), 'ending a ' .. name .. ' selection must restore the diagram' .. label)
        end
        vim.api.nvim_get_mode = fake_get_mode
    end

    vim.cmd('new')
    mode = 'i'
    display.render(buf, plugin.config)
    assert(marks(buf) > 0, 'typing in another buffer must keep the diagram')
    print('insert mode: all checks passed')
end
local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err .. '\n')
    vim.cmd('cquit 1')
else
    vim.cmd('qa!')
end
