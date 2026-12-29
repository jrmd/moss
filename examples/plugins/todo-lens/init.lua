-- TODO Lens — comprehensive Moss Plugin API v2 reference plugin (pure Lua 5.1).
-- Demonstrates:
--   1. moss.decorations.set  (gutter signs + inline virtual text + hex color swatches)
--   2. moss.diagnostics.set  (FIXME/TODO surfaced as diagnostics)
--   3. moss.code_action.register (⌘. quick fixes to mark DONE or remove marker)
--   4. moss.ui.panel.register / update (declarative sidebar list of findings)
--   5. moss.ui.open_virtual  (read-only Markdown summary report)
--   6. moss.store            (persisted scan count & last-scanned file metadata)

local PANEL_ID = "items"

local TAG_META = {
    FIXME = { severity = "warning", glyph = "!", color = "#E06C75", note = "needs fix" },
    TODO  = { severity = "info",    glyph = "•", color = "#E5C07B", note = "follow-up" },
    NOTE  = { severity = "info",    glyph = "i", color = "#61AFEF", note = "note" },
}

local last_findings = {}
local last_path = ""

local function split_lines(text)
    local out = {}
    local start = 1
    while true do
        local pos = string.find(text, "\n", start, true)
        if not pos then
            local tail = string.sub(text, start)
            if string.sub(tail, -1) == "\r" then
                tail = string.sub(tail, 1, -2)
            end
            table.insert(out, tail)
            break
        end
        local line = string.sub(text, start, pos - 1)
        if string.sub(line, -1) == "\r" then
            line = string.sub(line, 1, -2)
        end
        table.insert(out, line)
        start = pos + 1
    end
    return out
end

local function trim(s)
    return (string.gsub(s or "", "^%s*(.-)%s*$", "%1"))
end

local function load_stats()
    local scans = moss.store.get("scan_count")
    if type(scans) ~= "number" then
        scans = 0
    end
    local total = moss.store.get("total_markers")
    if type(total) ~= "number" then
        total = 0
    end
    return scans, total
end

local function save_stats(marker_count, path)
    local scans, total = load_stats()
    scans = scans + 1
    total = total + marker_count
    moss.store.set("scan_count", scans)
    moss.store.set("total_markers", total)
    moss.store.set("last_path", path or "")
    moss.store.set("last_count", marker_count)
    return scans, total
end

local function scan_text(text)
    local findings = {}
    local gutter = {}
    local virtual_text = {}
    local highlights = {}
    local diagnostics = {}

    local lines = split_lines(text)
    for i, line_text in ipairs(lines) do
        local line_0 = i - 1

        -- 1. Match FIXME / TODO / NOTE markers.
        for _, tag in ipairs({ "FIXME", "TODO", "NOTE" }) do
            local s, e = string.find(line_text, tag, 1, true)
            if s then
                local meta = TAG_META[tag]
                local rest = trim(string.sub(line_text, e + 1))
                rest = string.gsub(rest, "^[:%-]%s*", "")
                local summary = rest ~= "" and rest or meta.note

                table.insert(findings, {
                    line = line_0,
                    tag = tag,
                    text = summary,
                })
                table.insert(gutter, {
                    line = line_0,
                    glyph = meta.glyph,
                    color = meta.color,
                    tooltip = tag .. ": " .. summary,
                })
                table.insert(virtual_text, {
                    line = line_0,
                    text = "  [" .. tag .. "]",
                    color = meta.color,
                })
                if tag == "FIXME" or tag == "TODO" then
                    table.insert(diagnostics, {
                        line = line_0,
                        col = s - 1,
                        end_col = e,
                        severity = meta.severity,
                        code = tag,
                        source = "todo-lens",
                        message = tag .. ": " .. summary,
                    })
                end
                break
            end
        end

        -- 2. Match inline #RRGGBB hex color literals for swatch chips.
        local search_from = 1
        while true do
            local hs, he, hex = string.find(line_text, "(#%x%x%x%x%x%x)", search_from)
            if not hs then
                break
            end
            table.insert(highlights, {
                line = line_0,
                start_col = hs - 1,
                end_col = he,
                swatch_color = hex,
                has_swatch = true,
            })
            search_from = he + 1
        end
    end

    return findings, gutter, virtual_text, highlights, diagnostics
end

local function update_panel(path, findings, scans)
    local items = {}
    if #findings == 0 then
        table.insert(items, {
            id = "empty",
            label = "No TODO / FIXME / NOTE markers",
            detail = "Run scan after adding a comment marker",
            icon = "·",
            depth = 0,
        })
    else
        for idx, f in ipairs(findings) do
            table.insert(items, {
                id = "item-" .. tostring(idx),
                label = f.text,
                detail = "line " .. tostring(f.line + 1),
                badge = f.tag,
                icon = TAG_META[f.tag].glyph,
                depth = 0,
                path = path,
                line = f.line,
            })
        end
    end
    table.insert(items, {
        id = "stats",
        label = "Saved scans: " .. tostring(scans),
        detail = "persisted via moss.store",
        icon = "≡",
        depth = 0,
    })
    moss.ui.panel.update(PANEL_ID, items)
end

local function scan_active_buffer(notify_user)
    local buf = moss.buffer.current()
    if not buf then
        if notify_user then
            moss.notify("TODO Lens: no active buffer", "warn")
        end
        return
    end
    local text = moss.buffer.get_text()
    local findings, gutter, virtual_text, highlights, diagnostics = scan_text(text)

    moss.decorations.set("gutter", buf.path, gutter)
    moss.decorations.set("virtual_text", buf.path, virtual_text)
    moss.decorations.set("highlight", buf.path, highlights)
    moss.diagnostics.set(buf.path, diagnostics)

    last_findings = findings
    last_path = buf.path
    local scans = save_stats(#findings, buf.path)
    update_panel(buf.path, findings, scans)

    moss.ui.status_item({
        id = "count",
        text = tostring(#findings) .. " TODO",
        side = "right",
        priority = 15,
        command = "todo-lens.report",
    })

    if notify_user then
        moss.notify(
            string.format("TODO Lens: %d marker(s), %d color swatch(es)", #findings, #highlights),
            "info"
        )
    end
end

local function open_report()
    local scans, total = load_stats()
    local lines = {
        "# TODO Lens Report",
        "",
        "- **File:** `" .. (last_path ~= "" and last_path or "(none scanned)") .. "`",
        "- **Markers in buffer:** " .. tostring(#last_findings),
        "- **Total scans (persisted):** " .. tostring(scans),
        "- **Cumulative markers seen:** " .. tostring(total),
        "",
        "## Findings",
        "",
    }
    if #last_findings == 0 then
        table.insert(lines, "_No TODO / FIXME / NOTE markers found._")
    else
        for _, f in ipairs(last_findings) do
            table.insert(
                lines,
                string.format("- **%s** (line %d): %s", f.tag, f.line + 1, f.text)
            )
        end
    end

    moss.ui.open_virtual({
        id = "todo-lens-report",
        title = "TODO Lens Report.md",
        lang = "markdown",
        read_only = true,
        content = table.concat(lines, "\n") .. "\n",
    })
end

-- Register declarative sidebar panel.
moss.ui.panel.register(PANEL_ID, {
    title = "TODO Lens",
    icon = "•",
    items = {},
    on_select = function(item)
        if type(item) == "table" and item.id == "stats" then
            open_report()
        elseif type(item) == "table" and item.badge then
            moss.notify(item.badge .. " · " .. tostring(item.label) .. " (" .. tostring(item.detail or "") .. ")", "info")
        end
    end,
})

-- Register ⌘. / <leader>ca Quick Fixes for FIXME and TODO lines.
moss.code_action.register("*", function(ctx)
    local actions = {}
    local line_text = ctx and ctx.line_text or ""
    local line_0 = ctx and ctx.line or 0

    for _, tag in ipairs({ "FIXME", "TODO" }) do
        local s, e = string.find(line_text, tag, 1, true)
        if s then
            table.insert(actions, {
                id = "mark-done-" .. string.lower(tag),
                title = "Mark " .. tag .. " as DONE",
                kind = "fix",
                edit = {
                    start_line = line_0,
                    start_col = s - 1,
                    end_line = line_0,
                    end_col = e,
                    new_text = "DONE",
                },
            })
            table.insert(actions, {
                id = "open-report",
                title = "Open TODO Lens Report",
                kind = "plugin",
                command = "todo-lens.report",
            })
            break
        end
    end

    return actions
end)

moss.command.register("scan", {
    title = "TODO Lens: Scan Active Buffer",
    ex = "TodoScan",
}, function()
    scan_active_buffer(true)
end)

moss.command.register("report", {
    title = "TODO Lens: Open Markdown Report",
    ex = "TodoReport",
}, function()
    open_report()
end)

moss.command.register("clear_history", {
    title = "TODO Lens: Clear Saved History",
}, function()
    moss.store.delete("scan_count")
    moss.store.delete("total_markers")
    moss.store.delete("last_path")
    moss.store.delete("last_count")
    update_panel(last_path, last_findings, 0)
    moss.notify("TODO Lens history cleared", "info")
end)

moss.keymap.set("normal", "<leader>pt", "todo-lens.scan", {
    desc = "Scan buffer for TODO/FIXME/NOTE and hex colors",
})

moss.on("buffer.save", function()
    scan_active_buffer(false)
end)

moss.on("buffer.close", function(payload)
    if type(payload) == "table" and type(payload.path) == "string" then
        moss.decorations.clear(payload.path)
        moss.diagnostics.clear(payload.path)
    end
end)

scan_active_buffer(false)
