local cache = require('render-markdown-mermaid.cache')
local renderer = require('render-markdown-mermaid.renderer')
local util = require('render-markdown-mermaid.util')
local scroll = require('render-markdown-mermaid.scroll')
local config_mod = require('render-markdown-mermaid.config')

local M = {
    ns = vim.api.nvim_create_namespace('render-markdown-mermaid.nvim'),
    timers = {},
}
local configs = {}
-- With `cache = false`, the entries used by the last pass of each buffer.
local uncached = {}
-- A failure may be transient, such as a timeout, so do not keep it forever.
local ERROR_RETRY_MS = 5000

local function stop_timer(buf)
    local timer = M.timers[buf]
    if not timer then
        return
    end
    M.timers[buf] = nil
    pcall(timer.stop, timer)
    pcall(timer.close, timer)
end

local QUERY = vim.treesitter.query.parse(
    'markdown',
    [[
      (fenced_code_block
        (info_string
          (language) @lang)
        (code_fence_content) @content) @code
    ]]
)

local function is_supported(buf)
    local ft = vim.bo[buf].filetype
    return ft == 'markdown' or ft == 'mdx' or ft == 'markdown.mdx'
end

local function current_row(buf)
    local focused = scroll.source_row(buf)
    if focused ~= nil then return focused end
    local current = vim.api.nvim_get_current_win()
    if vim.api.nvim_win_get_buf(current) == buf then
        return vim.api.nvim_win_get_cursor(current)[1] - 1
    end
    local wins = vim.fn.win_findbuf(buf)
    if #wins == 0 then
        return nil
    end
    return vim.api.nvim_win_get_cursor(wins[1])[1] - 1
end

local function in_insert_mode()
    local mode = vim.api.nvim_get_mode().mode or ''
    return mode:match('^[iR]') ~= nil
end

local function is_editing(buf)
    if vim.api.nvim_get_current_buf() ~= buf then return false end
    local mode = vim.api.nvim_get_mode().mode
    -- \22 and \19 are blockwise Visual and Select mode.
    -- ni*: a single Normal command from Insert mode (CTRL-O).
    return mode:match('^[iRvV\22sS\19]') ~= nil or mode:match('^ni') ~= nil
end

---Narrowest text area among the windows showing the buffer, which all share
---the same extmarks.
local function text_width(buf)
    local width = nil
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
        local info = vim.fn.getwininfo(win)[1]
        local available = vim.api.nvim_win_get_width(win) - info.textoff
        width = math.min(width or available, available)
    end
    return width
end

---Resolve the configured render width for renderers that accept one.
---@param config table
---@param buf integer
---@return integer?
local function resolve_width(config, buf)
    if config.width == nil then
        return nil
    end
    if config.width ~= 'auto' then
        return config.width
    end
    local available = text_width(buf)
    return available and math.max(available, config.min_width)
end

local function preview_height(config, buf, total)
    if config.max_preview_lines == false then
        return math.max(1, total)
    end
    -- Extmarks are buffer-local and shared by all windows showing the buffer.
    -- Fit the smallest window rather than clipping the diagram in a split.
    local height = vim.o.lines
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
        height = math.min(height, vim.api.nvim_win_get_height(win))
    end
    local limit = config.max_preview_lines
    local percent = type(limit) == 'string' and tonumber(limit:match('^(%d+%.?%d*)%%$')) or nil
    local requested = percent and math.floor(height * percent / 100) or limit
    return math.max(1, math.min(requested, height - 4))
end

local function preview_padding(config, buf, lines)
    if not config.center then return 0 end
    local width = text_width(buf) or vim.o.columns
    local widest = 0
    for _, line in ipairs(lines) do
        widest = math.max(widest, vim.fn.strdisplaywidth(line))
    end
    return math.max(0, math.floor((width - widest) / 2))
end

local function cursor_inside_block(row, start_row, end_row)
    return row and row >= start_row and row < end_row
end

---Diagram source without the prefix of the fence's container: a list indent or
---block quote marker is part of the content text, as a block_continuation node.
local function fence_source(block, buf)
    local start_row, start_col = block.content:range()
    local lines = vim.split(util.node_text(block.content, buf), '\n', { plain = true })
    local prefixes = {}
    for _, node in ipairs({ block.code, block.content }) do
        for child in node:iter_children() do
            if child:type() == 'block_continuation' then
                local row, _, _, end_col = child:range()
                prefixes[row] = math.max(prefixes[row] or 0, end_col)
            end
        end
    end
    for index, line in ipairs(lines) do
        local offset = index == 1 and start_col or 0
        lines[index] = line:sub(math.max((prefixes[start_row + index - 1] or 0) - offset, 0) + 1)
    end
    return vim.trim(table.concat(lines, '\n'))
end

---Encode a list: the key order of an encoded map differs between equal tables.
local function key_for(source, config, width)
    local cli = config.cli
    return util.hash(vim.json.encode({
        source, config.cmd, config.mode, width or false,
        cli.border_padding, cli.padding_x, cli.padding_y,
    }))
end

local function preview_anchor(config, start_row, end_row, replacing, total)
    if replacing then
        if start_row > 0 then
            return start_row - 1, false
        end
        return end_row, true
    end
    if config.placement == 'below' then
        if end_row >= total then
            -- At EOF there is no following line. Use the last content line,
            -- not the closing delimiter that Markdown highlighting can hide.
            return math.max(start_row + 1, end_row - 2), false
        end
        return end_row, true
    end
    -- Markdown highlighting can conceal the opening fence, including virtual
    -- lines attached to it. Anchor below its preceding line instead. At BOF,
    -- use the first content line so a concealed delimiter cannot hide output.
    if start_row > 0 then return start_row - 1, false end
    return start_row + 1, true
end

local function render_preview(buf, row, lines, above, notice, indicator, padding, id)
    local virt_lines = {}
    if notice and notice ~= '' then
        virt_lines[#virt_lines + 1] = { { notice, 'RenderMarkdownMermaidNotice' } }
    end
    if indicator then
        virt_lines[#virt_lines + 1] = { { indicator, 'RenderMarkdownMermaidScroll' } }
    end
    local aligned = {}
    local prefix = string.rep(' ', padding)
    for _, line in ipairs(lines) do aligned[#aligned + 1] = prefix .. line end
    -- Extmarks are shared between windows: fill the widest text area and let
    -- Neovim clip excess spaces in narrower splits. Recompute on every redraw.
    local width = 0
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
        local info = vim.fn.getwininfo(win)[1]
        width = math.max(width, vim.api.nvim_win_get_width(win) - info.textoff)
    end
    vim.list_extend(virt_lines, util.to_virt_lines(aligned, width))
    return vim.api.nvim_buf_set_extmark(buf, M.ns, row, 0, {
        id = id,
        virt_lines = virt_lines,
        virt_lines_above = above,
        priority = 200,
        strict = false,
    })
end

local function render_message(buf, row, text, highlight, above)
    vim.api.nvim_buf_set_extmark(buf, M.ns, row, 0, {
        virt_lines = { { { text, highlight } } },
        virt_lines_above = above,
        priority = 200,
        strict = false,
    })
end

local function conceal_source(buf, start_row, end_row)
    vim.api.nvim_buf_set_extmark(buf, M.ns, start_row, 0, {
        end_row = end_row,
        end_col = 0,
        conceal = '',
        priority = 199,
        strict = false,
    })
end

local function conceal_lines(buf, start_row, end_row)
    vim.api.nvim_buf_set_extmark(buf, M.ns, start_row, 0, {
        -- Unlike `conceal`, `conceal_lines` also hides the row the mark ends on.
        end_row = end_row - 1,
        end_col = 0,
        conceal_lines = '',
        priority = 199,
        strict = false,
    })
end

local function blocks(buf)
    local ok, parser = pcall(vim.treesitter.get_parser, buf, 'markdown')
    if not ok or not parser then
        return {}
    end
    local tree = parser:parse()[1]
    if not tree then
        return {}
    end

    local root = tree:root()
    local result = {}
    for _, match, _ in QUERY:iter_matches(root, buf, 0, -1) do
        local lang_node = match[1] and match[1][1] or nil
        local content_node = match[2] and match[2][1] or nil
        local code_node = match[3] and match[3][1] or nil
        if code_node and lang_node and content_node then
            local language = vim.trim(util.node_text(lang_node, buf))
            if language == 'mermaid' then
                result[#result + 1] = {
                    code = code_node,
                    content = content_node,
                }
            end
        end
    end
    return result
end

local function show_preview(buf, config, start_row, end_row, row, above, entry, key, name)
    local mark = nil
    local padding = preview_padding(config, buf, entry.lines)
    scroll.show(buf, {
        start_row = start_row,
        end_row = end_row,
        key = key,
        above = above,
        anchor_row = row,
        preview_row = row,
        focus_key = config.focus_key,
        notice = entry.notice,
        notice_lines = entry.notice and entry.notice ~= '' and 1 or 0,
        padding = padding,
        renderer = name,
    }, entry.lines, preview_height(config, buf, #entry.lines), function(visible, indicator)
        if vim.api.nvim_buf_is_valid(buf) then
            -- A full render may already have removed this mark while
            -- releasing focus on an edited/removed fence.
            if mark and #vim.api.nvim_buf_get_extmark_by_id(buf, M.ns, mark, {}) == 0 then return end
            mark = render_preview(buf, row, visible, above, entry.notice, indicator, padding, mark)
        end
    end)
end

local function start_render(buf, config, source, width, entry)
    entry.failed_at = nil
    renderer.render(config, source, width, function(result)
        if result.ok then
            entry.status, entry.lines, entry.notice = 'done', result.output, result.notice
        else
            entry.status, entry.error, entry.failed_at = 'error', result.error, vim.uv.now()
        end
        vim.schedule(function()
            -- A renderer cycle may have superseded this request. Cache its
            -- result, but never let an old backend repaint the current preview.
            if configs[buf] == config then M.render(buf, config) end
        end)
    end)
end

local function retry_due(entry)
    return entry.failed_at ~= nil and vim.uv.now() - entry.failed_at >= ERROR_RETRY_MS
end

function M.render(buf, config)
    if not vim.api.nvim_buf_is_valid(buf) or not is_supported(buf) then
        return
    end

    configs[buf] = config

    vim.api.nvim_buf_clear_namespace(buf, M.ns, 0, -1)
    scroll.begin(buf)
    if config.hide_while_editing and is_editing(buf) then
        scroll.finish(buf)
        return
    end
    local row = current_row(buf)
    local editing = in_insert_mode()
    local width = resolve_width(config, buf)
    local last_used = uncached[buf] or {}
    local used = {}

    for _, block in ipairs(blocks(buf)) do
        local start_row, _, end_row = block.code:range()
        local line_count = end_row - start_row
        if line_count <= config.max_block_lines then
            local source = fence_source(block, buf)
            if source ~= '' then
                local key = key_for(source, config, width)
                local entry = config.cache and cache.get(key) or used[key] or last_used[key]
                if not entry then
                    entry = { status = 'pending' }
                    if config.cache then cache.set(key, entry) end
                    start_render(buf, config, source, width, entry)
                elseif retry_due(entry) then
                    start_render(buf, config, source, width, entry)
                end
                used[key] = entry
                local cursor_inside = cursor_inside_block(row, start_row, end_row)
                local replacing = config.replace and not editing and not cursor_inside

                if replacing then
                    conceal_lines(buf, start_row, end_row)
                elseif config.hide_source and not cursor_inside then
                    conceal_source(buf, start_row, end_row)
                end

                local preview_row, preview_above = preview_anchor(config, start_row, end_row, replacing, vim.api.nvim_buf_line_count(buf))

                if entry.status == 'done' then
                    show_preview(buf, config, start_row, end_row, preview_row, preview_above,
                        entry, key, config_mod.renderer_name(config.cmd))
                elseif entry.status == 'error' then
                    render_message(buf, preview_row, config.ui.error, 'RenderMarkdownMermaidError', preview_above)
                else
                    local previous = scroll.previous(buf, start_row)
                    if previous then
                        show_preview(buf, config, start_row, end_row, preview_row, preview_above,
                            previous, previous.key, previous.renderer)
                    else
                        render_message(buf, preview_row, config.ui.pending, 'RenderMarkdownMermaidPending', preview_above)
                    end
                end
            end
        end
    end
    uncached[buf] = not config.cache and used or nil
    scroll.finish(buf)
end

function M.schedule(buf, config, delay)
    configs[buf] = config
    stop_timer(buf)

    local next_timer = vim.uv.new_timer()
    M.timers[buf] = next_timer
    next_timer:start(delay, 0, vim.schedule_wrap(function()
        if M.timers[buf] ~= next_timer then
            return
        end
        stop_timer(buf)
        M.render(buf, config)
    end))
end

function M.clear(buf)
    configs[buf] = nil
    uncached[buf] = nil
    scroll.clear(buf)
    if vim.api.nvim_buf_is_valid(buf) then
        vim.api.nvim_buf_clear_namespace(buf, M.ns, 0, -1)
    end
    stop_timer(buf)
end

return M
