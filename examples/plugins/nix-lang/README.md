# nix-lang

Reference custom language plugin for **Moss Plugin API v2** (`moss_api_version: "2"`).

## What It Demonstrates
- `moss.lang.register(spec)` — registers a declarative **zero-Lua-per-frame** lexer executed entirely in pure Blood for `.nix` files (`flake.nix`, `default.nix`, `shell.nix`, `configuration.nix`):
  - **Keywords:** `let`, `in`, `with`, `inherit`, `rec`, `import`, `or`
  - **Control flow:** `if`, `then`, `else`, `assert`
  - **Types & builtins:** `string`, `int`, `float`, `bool`, `path`, `list`, `attrs`, `lambda`, `derivation`, `builtins`, `pkgs`, `lib`, `config`, `options`, `mkDerivation`, `mkIf`, `mkOption`
  - **Constants & numbers:** `true`, `false`, `null`, plus decimal/hex/float literals
  - **Strings:** `"..."` and indented `''...''` delimiters
  - **Comments:** `#` line comments and multi-line `/* ... */` block comments
  - **Operators & attributes:** `//`, `++`, `==`, `!=`, `<=`, `>=`, `&&`, `||`, `->`, `?`, `=`, `:`, `;`, `.`, and `@` attribute prefixes
  - **Indent & bracket pairs:** `()`, `[]`, `{}`
- Minimal least-privilege permissions: `["syntax", "commands"]`.

## Editor Types
See [`types/moss.lua`](../../../types/moss.lua) for LuaLS autocomplete and typechecking.

## Try It
```sh
moss plugin pack examples/plugins/nix-lang -o /tmp/nix-lang-1.0.0.tar.gz
moss plugin install /tmp/nix-lang-1.0.0.tar.gz
moss plugin list
```

Open any `.nix` file (e.g. `flake.nix`) and run **`:NixInfo`** or **Nix: Show Grammar Info** from the Command Palette (`⌘K`).
