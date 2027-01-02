# moss

A comfy, crafted native macOS code editor written in **Blood** (`0.0.30`).

Built for calm focus and fast everyday work:
- **Native macOS arm64 UI** powered by Blood's `pkg/ui` (AppKit + Metal + CoreText, ligatures, crisp hairline layering, zero browser overhead).
- **Embedded `libghostty-vt 1.1.0` terminal drawer** with real PTY sessions, truecolor ANSI, scrollback, bracketed paste, and live theme syncing.
- **Modal Vim + LazyVim + `mini.surround`** (`Space` leader, `gs"` surround in Visual and Normal mode, autopairs, smart indent, commenting, Ex commands).
- **Full Blood 0.0.30 syntax highlighting & autocomplete** with dot-method, enum variant, `@attribute`, `std.*`, and `needs`/`fails` completions plus `blood lsp` integration.
- **6 bundled themes + VS Code JSON/JSONC theme loader** (defaulting to the warm, mossy charcoal **Moss Dark**).

---

## Build & Run

Requires **Blood 0.0.30** and Apple Command Line Tools / Xcode (Apple Clang 17+) on macOS arm64 (`vendor/ghostty-vt/` already ships the prebuilt arm64 `libghostty-vt.a` static library and headers).

```sh
# Check, test, and build the native binary
blood check
blood test
blood build -o moss

# Launch moss
./moss
./moss src/main.blood
./moss src/vim.blood:42:7      # open directly at 1-based line:col

# Headless modes
./moss --check                 # verify config, theme, lexer, and libghostty-vt
./moss --lsp                   # (or `./moss lsp`) built-in Blood autocomplete LSP over stdio
./moss --help                  # list all CLI flags
./moss --version
```

Other CLI flags: `--theme <name|path>`, `--font <family>`, `--font-size <px>`, `--lsp` / `--no-lsp`, `--cwd <dir>`, `--new-window`, and `-w` / `--wait` (for `EDITOR="moss --wait"`).

---

## Keybindings

Leader key is **`Space`** (local leader `\`). Most defaults follow **LazyVim**.

### Surround (`mini.surround` / `gs` prefix)
| Mode | Keys | Action |
|---|---|---|
| Visual | `gs"` *(or `'`, `` ` ``, `(`, `)`, `[`, `]`, `{`, `}`, `<`, `>`)* | Wrap selection with delimiter pair |
| Visual | `gsa{ch}` | Wrap selection with any character/pair |
| Normal | `gs"` *(or any delimiter char)* | Direct shortcut: surround inner word (`iw`) |
| Normal | `gsa{motion/textobj}{ch}` | Add surrounding (e.g. `gsaiw"`, `gsa$)`) |
| Normal | `gsd{ch}` | Delete nearest surrounding pair |
| Normal | `gsr{old}{new}` | Replace nearest surrounding pair |
| Normal | `gsf{ch}` / `gsF{ch}` | Find next / previous surrounding pair |
| Normal | `gsh{ch}` | Highlight nearest surrounding pair |
| Normal | `gsn` | Update search line range (`n_lines`) |

### Navigation, Editing & LSP
| Keys | Action |
|---|---|
| `gd` / `K` / `gr` | Go to definition / Hover popup / References |
| `<leader><space>` / `<leader>ff` | Fuzzy file finder |
| `<leader>/` | Live project grep (smart-case) |
| `<leader>,` / `<leader>fb` | Open buffers picker |
| `<leader>e` / `<leader>fe` | Toggle file explorer sidebar |
| `<leader>ss` / `<leader>sS` | Document / workspace symbols |
| `<leader>uC` | Theme picker (bundled + custom VS Code themes) |
| `<leader>sC` | Command palette |
| `<C-/>` / `<C-_>` / `<leader>ft` | Toggle / focus embedded Ghostty terminal drawer |
| `<C-h/j/k/l>` | Move focus between splits and terminal pane |
| `<leader>-` / `<leader>\|` | Split below / split right |
| `<S-h>` / `<S-l>` (`[b` / `]b`) | Previous / next buffer tab |
| `]d` / `[d` (`<leader>cd`) | Next / previous diagnostic (line float) |
| `<C-s>` | Save buffer |
| `gcc` / `gc{motion}` / `gco` / `gcO` | Toggle comment (`// ` in `.blood` files) |
| `<A-j>` / `<A-k>` | Move line(s) down / up |
| `<C-n>` / `<C-p>` / `<C-Space>` | Trigger / navigate autocomplete (`<Tab>`/`<CR>` accept) |

### Ex Commands
`:w`, `:wa`, `:q`, `:q!`, `:wq`, `:qa`, `:e <path>`, `:b`, `:bn`, `:bp`, `:bd`, `:vs`, `:sp`, `:term`, `:theme <name|path>`, `:font <family>`, `:font-size <px>`, `:config`, `:lsp`, `:check`, `:test`, `:relnum`, `:wrap`, `:noh`, `:<N>`.

---

## Configuration & Themes

- **Global config:** `~/.config/moss/config.json` (respects `$XDG_CONFIG_HOME/moss/config.json`)
- **Project override:** `.moss/config.json` inside a workspace root (partial JSON merge; missing keys keep global/default values)
- **Custom VS Code themes:** drop any `.json` or `.jsonc` theme into `~/.config/moss/themes/` (comments and trailing commas supported), then select it with `<leader>uC`, `:theme <name>`, or `--theme /path/to/theme.jsonc`.

Key defaults: `theme: "moss-dark"`, `font_family: "JetBrains Mono"`, `font_size: 15`, `line_height: 1.4`, `ligatures: true`, `tab_width: 2`, `blood_tab_width: 4`, `relative_numbers: true`, `scrolloff: 4`, `lsp_enabled: true`, `terminal_shell: "/bin/zsh"`, `terminal_scrollback: 10000`.

### Bundled Themes
- **`moss-dark`** *(default)* — warm mossy charcoal (`#1c221e`), sage accent (`#8fbc8f`), cream ink (`#e6e3d6`), terracotta keywords (`#e0917a`), soft honey types (`#e2c285`)
- **`tokyonight-moon`** — matches LazyVim's default moon palette
- **`blood-dark`** — inspired by `blood-lang.org` (`#0a0a0a` ground, `#dc1f3a` crimson keywords, `#d1bc8c` bone literals)
- **`catppuccin-mocha`** — soft pastel dark palette
- **`one-dark`** / **`one-light`** — classic dark and light themes matching Zed defaults

---

## Blood LSP & Autocomplete

`blood lsp` (Blood `0.0.26`) currently implements full-document sync (`change: 1`, UTF-16 positions), `publishDiagnostics`, `hover`, `definition`, `documentSymbol`, `workspace/symbol`, and `foldingRange`, and does **not** yet implement `textDocument/completion`, `references`, `formatting`, `rename`, `signatureHelp`, `semanticTokens`, `inlayHint`, or `codeAction`.

To give you a great Blood editing experience today:
- Inside projects with `package.blood` or `workspace.blood`, moss connects to **`blood lsp`** for real compiler diagnostics, hover signatures, and go-to-definition.
- **moss's built-in Blood autocomplete engine** (also exposed standalone via `moss --lsp`) fills in context-aware completions (dot methods on locals/params/std types, `.Some`/`.None`/enum variants, `@attributes`, `std.*` module paths, `needs`/`fails` effects, keywords, and workspace symbols) plus fallback `gd`/`K`/diagnostics for standalone `.blood` files without a manifest.
- Syntax highlighting uses moss's own Blood 0.0.30 lexer (covering interpolated strings, raw strings, block strings, doc comments, `/* */` error flagging, `region`/`recur` warnings, attributes, typed holes, and 15 fallback languages).

---

## Design & Layout

The visual system, icons, and tokens live in [`design/`](design/):
- `design/tokens.elyx` & `design/tokens-tokyo.elyx` — semantic color, radius, and typography tokens (`Moss Dark` and `Tokyo Night Moon`)
- `design/components.elyx` — reusable chrome badges, key chips, and completion kind pills
- `design/moss.elyx` — main workspace and fuzzy/theme palette layouts
- `design/icons/` — monochrome SVG icon set
- `docs/design-spec.md` — Blood lexer, theme, Vim/surround, config, and CLI specification

Inspect or validate the design files with the `elyx` CLI (`elyx diagnostics` inside `design/`).

---

## Architecture Overview

- `src/contracts.blood` — shared pure-Blood data types (`Pos`, `Range`, `Theme`, `Config`, `Diagnostic`, `CompletionItem`, `EditorMode`, `TerminalCell`)
- `src/syntax.blood` & `src/theme.blood` — Blood 0.0.30 + fallback lexers, 6 bundled themes, VS Code JSON/JSONC loader
- `src/buffer.blood` & `src/vim.blood` — UTF-8 line buffer, grouped undo/redo, Vim modal engine, LazyVim leader bindings, `mini.surround`
- `src/lsp_complete.blood`, `src/lsp_client.blood`, `src/lsp_server.blood` — autocomplete engine, JSON-RPC framing & UTF-16 conversion, `blood lsp` client, standalone `moss --lsp` server
- `src/terminal.blood` & `native/ghostty_bridge.{h,c}` — `libghostty-vt 1.1.0` FFI bindings, PTY management, xterm/Ghostty key encoding
- `src/config.blood`, `src/project.blood`, `src/cli.blood`, `src/ipc.blood` — config merging, workspace tree, fuzzy finder/grep, CLI parsing, single-instance IPC
- `src/render.blood`, `src/app.blood`, `src/main.blood` — Metal/CoreText draw-list renderer, full editor event loop, entry point

---

## License

The icons in the `design/icons/` folder are from Lunicons (https://lunicons.app) and are not covered by this project's license. You may use them as part of this project and its forks. To use them anywhere else, get a license at https://lunicons.app/license.
