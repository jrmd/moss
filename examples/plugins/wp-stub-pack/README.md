# wp-stub-pack

Reference WordPress stub pack plugin template for **Moss** (`moss_api_version: "1"`).

## What It Registers
Uses `moss.stubs.register(pack)` with the flat `PluginStubPack` shape (`lang`, `id`, `path`, `detect`, `intelephense_stubs`) — no filesystem, `io`, or `os` access inside Lua — for four common WordPress ecosystems. Each string in `detect` is checked against both path existence under the project root and `composer.json` text:

1. **WordPress Core** (`wordpress-core`) — detects `wp-config.php`, `wp-load.php`, `wp-content`, `vendor/php-stubs/wordpress-stubs`, or `composer.json` (`php-stubs/wordpress-stubs`, `roots/wordpress`).
2. **WooCommerce** (`woocommerce`) — detects plugin files/dirs or Composer packages (`php-stubs/woocommerce-stubs`, `woocommerce/woocommerce`).
3. **Advanced Custom Fields** (`acf-pro`) — detects ACF / ACF Pro plugin dirs or Composer packages (`php-stubs/acf-pro-stubs`).
4. **WP-CLI** (`wp-cli`) — detects `wp-cli.yml`, `wp-cli.local.yml`, or Composer packages (`php-stubs/wp-cli-stubs`, `wp-cli/wp-cli`).

Multiple matching packs are **merged additively** by Moss alongside built-in WordPress detection and user config (`cfg.php_wordpress_stubs` and `cfg.php_stubs_path`).

It also registers the command `wp.stubs.inspect` (`WordPress: Inspect Registered Stub Packs`) to browse registered pack metadata and Composer install hints via `moss.ui.pick` and `moss.ui.popup`.

## Customization
Copy this directory as a starting point for your own PHP/WordPress stub pack, drop any bundled `.php` stub files under `stubs/<pack>/`, and update `plugin.json` (`id`, `name`, `version`, `contributes.stubs`).

## Try It
```sh
moss plugin pack examples/plugins/wp-stub-pack -o /tmp/wp-stub-pack-1.0.0.tar.gz
moss plugin install /tmp/wp-stub-pack-1.0.0.tar.gz
moss plugin list
```

See [`docs/plugins.md`](../../../docs/plugins.md) for the full specification.
