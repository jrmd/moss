# hello-moss

Minimal multi-file reference plugin for **Moss** (`moss_api_version: "1"`).

## Files
- `plugin.json` — manifest declaring metadata, activation events, declarative contributions, and least-privilege permissions.
- `init.lua` — registers commands, a keymap (`<leader>ph`), a `blood` filetype hook, a `buffer.save` listener, a status bar item, a picker (`moss.ui.pick`), and notifications (`moss.notify`).
- `lua/helpers.lua` — pure Lua 5.1 helper module loaded via Moss's preloaded, realpath-confined `require("helpers")`.

## Try It
```sh
# Validate and pack into a tarball with SHA-256
moss plugin pack examples/plugins/hello-moss -o /tmp/hello-moss-1.0.0.tar.gz

# Install globally
moss plugin install /tmp/hello-moss-1.0.0.tar.gz

# Inspect and reload
moss plugin list
moss plugin reload hello-moss
```

Inside Moss, press `<leader>ph` in Normal mode (unless overridden in `cfg.keymap_overrides`), or run `Hello: Greet Current Buffer` / `Hello: Pick Action` from the command palette.

See [`docs/plugins.md`](../../../docs/plugins.md) for the full specification.
