# todo-lens

Reference **Moss Plugin API v2** plugin (`moss_api_version: "2"`) demonstrating decorations, diagnostics, code actions, declarative sidebar panels, virtual buffers, and persistent storage working together in pure sandboxed Lua 5.1.

## What It Demonstrates
- **`moss.decorations.set`** — renders quiet gutter signs (`!`, `•`, `i`), inline virtual text badges (`[FIXME]`, `[TODO]`, `[NOTE]`), and inline hex color swatch chips for `#RRGGBB` literals.
- **`moss.diagnostics.set`** — surfaces `FIXME` (warning) and `TODO` (info) markers as diagnostics (cleared cleanly on `buffer.close`).
- **`moss.code_action.register`** — adds **`Mark TODO/FIXME as DONE`** quick fixes (`kind = "fix"`) and **`Open TODO Lens Report`** (`kind = "plugin"`) to the `⌘.` / `<leader>ca` popover.
- **`moss.ui.panel.register` / `moss.ui.panel.update`** — populates a declarative **TODO Lens** sidebar panel with marker badges, line numbers, and persisted scan count.
- **`moss.ui.open_virtual`** — opens a read-only Markdown summary report (`TODO Lens Report.md`).
- **`moss.store`** — persists `scan_count`, `total_markers`, `last_path`, and `last_count` across sessions (plus `todo-lens.clear_history` using `moss.store.delete`).

## Editor Types
See [`types/moss.lua`](../../../types/moss.lua) for LuaLS autocomplete and typechecking.

## Try It
```sh
moss plugin pack examples/plugins/todo-lens -o /tmp/todo-lens-1.0.0.tar.gz
moss plugin install /tmp/todo-lens-1.0.0.tar.gz
moss plugin list
```

Inside Moss:
- Press **`<leader>pt`** (or run **`:TodoScan`**) to scan the active buffer.
- Move onto a `TODO` / `FIXME` line and press **`⌘.`** (or **`<leader>ca`**) to run **Mark TODO as DONE**.
- Run **`:TodoReport`** (or click the **`N TODO`** status item) to open the virtual Markdown report.
