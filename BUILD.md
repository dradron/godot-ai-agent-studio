# Building Dradron

Run every command from the repo root unless a step says otherwise.

| I want to... | Go to |
|---|---|
| Get a plugin zip I can install in Godot | [Build the plugin](#build-the-plugin) |
| Edit the plugin and try my changes | [Develop the plugin](#develop-the-plugin) |
| Build the standalone MCP server (optional) | [Build the MCP server](#build-the-mcp-server) |

## Requirements

- **Node.js 20 or newer** (includes npm)
- **Godot 4.3 or newer**, to install or test the plugin

## Build the plugin

The plugin is pure GDScript, so there is nothing to compile and no `npm install`. Building it means packaging it as a zip:

```
node scripts/package-addon.mjs
```

This writes two files to `build/`:

| File | Use it for |
|---|---|
| `dradron-v<version>.zip` | Installing or updating Dradron |
| `godotpilot-to-dradron-v<version>.zip` | Upgrading a project that still has GodotPilot, the plugin's old name |

### Install the zip

**First time:**

1. In Godot, open **AssetLib → Import...**, pick `dradron-v<version>.zip` and click **Install**.
2. Enable **Dradron** in **Project → Project Settings → Plugins**.

**Updating:** in the Dradron dock, open **Settings (gear) → Updates → Install update…** and pick the new zip.

### Change the version

Edit `version` in [addons/dradron/plugin.cfg](addons/dradron/plugin.cfg), then build again. The zip names use this value.

## Develop the plugin

Link the plugin into the demo project, so you don't have to rebuild the zip after each change:

```
node scripts/sync-demo.mjs --link
```

Then open `examples/demo_project/project.godot` in Godot and enable **Dradron** in **Project Settings → Plugins**.

### Run a test

Tests run in a headless copy of Godot, so your own editor settings are not touched. Pass the path to your Godot executable:

```
node scripts/godot-test.mjs --godot "C:\path\to\Godot.exe" editor_tests.gd
```

The other test suites are listed in the [README](README.md#development-and-tests).

## Build the MCP server

You don't need this for the chat dock. It is a separate TypeScript program that lets external MCP clients control Godot.

```
cd mcp-server
npm install
npm run build
```

The result is `mcp-server/dist/index.js`. To build it and run its tests, use `npm test`. For setup, see the [MCP server README](mcp-server/README.md).

## Troubleshooting

**`npm error ENOENT ... Could not read package.json`**
You ran npm in the repo root. Only `mcp-server/` has a `package.json`, so run `cd mcp-server` first. If you only want the plugin, you don't need npm.

**`Cannot find module '...\scripts\package-addon.mjs'`**
You are not in the repo root. If you are in `mcp-server/`, run `cd ..`.

**`'node' is not recognized`**
Install Node.js, then open a new terminal.
