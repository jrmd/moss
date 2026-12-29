-- Pure Lua 5.1 helper module loaded via Moss's preloaded sandboxed require("helpers").
local M = {}

function M.format_buffer_label(buf)
    if type(buf) ~= "table" then
        return "no buffer"
    end
    local name = buf.name
    if type(name) ~= "string" or name == "" then
        name = "untitled"
    end
    local lang = buf.lang
    if type(lang) ~= "string" or lang == "" then
        lang = "text"
    end
    local lines = tonumber(buf.line_count) or 0
    return string.format("%s (%s, %d lines)", name, lang, lines)
end

function M.status_text(saves, lang)
    local suffix = ""
    if type(lang) == "string" and lang ~= "" then
        suffix = " · " .. lang
    end
    return string.format("hello:%d%s", saves, suffix)
end

function M.build_greeting(buf)
    return "Hello from Moss! Active: " .. M.format_buffer_label(buf)
end

return M
