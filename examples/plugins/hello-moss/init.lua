-- Reference multi-file plugin for Moss (pure sandboxed Lua 5.1).
local helpers = require("helpers")

local state = {
    saves = 0,
    lang = "",
}

local function refresh_status()
    moss.ui.status_item({
        id = "main",
        text = helpers.status_text(state.saves, state.lang),
        tooltip = "Hello Moss — click or press <leader>ph for actions",
        align = "right",
        command = "hello-moss.hello.pick",
    })
end

local function greet()
    local buf = moss.buffer.current()
    moss.notify(helpers.build_greeting(buf), "info")
end

local function open_picker()
    local items = {
        { label = "Greet current buffer", detail = "Show a notification with buffer info", value = "greet" },
        { label = "Reset save counter", detail = "Set hello-moss save counter back to 0", value = "reset" },
        { label = "Log status snapshot", detail = "Write current state to Moss log", value = "log" },
    }
    moss.ui.pick(items, {
        title = "Hello Moss",
        placeholder = "Choose an action...",
    }, function(item)
        local action = nil
        if type(item) == "table" then
            action = item.value or item.label
        elseif type(item) == "string" then
            action = item
        end
        if action == "greet" or action == "Greet current buffer" then
            greet()
        elseif action == "reset" or action == "Reset save counter" then
            state.saves = 0
            refresh_status()
            moss.notify("Hello Moss save counter reset", "info")
        elseif action == "log" or action == "Log status snapshot" then
            moss.log(helpers.status_text(state.saves, state.lang))
            moss.notify("Logged hello-moss status", "info")
        end
    end)
end

moss.command.register("hello.greet", { title = "Hello: Greet Current Buffer" }, function()
    greet()
end)

moss.command.register("hello.pick", { title = "Hello: Pick Action" }, function()
    open_picker()
end)

-- User cfg.keymap_overrides always takes precedence over plugin keymaps.
moss.keymap.set("normal", "<leader>ph", "hello-moss.hello.pick", { desc = "Hello Moss action picker" })

moss.filetype.hook("blood", function(buf)
    state.lang = "blood"
    refresh_status()
    moss.log("hello-moss saw blood buffer: " .. helpers.format_buffer_label(buf))
end)

moss.on("buffer.save", function(payload)
    state.saves = state.saves + 1
    if type(payload) == "table" and type(payload.lang) == "string" then
        state.lang = payload.lang
    end
    refresh_status()
    moss.notify("Saved #" .. tostring(state.saves), "info")
end)

refresh_status()
