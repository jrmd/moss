-- Reference WordPress multi-pack stub template for Moss (pure sandboxed Lua 5.1).
-- No filesystem/os/io calls: workspace detection is declared via flat `detect`
-- marker strings matching Moss's `PluginStubPack` struct:
--   { lang, id, path, detect, intelephense_stubs }
-- Each marker is checked against both path existence under the project root and
-- `composer.json` text by `detect_stub_pack`.

local packs = {
    {
        lang = "php",
        id = "wordpress-core",
        label = "WordPress Core",
        path = "vendor/php-stubs/wordpress-stubs",
        detect = {
            "wp-config.php",
            "wp-load.php",
            "wp-blog-header.php",
            "wp-content",
            "vendor/php-stubs/wordpress-stubs",
            "php-stubs/wordpress-stubs",
            "roots/wordpress",
        },
        intelephense_stubs = { "wordpress" },
        install_hint = "composer require --dev php-stubs/wordpress-stubs",
    },
    {
        lang = "php",
        id = "woocommerce",
        label = "WooCommerce",
        path = "vendor/php-stubs/woocommerce-stubs",
        detect = {
            "wp-content/plugins/woocommerce/woocommerce.php",
            "wp-content/plugins/woocommerce",
            "vendor/php-stubs/woocommerce-stubs",
            "php-stubs/woocommerce-stubs",
            "woocommerce/woocommerce",
        },
        intelephense_stubs = { "woocommerce" },
        install_hint = "composer require --dev php-stubs/woocommerce-stubs",
    },
    {
        lang = "php",
        id = "acf-pro",
        label = "Advanced Custom Fields (ACF)",
        path = "vendor/php-stubs/acf-pro-stubs",
        detect = {
            "wp-content/plugins/advanced-custom-fields/acf.php",
            "wp-content/plugins/advanced-custom-fields-pro/acf.php",
            "wp-content/plugins/advanced-custom-fields",
            "wp-content/plugins/advanced-custom-fields-pro",
            "vendor/php-stubs/acf-pro-stubs",
            "php-stubs/acf-pro-stubs",
            "wpengine/advanced-custom-fields-pro",
        },
        intelephense_stubs = { "acf-pro" },
        install_hint = "composer require --dev php-stubs/acf-pro-stubs",
    },
    {
        lang = "php",
        id = "wp-cli",
        label = "WP-CLI",
        path = "vendor/php-stubs/wp-cli-stubs",
        detect = {
            "wp-cli.yml",
            "wp-cli.local.yml",
            "vendor/php-stubs/wp-cli-stubs",
            "php-stubs/wp-cli-stubs",
            "wp-cli/wp-cli",
        },
        intelephense_stubs = { "wp-cli" },
        install_hint = "composer require --dev php-stubs/wp-cli-stubs",
    },
}

for _, pack in ipairs(packs) do
    moss.stubs.register({
        lang = pack.lang,
        id = pack.id,
        path = pack.path,
        detect = pack.detect,
        intelephense_stubs = pack.intelephense_stubs,
    })
end

local function inspect_stubs()
    local items = {}
    for _, pack in ipairs(packs) do
        table.insert(items, {
            label = pack.label,
            detail = "id=" .. pack.id .. " · " .. table.concat(pack.intelephense_stubs, ", "),
            value = pack.id,
        })
    end

    moss.ui.pick(items, {
        title = "WordPress Stub Packs",
        placeholder = "Select a pack to inspect detection markers...",
    }, function(choice)
        local key = nil
        if type(choice) == "table" then
            key = choice.value or choice.label
        elseif type(choice) == "string" then
            key = choice
        end
        if not key then
            return
        end
        for _, pack in ipairs(packs) do
            if pack.id == key or pack.label == key then
                local lines = {
                    pack.label .. " (" .. pack.id .. ")",
                    "Language: " .. pack.lang,
                    "Path: " .. pack.path,
                    "Intelephense stubs: " .. table.concat(pack.intelephense_stubs, ", "),
                    "Detect markers: " .. table.concat(pack.detect, ", "),
                    "Install: " .. pack.install_hint,
                }
                moss.ui.popup(lines, { title = pack.label, anchor = "cursor" })
                moss.notify("Showing stub metadata for " .. pack.label, "info")
                return
            end
        end
    end)
end

moss.command.register("wp.stubs.inspect", {
    title = "WordPress: Inspect Registered Stub Packs",
}, function()
    inspect_stubs()
end)
