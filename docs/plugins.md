# Moss Plugin Architecture & Specification (`moss_api_version: "1"`)

This document specifies the architecture, sandbox invariants, manifest format, distribution workflow, Lua 5.1 API, and precedence rules for **Moss** plugins.

Moss plugins are written in **pure sandboxed Lua 5.1** and executed in-process by Blood's `pkg/lua` engine — with zero C/native FFI, zero `unsafe`, zero subprocess authority inside Lua, and zero new capability `Grant`s in `package.blood`.

---

## 1. Design Goals & Non-Goals

### Goals
- **Safe by construction:** every plugin executes inside an isolated, capability-free Lua 5.1 VM with hard step, memory, table, and recursion budgets.
- **Zero new runtime risk:** adding `pkg/lua` requires `caps: []`, no `allow_ffi`, no `unsafe`, and no new `Grant` entries in `package.blood`.
- **Tarball-first distribution:** plugins ship as self-contained `.tar.gz` archives verified by SHA-256. No `git` CLI is required and no central `index.json` catalog is required yet.
- **Explicit workspace trust:** project-local plugins under `<project>/.moss/plugins/` are untrusted by default and cannot execute Lua or register external LSP/formatter commands until approved by exact content hash.
- **Calm, native UI:** plugins contribute through declarative UI primitives (`pick`, `input`, `confirm`, `status_item`, `popup`) rendered by Moss's native Night Canopy UI with hairline geometry and zero box soup.
- **User always wins:** `cfg.*_overrides` in user configuration always supersede plugin registrations.

### Non-Goals
- No raw `DrawList`, Metal shaders, AppKit/`NSWindow` handles, or HTML/CSS webviews.
- No direct filesystem (`io`), environment/clock/process (`os`), shell execution, or network sockets from Lua.
- No in-process dynamic libraries, WASM hosts, or native extensions.
- No central plugin registry/index service (`index.json`) in API v1.

---

## 2. Blood `v0.0.26` `pkg/lua` Constraints

Moss targets **Blood `v0.0.26`** `pkg/lua` (commit `5e39bf1df33b6f948a10ad29dc8060682bf0233d`). All runtime design choices below follow directly from its contract:

| Property | Contract |
|---|---|
| Implementation | Pure-Blood sandboxed Lua 5.1 interpreter |
| Capabilities | `caps: []` — zero FFI, zero `unsafe`, zero new `Grant`s in `package.blood` |
| Resource limits | Built-in `Limits { max_steps, max_depth, max_tables, max_mem_bytes }` |
| Hash-flood protection | SipHash-1-3 keyed tables seeded via `std.crypto.SipKey.random()` per VM |
| Native re-entry cap | 64 native re-entry frames |
| Limit errors | Uncatchable `ErrorKind.Limit` (Lua `pcall` / `xpcall` **cannot** swallow it) |
| Function values | `lua.Value.Function` is an opaque unit variant (host cannot hold a Lua closure reference directly) |
| Entrypoint invocation | `Vm.call_with_host(name, args)` calls **only named global Lua functions** |
| Host re-entrancy | `Host.call` **cannot** re-enter `Vm` while a Lua call is active |

### Intentionally Omitted Lua Features
The following standard Lua 5.1 globals, libraries, and metamethods are intentionally **not** present in `pkg/lua`:

- **I/O & OS:** `io`, `os`
- **Introspection & loading:** `debug`, `package`, `require` (provided instead by Moss's preloaded sandboxed shim), `dofile`, `loadfile`, `load`, `loadstring`
- **Concurrency & env mutation:** `coroutine` (coroutines), `setfenv`, `getfenv`
- **Unsafe/lifecycle:** `userdata`, weak tables (`__mode`), finalizers (`__gc`)

Plugin authors should write standard pure Lua 5.1 and avoid Lua 5.2+ features (`goto`, `//` integer division, bitwise operators, `table.pack`/`table.unpack`).

---

## 3. Runtime Architecture

### 3.1 Per-Plugin Isolated `lua.Vm`
Every enabled, trusted plugin runs inside its own dedicated `lua.Vm` instance:

1. **Unique SipHash key:** initialized with `std.crypto.SipKey.random()` so plugins cannot collide or probe table layouts.
2. **Strict resource budgets:** configured with `Limits { max_steps, max_depth, max_tables, max_mem_bytes }` (with tighter per-hook budgets for high-frequency events like `buffer.change`).
3. **Inter-call collection:** the host calls `Vm.collect()` between top-level calls to bound retained memory and prevent runaway growth.
4. **Fault isolation & auto-disable:**
   - Any uncatchable `ErrorKind.Limit` (step, depth, table, or memory budget exceeded) immediately aborts the call, logs a diagnostic, notifies the user, and **auto-disables** the plugin for the session.
   - Repeated ordinary Lua runtime errors beyond the fault threshold (e.g., 5 consecutive faults or 3 startup faults) also auto-disable the plugin and surface a clear status message with the plugin id and error summary.
   - One failing plugin never crashes Moss or interferes with another plugin's VM.

```mermaid
flowchart LR
    subgraph Host["Moss Host (Blood, pure safe)"]
        Mgr["Plugin Manager & Trust Gate"]
        Reg["Registries (commands, keymaps, lsp, formatters, stubs, ui)"]
        Disp["Event / Callback Queue"]
    end

    subgraph Vm["Isolated lua.Vm (per plugin)"]
        Limits["Limits + SipKey.random()"]
        Prelude["Bootstrap Prelude (__moss_callbacks, __moss_dispatch)"]
        Require["Preloaded require() (__moss_modules)"]
        User["Plugin Lua (init.lua + lua/*.lua)"]
    end

    Mgr -->|"load & validate plugin.json + SHA-256"| Vm
    User -->|"moss.* calls"| Prelude
    Prelude -->|"Host.call (no re-entry)"| Reg
    Reg -->|"enqueue callback / event"| Disp
    Disp -->|"top-level Vm.call_with_host('__moss_dispatch', ...)"| Prelude
    Prelude -->|"invoke stored closure"| User
```

### 3.2 Bootstrap Prelude & Callback Trampoline
Because `lua.Value.Function` is an opaque unit variant, `Vm.call_with_host(name, args)` can only call named global Lua functions, and `Host.call` cannot re-enter `Vm`, Moss installs a tiny **Lua bootstrap prelude** before loading the plugin's entry module:

- `__moss_callbacks`: table mapping integer callback IDs (`cb_id`) to Lua functions registered by the plugin.
- `__moss_register_cb(fn)`: stores `fn` in `__moss_callbacks` under a monotonically increasing integer ID and returns `cb_id`.
- `__moss_dispatch(cb_id, ...)`: named global trampoline invoked later by the host via `Vm.call_with_host("__moss_dispatch", args)`. Looks up `__moss_callbacks[cb_id]` and invokes it inside a clean top-level turn. If `cb_id` is absent, returns `nil` safely without faulting.

When a plugin writes:

```lua
moss.command.register("hello.greet", { title = "Greet" }, function(args)
    moss.notify("Hello from Lua", "info")
end)
```

the prelude converts the function argument into `cb_id = __moss_register_cb(fn)` and calls the host with `(id, opts, cb_id)`. The host never stores a Lua function value and never re-enters `Vm` inside `Host.call`. Instead, when the command, keymap, event, or UI picker resolves, the host invokes `Vm.call_with_host("__moss_dispatch", [cb_id, payload])` as a fresh top-level call, followed by `Vm.collect()`.

UI callbacks (`on_select`, `on_submit`, `on_result`) are one-shot and may be released by the prelude via `__moss_unregister_cb(cb_id)` after invocation.

### 3.3 Preloaded Sandboxed `require(modname)`
Because `pkg/lua` omits `package`, `require`, `dofile`, `loadfile`, `load`, and `loadstring`, the host **preloads** all `.lua` files belonging to the plugin before executing `entry`:

1. **Module table:** sources are registered into `__moss_modules["<modname>"]` as chunk loader closures (or compiled functions installed during VM bootstrap — never dynamic string loading at runtime from untrusted input).
2. **Realpath confinement:** while scanning the plugin directory on the host, every file is canonicalized with realpath and verified to remain strictly inside the plugin's canonical root directory. Files escaping via symlinks or `..` segments are rejected.
3. **Name mapping:** dotted module names (`"a.b"`) map cleanly inside the plugin root in this order:
   - `lua/a/b.lua`
   - `lua/a/b/init.lua`
   - `a/b.lua`
   - `a/b/init.lua`
   Module names containing `..`, leading/trailing `/`, null bytes, or path separators outside `[A-Za-z0-9_.-]` are rejected immediately.
4. **Memoization:** once loaded, the return value of a module (defaulting to `true` if the module returns `nil`) is cached in `__moss_loaded[modname]`. Subsequent `require(modname)` calls return the cached value without re-running the module.
5. **Cycle detection:** a `__moss_loading[modname]` sentinel set detects circular `require` chains (e.g. `a -> b -> a`) and raises a deterministic error naming the cycle path instead of overflowing the stack.

---

## 4. Manifest Schema (`plugin.json`)

Every plugin directory must contain a `plugin.json` manifest at its root. Moss reads `plugin.json` **without executing any Lua code**, enabling instant listing, permission auditing, lazy activation, and trust prompts.

### 4.1 Fields

| Field | Type | Required | Default | Description |
|---|---|---|---|---|
| `id` | `string` | yes | — | Globally unique lowercase identifier (`[a-z0-9][a-z0-9._-]*`), e.g. `"hello-moss"` or `"acme.wp-stubs"`. |
| `name` | `string` | yes | — | Human-readable display name. |
| `version` | `string` | yes | — | Semantic version string (e.g. `"1.0.0"`). |
| `description` | `string` | no | `""` | Short one-line summary shown in `moss plugin list` and UI pickers. |
| `author` | `string` | no | `""` | Author or organization name. |
| `license` | `string` | no | `""` | SPDX license identifier (e.g. `"MIT"`, `"Apache-2.0"`). |
| `homepage` | `string` | no | `""` | Optional HTTPS URL to documentation or source repository. |
| `moss_api_version` | `string` | yes | — | Target Moss plugin API version. Must be `"1"`. |
| `entry` | `string` | no | `"init.lua"` | Entry Lua file relative to the plugin root (realpath-confined). |
| `dependencies` | `string[]` | no | `[]` | Other plugin IDs that must be installed/enabled first (cycles rejected). |
| `activation` | `string[]` | no | `["startup"]` | Lazy activation triggers (see [4.2 Activation Events](#42-activation-events)). |
| `contributes` | `object` | no | `{}` | Declarative metadata readable without executing Lua (see [4.3 Declarative Contributions](#43-declarative-contributions)). |
| `permissions` | `string[]` | no | `[]` | Least-privilege capability list (see [4.4 Permissions](#44-permissions)). |

### 4.2 Activation Events
| Event | Trigger |
|---|---|
| `"startup"` | Load immediately when Moss starts (or when the plugin is enabled/reloaded). |
| `"on_lang:<lang>"` | Load when a buffer with language `<lang>` (e.g. `"on_lang:php"`, `"on_lang:blood"`) is opened or detected. |
| `"on_command:<id>"` | Load lazily the first time command `<id>` is invoked. |
| `"on_project_marker:<file>"` | Load when the workspace root contains `<file>` (e.g. `"on_project_marker:wp-config.php"`, `"on_project_marker:composer.json"`). |

### 4.3 Declarative Contributions (`contributes`)
`contributes` exposes static metadata to Moss's command palette, keymap viewer, status UI, and trust prompt **before any Lua VM is created**:

```json
"contributes": {
  "commands": [
    { "id": "hello.greet", "title": "Hello: Greet" }
  ],
  "keymaps": [
    { "mode": "normal", "lhs": "<leader>ph", "command": "hello.greet", "desc": "Greet from hello-moss" }
  ],
  "languages": ["php"],
  "stubs": ["wordpress", "woocommerce"],
  "lsp": [],
  "formatters": []
}
```

Any Lua registration whose permission is missing or whose command/keymap conflicts with user overrides is rejected at registration time.

### 4.4 Permissions
Permissions are enforced by the host on every `moss.*` call. Request only what the plugin uses:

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
| `"api_expose"` | `moss.api.expose` (`moss.api.call` is allowed from any plugin to invoke already-exposed endpoints) |
| `"ui"` | `moss.ui.pick`, `moss.ui.input`, `moss.ui.confirm`, `moss.ui.status_item`, `moss.ui.popup` |

`moss.notify` and `moss.log` are always allowed (rate-limited by the host to prevent spam).

---

## 5. Directory Layout, Distribution & Trust

Moss uses a **tarball-first** distribution model:
- **No central `index.json` catalog yet.** Plugins are installed from local directories, local `.tar.gz` archives, or direct HTTPS `.tar.gz` URLs with SHA-256 verification.
- **No `git` CLI required.** Installing, updating, packing, and verifying plugins never shells out to `git`.

### 5.1 Directory & State Layout

| Path | Purpose |
|---|---|
| `~/.config/moss/plugins/<id>/` | Global installed plugins (XDG-aware: `$XDG_CONFIG_HOME/moss/plugins/<id>/`). |
| `<project>/.moss/plugins/<id>/` | Project-local plugins. **Untrusted by default.** |
| `<project>/.moss/plugins.json` | Workspace plugin recommendations (tarball URL + `sha256` + `version`). |
| `~/.config/moss/plugins.lock.json` | Pinned install lockfile (resolved source, version, `sha256`, install scope). |
| `~/.config/moss/trusted_plugins.json` | Per-plugin SHA-256 content-hash trust store. |

Example `<project>/.moss/plugins.json`:

```json
{
  "recommendations": [
    {
      "id": "wp-stub-pack",
      "version": "1.0.0",
      "url": "https://example.com/releases/wp-stub-pack-1.0.0.tar.gz",
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    }
  ]
}
```

### 5.2 Workspace Trust Store (`trusted_plugins.json`)
- Project-local plugins in `<project>/.moss/plugins/<id>/` are **never executed** automatically.
- Moss computes a deterministic SHA-256 **content hash** over the plugin's canonical directory tree (sorted relative paths + file bytes + manifest).
- Trust is keyed by `(plugin_id, path, content_sha256)`. **Modifying even a single byte** inside a trusted plugin directory invalidates its hash and moves it back to untrusted until explicitly re-approved.
- Untrusted plugins cannot execute Lua, cannot register keymaps/commands, and **cannot register or spawn external LSP servers or formatters**.
- Global plugins installed via `moss plugin install` are recorded with their verified tarball `sha256` in `~/.config/moss/plugins.lock.json`.
- Users can toggle the plugin system globally via `plugins_enabled` (default `true`) or disable individual plugins via `disabled_plugins` (array of plugin IDs) in `config.json`.

### 5.3 CLI Commands
```sh
moss plugin list                       # list global & project plugins with status, scope, trust, permissions
moss plugin install <path|tarball|url> # install from dir, .tar.gz, or HTTPS URL (supports --sha256 <hex>)
moss plugin pack <dir> [-o out.tar.gz] # build a reproducible .tar.gz and print its SHA-256
moss plugin update [<id>]              # update plugin(s) from configured tarball sources and re-lock
moss plugin remove <id>                # remove an installed plugin and update plugins.lock.json
moss plugin enable <id>                # enable a disabled plugin
moss plugin disable <id>               # disable a plugin without removing its files
moss plugin reload [<id>]              # recreate VM(s) and reload plugin(s) cleanly
moss plugin init <id>                  # scaffold a new plugin directory with plugin.json, init.lua, README.md
```

### 5.4 Tarball Safety Rules
Every `.tar.gz` extraction performed by `moss plugin install` or `update` enforces all of the following rules before anything touches the live plugins directory:

1. **SHA-256 verification:** when a `sha256` is provided (from `--sha256`, `.moss/plugins.json`, or `plugins.lock.json`), the archive digest must match exactly before extraction proceeds.
2. **No absolute paths:** archive entries starting with `/` (or Windows drive prefixes) are rejected.
3. **No path traversal (zip-slip):** archive entries containing `..` components or normalizing outside the extraction root are rejected.
4. **No symlink / hardlink escape:** symlinks and hardlinks whose targets are absolute, contain `..`, or resolve outside the staging root are rejected. Special files (devices, FIFOs, sockets) are rejected.
5. **Size & decompression cap:** enforce strict caps on compressed archive size, total uncompressed bytes, single-file size, and entry count to stop zip/gzip bombs.
6. **Atomic staging swap:** extract into a temporary staging directory on the same filesystem, validate `plugin.json` (`moss_api_version == "1"`, matching `id`, valid `entry`), compute the content hash, and atomically rename into `~/.config/moss/plugins/<id>/` (rolling back cleanly on any failure).

---

## 6. Lua API Reference (`moss.*`)

All functions live under the global `moss` table injected by the bootstrap prelude. Every call validates argument types, checks the plugin's declared `permissions`, and never leaks raw host pointers or file descriptors.

### 6.1 Commands
- **`moss.command.register(id, opts, fn)`** *(perm: `"commands"`)*
  Registers a command. Commands are automatically namespaced as `<plugin_id>.<id>` when `id` does not already start with `<plugin_id>.` (so plugins cannot collide with built-in commands or each other). `opts` is an optional table:
  - `title` (`string`): label shown in the command palette.
  - `desc` (`string`): optional description.
  - `ex` (`string`): optional Ex command alias (e.g. `":WpStubs"`).
  The callback receives `fn(args)` when invoked. Returns `true` on success.
- **`moss.command.run(full_id, args)`** *(perm: `"commands"`)*
  Queues execution of a built-in or plugin command by its full ID (e.g. `"editor.save"` or `"hello-moss.hello.greet"`). `args` is an optional table/value.

### 6.2 Keymaps
- **`moss.keymap.set(mode, lhs, fn_or_cmd, opts)`** *(perm: `"keymaps"`)*
  Binds `lhs` (e.g. `"<leader>ph"`, `"<C-k>"`) in `mode` (`"normal"`, `"insert"`, `"visual"`, `"terminal"`).
  - `fn_or_cmd`: either a Lua callback `function()` or a command ID string (e.g. `"hello.greet"`).
  - `opts`: optional table `{ desc = "...", lang = "php" }`.
  - **Precedence:** user `cfg.keymap_overrides` always wins; if the user already mapped `(mode, lhs)`, the plugin binding is ignored and logged.

### 6.3 Notifications, Logging & Config
- **`moss.notify(msg, level)`** *(always allowed, rate-limited)*
  Shows a calm, non-blocking toast/status notification. `level` is `"info"` (default), `"warn"`, or `"error"`.
- **`moss.log(msg)`** *(always allowed, rate-limited)*
  Appends a diagnostic line attributed to `[plugin:<id>]` to Moss's log.
- **`moss.config.get(key)`** *(perm: `"config_read"`)*
  Reads a read-only allowlisted editor config key (e.g. `"theme"`, `"tab_width"`, `"blood_tab_width"`, `"vim_mode"`, `"php_wordpress_stubs"`, `"php_stubs_path"`, `"format_on_save"`). Returns `nil` for unknown or non-exposed keys.

### 6.4 Buffers
Buffer positions are 0-based `line` and 0-based UTF-8 byte `col`, matching Moss's `moss.Pos` / `moss.Range` model (`range = { start = { line = 0, col = 0 }, ["end"] = { line = 0, col = 5 } }`).

- **`moss.buffer.current()`** *(perm: `"buffer_read"`)*
  Returns a snapshot table `{ id, path, name, lang, line_count, cursor = { line, col }, modified }`, or `nil` if no buffer is open.
- **`moss.buffer.get_text()`** *(perm: `"buffer_read"`)*
  Returns the full UTF-8 text of the active buffer as a string (bounded by the VM memory limit).
- **`moss.buffer.get_line(n)`** *(perm: `"buffer_read"`)*
  Returns the text of 0-based line `n` (without trailing newline), or `nil` if out of bounds.
- **`moss.buffer.replace_range(range, text)`** *(perm: `"buffer_write"`)*
  Replaces `[range.start, range["end"])` in the active buffer with `text`. Recorded as a single undo step.
- **`moss.buffer.insert_at_cursor(text)`** *(perm: `"buffer_write"`)*
  Inserts `text` at the current cursor position in the active buffer.

### 6.5 Filetype Hooks & Events
- **`moss.filetype.hook(lang_or_ext, fn)`** *(perm: `"events"`)*
  Registers `fn(buf)` to run when a buffer matches language ID (e.g. `"php"`, `"blood"`) or extension (e.g. `".php"`, `".blood"`).
- **`moss.on(event, fn)`** *(perm: `"events"`)*
  Subscribes `fn(payload)` to a lifecycle event. Standard events include:
  - `"buffer.open"` — `{ path, lang, buf_id }`
  - `"buffer.save"` — `{ path, lang, buf_id }`
  - `"buffer.change"` — `{ path, lang, buf_id }` *(tighter step budget)*
  - `"buffer.close"` — `{ path, lang, buf_id }`
  - `"project.open"` — `{ root }`
  - `"theme.change"` — `{ theme }`
  - `"plugin.reload"` — `{ id }`
- **`moss.events.emit(event, payload)`** *(perm: `"events"`)*
  Emits a custom plugin event (namespaced to the plugin as `"<plugin_id>:<event>"` or `"plugin.<event>"`) with a JSON-serializable `payload` table/scalar.

### 6.6 Cross-Plugin API
- **`moss.api.expose(method, fn)`** *(perm: `"api_expose"`)*
  Exposes a named RPC-style method on this plugin for other plugins to invoke. Arguments and return values are serialized as JSON-safe data (no shared Lua tables or closures across VMs).
- **`moss.api.call(plugin_id, method, payload)`** *(no permission required)*
  Invokes an already-exposed method on another enabled, trusted plugin via the host queue (non-reentrant, depth/cycle capped — never direct VM-to-VM re-entry). Fails cleanly if the target plugin is missing, disabled, untrusted, or does not expose `method`.

### 6.7 Tooling: LSP, Formatters & Stub Packs
External commands registered via `moss.lsp.register` or `moss.formatter.register` are **only accepted from trusted plugins** and are **always overridden** by user `cfg.*_overrides`.

- **`moss.lsp.register(spec)`** *(perm: `"lsp"`)*
  Registers a language server specification:
  ```lua
  moss.lsp.register({
      lang = "php",
      command = "intelephense",
      args = { "--stdio" },
      root_markers = { "composer.json", "wp-config.php" },
      settings = {},
  })
  ```
- **`moss.formatter.register(spec)`** *(perm: `"formatters"`)*
  Registers an external formatter specification:
  ```lua
  moss.formatter.register({
      lang = "php",
      command = "php-cs-fixer",
      args = { "fix", "--using-cache=no", "$FILE" },
      stdin = false,
  })
  ```
- **`moss.stubs.register(pack)`** *(perm: `"stubs"`)*
  Registers a stub pack descriptor for language servers such as Intelephense, matching Moss's `PluginStubPack` shape (`{ lang, id, path, detect, intelephense_stubs }`). Multiple packs (for example WordPress core, WooCommerce, ACF, and WP-CLI) are **merged additively** and deduplicated when their `detect` markers match the active workspace root, alongside Moss's built-in detection (`wp-config.php`, `wp-content`, `vendor/php-stubs/wordpress-stubs`, `composer.json`) and `cfg.php_wordpress_stubs` / `cfg.php_stubs_path`.
  - `detect` is a flat array of marker strings; `detect_stub_pack` checks each string against **both** file/directory path existence under the project root **and** `composer.json` text (an empty `detect` list always matches).
  ```lua
  moss.stubs.register({
      lang = "php",
      id = "wordpress-core",
      path = "vendor/php-stubs/wordpress-stubs",
      detect = {
          "wp-config.php",
          "wp-load.php",
          "wp-content",
          "vendor/php-stubs/wordpress-stubs",
          "php-stubs/wordpress-stubs",
          "roots/wordpress",
      },
      intelephense_stubs = { "wordpress" },
  })
  ```

### 6.8 Declarative UI Primitives
All UI is rendered natively by Moss in the **Night Canopy** aesthetic (calm hairline surfaces, no box soup). Every function requires permission `"ui"`.

- **`moss.ui.pick(items, opts, on_select)`**
  Opens a fuzzy picker overlay.
  - `items`: array of strings or tables `{ label, detail?, value? }`.
  - `opts`: optional `{ title = "...", placeholder = "..." }`.
  - `on_select`: callback `function(item, index)` invoked when the user confirms a choice (not called on cancel).
- **`moss.ui.input(opts, on_submit)`**
  Opens a single-line prompt.
  - `opts`: `{ title = "...", prompt = "...", default = "" }`.
  - `on_submit`: callback `function(text)` invoked when the user presses Enter.
- **`moss.ui.confirm(opts, on_result)`**
  Opens a yes/no confirmation prompt.
  - `opts`: `{ title = "...", message = "...", confirm_label = "Confirm", cancel_label = "Cancel" }`.
  - `on_result`: callback `function(accepted)` where `accepted` is a boolean.
- **`moss.ui.status_item(spec)`**
  Creates or updates a compact status-bar item owned by this plugin.
  - `spec`: `{ id = "default", text = "...", tooltip = "...", align = "right", command = "hello.greet" }`.
  Passing `text = ""` or `visible = false` hides the item.
- **`moss.ui.popup(lines, opts)`**
  Displays a calm, dismissible read-only floating popup containing `lines` (array of strings).
  - `opts`: optional `{ title = "...", anchor = "cursor" }`.

#### Explicitly NOT Exposed
Plugins **cannot** access:
- Raw `DrawList` / `QuadInst` / `TextRun` frame buffers
- Metal shaders, GPU contexts, or AppKit / `NSWindow` pointers
- HTML / CSS / JavaScript webviews
- `io`, `os`, raw filesystem APIs, shell/subprocess execution, or network sockets

---

## 7. Precedence Rules

When multiple layers configure the same keybinding, LSP server, formatter, linter, or stub pack, Moss resolves conflicts strictly in this order (highest priority first):

```text
cfg.*_overrides  >  trusted project plugin  >  global plugin  >  built-in default
```

| Domain | Highest Priority (`cfg.*_overrides`) | Trusted Project Plugin | Global Plugin | Built-in Default |
|---|---|---|---|---|
| **Keymaps** | `cfg.keymap_overrides` | `.moss/plugins/<id>/` | `~/.config/moss/plugins/<id>/` | Default LazyVim/Moss bindings |
| **LSP servers** | `cfg.disabled_lsps`, `cfg.lsp_command_overrides`, `cfg.php_server`, `cfg.swift_lsp_path` | `.moss/plugins/<id>/` (`moss.lsp.register`) | `~/.config/moss/plugins/<id>/` (`moss.lsp.register`) | Built-in LSP table |
| **Formatters** | `cfg.formatter_overrides` | `.moss/plugins/<id>/` (`moss.formatter.register`) | `~/.config/moss/plugins/<id>/` (`moss.formatter.register`) | Built-in formatter table |
| **Linters** | `cfg.linter_overrides` | `.moss/plugins/<id>/` | `~/.config/moss/plugins/<id>/` | Built-in linter table |
| **PHP / WP Stubs** | `cfg.php_wordpress_stubs`, `cfg.php_stubs_path` | Merged packs from trusted project plugins | Merged packs from global plugins | Built-in WordPress detection + `vendor/php-stubs/wordpress-stubs` |

Untrusted project plugins are excluded from **every** row above until their SHA-256 content hash is approved in `~/.config/moss/trusted_plugins.json`.

---

## 8. Reference Examples

See [`examples/plugins/`](../examples/plugins/) for working starter plugins:

- [`examples/plugins/hello-moss/`](../examples/plugins/hello-moss/) — minimal multi-file plugin demonstrating preloaded `require("helpers")`, `moss.command.register`, `moss.keymap.set`, `moss.filetype.hook`, `moss.on("buffer.save")`, `moss.ui.status_item`, `moss.ui.pick`, and `moss.notify`.
- [`examples/plugins/wp-stub-pack/`](../examples/plugins/wp-stub-pack/) — WordPress stub pack template demonstrating additive multi-pack `moss.stubs.register` with `detect` markers for WordPress, WooCommerce, ACF, and WP-CLI plus a helper inspection command.
