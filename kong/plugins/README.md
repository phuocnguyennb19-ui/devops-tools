# Custom Kong plugins

Put your own Lua plugins here. Kong's built-in plugins need nothing here: just add them to `config/kong.yaml`
(see the main [README](../README.md#add-a-plugin)).

## Layout

One folder per plugin. The folder name is the plugin name: lowercase letters, digits and `-`, and not the name of a
built-in plugin (for example not `rate-limiting`).

```
plugins/
  my-plugin/
    handler.lua     # required: what the plugin does (access, header_filter, ... phases), PRIORITY, VERSION
    schema.lua      # required: the config fields the plugin accepts
    daos.lua        # optional: the plugin's own database tables
    migrations/     # optional: needed when daos.lua exists
```

## Add a custom plugin

1. Create `plugins/<name>/handler.lua` and `plugins/<name>/schema.lua`.
2. Add the name to `KONG_PLUGINS` in **both** `env/kong.env` and `env/kong-migrations.env`:

   ```
   KONG_PLUGINS=bundled,my-plugin
   ```

3. Check, build and start:

   ```bash
   make check          # also checks the plugin folder and that both KONG_PLUGINS lines match
   make build scan
   make up
   make migrate        # only if the plugin has daos.lua + migrations/
   ```

4. Turn it on in `config/kong.yaml` (globally, on a service or on a route), then `make diff` and `make sync`:

   ```yaml
   plugins:
     - name: my-plugin
       config: {}
   ```

## Disable or remove a custom plugin

- Turn it off: `enabled: false` on the plugin in `config/kong.yaml`, then `make sync`.
- Remove it, in this order: delete it from `config/kong.yaml` and `make sync`; remove it from `KONG_PLUGINS` in both
  env files; `make up`. If you remove it from `KONG_PLUGINS` first, Kong refuses to start while the database still
  holds its config.

## Notes

- The image copies this folder to `/opt/kong-plugins/kong/plugins/`, owned by root and read-only for Kong.
  `*.md` files are not copied.
- Pure Lua only. A plugin that needs a LuaRocks package or a C library needs an extra build step in the
  `Dockerfile`.
