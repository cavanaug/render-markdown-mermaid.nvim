-- Run from the repo root: nvim --headless -u NONE -l tests/highlight_spec.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd())
local plugin = require('render-markdown-mermaid')
local links = {
    RenderMarkdownMermaidPending = 'DiagnosticInfo',
    RenderMarkdownMermaidError = 'DiagnosticWarn',
    RenderMarkdownMermaidNotice = 'DiagnosticHint',
    RenderMarkdownMermaidScroll = 'DiagnosticInfo',
}
local function run()
    vim.api.nvim_set_hl(0, 'RenderMarkdownMermaidError', { link = 'Comment' })
    plugin.setup({ auto_setup_render_markdown = false })
    assert(vim.api.nvim_get_hl(0, { name = 'RenderMarkdownMermaidError' }).link == 'Comment',
        'setup must keep a highlight that is already defined')
    vim.cmd('colorscheme habamax')
    for name, link in pairs(links) do
        assert(vim.api.nvim_get_hl(0, { name = name }).link == link, name .. ' must survive a color scheme change')
    end
    print('highlight groups: all checks passed')
end
local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err .. '\n')
    vim.cmd('cquit 1')
else
    vim.cmd('qa!')
end
