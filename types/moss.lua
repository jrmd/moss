---@meta moss
---
--- LuaLS / sumneko type definitions for the **Moss Plugin API v1 + v2**.
---
--- Runtime environment:
--- - Pure sandboxed **Lua 5.1** via Blood `pkg/lua` (zero FFI, zero `io`/`os`/`debug`/`package`/`loadstring`/coroutines/`setfenv`).
--- - Preloaded, memoized, cycle-checked `require(modname)` resolves `lua/<mod>.lua`, `lua/<mod>/init.lua`, `<mod>.lua`, `<mod>/init.lua`.
--- - Indexing note:
---   - `moss.buffer.get_line(n)` is **1-based** (`1..=buf.line_count`).
---   - `moss.buffer.current().cursor_line` / `cursor_col` and `moss.buffer.replace_range(range, text)` are **0-based** (UTF-8 byte columns).
--- - Async note:
---   - `Host.call` is strictly non-reentrant. `moss.api.call`, `moss.task.run`, `moss.http.request`, and interactive `moss.ui.*` prompts return `true` when queued and invoke their callback in a fresh top-level turn.
---
--- To enable editor autocomplete/typechecking in a plugin repo, add `types/` to your `.luarc.json`:
--- ```json
--- {
---   "runtime.version": "Lua 5.1",
---   "workspace.library": ["/path/to/moss/types"]
--- }
--- ```

-- ---------------------------------------------------------------------------
-- Core aliases & permissions
-- ---------------------------------------------------------------------------

---@alias MossPermission
---| "commands"
---| "keymaps"
---| "lsp"
---| "formatters"
---| "stubs"
---| "buffer_read"
---| "buffer_write"
---| "events"
---| "config_read"
---| "api_expose"
---| "ui"
---| "syntax"
---| "decorations"
---| "diagnostics"
---| "intellisense"
---| "storage"
---| "fs_read"
---| "fs_write"
---| "tasks"
---| "agent"
---| string  # Also supports exact host-scoped `"net:<hostname>"` (HTTPS only, SSRF-guarded).

---@alias MossNotifyLevel "info" | "warn" | "error"

---@alias MossKeymapMode
---| "n" | "normal"
---| "i" | "insert"
---| "v" | "visual"
---| "c" | "command"
---| "*" | "all"

---@alias MossConfigKey
---| "theme"
---| "font_family"
---| "tab_width"
---| "blood_tab_width"
---| "expand_tab"
---| "vim_mode"
---| "format_on_save"
---| "php_server"
---| "php_wordpress_stubs"

---@alias MossTokenKind
---| "keyword"
---| "control"
---| "effect"
---| "type"
---| "trait"
---| "function"
---| "method"
---| "variable"
---| "parameter"
---| "field"
---| "variant"
---| "string"
---| "string_interp"
---| "char"
---| "number"
---| "bool"
---| "comment"
---| "doc_comment"
---| "attribute"
---| "operator"
---| "punctuation"
---| "macro"
---| "constant"
---| "error"
---| "warning"

---@alias MossDiagnosticSeverity "error" | "warning" | "warn" | "info" | "hint"

---@alias MossDecorationKind "virtual_text" | "gutter" | "highlight"

---@alias MossCodeActionKind "fix" | "quickfix" | "refactor" | "source" | "plugin" | "agent" | string

---@alias MossCoreEvent
---| "project.open"    # payload: { root: string }
---| "buffer.save"     # payload: { path: string, lang: string }
---| "buffer.close"    # payload: { path: string }
---| "theme.change"    # payload: { theme: string }
---| string

--- JSON-serializable pure-data value (functions and nesting > 16 are rejected).
---@alias MossJsonValue nil | boolean | number | string | table

-- ---------------------------------------------------------------------------
-- Shared data structures
-- ---------------------------------------------------------------------------

---@class MossBufferInfo
---@field path string Full buffer file path (empty for untitled buffers).
---@field name string Basename of `path`.
---@field lang string Active language key (e.g. `"blood"`, `"php"`, `"nix"`).
---@field line_count integer Total number of lines in the buffer.
---@field dirty boolean Whether the buffer has unsaved edits.
---@field cursor_line integer **0-based** cursor line index.
---@field cursor_col integer **0-based** cursor UTF-8 byte column.

---@class MossBufferRange
--- Flat **0-based** range with UTF-8 byte columns (`[start_col, end_col)`).
---@field start_line integer **0-based** start line index.
---@field start_col integer **0-based** start UTF-8 byte column.
---@field end_line integer **0-based** end line index.
---@field end_col integer **0-based** end UTF-8 byte column.

---@class MossCommandOpts
---@field title? string Display title in the Command Palette (`⌘K`).
---@field ex? string Optional Ex command alias (e.g. `"TodoLens"`).

---@class MossKeymapOpts
---@field desc? string Human-readable description shown in Settings → Plugins.

---@class MossRpcResponse
---@field ok boolean `true` if the target RPC method succeeded.
---@field value? MossJsonValue Return value when `ok == true`.
---@field error? string Error message when `ok == false`.

---@class MossLspSpec
---@field lang string Language key (e.g. `"sql"`, `"nix"`).
---@field command string Executable name or path (user `cfg.lsp_command_overrides` always win).
---@field args? string[] Optional argv array passed without shell interpolation.
---@field root_markers? string[] Workspace marker files used to detect project root.

---@class MossFormatterSpec
---@field lang string Language key (user `cfg.formatter_overrides` always win).
---@field command string Executable name or path.
---@field args? string[] Optional argv array passed without shell interpolation.
---@field stdin? boolean Pipe buffer contents via stdin (default `true`).

---@class MossStubPack
---@field lang? string Target language (default `"php"`).
---@field id? string Pack identifier (defaults to plugin ID).
---@field path? string Relative or vendor path to stub files.
---@field detect? string[] Flat marker strings checked against project paths AND `composer.json`.
---@field intelephense_stubs? string[] Intelephense stub names to enable when detected.
---@field stubs? string[] Alias for `intelephense_stubs`.

---@class MossStatusItemSpec
---@field id? string Unique item id within this plugin (default `"default"`).
---@field text? string Display text; empty string hides the item.
---@field icon? string Optional quiet glyph/icon.
---@field side? "right" | "left" Bar side (default `"right"`).
---@field priority? integer Higher priorities render first (top 4 shown).
---@field command? string Namespaced command ID (`<plugin_id>.<id>`) invoked on click.
---@field on_click? fun() Optional click callback.

---@class MossPickItem
---@field label string Primary row label.
---@field title? string Fallback alias for `label`.
---@field detail? string Optional secondary muted text.
---@field value? MossJsonValue Optional value passed inside the selected payload.

---@class MossPickOpts
---@field title? string Picker heading.

---@class MossInputOpts
---@field title? string Prompt dialog heading.
---@field prompt? string Field label/prompt text.
---@field default? string Initial text value.

---@class MossConfirmOpts
---@field title? string Dialog heading.
---@field message? string Confirmation message body.

---@class MossPopupOpts
---@field title? string Popup heading.

---@class MossVirtualBufferOpts
---@field id string Logical buffer ID within this plugin (or virtual URI key).
---@field title? string Display title for the tab/buffer.
---@field content string Initial UTF-8 text content.
---@field lang? string Optional language ID for syntax highlighting (default `"markdown"` / `"text"`).
---@field read_only? boolean Open read-only (default `true`).

---@class MossPanelItem
---@field id string Stable item identifier returned in `on_select` / click events.
---@field label string Primary display text.
---@field detail? string Optional muted secondary text / line summary.
---@field icon? string Optional single-glyph icon.
---@field badge? string Optional short tag (e.g. `"TODO"`, `"FIXME"`, count).
---@field depth? integer Tree indentation depth (default `0`).
---@field expandable? boolean Whether the item has collapsible children.
---@field expanded? boolean Current expanded state.
---@field path? string Optional file path associated with the item.
---@field line? integer Optional 0-based line number for jump-to-location convenience.

---@class MossPanelSpec
---@field title string Sidebar panel title.
---@field icon? string Optional tab/header icon glyph.
---@field items? MossPanelItem[] Initial panel items.
---@field on_select? fun(item: MossPanelItem | string) Optional callback when a row is activated.

---@class MossLangSpec
--- Declarative pure-Blood grammar executed with **zero Lua per frame**.
---@field id string Unique language identifier (e.g. `"nix"`).
---@field name string Human-readable language name (e.g. `"Nix"`).
---@field extensions? string[] File extensions including leading dot (e.g. `{ ".nix" }`).
---@field filenames? string[] Exact filenames matched case-insensitively (e.g. `{ "flake.nix" }`).
---@field comment_prefix? string Prefix used by toggle-comment (e.g. `"#"`).
---@field tab_width? integer Default tab width (default `2`).
---@field line_comments? string[] Line comment starters (e.g. `{ "#" }`).
---@field block_comment_start? string Multi-line block comment opener (e.g. `"/*"`).
---@field block_comment_end? string Multi-line block comment closer (e.g. `"*/"`).
---@field string_delims? string[] String delimiter characters/sequences (e.g. `{ '"', "''" }`).
---@field keywords? string[] Keyword tokens (e.g. `let`, `in`, `with`, `inherit`).
---@field control_keywords? string[] Control-flow keywords (e.g. `if`, `then`, `else`, `assert`).
---@field types? string[] Type names (e.g. `string`, `int`, `list`, `attrs`).
---@field builtins? string[] Built-in function/namespace names (e.g. `builtins`, `pkgs`).
---@field constants? string[] Constant literals (e.g. `true`, `false`, `null`).
---@field operators? string[] Operator tokens (e.g. `"//"`, `"++"`, `"=="`, `"->"`).
---@field attr_prefix? string Attribute prefix character (e.g. `"@"` or `"#"`).
---@field number_highlight? boolean Highlight decimal/hex/float literals (default `true`).
---@field bracket_pairs? string[] Bracket pairs (e.g. `{ "()", "[]", "{}" }`).
---@field indent_open? string[] Tokens that increase indentation.
---@field indent_close? string[] Tokens that decrease indentation.

---@class MossSyntaxOverlayItem
---@field line integer **0-based** line index.
---@field start integer **0-based** UTF-8 start byte column (inclusive).
---@field ["end"] integer **0-based** UTF-8 end byte column (exclusive).
---@field kind MossTokenKind Token color category.

---@class MossVirtualTextDecoration
---@field line integer **0-based** line index.
---@field text string Inline ghost text rendered after line content.
---@field color? integer | string Optional RGB hex integer (`0xRRGGBB`) or `"#RRGGBB"` string.

---@class MossGutterDecoration
---@field line integer **0-based** line index.
---@field glyph string Quiet gutter sign glyph (e.g. `"!"`, `"•"`, `"*"`).
---@field color? integer | string Optional RGB hex integer (`0xRRGGBB`) or `"#RRGGBB"` string.
---@field tooltip? string Optional hover tooltip for the sign.

---@class MossHighlightDecoration
---@field line integer **0-based** line index.
---@field start_col integer **0-based** UTF-8 start byte column (inclusive).
---@field end_col integer **0-based** UTF-8 end byte column (exclusive).
---@field bg_color? integer | string Optional subtle background tint (`0xRRGGBB` / `"#RRGGBB"`).
---@field swatch_color? integer | string Optional inline color swatch chip rendered before the token.
---@field has_swatch? boolean Explicitly enable/disable the inline color swatch chip.

---@alias MossDecorationItem MossVirtualTextDecoration | MossGutterDecoration | MossHighlightDecoration

---@class MossDiagnosticItem
---@field line integer **0-based** line index.
---@field col? integer **0-based** start UTF-8 byte column.
---@field end_col? integer **0-based** end UTF-8 byte column.
---@field severity MossDiagnosticSeverity Diagnostic level (`"error"`, `"warning"`, `"info"`, `"hint"`).
---@field message string Human-readable diagnostic message.
---@field code? string Optional diagnostic code (e.g. `"TODO"`, `"FIXME"`).
---@field source? string Optional source label (defaults to plugin ID).

---@class MossCompletionContext
---@field path string Buffer file path.
---@field lang string Language key.
---@field line integer **0-based** cursor line index.
---@field col integer **0-based** cursor UTF-8 byte column.
---@field prefix string Word prefix before cursor.
---@field line_text string Full text of the cursor line.

---@class MossCompletionItem
---@field label string Displayed completion label.
---@field insert_text? string Text inserted on accept (defaults to `label`).
---@field detail? string Optional type/signature summary.
---@field kind? string Optional completion kind (e.g. `"function"`, `"keyword"`, `"snippet"`).
---@field doc? string Optional documentation text.

---@class MossHoverContext
---@field path string Buffer file path.
---@field lang string Language key.
---@field line integer **0-based** hovered line index.
---@field col integer **0-based** hovered UTF-8 byte column.
---@field word string Token/word under the cursor/pointer.
---@field line_text string Full text of the hovered line.

---@class MossHoverResult
---@field title? string Optional heading line.
---@field body string Markdown or plain-text hover body.

---@class MossCodeActionContext
---@field path string Buffer file path.
---@field lang string Language key.
---@field line integer **0-based** cursor line index.
---@field col integer **0-based** cursor UTF-8 byte column.
---@field line_text string Full text of the cursor line.
---@field diagnostics? MossDiagnosticItem[] Active diagnostics overlapping this line.

---@class MossTextEdit
---@field start_line integer **0-based** start line index.
---@field start_col integer **0-based** start UTF-8 byte column.
---@field end_line integer **0-based** end line index.
---@field end_col integer **0-based** end UTF-8 byte column.
---@field new_text string Replacement text.

---@class MossCodeActionItem
---@field id? string Optional action identifier.
---@field title string Label shown in the `⌘.` Quick Fix popover.
---@field kind? MossCodeActionKind Category badge (`"fix"`, `"refactor"`, `"plugin"`, `"agent"`).
---@field edit? MossTextEdit Optional single buffer edit applied atomically on select.
---@field edits? MossTextEdit[] Optional list of buffer edits applied on select.
---@field command? string Optional command ID run when selected.
---@field args? MossJsonValue Optional args passed to `command`.

---@class MossTaskResult
---@field ok boolean `true` when process exited with status 0.
---@field exit_code integer Process exit code.
---@field stdout string Captured stdout (capped at 256 KiB).
---@field stderr string Captured stderr (capped at 256 KiB).
---@field error? string Host error message if task failed to launch or timed out.

---@class MossHttpRequestOpts
---@field url string **HTTPS only** URL whose exact hostname matches a `"net:<hostname>"` permission (private/loopback/local IPs are rejected).
---@field method? "GET" | "POST" | "PUT" | "PATCH" | "DELETE" | "HEAD" HTTP method (default `"GET"`).
---@field headers? table<string, string> Optional HTTP request headers.
---@field body? string Optional request body string.
---@field timeout_s? integer Optional timeout in seconds (capped at 10s by host).

---@class MossHttpResponse
---@field ok boolean `true` when the request succeeded (2xx).
---@field status integer HTTP status code (0 on transport/policy error).
---@field body string Response body (capped at 1 MiB).
---@field error? string Error description on failure or policy rejection.

---@class MossAgentToolSpec
---@field name string Tool name exposed to the agent runtime.
---@field description string Clear description of what the tool does and when to call it.
---@field input_schema? table JSON Schema object describing accepted input parameters.
---@field read_only? boolean Mark tool as read-only for permission UX.

-- ---------------------------------------------------------------------------
-- Module namespaces
-- ---------------------------------------------------------------------------

---@class MossCommandApi
local MossCommandApi = {}

--- Register a plugin command (requires permission: `"commands"`).
--- Automatically namespaced as `<plugin_id>.<id>` unless already prefixed.
---@param id string Local or already-namespaced command identifier.
---@param optsOrFn MossCommandOpts | fun(args?: MossJsonValue): MossJsonValue? Options table or callback function.
---@param fn? fun(args?: MossJsonValue): MossJsonValue? Callback function when `optsOrFn` is a table.
---@return string full_id Resolved namespaced command ID (`<plugin_id>.<id>`).
function MossCommandApi.register(id, optsOrFn, fn) end

--- Queue execution of a built-in or plugin command (requires permission: `"commands"`).
---@param full_id string Full command ID (e.g. `"my-plugin.run"`).
---@param args? MossJsonValue Optional JSON-serializable arguments.
---@return boolean ok `true` when queued.
function MossCommandApi.run(full_id, args) end

---@class MossKeymapApi
local MossKeymapApi = {}

--- Register a keybinding or multi-key `<leader>` chord (requires permission: `"keymaps"`).
--- User `cfg.keymap_overrides` and built-in Vim `<leader>` prefixes always take precedence.
---@param mode MossKeymapMode Editor mode (`"n"`/`"normal"`, `"i"`/`"insert"`, `"v"`/`"visual"`, `"c"`/`"command"`, `"*"`/`"all"`).
---@param lhs string Single key or chord sequence (supports `<leader>`, `<space>`, `<cr>`, `<esc>`, `<tab>`, `<bs>`, `<C-x>`, `<A-x>`, `<D-x>`, `<S-x>`).
---@param fn_or_cmd string | fun() Full command ID string or Lua callback.
---@param opts? MossKeymapOpts Optional metadata.
---@return boolean ok `true` when registered.
function MossKeymapApi.set(mode, lhs, fn_or_cmd, opts) end

---@class MossConfigApi
local MossConfigApi = {}

--- Read an allowlisted Moss configuration value (requires permission: `"config_read"`).
---
--- Exact read-only allowlist:
--- - `"theme"` (`string`)
--- - `"font_family"` (`string`)
--- - `"tab_width"` (`integer`)
--- - `"blood_tab_width"` (`integer`)
--- - `"expand_tab"` (`boolean`)
--- - `"vim_mode"` (`boolean`)
--- - `"format_on_save"` (`boolean`)
--- - `"php_server"` (`string`)
--- - `"php_wordpress_stubs"` (`boolean`)
---
--- Any other key returns `nil`.
---@param key MossConfigKey Allowlisted config key.
---@return string | integer | boolean | nil value Current value, or `nil` if unavailable / not allowlisted.
function MossConfigApi.get(key) end

---@class MossBufferApi
local MossBufferApi = {}

--- Return metadata for the active buffer (requires permission: `"buffer_read"`).
--- Note: `cursor_line` and `cursor_col` are **0-based** (UTF-8 byte columns).
---@return MossBufferInfo | nil buf Buffer snapshot, or `nil` if no buffer is active.
function MossBufferApi.current() end

--- Return the full UTF-8 contents of the active buffer (requires permission: `"buffer_read"`).
---@return string text Buffer text.
function MossBufferApi.get_text() end

--- Return a single line from the active buffer (requires permission: `"buffer_read"`).
--- **IMPORTANT:** `n` is **1-based** (`1..=buf.line_count`), with trailing `\r` stripped.
--- (Contrast with `replace_range`, which uses **0-based** line/column coordinates.)
---@param n integer **1-based** line index.
---@return string | nil line Line text without trailing newline, or `nil` if out of range.
function MossBufferApi.get_line(n) end

--- Replace a flat **0-based** range in the active buffer as a single undo group (requires permission: `"buffer_write"`).
--- **IMPORTANT:** `start_line`, `start_col`, `end_line`, and `end_col` are **0-based** (UTF-8 byte columns).
--- (Contrast with `get_line(n)`, which is **1-based**.)
---@param range MossBufferRange Flat 0-based range table `{ start_line, start_col, end_line, end_col }`.
---@param text string Replacement UTF-8 text.
---@return boolean ok `true` when queued.
function MossBufferApi.replace_range(range, text) end

--- Insert text at the current cursor position as a single undo group (requires permission: `"buffer_write"`).
---@param text string UTF-8 text to insert.
---@return boolean ok `true` when queued.
function MossBufferApi.insert_at_cursor(text) end

---@class MossFiletypeApi
local MossFiletypeApi = {}

--- Register a callback invoked when a buffer matches `lang_or_ext` (requires permission: `"events"`).
---@param lang_or_ext string Language ID (e.g. `"blood"`, `"php"`), extension (e.g. `".nix"`), or `"*"`.
---@param fn fun(buf: MossBufferInfo | table) Callback invoked with buffer info payload.
---@return boolean ok `true` when registered.
function MossFiletypeApi.hook(lang_or_ext, fn) end

---@class MossEventsApi
local MossEventsApi = {}

--- Broadcast a JSON-serializable event to subscribed plugins (requires permission: `"events"`).
--- Depth is capped at `8`; fanout per emit is capped at `32`.
---@param event string Event name.
---@param payload? MossJsonValue Optional JSON-serializable payload.
---@return boolean ok `true` when queued.
function MossEventsApi.emit(event, payload) end

---@class MossApiBus
local MossApiBus = {}

--- Expose a cross-plugin RPC endpoint `<plugin_id>.<method>` (requires permission: `"api_expose"`).
---@param method string Method name local to this plugin.
---@param fn fun(payload: MossJsonValue): MossJsonValue? Handler returning a JSON-serializable result.
---@return boolean ok `true` when exposed.
function MossApiBus.expose(method, fn) end

--- Call an exposed RPC method on another plugin **asynchronously** (no extra permission required).
--- Returns `true` immediately when queued; `on_result` runs on a fresh top-level turn with `{ ok, value?, error? }`.
---@param plugin_id string Target plugin ID.
---@param method string Exposed method name on `plugin_id`.
---@param payload? MossJsonValue Optional JSON-serializable payload.
---@param on_result? fun(res: MossRpcResponse) Optional async callback receiving `{ ok = bool, value = any, error = str }`.
---@return boolean ok `true` when queued.
function MossApiBus.call(plugin_id, method, payload, on_result) end

---@class MossLspApi
local MossLspApi = {}

--- Register an LSP server definition (requires permission: `"lsp"`).
--- Untrusted project plugins cannot register LSPs; user `cfg.lsp_command_overrides` always win.
---@param spec MossLspSpec LSP server spec.
---@return boolean ok `true` when registered.
function MossLspApi.register(spec) end

---@class MossFormatterApi
local MossFormatterApi = {}

--- Register a code formatter definition (requires permission: `"formatters"`).
--- Untrusted project plugins cannot register formatters; user `cfg.formatter_overrides` always win.
---@param spec MossFormatterSpec Formatter spec.
---@return boolean ok `true` when registered.
function MossFormatterApi.register(spec) end

---@class MossStubsApi
local MossStubsApi = {}

--- Register an additive PHP/WordPress stub pack (requires permission: `"stubs"`).
---@param pack MossStubPack Stub pack specification.
---@return boolean ok `true` when registered.
function MossStubsApi.register(pack) end

---@class MossUiPanelApi
local MossUiPanelApi = {}

--- Register a declarative sidebar panel rendered natively by Moss (API v2, requires permission: `"ui"`).
---@param id string Panel identifier local to this plugin.
---@param spec MossPanelSpec Panel metadata and optional initial items.
---@return boolean ok `true` when registered.
function MossUiPanelApi.register(id, spec) end

--- Replace the items displayed in a registered sidebar panel (API v2, requires permission: `"ui"`).
---@param id string Panel identifier previously registered with `moss.ui.panel.register`.
---@param items MossPanelItem[] Updated list of panel items.
---@return boolean ok `true` when updated.
function MossUiPanelApi.update(id, items) end

---@class MossUiApi
---@field panel MossUiPanelApi Declarative sidebar panel API (API v2).
local MossUiApi = {}

--- Create, update, or hide a status bar item (requires permission: `"ui"`).
--- Up to 4 items are shown at once, ordered by descending `priority`.
---@param spec MossStatusItemSpec Status bar item spec.
---@return boolean ok `true` when updated.
function MossUiApi.status_item(spec) end

--- Open a fuzzy picker overlay (requires permission: `"ui"`).
--- Returns `true` when queued; `on_select` runs on a fresh top-level turn.
---@param items (string | MossPickItem)[] Array of labels or structured item tables.
---@param optsOrFn MossPickOpts | fun(choice: string | MossPickItem) Options table or selection callback.
---@param fn? fun(choice: string | MossPickItem) Selection callback when `optsOrFn` is a table.
---@return boolean ok `true` when queued.
function MossUiApi.pick(items, optsOrFn, fn) end

--- Open a single-line text input prompt (requires permission: `"ui"`).
--- Returns `true` when queued; `on_submit` fires on Enter.
---@param optsOrFn MossInputOpts | fun(text: string) Options table or submit callback.
---@param fn? fun(text: string) Submit callback when `optsOrFn` is a table.
---@return boolean ok `true` when queued.
function MossUiApi.input(optsOrFn, fn) end

--- Open a confirmation dialog (requires permission: `"ui"`).
--- Returns `true` when queued; `on_result` receives a boolean.
---@param optsOrFn MossConfirmOpts | fun(accepted: boolean) Options table or result callback.
---@param fn? fun(accepted: boolean) Result callback when `optsOrFn` is a table.
---@return boolean ok `true` when queued.
function MossUiApi.confirm(optsOrFn, fn) end

--- Display a declarative multi-line popup (requires permission: `"ui"`).
---@param lines string[] Text lines to render.
---@param opts? MossPopupOpts Optional popup metadata.
---@return boolean ok `true` when queued.
function MossUiApi.popup(lines, opts) end

--- Open or update a virtual read-only buffer tab (API v2, requires permission: `"ui"`).
---@param opts MossVirtualBufferOpts Virtual buffer specification.
---@return boolean ok `true` when queued.
function MossUiApi.open_virtual(opts) end

--- Show or clear quiet status-bar progress text (API v2, requires permission: `"ui"`).
--- Pass empty strings (`"", ""`) to clear the progress indicator.
---@param title string Short operation label.
---@param message? string Optional detail message.
---@return boolean ok `true` when queued.
function MossUiApi.progress(title, message) end

---@class MossLangApi
local MossLangApi = {}

--- Register a custom language with a declarative pure-Blood lexer (API v2, requires permission: `"syntax"`).
--- Runs with **zero Lua per frame** once registered.
---@param spec MossLangSpec Declarative language grammar specification.
---@return boolean ok `true` when registered.
function MossLangApi.register(spec) end

---@class MossSyntaxApi
local MossSyntaxApi = {}

--- Set semantic syntax overlay spans for a buffer path (API v2, requires permission: `"syntax"`).
--- Spans are clamped to valid UTF-8 byte ranges and merged non-overlapping over base tokens.
---@param path string Target buffer path (empty string targets active buffer).
---@param items MossSyntaxOverlayItem[] Overlay token spans (pass `{}` to clear).
---@return boolean ok `true` when queued.
function MossSyntaxApi.overlay(path, items) end

---@class MossDecorationsApi
local MossDecorationsApi = {}

--- Set editor decorations of `kind` for a buffer path (API v2, requires permission: `"decorations"`).
---@param kind MossDecorationKind `"virtual_text"`, `"gutter"`, or `"highlight"`.
---@param path string Target buffer path.
---@param items MossDecorationItem[] List of decorations matching `kind`.
---@return boolean ok `true` when queued.
function MossDecorationsApi.set(kind, path, items) end

--- Clear all decorations set by this plugin for `path` (API v2, requires permission: `"decorations"`).
---@param path string Target buffer path (empty string clears all buffers for this plugin).
---@return boolean ok `true` when queued.
function MossDecorationsApi.clear(path) end

---@class MossDiagnosticsApi
local MossDiagnosticsApi = {}

--- Publish plugin diagnostics for a buffer path (API v2, requires permission: `"diagnostics"`).
---@param path string Target buffer path.
---@param items MossDiagnosticItem[] Diagnostic entries (0-based line/column).
---@return boolean ok `true` when queued.
function MossDiagnosticsApi.set(path, items) end

--- Clear all diagnostics published by this plugin for `path` (API v2, requires permission: `"diagnostics"`).
---@param path string Target buffer path (empty string clears all buffers for this plugin).
---@return boolean ok `true` when queued.
function MossDiagnosticsApi.clear(path) end

---@class MossCompleteApi
local MossCompleteApi = {}

--- Register a completion provider for `lang` (API v2, requires permission: `"intellisense"`).
---@param lang string Language key (e.g. `"php"`, `"nix"`, or `"*"`).
---@param fn fun(ctx: MossCompletionContext): MossCompletionItem[] Provider returning completion items.
---@return boolean ok `true` when registered.
function MossCompleteApi.register(lang, fn) end

---@class MossHoverApi
local MossHoverApi = {}

--- Register a hover documentation provider for `lang` (API v2, requires permission: `"intellisense"`).
---@param lang string Language key (e.g. `"php"`, `"nix"`, or `"*"`).
---@param fn fun(ctx: MossHoverContext): MossHoverResult | string | nil Provider returning hover content or `nil`.
---@return boolean ok `true` when registered.
function MossHoverApi.register(lang, fn) end

---@class MossCodeActionApi
local MossCodeActionApi = {}

--- Register a Quick Fix / Code Action provider for `lang` (API v2, requires permission: `"intellisense"`).
--- Actions appear in the `⌘.` / `<leader>ca` popover alongside LSP and `Fix with Agent` actions.
---@param lang string Language key (e.g. `"markdown"`, `"blood"`, or `"*"`).
---@param fn fun(ctx: MossCodeActionContext): MossCodeActionItem[] Provider returning available code actions.
---@return boolean ok `true` when registered.
function MossCodeActionApi.register(lang, fn) end

---@class MossStoreApi
local MossStoreApi = {}

--- Read a persisted JSON value from this plugin's KV store (API v2, requires permission: `"storage"`).
--- Stored at `<config_dir>/plugin-data/<plugin_id>.json` (2 MiB quota per plugin).
---@param key string Storage key.
---@return MossJsonValue value Stored value, or `nil` if absent.
function MossStoreApi.get(key) end

--- Write a JSON-serializable value to this plugin's KV store (API v2, requires permission: `"storage"`).
--- Keys must be 1..256 bytes.
---@param key string Storage key (`1..256` bytes).
---@param value MossJsonValue JSON-serializable value.
---@return boolean ok `true` on success.
function MossStoreApi.set(key, value) end

--- Delete a key from this plugin's KV store (API v2, requires permission: `"storage"`).
---@param key string Storage key.
---@return boolean ok `true` if deleted or absent.
function MossStoreApi.delete(key) end

--- List all keys currently stored by this plugin (API v2, requires permission: `"storage"`).
---@return string[] keys Sorted key names.
function MossStoreApi.keys() end

---@class MossFsApi
local MossFsApi = {}

--- Read a UTF-8 file inside the workspace root (API v2, requires permission: `"fs_read"`).
--- Enforces canonical path confinement, symlink-escape checks, a 1 MiB cap, and a hard secret denylist
--- (`.env`, `.env.*`, `.ssh/**`, `.git/config`, `.git/credentials`, `*.pem`, `*.key`, `id_rsa*`, `id_ed25519*`, `.npmrc`, `.netrc`, `credentials.json`).
---@param rel_path string Relative path inside the active workspace root.
---@return string | nil content File text on success, or raises a catchable error on policy denial.
function MossFsApi.read(rel_path) end

--- Write a UTF-8 file inside the workspace root (API v2, requires permission: `"fs_write"`).
--- Subject to the same canonical confinement, 1 MiB cap, and hard secret denylist as `fs.read`.
---@param rel_path string Relative path inside the active workspace root.
---@param content string UTF-8 file contents to write.
---@return boolean ok `true` on success.
function MossFsApi.write(rel_path, content) end

--- List direct entries of a directory inside the workspace root (API v2, requires permission: `"fs_read"`).
---@param rel_path? string Relative directory path (default `"."` / workspace root).
---@return string[] entries Entry names within the directory.
function MossFsApi.list(rel_path) end

--- Check whether a non-denied path exists inside the workspace root (API v2, requires permission: `"fs_read"`).
---@param rel_path string Relative path inside the active workspace root.
---@return boolean exists `true` if the confined path exists.
function MossFsApi.exists(rel_path) end

---@class MossTaskApi
local MossTaskApi = {}

--- Execute an audited task declared in `plugin.json`'s `tasks` array **asynchronously** (API v2, requires permission: `"tasks"`).
--- Zero shell interpolation; shell wrappers (`sh`, `bash`, `zsh`, etc.) are rejected, output is capped at 256 KiB, and `timeout_ms` defaults to 10,000 ms (clamped at 60,000 ms).
---@param task_id string Task ID declared in `plugin.json`.
---@param on_done? fun(res: MossTaskResult) Async callback invoked on a fresh top-level turn when the task exits.
---@return boolean ok `true` when queued.
function MossTaskApi.run(task_id, on_done) end

---@class MossHttpApi
local MossHttpApi = {}

--- Perform an **HTTPS-only**, host-allowlisted HTTP request **asynchronously** (API v2, requires permission: `"net:<hostname>"`).
--- Blocks `http://`, userinfo (`@`), redirects (`--max-redirs 0`), `localhost`/`*.local`/`*.localhost`, all raw IPv4/IPv6 literals, and responses > 1 MiB.
---@param opts MossHttpRequestOpts Request options (`url`, optional `method`, `headers`, `body`, `timeout_s`).
---@param on_done? fun(res: MossHttpResponse) Async callback invoked on a fresh top-level turn with `{ ok, status, body, error? }`.
---@return boolean ok `true` when queued.
function MossHttpApi.request(opts, on_done) end

---@class MossAgentToolApi
local MossAgentToolApi = {}

--- Register a custom tool callable by Moss's agent runtime (API v2, requires permission: `"agent"`).
---@param spec MossAgentToolSpec Tool schema and metadata.
---@param fn fun(input: MossJsonValue): MossJsonValue? Tool execution handler returning JSON-serializable output.
---@return boolean ok `true` when registered.
function MossAgentToolApi.register(spec, fn) end

---@class MossAgentApi
---@field tool MossAgentToolApi Custom agent tool registration API (API v2).
local MossAgentApi = {}

-- ---------------------------------------------------------------------------
-- Root `moss` global
-- ---------------------------------------------------------------------------

---@class MossGlobal
---@field command MossCommandApi
---@field keymap MossKeymapApi
---@field config MossConfigApi
---@field buffer MossBufferApi
---@field filetype MossFiletypeApi
---@field events MossEventsApi
---@field api MossApiBus
---@field lsp MossLspApi
---@field formatter MossFormatterApi
---@field stubs MossStubsApi
---@field ui MossUiApi
---@field lang MossLangApi
---@field syntax MossSyntaxApi
---@field decorations MossDecorationsApi
---@field diagnostics MossDiagnosticsApi
---@field complete MossCompleteApi
---@field hover MossHoverApi
---@field code_action MossCodeActionApi
---@field store MossStoreApi
---@field fs MossFsApi
---@field task MossTaskApi
---@field http MossHttpApi
---@field agent MossAgentApi
moss = {}

--- Show a toast notification in Moss (always allowed — no permission required).
---@param msg string Message text.
---@param level? MossNotifyLevel Severity level (`"info"` default, `"warn"`, or `"error"`).
---@return boolean ok `true` when queued.
function moss.notify(msg, level) end

--- Append a line to the plugin's 200-line log ring buffer (always allowed — no permission required).
---@param msg string Log message text.
---@return boolean ok `true` when logged.
function moss.log(msg) end

--- Subscribe to a core or custom plugin event (requires permission: `"events"`).
---@param event MossCoreEvent Event name (`"project.open"`, `"buffer.save"`, `"buffer.close"`, `"theme.change"`, or custom event).
---@param fn fun(payload: MossJsonValue) Listener callback.
---@return boolean ok `true` when registered.
function moss.on(event, fn) end
