# `bled` Design Specification

Implementation-ready specification derived from local user configuration and Blood 0.0.25 assets:
- `/Users/jerome/.config/nvim` (stock LazyVim v16.0.2, `install_version: 8`, `lazyvim.json` `extras: []`)
- `/Users/jerome/Work/blood-highlight/{syntax/blood.vim,indent/blood.vim,ftplugin/blood.lua,lsp/blood.lua}`
- `/Users/jerome/Work/blood-type/src/{lib/bloodSyntax.ts,index.css}`
- `/Users/jerome/.config/zed/settings.json` (`vim_mode: true`, `ui_font_size: 16`, `buffer_font_size: 15`, `One Dark`/`One Light`)
- `/Users/jerome/Library/Application Support/com.mitchellh.ghostty/config.ghostty` (0 bytes / defaults)
- `/Users/jerome/Library/Fonts/` (`JetBrainsMono`, `JetBrainsMonoNL`, `DankMono`)
- `~/.local/share/nvim/lazy/tokyonight.nvim/lua/tokyonight/colors/moon.lua`
- `~/.local/share/nvim/lazy/catppuccin/lua/catppuccin/palettes/mocha.lua`

> Note on coordinates & units: editor buffer positions use 0-based `line` and 0-based UTF-8 byte `col`. Colors are stored as packed RGBA `u32` (`0xRRGGBBAA`), shown below in both `#RRGGBB` and `#RRGGBBAA`.

---

## 1. Blood 0.0.25 Lexer & Indentation Rules

Case-sensitive; identifier chars are `[A-Za-z0-9_]` (starting with `[A-Za-z_]`). Match rules in priority order so longer/specific tokens win. Emit `{ start, end, kind }` byte offsets per line (multi-line state carries across lines for `"""..."""`, `r#*"..."#*`, and invalid `/*...*/`).

### 1.1 Comments & Invalid Block Comments
| Construct | `TokenKind` | Notes |
|---|---|---|
| `///...` to EOL | `DocComment` | Checked before `//`. |
| `//...` to EOL | `Comment` | Single-line comment only. |
| `/* ... */` | `Error` | Disallowed by Blood compiler; highlight entire span as `Error` (multi-line aware). |

### 1.2 Strings & Characters
| Construct | `TokenKind` | Escape / Interpolation Rules |
|---|---|---|
| `r"..."`, `r#"..."#`, `r##"..."##`, `r###"..."###` | `String` | Verbatim raw string (supports `N >= 0` matching `#`s). No escapes, no interpolation. May span lines. |
| `b"..."` | `String` | Byte string. Backslash escapes allowed; **no** interpolation. |
| `c"..."` | `String` | C string literal (supported in `bloodSyntax.ts`). Backslash escapes allowed; **no** interpolation. |
| `"""..."""` | `String` | Multi-line block string. Escapes + `$ident` / `${expr}` / `$$` interpolation. |
| `"..."` | `String` | Interpolated string. Escapes: `\n`, `\r`, `\t`, `\0`, `\\`, `\'`, `\"`, `\a`, `\b`, `\f`, `\v`, `\xHH`, `\u{H+}`. Stops at unescaped `"` or EOL. |
| `$$` (inside `"..."` / `"""..."""`) | `StringInterp` | Escaped literal `$` — must **not** start interpolation. |
| `$[A-Za-z_][A-Za-z0-9_]*` (inside `"..."` / `"""..."""`) | `StringInterp` | Variable interpolation. |
| `${ ... }` (inside `"..."` / `"""..."""`) | `StringInterp` / nested | Delimiters `${` and `}` as `StringInterp`; inner tokens lexed recursively with brace-depth tracking (`{}` inside nested exprs). |
| `'c'`, `'\n'`, `'\xHH'` | `Char` | ASCII single-quoted literal (Blood has no lifetimes). Escape sequence emits `Char` (or `StringInterp` / escape accent). |

### 1.3 Numbers
Optional `_` digit separators allowed inside digits. All literals emit `Number`:
- Hex: `0[xX][0-9a-fA-F_]+([ui](8|16|32|64))?`
- Binary: `0[bB][01_]+([ui](8|16|32|64))?`
- Octal: `0[oO][0-7_]+([ui](8|16|32|64))?`
- Float (decimal): `[0-9][0-9_]*\.[0-9][0-9_]*([eE][+-]?[0-9_]+)?(f(16|32|64))?` (require digit after `.` so `1..5` and `x.method()` do not lex as float)
- Float (exponent): `[0-9][0-9_]*[eE][+-]?[0-9_]+(f(16|32|64))?`
- Decimal int: `[0-9][0-9_]*([ui](8|16|32|64)|f(16|32|64))?`

### 1.4 Attributes, Holes, Variants, Raw Idents, Functions
| Construct | `TokenKind` | Rule |
|---|---|---|
| `@[A-Za-z_][A-Za-z0-9_.]*` | `Attribute` | `@derive`, `@repr`, `@align`, `@overflow`, `@budget`, `@export`, `@c_fn`, etc. |
| `?\d+` | `Macro` (or `Constant`) | Typed hole (`?0`, `?1`), matched before `?` operator. |
| `r#[A-Za-z_][A-Za-z0-9_]*` | `Variable` | Raw escaped identifier (`r#if`, `r#region`, `r#recur`, `r#test`). Matched **before** keyword lookup so it is not colored as a keyword. |
| `.[A-Z][A-Za-z0-9_]*` | `Variant` | Leading-dot enum variant (`.Some`, `.None`, `.Ok`, `.Err`, `.WouldBlock`) when preceded by start-of-line, whitespace, or any of `( , = ; : ! | & ? < > { [ ]`. |
| `fn <ident>` | `Function` | Declaration name immediately following `fn` keyword. |
| `fn <Type>.<method>` | `Type` + `Punctuation` + `Method` | Inherent/trait method declaration (`Type` before `.`, `method` after `.`). |
| `<ident>(` (not keyword) | `Function` | Call site (`[a-z_][A-Za-z0-9_]*` followed by optional ws + `(`). |
| `.<ident>(` | `Method` | Method call site (after `.`). |
| `dbg(` | `Macro` | Built-in debug helper when followed by optional ws + `(`. |
| `[A-Z][A-Za-z0-9_]*` | `Type` | User-defined UpperCamelCase types (and manifest structs `Package`, `Workspace`, `Dep`). |

### 1.5 Keyword Groups (exact set from `blood.vim` + `bloodSyntax.ts`)
- **`Keyword` (declarations, ownership, misc):**
  `namespace`, `pub`, `priv`, `fn`, `struct`, `enum`, `trait`, `impl`, `service`, `layer`, `bundle`, `type`, `const`, `extern`, `linear`, `shareable`, `default`, `test`, `where`, `let`, `mut`, `move`, `view`, `dyn`, `defer`, `errdefer`, `assert`
- **`KeywordControl`:**
  `if`, `else`, `match`, `is`, `loop`, `while`, `for`, `in`, `break`, `continue`, `return`, `try`, `catch`, `fail`
- **`KeywordEffect` (effects, contracts, structured concurrency):**
  `needs`, `fails`, `provide`, `from`, `requires`, `ensures`, `scope`, `all`, `race`, `race_ok`, `fork`
- **`Bool`:** `true`, `false`
- **`Variable` / self (or `Constant`):** `self`, `Self` (highlight `Self` as `Type` or `Constant`; `self` as `Variable` or `Constant` — in `blood.vim` both link to `Constant`)
- **`Warning` (legacy reserved words on Blood dev; must be escaped as `r#region` / `r#recur`):**
  `region`, `recur`
- **`Type` — primitive types:**
  `u8`, `u16`, `u32`, `u64`, `i8`, `i16`, `i32`, `i64`, `f16`, `f32`, `f64`, `bool`, `str`, `char`, `never`, `buf`, `simd`
- **`Type` — `@prelude` / common std types & traits:**
  `Vec`, `Box`, `Option`, `Result`, `Map`, `Set`, `OrderedMap`, `SecureMap`, `Ordering`, `NotFound`, `Malformed`, `Overflow`, `Eq`, `Ord`, `Hash`, `Show`, `Copy`, `Clone`, `Discard`, `Default`, `Storable`, `Portable`, `Shareable`, `Shared`, `Mutex`, `Atomic`, `Channel`, `Sink`, `Task`, `CancelToken`, `CancelSource`, `WaitFlag`, `CachePadded`, `Cell`, `Arena`, `Host`, `Unsafe`, `Log`, `NoError`, `Bytes`, `OsPath`, `Tape`, `Secret`, `Fd`, `DirFd`, `BorrowedFd`, `ReadMap`, `IoError`, `IoKind`, `Errno`, `Bencher`
  - Optional refinement: `Eq`, `Ord`, `Hash`, `Show`, `Copy`, `Clone`, `Discard`, `Default`, `Storable`, `Portable`, `Shareable` may be classified as `Trait`.

### 1.6 Operators & Punctuation
- **`Operator`** (longest-first):
  `..=`, `<<=`, `>>=`, `??`, `..`, `->`, `=>`, `+=`, `-=`, `*=`, `/=`, `%=`, `|=`, `&=`, `^=`, `==`, `!=`, `<=`, `>=`, `&&`, `||`, `<<`, `>>`, `?`, `!`, `~`, `+`, `-`, `*`, `/`, `%`, `&`, `|`, `^`, `<`, `>`, `=`
- **`Punctuation`:** `{`, `}`, `[`, `]`, `(`, `)`, `,`, `.`, `;`, `:`

### 1.7 Indentation & Filetype Rules (`indent/blood.vim` + `ftplugin/blood.lua`)
- **`.blood` files:** `tab_width = 4`, `expand_tab = true`, `comment_prefix = "// "` (never emit `/* */`).
- **All other files (default LazyVim):** `tab_width = 2`, `expand_tab = true`.
- **Auto-indent algorithm (on newline / electric closing delimiter):**
  1. Take previous non-blank line `prev`, strip `//...` comment outside `"..."` strings (handling `\"` and `\\`), trim trailing whitespace.
  2. Strip leading whitespace and any leading closing delimiters `^[}\])]+` from `prev` (those were already dedented on their own line).
  3. Compute `open_delta = count('{','(','[') - count('}',')',']')` outside strings in the remainder of `prev`.
  4. Start `indent = indent(prev) + max(0, open_delta) * tab_width`.
  5. If the current line begins with `^[}\])]+` (after whitespace), subtract `count_leading_closes * tab_width` (clamped at `0`).
  6. Electric dedent: typing `}`, `)`, or `]` as the first non-whitespace char on a line immediately recomputes that line's indent.

---

## 2. Bundled Theme Palettes

All 5 themes define full UI surface colors + every `TokenKind`.

### 2.1 `tokyonight-moon` (DEFAULT — matches LazyVim default)
Source: `tokyonight.nvim/lua/tokyonight/colors/moon.lua`.

| Slot | Hex | RGBA (`u32`) |
|---|---|---|
| `bg` (editor) | `#222436` | `0x222436ff` |
| `bg_sidebar` / `bg_panel` (`bg_dark`) | `#1e2030` | `0x1e2030ff` |
| `bg_status` / `bg_title` (`bg_dark1`) | `#191b29` | `0x191b29ff` |
| `bg_popup` / `bg_float` (`bg_dark`) | `#1e2030` | `0x1e2030ff` |
| `bg_cursor_line` (`bg_highlight`) | `#2f334d` | `0x2f334dff` |
| `bg_selection` (`blue7`) | `#394b70` | `0x394b70ff` |
| `border` (`fg_gutter`) | `#3b4261` | `0x3b4261ff` |
| `fg` (primary text) | `#c8d3f5` | `0xc8d3f5ff` |
| `fg_muted` (`fg_dark`) | `#828bb8` | `0x828bb8ff` |
| `fg_gutter` (`dark5`) | `#737aa2` | `0x737aa2ff` |
| `accent` (`blue`) | `#82aaff` | `0x82aaffff` |
| `search_match` (`blue0`) | `#3e68d7` | `0x3e68d7ff` |
| `diag_error` (`red`) | `#ff757f` | `0xff757fff` |
| `diag_warn` (`yellow`) | `#ffc777` | `0xffc777ff` |
| `diag_info` (`blue1`) | `#65bcff` | `0x65bcffff` |
| `diag_hint` (`teal`) | `#4fd6be` | `0x4fd6beff` |
| `git_add` / `git_change` / `git_delete` | `#b8db87` / `#7ca1f2` / `#e26a75` | `0xb8db87ff` / `0x7ca1f2ff` / `0xe26a75ff` |
| **Syntax:** `Keyword` / `KeywordEffect` | `#c099ff` (magenta) | `0xc099ffff` |
| `KeywordControl` | `#fca7ea` (purple) | `0xfca7eaff` |
| `Type` / `Trait` | `#65bcff` (blue1) | `0x65bcffff` |
| `Function` / `Method` | `#82aaff` (blue) | `0x82aaffff` |
| `Variable` / `Plain` | `#c8d3f5` (fg) | `0xc8d3f5ff` |
| `Parameter` | `#ffc777` (yellow) | `0xffc777ff` |
| `Field` | `#4fd6be` (teal) | `0x4fd6beff` |
| `Variant` / `Constant` / `Number` / `Bool` | `#ff966c` (orange) | `0xff966cff` |
| `String` / `Char` | `#c3e88d` (green) | `0xc3e88dff` |
| `StringInterp` / `Macro` | `#89ddff` (blue5) | `0x89ddffff` |
| `Comment` / `DocComment` | `#636da6` / `#828bb8` | `0x636da6ff` / `0x828bb8ff` |
| `Attribute` | `#ff757f` (red) | `0xff757fff` |
| `Operator` / `Punctuation` | `#89ddff` / `#828bb8` | `0x89ddffff` / `0x828bb8ff` |
| `Error` / `Warning` | `#ff757f` / `#ffc777` | `0xff757fff` / `0xffc777ff` |

### 2.2 `blood-dark` (matches `blood-lang.org` / `blood-type`)
Source: `/Users/jerome/Work/blood-type/src/lib/bloodSyntax.ts` & `src/index.css`.

| Slot | Hex | RGBA (`u32`) |
|---|---|---|
| `bg` (`--bs-ground`) | `#0a0a0a` | `0x0a0a0aff` |
| `bg_sidebar` / `bg_panel` (`--bs-surface-1`) | `#111110` | `0x111110ff` |
| `bg_status` / `bg_title` (`--bs-surface-2`) | `#161615` | `0x161615ff` |
| `bg_cursor_line` / `bg_popup` (`--bs-surface-3`) | `#1c1c1a` | `0x1c1c1aff` |
| `bg_selection` | `#3a151c` | `0x3a151cff` |
| `border` (`--bs-rule`) / strong | `#262626` / `#444440` | `0x262626ff` / `0x444440ff` |
| `fg` (`--bs-code-ink`) | `#e3e1dd` | `0xe3e1ddff` |
| `fg_bright` (`--bs-head-ink`) | `#f2f2f2` | `0xf2f2f2ff` |
| `fg_muted` (`--bs-ink-2`) | `#a2a2a2` | `0xa2a2a2ff` |
| `fg_gutter` (`--bs-ink-3`) | `#8f8d87` | `0x8f8d87ff` |
| `accent` (`--bs-red`) | `#dc1f3a` | `0xdc1f3aff` |
| `diag_error` / `diag_warn` / `diag_info` / `diag_hint` | `#ff4057` / `#d1bc8c` / `#a8a195` / `#8f8d87` | `0xff4057ff` / `0xd1bc8cff` / `0xa8a195ff` / `0x8f8d87ff` |
| **Syntax:** `Keyword` / `KeywordControl` / `KeywordEffect` | `#dc1f3a` | `0xdc1f3aff` |
| `Attribute` | `#f4475f` | `0xf4475fff` |
| `Type` / `Trait` | `#a8a195` | `0xa8a195ff` |
| `Function` / `Method` | `#ffffff` | `0xffffffff` |
| `String` / `Char` / `Number` / `Bool` / `Constant` / `Variant` | `#d1bc8c` | `0xd1bc8cff` |
| `StringInterp` / `Macro` | `#e8324c` | `0xe8324cff` |
| `Comment` / `DocComment` | `#6f6f6a` / `#8f8d87` | `0x6f6f6aff` / `0x8f8d87ff` |
| `Operator` / `Punctuation` | `#c8c4bc` / `#7c7c77` | `0xc8c4bcff` / `0x7c7c77ff` |
| `Variable` / `Parameter` / `Field` / `Plain` | `#e3e1dd` | `0xe3e1ddff` |
| `Error` / `Warning` | `#ff4057` / `#d1bc8c` | `0xff4057ff` / `0xd1bc8cff` |

### 2.3 `catppuccin-mocha`
Source: `catppuccin/lua/catppuccin/palettes/mocha.lua`.

| Slot | Hex | RGBA (`u32`) |
|---|---|---|
| `bg` (`base`) / `bg_sidebar` (`mantle`) / `bg_status` (`crust`) | `#1e1e2e` / `#181825` / `#11111b` | `0x1e1e2eff` / `0x181825ff` / `0x11111bff` |
| `bg_cursor_line` (`surface0`) / `bg_selection` (`surface1`) / `border` (`surface2`) | `#313244` / `#45475a` / `#585b70` | `0x313244ff` / `0x45475aff` / `0x585b70ff` |
| `fg` (`text`) / `fg_muted` (`subtext0`) / `fg_gutter` (`overlay0`) | `#cdd6f4` / `#a6adc8` / `#6c7086` | `0xcdd6f4ff` / `0xa6adc8ff` / `0x6c7086ff` |
| `accent` (`mauve`) | `#cba6f7` | `0xcba6f7ff` |
| `diag_error` / `diag_warn` / `diag_info` / `diag_hint` | `#f38ba8` / `#f9e2af` / `#89dceb` / `#94e2d5` | `0xf38ba8ff` / `0xf9e2afff` / `0x89dcebff` / `0x94e2d5ff` |
| **Syntax:** `Keyword` / `KeywordControl` / `KeywordEffect` | `#cba6f7` (mauve) | `0xcba6f7ff` |
| `Type` / `Trait` | `#f9e2af` (yellow) | `0xf9e2afff` |
| `Function` / `Method` | `#89b4fa` (blue) | `0x89b4faff` |
| `String` / `Char` | `#a6e3a1` (green) | `0xa6e3a1ff` |
| `StringInterp` / `Macro` | `#f5c2e7` (pink) | `0xf5c2e7ff` |
| `Number` / `Bool` / `Constant` / `Variant` | `#fab387` (peach) | `0xfab387ff` |
| `Parameter` / `Field` | `#eba0ac` / `#b4befe` | `0xeba0acff` / `0xb4befeff` |
| `Attribute` | `#f5e0dc` (rosewater) | `0xf5e0dcff` |
| `Comment` / `DocComment` | `#6c7086` / `#7f849c` | `0x6c7086ff` / `0x7f849cff` |
| `Operator` / `Punctuation` | `#89dceb` / `#9399b2` | `0x89dcebff` / `0x9399b2ff` |
| `Variable` / `Plain` | `#cdd6f4` | `0xcdd6f4ff` |
| `Error` / `Warning` | `#f38ba8` / `#f9e2af` | `0xf38ba8ff` / `0xf9e2afff` |

### 2.4 `one-dark` (matches Zed dark mode)
| Slot | Hex | Slot | Hex |
|---|---|---|---|
| `bg` | `#282c34` | `Keyword`/`Control`/`Effect` | `#c678dd` |
| `bg_sidebar` / `bg_status` | `#21252b` / `#1b1d23` | `Type` / `Trait` | `#e5c07b` |
| `bg_cursor_line` / `bg_selection` | `#2c313c` / `#3e4451` | `Function` / `Method` | `#61afef` |
| `border` | `#3b4048` | `String` / `Char` | `#98c379` |
| `fg` / `fg_muted` / `fg_gutter` | `#abb2bf` / `#7f848e` / `#4b5263` | `StringInterp` / `Macro` | `#56b6c2` |
| `accent` | `#61afef` | `Number`/`Bool`/`Constant`/`Variant` | `#d19a66` |
| `diag_error`/`warn`/`info`/`hint` | `#e06c75`/`#e5c07b`/`#61afef`/`#56b6c2` | `Attribute` / `Operator` / `Comment` | `#e06c75` / `#56b6c2` / `#5c6370` |

### 2.5 `one-light` (matches Zed light mode)
| Slot | Hex | Slot | Hex |
|---|---|---|---|
| `bg` | `#fafafa` | `Keyword`/`Control`/`Effect` | `#a626a4` |
| `bg_sidebar` / `bg_status` | `#f0f0f1` / `#eaeaeb` | `Type` / `Trait` | `#c18401` |
| `bg_cursor_line` / `bg_selection` | `#f0f0f1` / `#e5e5e6` | `Function` / `Method` | `#4078f2` |
| `border` | `#dbdbdc` | `String` / `Char` | `#50a14f` |
| `fg` / `fg_muted` / `fg_gutter` | `#383a42` / `#696c77` / `#9d9d9f` | `StringInterp` / `Macro` | `#0184bc` |
| `accent` | `#4078f2` | `Number`/`Bool`/`Constant`/`Variant` | `#986801` |
| `diag_error`/`warn`/`info`/`hint` | `#e45649`/`#c18401`/`#4078f2`/`#0184bc` | `Attribute` / `Operator` / `Comment` | `#e45649` / `#0184bc` / `#a0a1a7` |

### 2.6 VS Code `theme.json` / `jsonc` Import Rules
Allow loading any external VS Code theme file via `config.theme_path` or `:theme /path/to/theme.json` (strip `//` comments, `/* */` comments, and trailing commas before parsing JSON).
- **UI `colors.*` mapping (fallback to `tokyonight-moon` if absent):**
  - `bg`: `editor.background`
  - `bg_sidebar`: `sideBar.background` → `editor.background`
  - `bg_status`: `statusBar.background` → `panel.background`
  - `bg_popup`: `editorWidget.background` → `editorSuggestWidget.background` → `bg_sidebar`
  - `bg_cursor_line`: `editor.lineHighlightBackground`
  - `bg_selection`: `editor.selectionBackground`
  - `border`: `panel.border` → `sideBar.border` → `editorWidget.border`
  - `fg`: `editor.foreground`
  - `fg_muted`: `descriptionForeground` → `tab.inactiveForeground`
  - `fg_gutter`: `editorLineNumber.foreground`
  - `accent`: `focusBorder` → `button.background` → `activityBar.activeBorder`
  - `diag_error` / `warn` / `info`: `editorError.foreground` / `editorWarning.foreground` / `editorInfo.foreground`
  - Terminal ANSI 16: `terminal.ansiBlack`..`terminal.ansiBrightWhite` (+ `terminal.foreground`/`background`/`cursor.foreground`).
- **`tokenColors` scope → `TokenKind` priority** (most specific matching prefix wins):
  - `comment.block.documentation` → `DocComment`; `comment` → `Comment`
  - `keyword.control` → `KeywordControl`; `keyword.operator` → `Operator`; `keyword` / `storage.type` / `storage.modifier` → `Keyword`
  - `entity.name.type` / `support.type` → `Type`; `entity.name.class` / `support.class` → `Trait`
  - `entity.name.function` / `support.function` → `Function`; `meta.function-call` → `Function`
  - `string.interpolated` / `punctuation.definition.template-expression` → `StringInterp`; `string` → `String`
  - `constant.numeric` → `Number`; `constant.language.boolean` → `Bool`; `constant` → `Constant`
  - `variable.parameter` → `Parameter`; `variable.other.property` / `variable.other.member` → `Field`; `variable` → `Variable`
  - `meta.attribute` / `entity.name.tag` / `meta.annotation` → `Attribute`
  - `punctuation` → `Punctuation`; `invalid` → `Error`

---

## 3. Vim + LazyVim + `mini.surround` Keymap Spec

Leader key: **`Space`** (`" "`). Local leader: **`\`**. `timeoutlen = 300ms`. `clipboard = "unnamedplus"` (yank/delete mirror to system clipboard). `j`/`k` move by visual line when count is 0.

### 3.1 Surround (`gs` prefix — exact `g + s + "` support)
LazyVim reserves `gs` as the `surround` group (keeping `s`/`S` free). Valid delimiter pairs:
- `"` → `"` / `"`, `'` → `'` / `'`, `` ` `` → `` ` `` / `` ` ``
- `(` / `)` → `(` / `)` (opening adds single inner space in `mini.surround`, closing does not — keep tight `(...)` by default or match `mini.surround` rule; **use tight `(...)`, `[...]`, `{...}`, `<...>` for `"`/`'`/`` ` `` and closing chars, optional space only if user types opening char or keep tight uniformly for predictability** — recommend tight for both `"`/`'`/`` ` `` and all brackets/parens/braces unless configured)
- `[` / `]` → `[` / `]`, `{` / `}` → `{` / `}`, `<` / `>` → `<` / `>`
- Any other printable ASCII char `c` → `c` / `c`.

Exact bindings:
| Mode | Sequence | Action |
|---|---|---|
| **Visual (`v`/`V`/`<C-v>`)** | **`gs"`** (or `gs'`, `` gs` ``, `gs(`, `gs)`, `gs[`, `gs]`, `gs{`, `gs}`, `gs<`, `gs>`, `gs{ch}`) | **Wrap current selection** with delimiter pair immediately. |
| **Visual** | `gsa{ch}` | Wrap current selection with delimiter pair (canonical `mini.surround`). |
| **Normal** | **`gs"`** (or any direct delimiter `gs'`, `` gs` ``, `gs(`, `gs)`, `gs[`, `gs]`, `gs{`, `gs}`, `gs<`, `gs>`) | **Direct shortcut:** surround inner word (`iw`) with delimiter pair (no collision with `a`/`d`/`r`/`f`/`F`/`h`/`n`!). |
| **Normal** | `gsa{motion/textobj}{ch}` | Canonical `mini.surround` add surrounding (e.g. `gsaiw"`, `gsa$)`, `gsa2w'`). |
| **Normal** | `gsd{ch}` | Delete nearest surrounding pair of `{ch}` on/around cursor. |
| **Normal** | `gsr{old}{new}` | Replace nearest surrounding `{old}` pair with `{new}`. |
| **Normal** | `gsf{ch}` / `gsF{ch}` | Jump to next (right) / previous (left) surrounding `{ch}`. |
| **Normal** | `gsh{ch}` | Briefly highlight nearest surrounding `{ch}` pair. |
| **Normal** | `gsn` | Prompt to update surround search line range (`n_lines`). |

### 3.2 Core Vim Motions, Operators, Text Objects, Registers, Search
- **Modes:** `i`/`a`/`I`/`A`/`o`/`O` (Insert), `v`/`V`/`<C-v>` (Visual/Line/Block), `:` (Command), `/`/`?` (Search), `r{ch}` (Replace char), `R` (optional), `<Esc>` returns to Normal and clears search highlight.
- **Motions (with numeric counts):** `h`/`j`/`k`/`l`, `0`/`^`/`$`, `w`/`b`/`e`/`W`/`B`/`E`, `gg`/`G`, `{n}G`, `f{c}`/`F{c}`/`t{c}`/`T{c}` + `;`/`,`, `%` (matching bracket), `{`/`}` (paragraphs), `<C-d>`/`<C-u>` (half page), `<C-f>`/`<C-b>` (full page), `<C-o>`/`<C-i>` (jump list), `H`/`M`/`L`, `zz`/`zt`/`zb`.
- **Operators:** `d`/`c`/`y`/`>`/`<`/`=`/`gc`, doubled linewise (`dd`/`cc`/`yy`/`>>`/`<<`/`gcc`), `D`/`C`/`Y` (`y$`), `x`/`X`, `p`/`P`, `J`, `~`, `.` (repeat last change), `u` (undo), `<C-r>` (redo). Visual `>`/`<` keep selection (`<gv`/`>gv`).
- **Text objects (`i`/`a`):** `w`, `W`, `"`, `'`, `` ` ``, `(`, `)`, `[`, `]`, `{`, `}`, `<`, `>`, `p` (paragraph).
- **Registers:** `""` unnamed (synced to `+` system clipboard by default), `"+` system clipboard, `"_` black hole, `"0` yank register, `"a`–`"z`.
- **Search:** `/` forward, `?` backward, `n` next, `N` prev, `*` word forward, `#` word backward.
- **Line moving:** `<A-j>` / `<A-k>` (Normal, Insert, Visual) move line(s) down/up.
- **Commenting:** `gcc` toggle line comment, `gc{motion}` / Visual `gc`, `gco` comment below, `gcO` comment above (uses `// ` for `.blood`).
- **Auto-pairs (`mini.pairs`):** auto-insert matching `""`, `''` (skip inside words/strings), `()`, `[]`, `{}`; skip over closing char when typed; backspace deletes empty pair.

### 3.3 LazyVim Leader (`Space`), LSP, Navigation, Picker, Terminal
| Binding | Mode | Action |
|---|---|---|
| `<C-s>` | `i/n/x/s` | Save current buffer |
| `<Esc>` | `n` | Clear search highlight (and dismiss popups/hover) |
| `<leader>qq` | `n` | Quit all (confirm if modified) |
| `<C-h/j/k/l>` | `n` | Focus left / lower / upper / right split (incl. terminal pane) |
| `<C-Up/Down/Left/Right>` | `n` | Resize split by ±2 cells/rows |
| `<leader>-` / `<leader>\|` | `n` | Split below / split right |
| `<leader>wd` | `n` | Close active split |
| `<leader>wm` / `<leader>uZ` | `n` | Toggle zoom/maximize split |
| `<S-h>` / `<S-l>` / `[b` / `]b` | `n` | Previous / next buffer |
| `<leader>bb` / ``<leader>` `` | `n` | Switch to alternate buffer |
| `<leader>bd` / `<leader>bo` / `<leader>bD` | `n` | Delete buffer / others / buffer+window |
| `<leader><tab><tab>` / `[` / `]` / `d` / `o` / `f` / `l` | `n` | New / prev / next / close / close others / first / last tab |
| `gd` | `n` | LSP Go to Definition |
| `gr` | `n` | LSP References (falls back to workspace grep/symbol notice when `blood lsp` lacks `references`) |
| `K` | `n` | LSP Hover popup (`q`/`<Esc>` closes) |
| `gK` / `<C-k>` (`i`) | `n`/`i` | Signature Help (if server supports) |
| `<leader>cd` | `n` | Line Diagnostics float |
| `]d` / `[d`, `]e` / `[e`, `]w` / `[w` | `n` | Next/prev diagnostic, error, warning |
| `<leader>cf` | `n`/`x` | Format buffer |
| `<leader>ss` / `<leader>sS` | `n` | Document symbols / workspace symbols (`blood lsp` supports both) |
| `<leader><space>` / `<leader>ff` | `n` | Fuzzy file finder (root dir) |
| `<leader>/` | `n` | Live grep (root dir) |
| `<leader>,` / `<leader>fb` | `n` | Open buffers picker |
| `<leader>e` / `<leader>fe` | `n` | Toggle file explorer (root dir) |
| `<leader>uC` | `n` | Theme picker (live preview across 5 bundled themes + imported JSON) |
| `<leader>sC` / `<leader>sk` | `n` | Command palette / keymaps lookup |
| `<C-/>` / `<C-_>` | `n`/`t` | Toggle/focus embedded `libghostty-vt` terminal pane (root dir) |
| `<leader>ft` / `<leader>fT` | `n` | Open terminal (root dir / cwd) |
| `q` / `<Esc>` | `n` (popup) | Close hover/diagnostic/guide popup |

### 3.4 Ex Commands
`:w [path]`, `:q`, `:q!`, `:wq`, `:qa`, `:e <path>`, `:b [name|idx]`, `:bd`, `:bn`, `:bp`, `:vs [path]`, `:sp [path]`, `:term [cmd]`, `:theme <name|path>`, `:font <family>`, `:font-size <px>`, `:config` (open `~/.config/bled/config.json`), `:lsp [restart|stop|status]`, `:check` (run `blood check`), `:test` (run `blood test`), `:<N>` (jump to 1-based line `N`), `:noh` (clear search highlight).

---

## 4. Configuration (`~/.config/bled/config.json`) & CLI Spec

### 4.1 Default Config
Create on demand with `:config` or load with sensible defaults if absent (also honor `$XDG_CONFIG_HOME/bled/config.json`):

```json
{
  "theme": "tokyonight-moon",
  "theme_path": "",
  "font_family": "JetBrains Mono",
  "font_size": 15,
  "ui_font_size": 14,
  "line_height": 1.35,
  "ligatures": true,
  "tab_width": 2,
  "blood_tab_width": 4,
  "expand_tab": true,
  "line_numbers": true,
  "relative_numbers": true,
  "wrap": false,
  "scrolloff": 4,
  "sidescrolloff": 8,
  "cursor_line": true,
  "auto_save": false,
  "format_on_save": false,
  "clipboard": "unnamedplus",
  "leader": " ",
  "lsp_enabled": true,
  "lsp_cmd": ["blood", "lsp"],
  "lsp_require_manifest": true,
  "terminal_shell": "/bin/zsh",
  "terminal_font_size": 14,
  "terminal_scrollback": 10000,
  "keymaps": {}
}
```
Font discovery notes: `JetBrains Mono` (`JetBrainsMono-*.ttf`), `JetBrainsMonoNL`, and `Dank Mono` (`DankMono-*.otf`) are all installed in `~/Library/Fonts`. `blood lsp` MUST only spawn when `package.blood` or `workspace.blood` exists above the file (matching `blood-highlight/lsp/blood.lua`).

### 4.2 CLI Flags (`bled`)
```text
bled [OPTIONS] [PATH...]
```
- `PATH` may be a directory (sets workspace root), a file, or `file:line` / `file:line:col` (1-based; converted to 0-based internally).
- `--theme <name|path>` — override theme for this session (`tokyonight-moon`, `blood-dark`, `catppuccin-mocha`, `one-dark`, `one-light`, or VS Code JSON path).
- `--font <family>` — override editor font family.
- `--font-size <px>` — override editor font size.
- `--lsp` / `--no-lsp` — force enable/disable `blood lsp`.
- `--new-window` — launch a fresh window instead of forwarding paths to an existing instance.
- `--wait` — block until opened file tab(s) or window are closed (for `EDITOR="bled --wait"`).
- `--check` — headless config/theme/syntax self-check and exit 0/1.
- `--version` — print version and exit.
- `-h`, `--help` — print usage and exit.

### 4.3 Single-Instance IPC Protocol
- Unix domain socket at `${TMPDIR}/bled-${UID}.sock` (fallback `/tmp/bled-${UID}.sock`).
- New invocation (without `--new-window`): attempt connect; if alive, send newline-delimited JSON request:
  `{"op":"open","cwd":"...","paths":[{"path":"...","line":1,"col":1}],"wait":false,"theme":"","font":"","font_size":0}\n`
  and exit 0 (or wait for `{"ok":true,"done":true}\n` when `--wait` is set). If no server is listening or socket is stale, unlink stale socket, bind listener, and launch the GUI window.
