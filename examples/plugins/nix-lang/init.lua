-- Declarative Nix syntax grammar for Moss Plugin API v2 (pure sandboxed Lua 5.1).
-- Registered once at startup; Moss's pure-Blood lexer highlights every frame with
-- zero Lua callbacks per frame.

moss.lang.register({
    id = "nix",
    name = "Nix",
    extensions = { ".nix" },
    filenames = { "flake.nix", "default.nix", "shell.nix", "configuration.nix" },
    comment_prefix = "#",
    tab_width = 2,
    line_comments = { "#" },
    block_comment_start = "/*",
    block_comment_end = "*/",
    string_delims = { '"', "''" },
    keywords = {
        "let", "in", "with", "inherit", "rec", "import", "or",
    },
    control_keywords = {
        "if", "then", "else", "assert",
    },
    types = {
        "string", "int", "float", "bool", "path", "list", "attrs", "lambda", "derivation",
    },
    builtins = {
        "builtins", "pkgs", "lib", "config", "options", "inputs", "outputs", "self",
        "map", "filter", "foldl", "fetchurl", "fetchFromGitHub", "mkDerivation", "mkIf", "mkOption",
    },
    constants = {
        "true", "false", "null",
    },
    operators = {
        "//", "++", "==", "!=", "<=", ">=", "&&", "||", "->", "?", "=", ":", ";", ".",
    },
    attr_prefix = "@",
    number_highlight = true,
    bracket_pairs = { "()", "[]", "{}" },
    indent_open = { "{", "[", "(" },
    indent_close = { "}", "]", ")" },
})

moss.command.register("info", {
    title = "Nix: Show Grammar Info",
    ex = "NixInfo",
}, function()
    moss.notify("Nix grammar active (.nix, flake.nix) — declarative zero-Lua-per-frame lexer", "info")
end)
