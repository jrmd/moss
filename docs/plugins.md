# Moss Plugin Developer Guide (`moss_api_version: "1"` & `"2"`)

Moss plugins are written in **pure sandboxed Lua 5.1** and run in-process via Blood `v0.0.26`'s `pkg/lua` engine — zero C/native FFI, zero `unsafe`, zero subprocess authority inside Lua, and zero new capability `Grant`s in `package.blood`.

This guide covers everything needed to **build, test, debug, package, and share** a Moss plugin from scratch, plus the complete API v1 + v2 reference and security specification.

---

## Table of Contents

1. [Quickstart: Build Your First Plugin](#1-quickstart-build-your-first-plugin)
2. [Plugin Directory Layout & Multi-File Modules](#2-plugin-directory-layout--multi-file-modules)
3. [Manifest Reference (`plugin.json`)](#3-manifest-reference-pluginjson)
4. [Permissions, Trust Gate & Sandbox Limits](#4-permissions-trust-gate--sandbox-limits)
5. [Cookbook: Common Plugin Recipes](#5-cookbook-common-plugin-recipes)
6. [Complete Lua 5.1 API Reference (`moss.*`)](#6-complete-lua-51-api-reference-moss)
7. [Packaging, Sharing & Team Recommendations](#7-packaging-sharing--team-recommendations)
8. [Debugging & Troubleshooting](#8-debugging--troubleshooting)
9. [Precedence Rules](#9-precedence-rules)
10. [Blood `v0.0.26` `pkg/lua` Architecture Notes](#10-blood-v0026-pkglua-architecture-notes)
11. [Reference Examples](#11-reference-examples)

---

## 1. Quickstart: Build Your First Plugin

### 1.1 Scaffold a starter plugin
Use `moss plugin init <dir> [id] [name]`:

```sh
moss plugin init ./word-count word-count "Word Count"
```

This creates:
```text
word-count/
├── plugin.json    # metadata, activation triggers, declared contributions, permissions
├── init.lua       # entrypoint executed inside an isolated Lua 5.1 VM
└── README.md      # usage notes for humans
```

### 1.2 Add a command, keymap, and status bar counter
Replace `word-count/plugin.json`:

```json
{
  "id": "word-count",
  "name": "Word Count",
  "version": "0.1.0",
  "description": "Counts words and lines in the active buffer.",
  "author": "You",
  "license": "MIT",
  "moss_api_version": "1",
  "entry": "init.lua",
  "activation": ["startup"],
  "contributes": {
    "commands": [
      { "id": "show", "title": "Word Count: Show Stats" }
    ],
    "keymaps": [
      { "mode": "normal", "lhs": "<leader>pw", "command": "word-count.show", "desc": "Show word count" }
    ]
  },
  "permissions": ["commands", "keymaps", "buffer_read", "events", "ui"]
}
```

Replace `word-count/init.lua`:

```lua
local function count_words(text)
    local count = 0
    for _ in string.gmatch(text, "%S+") do
        count = count + 1
    end
    return count
end

local function update_status()
    local buf = moss.buffer.current()
    if not buf then
        moss.ui.status_item({ id = "main", text = "" })
        return
    end
    local words = count_words(moss.buffer.get_text())
    moss.ui.status_item({
        id = "main",
        text = tostring(words) .. "w",
        side = "right",
        priority = 10,
        command = "word-count.show",
    })
end

moss.command.register("show", {
    title = "Word Count: Show Stats",
    ex = "WordCount",
}, function()
    local buf = moss.buffer.current()
    if not buf then
        moss.notify("No active buffer", "warn")
        return
    end
    local words = count_words(moss.buffer.get_text())
    moss.notify(
        string.format("%s — %d words, %d lines", buf.name, words, buf.line_count),
        "info"
    )
end)

moss.keymap.set("normal", "<leader>pw", "word-count.show", {
    desc = "Show buffer word count",
})

moss.on("buffer.save", function()
    update_status()
end)

update_status()
```

### 1.3 Link it in dev mode & reload live
Install with `--dev` (symlinks your working folder directly into `~/.config/moss/plugins/word-count/`):

```sh
moss plugin install ./word-count --dev
moss plugin list
```

Inside Moss:
- Run **`:plugin reload`** or click **Reload** in **Settings → Languages & Plugins → Plugins**.
- Open the Command Palette (`⌘K`) and run **`Word Count: Show Stats`**, run **`:WordCount`**, or press **`<leader>pw`** in Normal mode.
- Click the quiet **`123w`** item in the status bar.

### 1.4 Pack it into a distributable `.tar.gz`
When ready to share (e.g. attach to a GitHub Release):

```sh
moss plugin pack ./word-count -o word-count-0.1.0.tar.gz
```

Moss validates `plugin.json`, builds a clean tarball, and prints the **SHA-256** digest anyone can pin when installing:

```sh
moss plugin install https://github.com/you/word-count/releases/download/v0.1.0/word-count-0.1.0.tar.gz \
  --sha256 <sha256-printed-by-pack>
```

---

## 2. Plugin Directory Layout & Multi-File Modules

```text
my-plugin/
├── plugin.json           # required manifest at plugin root
├── init.lua              # default entry (override via manifest "entry")
├── lua/
│   ├── helpers.lua       # loaded via require("helpers")
│   └── fmt/
│       └── text.lua      # loaded via require("fmt.text")
└── README.md             # optional documentation
```

### How `require(modname)` works in Moss
Because `pkg/lua` omits `package`, `require`, `dofile`, `loadfile`, `load`, and `loadstring`, Moss **pre-scans** all `.lua` files inside your plugin root before running `entry` and compiles them into `__moss_modules`.

- **Resolution order** for `require("a.b")`:
  1. `lua/a/b.lua`
  2. `lua/a/b/init.lua`
  3. `a/b.lua`
  4. `a/b/init.lua`
- Forward slashes are normalized to dots (`require("a/b")` === `require("a.b")`).
- **Memoized:** return values are cached in `__moss_loaded[name]` (`nil` becomes `true`), so a module runs at most once per VM.
- **Cycle-checked:** circular chains (`a -> b -> a`) fail with a deterministic error instead of overflowing the stack.
- **Path-confined:** module names containing `..` or `\`, and files escaping the plugin root via symlinks, are rejected.
- **Pure Lua 5.1:** do not use Lua 5.2+ syntax (`goto`, `//`, bitwise operators, `table.pack`, `table.unpack`).

Example helper module (`lua/helpers.lua`):

```lua
local M = {}

function M.trim(s)
    return (string.gsub(s or "", "^%s*(.-)%s*$", "%1"))
end

function M.basename(path)
    if type(path) ~= "string" or path == "" then
        return "untitled"
    end
    return string.match(path, "([^/\\]+)$") or path
end

return M
```

Loaded in `init.lua`:

```lua
local helpers = require("helpers")
moss.notify(helpers.basename("/a/b/main.blood"), "info")
```

---

## 3. Manifest Reference (`plugin.json`)

Moss reads `plugin.json` **without executing any Lua**, so `moss plugin list`, Settings inspection, permission auditing, lazy activation, and trust prompts stay instant.

### 3.1 Fields

| Field | Type | Required | Default | Description |
|---|---|---|---|---|
| `id` | `string` | yes | — | Unique lowercase identifier matching `[a-z0-9][a-z0-9._-]*` (e.g. `"hello-moss"`, `"acme.wp-stubs"`). |
| `name` | `string` | yes | — | Human-readable display name shown in Settings and prompts. |
| `version` | `string` | yes | — | Semantic version string (e.g. `"1.0.0"`). |
| `description` | `string` | no | `""` | Short one-line description. |
| `author` | `string` | no | `""` | Author or organization name. |
| `license` | `string` | no | `""` | SPDX license identifier (e.g. `"MIT"`, `"Apache-2.0"`). |
| `homepage` | `string` | no | `""` | Optional HTTPS documentation or repository URL. |
| `moss_api_version` | `string` | yes | — | `"1"` or `"2"` (API v2 enables custom grammars, decorations, diagnostics, intellisense, panels, store, jailed fs, tasks, HTTPS, and agent tools). |
| `entry` | `string` | no | `"init.lua"` | Relative path to entry Lua script. Empty, `..`, and dot-prefixed segments (e.g. `.hidden.lua`) are rejected. |
| `dependencies` | `string[]` | no | `[]` | Plugin IDs that must load first. Topologically sorted; cycles or missing deps suspend dependents cleanly. |
| `activation` | `string[]` | no | `["startup"]` | Lazy activation triggers (see below). |
| `contributes` | `object` | no | `{}` | Static metadata shown in Settings / trust prompts before any Lua runs. |
| `permissions` | `string[]` | no | `[]` | Least-privilege host API capabilities (see Section 4). |
| `themes` | `string[]` | no | `[]` | *(API v2)* Relative `.json`/`.jsonc` theme files confined inside the plugin root. |
| `snippets` | `string[]` | no | `[]` | *(API v2)* Optional snippet asset paths declared in the manifest. |
| `skills` | `string[]` | no | `[]` | *(API v2)* Optional ACP skill directory paths (`skills/*/SKILL.md`). |
| `tasks` | `object[]` | no | `[]` | *(API v2)* Declared task templates `{ id, title, binary, args, cwd, timeout_ms }` required for `moss.task.run`. |

### 3.2 Activation Events

| Event | When the plugin VM loads |
|---|---|
| `"startup"` | Immediately on editor start, enable, or reload. |
| `"on_lang:<lang>"` | When a buffer with language `<lang>` opens or switches to that language (e.g. `"on_lang:php"`, `"on_lang:blood"`). |
| `"on_command:<id>"` | Lazily the first time command `<id>` is invoked. |
| `"on_project_marker:<file>"` | When the active project root contains `<file>` (e.g. `"on_project_marker:wp-config.php"`). |

### 3.3 Declarative Contributions (`contributes`)

```json
"contributes": {
  "commands": [
    { "id": "greet", "title": "Hello: Greet" }
  ],
  "keymaps": [
    { "mode": "normal", "lhs": "<leader>ph", "command": "hello-moss.greet", "desc": "Open picker" }
  ],
  "languages": ["php"],
  "stubs": ["wordpress", "woocommerce"],
  "lsp": [],
  "formatters": []
}
```

### 3.4 Dependency Ordering
Declare required plugins in `"dependencies"`:

```json
"dependencies": ["wp-stub-pack"]
```

Moss loads dependencies first via topological sort. If a required dependency is disabled, missing, untrusted, or auto-disabled due to a fault/limit hit, dependents are suspended cleanly rather than faulting on missing APIs.

---

## 4. Permissions, Trust Gate & Sandbox Limits

### 4.1 Permissions
Every permission-gated `moss.*` call fails with a **catchable** Lua error (`permission denied: plugin '<id>' lacks '<perm>'`) if omitted from `plugin.json`.

| Permission | Grants access to |
|---|---|
| `"commands"` | `moss.command.register`, `moss.command.run` |
| `"keymaps"` | `moss.keymap.set` |
| `"lsp"` | `moss.lsp.register` |
| `"formatters"` | `moss.formatter.register` |
| `"stubs"` | `moss.stubs.register` |
| `"buffer_read"` | `moss.buffer.current`, `moss.buffer.get_text`, `moss.buffer.get_line` |
| `"buffer_write"` | `moss.buffer.replace_range`, `moss.buffer.insert_at_cursor` |
| `"events"` | `moss.on`, `moss.events.emit`, `moss.filetype.hook` |
| `"config_read"` | `moss.config.get` |
| `"api_expose"` | `moss.api.expose` *(calling an already-exposed endpoint via `moss.api.call` does not require `api_expose`)* |
| `"ui"` | `moss.ui.pick`, `moss.ui.input`, `moss.ui.confirm`, `moss.ui.status_item`, `moss.ui.popup`, `moss.ui.open_virtual`, `moss.ui.panel.*`, `moss.ui.progress` |
| `"syntax"` | *(API v2)* `moss.lang.register`, `moss.syntax.overlay` |
| `"decorations"` | *(API v2)* `moss.decorations.set`, `moss.decorations.clear` |
| `"diagnostics"` | *(API v2)* `moss.diagnostics.set`, `moss.diagnostics.clear` |
| `"intellisense"` | *(API v2)* `moss.complete.register`, `moss.hover.register`, `moss.code_action.register` |
| `"storage"` | *(API v2)* `moss.store.get`, `moss.store.set`, `moss.store.delete`, `moss.store.keys` |
| `"fs_read"` | *(API v2)* `moss.fs.read`, `moss.fs.list`, `moss.fs.exists` (workspace-jailed, secret-denylist enforced) |
| `"fs_write"` | *(API v2)* `moss.fs.write` (workspace-jailed, secret-denylist & symlink-escape enforced) |
| `"tasks"` | *(API v2)* `moss.task.run` (manifest-declared argv templates only; zero shell) |
| `"agent"` | *(API v2)* `moss.agent.tool.register` (plus ACP `skills/*/SKILL.md` discovery) |
| `"net:<hostname>"` | *(API v2)* `moss.http.request` scoped to the exact HTTPS hostname (e.g. `"net:api.wordpress.org"`) |

`moss.notify` and `moss.log` are always allowed.

### 4.2 Workspace Trust Gate (`trusted_plugins.json`)
- **Global plugins** (`~/.config/moss/plugins/<id>/`, XDG-aware via `$XDG_CONFIG_HOME`) are user-installed and trusted by default (toggleable in `config.json` via `plugins_enabled` and `disabled_plugins`).
- **Project plugins** (`<project>/.moss/plugins/<id>/`) are **untrusted by default**. Zero Lua executes and zero LSP/formatter binaries spawn until you click **Approve Trust** in **Settings → Languages & Plugins → Plugins**.
- Moss hashes `plugin.json`, the resolved `manifest.entry`, and all sorted `.lua` files into a deterministic SHA-256 content hash stored in `~/.config/moss/trusted_plugins.json`.
- **Changing even a single byte** in a trusted project plugin marks it `modified` and pauses execution until re-approved.

### 4.3 Sandbox & Archive Limits
Enforced per plugin VM and during tarball operations:

| Limit | Value | Constant |
|---|---|---|
| Steps per Lua call | `200,000` | `PLUGIN_MAX_STEPS` |
| Call depth | `64` | `PLUGIN_MAX_DEPTH` |
| Tables allocated | `4,096` | `PLUGIN_MAX_TABLES` |
| Tracked VM memory | `8 MiB` (`8,388,608` B) | `PLUGIN_MAX_MEM_BYTES` |
| Log ring lines | `200` | `PLUGIN_MAX_LOG_LINES` |
| Event emission depth | `8` | `PLUGIN_MAX_EVENT_DEPTH` |
| Event fanout per emit | `32` | `PLUGIN_MAX_EVENT_FANOUT` |
| Cross-plugin RPC depth | `8` | `PLUGIN_MAX_RPC_DEPTH` |
| Consecutive faults before auto-disable | `3` *(1 for `ErrorKind.Limit`)* | `PLUGIN_MAX_CONSECUTIVE_FAULTS` |
| Max single `.lua` file | `1 MiB` (`1,048,576` B) | `PLUGIN_MAX_FILE_BYTES` |
| Max files per plugin | `256` | `PLUGIN_MAX_FILES` |
| Max directory scan depth | `8` | `PLUGIN_MAX_SCAN_DEPTH` |
| Max JSON nesting depth | `16` | `PLUGIN_MAX_JSON_DEPTH` |
| Max compressed `.tar.gz` | `16 MiB` (`16,777,216` B) | `PLUGIN_ARCHIVE_MAX_BYTES` |
| Max extracted tree | `32 MiB` (`33,554,432` B) | `PLUGIN_EXTRACTED_MAX_BYTES` |
| Max extracted entries | `1,024` | `PLUGIN_EXTRACTED_MAX_FILES` |

---

## 5. Cookbook: Common Plugin Recipes

### 5.1 Command + Multi-Key `<leader>` Chord + Fuzzy Picker
Commands are automatically namespaced as `<plugin_id>.<id>` when `id` doesn't already start with `<plugin_id>.`. Always reference the full namespaced ID from `moss.keymap.set` and `moss.ui.status_item`.

```lua
local actions = {
    { label = "Insert TODO", detail = "Insert a TODO comment at cursor", value = "todo" },
    { label = "Insert FIXME", detail = "Insert a FIXME comment at cursor", value = "fixme" },
    { label = "Show config", detail = "Read theme & tab width", value = "cfg" },
}

moss.command.register("menu", { title = "Quick Notes: Menu" }, function()
    moss.ui.pick(actions, { title = "Quick Notes" }, function(choice)
        local key = type(choice) == "table" and choice.value or choice
        if key == "todo" then
            moss.buffer.insert_at_cursor("// TODO: ")
        elseif key == "fixme" then
            moss.buffer.insert_at_cursor("// FIXME: ")
        elseif key == "cfg" then
            local theme = moss.config.get("theme") or "unknown"
            local tw = moss.config.get("tab_width") or 2
            moss.notify("theme=" .. theme .. ", tab_width=" .. tostring(tw), "info")
        end
    end)
end)

-- Multi-key sequences expand <leader> using cfg.leader (default Space).
-- Supports <C-x>k, <A-x>, <D-x>, <S-x>, <space>, <cr>, <esc>, <tab>, <bs>.
-- Escape cancels a pending sequence; built-in bindings & cfg.keymap_overrides always win.
moss.keymap.set("normal", "<leader>pn", "quick-notes.menu", { desc = "Quick Notes menu" })
```

*(Requires permissions: `commands`, `keymaps`, `buffer_write`, `config_read`, `ui`.)*

### 5.2 Transform the Current Line (Undo-Grouped Buffer Edit)
Notice the exact indexing conventions:
- **`moss.buffer.get_line(n)` is 1-based** (`1..=buf.line_count`).
- **`moss.buffer.current().cursor_line` / `cursor_col` and `replace_range(...)` are 0-based** (byte columns).

```lua
moss.command.register("upper_line", { title = "Case: Uppercase Current Line" }, function()
    local buf = moss.buffer.current()
    if not buf then return end

    local line_1 = buf.cursor_line + 1
    local text = moss.buffer.get_line(line_1)
    if not text then return end

    moss.buffer.replace_range({
        start_line = buf.cursor_line,
        start_col = 0,
        end_line = buf.cursor_line,
        end_col = string.len(text),
    }, string.upper(text))
end)
```

*(Requires permissions: `commands`, `buffer_read`, `buffer_write`.)*

### 5.3 Filetype & Save Hooks + Priority Status Bar Item
Up to **4** status bar items are shown at once, ordered by descending `priority`.

```lua
local last_lang = ""
local saves = 0

local function render()
    local text = last_lang ~= "" and (last_lang .. " · " .. tostring(saves)) or tostring(saves)
    moss.ui.status_item({
        id = "counter",
        text = text,
        side = "right",
        priority = 20,
        command = "my-plugin.reset",
    })
end

moss.filetype.hook("blood", function(buf)
    last_lang = "blood"
    render()
end)

moss.on("buffer.save", function(payload)
    saves = saves + 1
    if type(payload) == "table" and type(payload.lang) == "string" then
        last_lang = payload.lang
    end
    render()
end)

moss.command.register("reset", { title = "My Plugin: Reset Counter" }, function()
    saves = 0
    render()
    moss.notify("Counter reset", "info")
end)

render()
```

*(Requires permissions: `commands`, `events`, `ui`.)*

### 5.4 Interactive Prompt → Confirm → Popup Flow
```lua
moss.command.register("new_snippet", { title = "Snippets: Create" }, function()
    moss.ui.input({
        title = "Snippet name",
        prompt = "Name:",
        default = "my-snippet",
    }, function(name)
        if not name or name == "" then return end
        moss.ui.confirm({
            title = "Confirm snippet",
            message = "Insert header for '" .. name .. "'?",
        }, function(ok)
            if ok then
                moss.buffer.insert_at_cursor("-- snippet: " .. name .. "\n")
                moss.ui.popup({
                    "Inserted snippet header",
                    "Name: " .. name,
                }, { title = "Snippets" })
            end
        end)
    end)
end)
```

*(Requires permissions: `commands`, `buffer_write`, `ui`.)*

### 5.5 Multi-Pack WordPress / PHP Stubs + Custom LSP / Formatter
Multiple stub packs stack additively and deduplicate automatically. Each entry in `detect` is checked against **both** file/dir existence under the project root **and** `composer.json` contents (empty `detect` always matches).

```lua
moss.stubs.register({
    lang = "php",
    id = "woocommerce",
    path = "vendor/php-stubs/woocommerce-stubs",
    detect = {
        "wp-content/plugins/woocommerce/woocommerce.php",
        "wp-content/plugins/woocommerce",
        "vendor/php-stubs/woocommerce-stubs",
        "woocommerce/woocommerce",
    },
    intelephense_stubs = { "woocommerce" },
})

moss.lsp.register({
    lang = "sql",
    command = "sqls",
    args = {},
    root_markers = { ".sqls.yml", "schema.sql" },
})

moss.formatter.register({
    lang = "sql",
    command = "sql-formatter",
    args = {},
    stdin = true,
})
```

*(Requires permissions: `stubs`, `lsp`, `formatters`. Remember: user `cfg.*_overrides` always win, and untrusted project plugins cannot register LSPs or formatters.)*

### 5.6 Cross-Plugin Composition (Events & Async RPC)
Plugins live in **isolated VMs** with zero shared Lua globals. Communicate strictly through JSON-safe data payloads:

**Provider plugin (`formatter-helper` — requires `"api_expose"` and `"events"`):**
```lua
moss.api.expose("slugify", function(payload)
    local s = type(payload) == "table" and tostring(payload.text or "") or tostring(payload or "")
    s = string.lower(s)
    s = string.gsub(s, "[^a-z0-9]+", "-")
    s = string.gsub(s, "^-+", "")
    s = string.gsub(s, "-+$", "")
    return { slug = s }
end)
```

**Caller plugin (`blog-tools` — calling `moss.api.call` does NOT require `api_expose`):**
```lua
moss.command.register("slug", { title = "Blog: Slugify Prompt" }, function()
    moss.ui.input({ title = "Title", default = "Hello Moss Plugins" }, function(title)
        -- Async callback-based! Returns true when queued; invokes callback on a fresh turn.
        moss.api.call("formatter-helper", "slugify", { text = title }, function(res)
            if type(res) == "table" and res.slug then
                moss.buffer.insert_at_cursor(res.slug)
                moss.events.emit("slug.inserted", { slug = res.slug })
            end
        end)
    end)
end)
```

---

## 6. Complete Lua 5.1 API Reference (`moss.*`)

### 6.1 Commands (`perm: "commands"`)
- **`moss.command.register(id, [opts,] fn) -> full_id`**
  - Auto-namespaces `id` as `<plugin_id>.<id>` unless already prefixed.
  - `opts`: `{ title = "...", ex = "ExAlias" }` (optional; if `opts` is a function it is treated as `fn`).
  - Returns the resolved `full_id` string.
- **`moss.command.run(full_id, [args]) -> true`**
  - Queues execution of a built-in or plugin command. `args` must be JSON-serializable.

### 6.2 Keymaps (`perm: "keymaps"`)
- **`moss.keymap.set(mode, lhs, fn_or_cmd, [opts]) -> true`**
  - `mode`: `"n"`/`"normal"`, `"i"`/`"insert"`, `"v"`/`"visual"`, `"c"`/`"command"`, or `"*"`/`"all"`.
  - `lhs`: single key or multi-key sequence (supports `<leader>`, `<space>`, `<cr>`/`<enter>`/`<return>`, `<esc>`, `<tab>`, `<bs>`, `<C-x>`, `<A-x>`, `<D-x>`, `<S-x>`, and multi-modifier chords).
  - `fn_or_cmd`: Lua callback function or full command ID string.
  - `opts`: `{ desc = "..." }`.
  - Collisions with built-in/user bindings are surfaced in Settings → Plugins (`keymap_conflicts`); `cfg.keymap_overrides` and built-in Vim `<leader>` prefixes always win.

### 6.3 Notifications, Logging & Config
- **`moss.notify(msg, [level]) -> true`** *(always allowed)* — `level` is `"info"` (default), `"warn"`, or `"error"`.
- **`moss.log(msg) -> true`** *(always allowed)* — appends to the plugin's 200-line log ring buffer. Standard Lua `print(...)` output is also captured between runs.
- **`moss.config.get(key) -> value | nil`** *(perm: `"config_read"`)* — read-only allowlist:
  `"theme"`, `"font_family"`, `"tab_width"`, `"blood_tab_width"`, `"expand_tab"`, `"vim_mode"`, `"format_on_save"`, `"php_server"`, `"php_wordpress_stubs"`.

### 6.4 Buffer API
- **`moss.buffer.current() -> table | nil`** *(perm: `"buffer_read"`)*
  Returns `{ path, name, lang, line_count, dirty, cursor_line, cursor_col }`.
  `cursor_line` and `cursor_col` are **0-based**.
- **`moss.buffer.get_text() -> string`** *(perm: `"buffer_read"`)* — full UTF-8 buffer contents.
- **`moss.buffer.get_line(n) -> string | nil`** *(perm: `"buffer_read"`)* — **1-based** line index (`1..=line_count`), trailing `\r` stripped.
- **`moss.buffer.replace_range(range, text) -> true`** *(perm: `"buffer_write"`)*
  Flat **0-based** range `{ start_line, start_col, end_line, end_col }`. Applied as a single undo group.
- **`moss.buffer.insert_at_cursor(text) -> true`** *(perm: `"buffer_write"`)* — inserts at cursor as a single undo group.

### 6.5 Filetype Hooks & Events (`perm: "events"`)
- **`moss.filetype.hook(lang_or_ext, fn) -> true`** — fires when a buffer matches language (e.g. `"php"`, `"blood"`) or extension (e.g. `".php"`).
- **`moss.on(event, fn) -> true`** — subscribes to core or custom plugin events:
  - Core events emitted by Moss:
    - `"project.open"` — `{ root }`
    - `"buffer.save"` — `{ path, lang }`
    - `"buffer.close"` — `{ path }`
    - `"theme.change"` — `{ theme }`
  - Custom events emitted via `moss.events.emit`.
- **`moss.events.emit(event, [payload]) -> true`** — broadcasts a JSON-serializable payload (depth capped at `8`, fanout capped at `32`).

### 6.6 Cross-Plugin RPC API
- **`moss.api.expose(method, fn) -> true`** *(perm: `"api_expose"`)* — registers endpoint `<plugin_id>.<method>`.
- **`moss.api.call(plugin_id, method, [payload], [on_result]) -> true`** *(no permission required)* — queues an async call to an already-exposed endpoint (recursion depth capped at `8`, errors isolated from caller). `on_result(result)` runs in a fresh top-level turn when provided.

### 6.7 Tooling Registration
- **`moss.lsp.register(spec) -> true`** *(perm: `"lsp"`)* — `{ lang, command, args = {}, root_markers = {} }`.
- **`moss.formatter.register(spec) -> true`** *(perm: `"formatters"`)* — `{ lang, command, args = {}, stdin = true }`.
- **`moss.stubs.register(pack) -> true`** *(perm: `"stubs"`)* — `{ lang = "php", id = <plugin_id>, path, detect = {}, intelephense_stubs = {} }` (`stubs` is accepted as an alias for `intelephense_stubs`).

### 6.8 Declarative UI Primitives (`perm: "ui"`)
All UI is rendered natively by Moss in **Night Canopy** (hairlines, zero box soup). No raw `DrawList`, Metal, AppKit, or HTML/webview access is exposed.

- **`moss.ui.status_item(spec) -> true`** — `{ id = "default", text = "", icon = "", side = "right"|"left", priority = 0, on_click = fn, command = "plugin.cmd" }`. Empty `text` hides the item. Top 4 items by descending `priority` are rendered.
- **`moss.ui.pick(items, [opts,] on_select) -> true`** — `items` is an array of strings or `{ label, detail?, value? }` tables; `opts = { title }`. `on_select(item)` receives the selected string or table payload.
- **`moss.ui.input([opts,] on_submit) -> true`** — `opts = { title, prompt, default }`. `on_submit(text)` fires on Enter.
- **`moss.ui.confirm([opts,] on_result) -> true`** — `opts = { title, message }`. `on_result(accepted)` receives a boolean.
- **`moss.ui.popup(lines, [opts]) -> true`** — `lines` is an array of strings; `opts = { title }`.
- **`moss.ui.open_virtual(opts) -> true`** *(API v2)* — opens a read-only/scratch virtual buffer tab (`{ title, uri?, lang?, text, readonly? }`) with full syntax highlighting.
- **`moss.ui.panel.register(id, spec) -> true`** *(API v2)* — registers a declarative sidebar panel (`{ title, icon?, items? }`) rendered with Moss's hairline Night Canopy layout.
- **`moss.ui.panel.update(id, items) -> true`** *(API v2)* — updates the rows (`{ id, label, detail?, icon?, badge?, depth?, expandable?, expanded? }`) in a registered sidebar panel.
- **`moss.ui.progress(title, [msg]) -> true`** *(API v2)* — sets or clears the quiet status-bar progress indicator.

### 6.9 API v2: Custom Languages, Decorations, Diagnostics & Intellisense
- **`moss.lang.register(spec) -> true`** *(perm: `"syntax"`)* — registers a declarative, zero-Lua-per-frame syntax grammar executed in pure Blood (`{ id, name, extensions, filenames, comment_prefix, tab_width, line_comments, block_comment_start, block_comment_end, string_delims, keywords, control_keywords, types, builtins, constants, operators, attr_prefix, number_highlight, bracket_pairs, indent_open, indent_close }`).
- **`moss.syntax.overlay(path, items) -> true`** *(perm: `"syntax"`)* — applies clamped, non-overlapping semantic token overlays (`{ line, start, end, kind }`, UTF-8 byte cols) merged over base lexer tokens.
- **`moss.decorations.set(kind, path, items) -> true`** / **`moss.decorations.clear(path) -> true`** *(perm: `"decorations"`)* — attaches `"virtual_text"`, `"gutter"` signs (`glyph`, `color`, `tooltip`), or `"highlight"` ranges (with optional inline hex color swatches) per buffer.
- **`moss.diagnostics.set(path, items) -> true`** / **`moss.diagnostics.clear(path) -> true`** *(perm: `"diagnostics"`)* — publishes diagnostics merged into the gutter, status bar, `]d`/`[d`, `⌘.` code actions, and **Fix with Agent**.
- **`moss.complete.register(lang, fn) -> true`** *(perm: `"intellisense"`)* — registers a completion provider callback.
- **`moss.hover.register(lang, fn) -> true`** *(perm: `"intellisense"`)* — registers a hover card provider callback.
- **`moss.code_action.register(lang, fn) -> true`** *(perm: `"intellisense"`)* — registers quick-fix / refactor actions surfaced in the native **`⌘.` / `<leader>ca`** popover (alongside LSP actions and **`Fix with Agent…`**).

### 6.10 API v2: Storage, Workspace-Jailed FS, Tasks, HTTPS & Agent Tools
All async host operations queue cleanly without re-entering `Vm`.

- **KV Store (`perm: "storage"`):** `moss.store.get(key)`, `moss.store.set(key, value)`, `moss.store.delete(key)`, `moss.store.keys()`. Persisted per plugin at `<config_dir>/plugin-data/<plugin_id>.json` (`2 MiB` quota, JSON-validated values, atomic temp+rename write).
- **Workspace-Jailed FS (`perm: "fs_read"` / `"fs_write"`):** `moss.fs.read(rel_path)`, `moss.fs.write(rel_path, content)`, `moss.fs.list(rel_dir)`, `moss.fs.exists(rel_path)`. Confined inside `workspace_root` with trailing-`/` boundary checks, `1 MiB` read/write cap, symlink-escape rejection (re-checked on non-existent target paths as well as existing targets), and a **hard case-insensitive secret denylist** blocking **all** paths under `.git/` (including `.git/hooks/*`, `.git/config`, `.git/credentials`), `.env`, `.env.*`, `.ssh/**`, `*.pem`, `*.key`, `id_rsa*`, `id_ed25519*`, `.npmrc`, `.netrc`, and `credentials.json`.
- **Audited Task Templates (`perm: "tasks"`):** `moss.task.run(task_id, [on_done])`. Runs only tasks declared verbatim in `plugin.json`'s `tasks` array via `std.sys.Process` argv arrays (zero shell interpolation; rejects shell wrappers `sh`/`bash`/`zsh`/`dash`/`fish`/`cmd`/`cmd.exe`/`powershell`/`pwsh` and shell meta chars). Bounded to `256 KiB` output and `10s` default / `60s` max timeout.
- **Host-Allowlisted HTTPS (`perm: "net:<hostname>"`):** `moss.http.request(opts, [on_done])`. Enforces HTTPS-only, exact `"net:<hostname>"` permission match, `--proto =https --proto-redir =https --max-redirs 0`, blocks userinfo `@`, `localhost`, `*.local`, private/reserved IPv4, IPv6, and integer/hex/octal/short IP literals, with `1 MiB` response cap and `10s` max timeout.
- **Agent Tools & Skills (`perm: "agent"`):** `moss.agent.tool.register(spec, fn)` registers plugin tools for ACP workflows; bundled `skills/*/SKILL.md` directories are discovered into ACP skills automatically.

### 6.11 LuaLS Type Definitions
Add `types/moss.lua` to your editor's `.luarc.json` (`"runtime.version": "Lua 5.1"`, `"workspace.library": ["/path/to/moss/types"]`) for full autocomplete and signature checking across API v1 + v2.

---

## 7. Packaging, Sharing & Team Recommendations

Moss is **tarball-first**: no `git` CLI is required and there is no central `index.json` catalog in API v1.

### 7.1 CLI Reference
```sh
moss plugin list                                # list global plugins (status, dev tag, sha256, source)
moss plugin init <dir> [id] [name]              # scaffold plugin.json, init.lua, README.md
moss plugin install <src> [--sha256 <hex>] [--dev]
                                                # install HTTPS .tar.gz, local .tar.gz, or dir (--dev symlinks)
moss plugin pack <dir> [-o <out.tar.gz>]        # validate manifest, pack .tar.gz, print SHA-256
moss plugin update <id>                         # re-install a locked plugin from its recorded source
moss plugin remove <id>                         # remove global plugin and lockfile entry
moss plugin enable <id>                         # remove from disabled_plugins in config.json
moss plugin disable <id>                        # add to disabled_plugins in config.json
moss plugin test <dir>                          # run <dir>/tests/*_test.lua in isolated mock VMs (exit 0/1)
moss plugin reload                              # print reload instructions for running Moss windows
```

### 7.2 Sharing a Plugin via GitHub Releases (Recommended)
1. Bump `"version"` in `plugin.json`.
2. Pack and capture the digest:
   ```sh
   moss plugin pack ./my-plugin -o my-plugin-1.0.0.tar.gz
   ```
3. Upload `my-plugin-1.0.0.tar.gz` to a GitHub Release (or any HTTPS static host).
4. Share the exact install command with the printed SHA-256:
   ```sh
   moss plugin install https://github.com/you/my-plugin/releases/download/v1.0.0/my-plugin-1.0.0.tar.gz \
     --sha256 <printed-sha256>
   ```

### 7.3 Team Recommendations (`.moss/plugins.json`)
Commit `<project>/.moss/plugins.json` to recommend plugins to teammates without checking Lua code into the repository. Moss surfaces them in **Settings → Languages & Plugins → Plugins** for explicit one-click review/install (never auto-installs):

```json
{
  "recommendations": [
    {
      "id": "wp-stub-pack",
      "name": "WordPress Stub Pack",
      "version": "1.0.0",
      "source": "https://example.com/releases/wp-stub-pack-1.0.0.tar.gz",
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    }
  ]
}
```

### 7.4 Tarball Safety Guarantees
Every `.tar.gz` extraction validates:
1. **HTTPS-only downloads** (`curl --proto =https --proto-redir =https`).
2. **SHA-256 verification** before extraction when pinned (`--sha256`, `.moss/plugins.json`, or `plugins.lock.json`).
3. **Pre-extract listing & mode check** (`tar -tzf` / `tar -tvzf`): rejects absolute paths, `..` traversal, symlinks/hardlinks, special files, and pre-summed byte bombs.
4. **Post-extract `lstat` walk** verifying real paths stay strictly inside the staging directory (trailing-`/` boundary check).
5. **Atomic swap with rollback:** validates `plugin.json`, `moss_api_version` (`"1"` or `"2"`), matching `id`, and valid `entry` before replacing `~/.config/moss/plugins/<id>/`.

---

## 8. Debugging & Troubleshooting

- **Inspect plugins in GUI:** open **Settings → Languages & Plugins → Plugins** (or `:plugins`). Expand any plugin row to inspect declared permissions, registered commands, keymaps (with conflict warnings), LSPs, formatters, stub packs, trust status, and fault messages.
- **Verify runtime health:** run `./moss --check` — look for `plugins-lua=ok api=1`.
- **View plugin logs & faults:** run `:plugin log <id>` to open a read-only `moss://logs/<id>` virtual buffer containing the plugin's log ring and fault history.
- **Run plugin tests:** run `moss plugin test <dir>` to execute `tests/*_test.lua` inside isolated VMs with strict `Limits` and a mock `moss.*` host.
- **Reload after editing (`--dev` symlink):** run `:plugin reload` or click **Reload** in Settings → Plugins.
- **Common mistakes:**
  - *`permission denied: plugin '...' lacks '...'`* — add the missing capability to `permissions` in `plugin.json` and reload.
  - *`moss.ui.pick` or `status_item` does nothing* — make sure `"ui"` is declared in `permissions`.
  - *`moss.buffer.get_line(0)` returns `nil`* — `get_line` is **1-based** (`buf.cursor_line + 1`); `replace_range` is **0-based** flat `{ start_line, start_col, end_line, end_col }`.
  - *`moss.api.call` returns `true` instead of the response table* — `api.call` is **async**; pass a 4th callback argument `function(res) ... end`.
  - *Keymap `<leader>ph` doesn't fire* — verify the command ID includes `<plugin_id>.` prefix, check `keymap_conflicts` in Settings → Plugins, and remember built-in LazyVim `<leader>` prefixes (`f`, `c`, `u`, `s`, `b`, `w`, `q`, `g`, `a`, `e`, `/`, `,`, `-`, `|`) and `cfg.keymap_overrides` always win.
  - *Syntax error on `goto`, `//`, `&`, `|`, `table.pack`* — `pkg/lua` targets **pure Lua 5.1**.
  - *Project plugin stays `untrusted` or `modified`* — approve (or re-approve after edits) inside **Settings → Languages & Plugins → Plugins**.
  - *Plugin auto-disabled after `Limit` or 3 consecutive faults* — check loop bounds (`200k` steps) and memory allocations (`8 MiB`), fix the bug, and reload.

---

## 9. Precedence Rules

```text
cfg.*_overrides  >  trusted project plugin  >  global plugin  >  built-in default
```

| Domain | Highest (`cfg.*_overrides`) | Trusted Project Plugin | Global Plugin | Built-in Default |
|---|---|---|---|---|
| **Keymaps** | `cfg.keymap_overrides` | `.moss/plugins/<id>/` | `~/.config/moss/plugins/<id>/` | Default LazyVim/Moss bindings |
| **LSP servers** | `cfg.disabled_lsps`, `cfg.lsp_command_overrides`, `cfg.php_server`, `cfg.swift_lsp_path` | `moss.lsp.register` | `moss.lsp.register` | Built-in LSP table |
| **Formatters** | `cfg.formatter_overrides` | `moss.formatter.register` | `moss.formatter.register` | Built-in formatter table |
| **Linters** | `cfg.linter_overrides` | `.moss/plugins/<id>/` | `~/.config/moss/plugins/<id>/` | Built-in linter table |
| **PHP / WP Stubs** | `cfg.php_wordpress_stubs`, `cfg.php_stubs_path` | Merged packs | Merged packs | Built-in WP detection + `vendor/php-stubs/wordpress-stubs` |

---

## 10. Blood `v0.0.26` `pkg/lua` Architecture Notes

Moss embeds Blood `v0.0.26` `pkg/lua` (`caps: []`, zero FFI, zero `unsafe`, commit `5e39bf1df33b6f948a10ad29dc8060682bf0233d`):
- **Omitted stdlibs:** `io`, `os`, `debug`, `package`, `dofile`, `loadfile`, `load`, `loadstring`, coroutines, `setfenv`/`getfenv`, userdata, weak tables (`__mode`), finalizers (`__gc`).
- **Hash-flood resistance:** each isolated `lua.Vm` uses a random SipHash-1-3 key via `std.crypto.SipKey.random()`.
- **Uncatchable quotas:** `ErrorKind.Limit` cannot be swallowed by `pcall` / `xpcall`.
- **Callback trampoline:** because `lua.Value.Function` is an opaque unit variant and `Vm.call_with_host` calls only named globals, Moss injects a bootstrap prelude (`__moss_callbacks`, `__moss_register_cb`, `__moss_dispatch`) and preloaded `__moss_modules`.
- **Non-reentrant host boundary:** `Host.call` cannot re-enter `Vm` directly; all effects, commands, events, RPC calls, and UI callbacks are queued in `PluginHostOutbox` and dispatched in fresh top-level turns followed by `Vm.collect()`.

---

## 11. Reference Examples

See [`examples/plugins/`](../examples/plugins/) and [`types/moss.lua`](../types/moss.lua) for complete working starter plugins and LuaLS stubs:
- [`examples/plugins/hello-moss/`](../examples/plugins/hello-moss/) — multi-file v1 plugin using `require("helpers")`, commands, `<leader>ph` chord, `filetype.hook`, `buffer.save`, `status_item`, `pick`, and `notify`.
- [`examples/plugins/wp-stub-pack/`](../examples/plugins/wp-stub-pack/) — additive multi-pack WordPress stub template (`wordpress-core`, `woocommerce`, `acf-pro`, `wp-cli`) with `detect` markers, `pick`, and `popup`.
- [`examples/plugins/nix-lang/`](../examples/plugins/nix-lang/) — v2 custom language example using declarative zero-Lua-per-frame `moss.lang.register` for `.nix` files.
- [`examples/plugins/todo-lens/`](../examples/plugins/todo-lens/) — v2 showcase using `moss.decorations.set` (gutter/virtual text/color swatches), `moss.diagnostics.set`, `moss.code_action.register`, `moss.ui.panel.register`, `moss.ui.open_virtual`, and `moss.store`.
