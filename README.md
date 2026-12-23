# Dradron

An open-source AI assistant for the **Godot 4** editor. You can use it in two ways:

1. **Chat in the editor.** A dock where you talk to an LLM: **your Claude Pro/Max subscription** (sign in with Claude, no API key), a Claude API key, any OpenAI-compatible server, or a local Ollama model. The model reads and changes your open project through tools, and you approve each change.
2. **Control from external agents.** The same tools are exposed over the [Model Context Protocol](https://modelcontextprotocol.io), so Claude Code, Cursor, Claude Desktop and other MCP clients can drive the editor.

Every change goes through Godot's undo history, so **Ctrl+Z reverts it**.

![Dradron in the Godot editor](docs/screenshots/editor.png)

| Approving a change | Settings |
|---|---|
| ![Approval card](docs/screenshots/dock-approval.png) | ![Settings dialog](docs/screenshots/settings.png) |

## Contents

- [Features](#features)
- [Install](#install)
- [Choose a model provider](#choose-a-model-provider)
- [Use your Claude subscription](#use-your-claude-subscription)
- [Browser control (Chrome)](#browser-control-chrome)
- [Web pages: three.js and WebGL](#web-pages-threejs-and-webgl)
- [Using the chat dock](#using-the-chat-dock)
- [Using Dradron from Claude Code, Cursor or Claude Desktop (MCP)](#using-dradron-from-claude-code-cursor-or-claude-desktop-mcp)
- [Tools](#tools)
- [Token use](#token-use)
- [Security and privacy](#security-and-privacy)
- [Demo project](#demo-project)
- [Development and tests](#development-and-tests)
- [Known limitations](#known-limitations)

## Features

- **The tools are defined once**, in GDScript. The chat agent and the MCP server both use the same registry, so they always have the same tools.
- **Scene and node editing**: create, open and save scenes; add, remove, rename, reparent and duplicate nodes; set properties (vectors, colors, enums by name, inline resources such as collision shapes); instance scenes; connect signals; select nodes.
- **Scripts**: create them from templates (top-down, platformer, 3D character) or from full source, attach them, and validate them with Godot's own compiler, which reports errors with line numbers.
- **Run and check**: run the project or the current scene, read the Output panel and the Debugger's error list, and take screenshots of the editor viewports or the running game for vision-capable models.
- **Safe by default**: you approve every write tool, or choose "Always allow this session". Paths are validated, so nothing is written outside `res://` or into `.godot/`.
- **Three providers**:
  - Anthropic: Messages API with streaming, thinking replay, tool use and images.
  - OpenAI-compatible: OpenAI, OpenRouter, LM Studio, vLLM and others.
  - Ollama: local models.
- **Chat dock**:
  - Replies stream token by token.
  - Each tool call appears as a collapsible card.
  - Context chips attach the scene tree, the selection, the open script or recent errors.
  - A **Fix errors** button.
  - Chat history is saved per project.

## Install

Requirements: **Godot 4.3 or newer** (tested on 4.3 and 4.7). The plugin is pure GDScript; there is nothing to compile.

1. Either install the zip: run `node scripts/package-addon.mjs` to build `build/dradron-v<version>.zip`, then in Godot open the **AssetLib** tab, click **Import...**, pick the zip and click **Install**. Or copy `addons/dradron` into your project's `addons/` folder by hand.
2. Open **Project → Project Settings → Plugins** and enable **Dradron**.
   Enabling it also registers a small `DradronRuntime` autoload. It only answers screenshot requests while the game runs from the editor, and does nothing in exported games.
3. The **Dradron** dock appears in its own column on the right side of the editor.

### Updating

Open **Settings (gear) → Updates → Install update…** and pick the new zip. Dradron checks the package, switches itself off, replaces its files in `addons/dradron`, switches back on and says "Dradron updated to vX" in the chat. Chats and settings are kept, and there is no need to delete the addon or restart the editor. (Updates are refused while the agent is working; stop it or let it finish first.)

### Coming from GodotPilot

Dradron was called GodotPilot before version 0.8.0. In a project that still has GodotPilot, open its **Settings → Updates → Install update…** and pick `build/godotpilot-to-dradron-v<version>.zip` (built by the same script). It installs Dradron in `addons/dradron`, and on its first start Dradron copies your settings (API keys, model, permissions, bridge token), moves your saved chats, replaces the `GodotPilotRuntime` autoload with `DradronRuntime`, adds an `addons/dradron` line next to an `addons/godot_pilot` one in `.gitignore`, and removes the old `addons/godot_pilot` folder. External MCP setups keep working: the MCP server still reads the old `GODOT_PILOT_*` variables, but the server name in new configs is `dradron`.

Importing the zip through the AssetLib tab instead also works, but then **restart the editor** right afterwards: Godot hot-reloads changed scripts into the running plugin, and a task in progress can crash the editor. Dradron notices when its files change this way and shows a **Restart editor** button.

## Choose a model provider

Click the gear button in the dock to open the settings.

| Provider | What to set |
|---|---|
| **Claude subscription** (default) | Click **Sign in with Claude**. See [below](#use-your-claude-subscription). |
| **Anthropic API key** | API key. The default model is `claude-sonnet-5-5`; the dropdown also offers `claude-sonnet-5-6`, `claude-opus-5-6`, `claude-opus-5-5`, `claude-fable-5-2` (Anthropic's most capable model, priced above Opus) and `claude-haiku-5-5`. **Effort** controls how much the model thinks before answering. |
| **OpenAI-compatible** | Base URL (`https://api.openai.com/v1`, `https://openrouter.ai/api/v1`, `http://localhost:1234/v1` for LM Studio, …), an API key if the server needs one, and a model. Click **Fetch models** to list what the server offers. |
| **Ollama** | Base URL (default `http://localhost:11434`) and a model that supports tool calling. Click **Fetch models** to list the installed ones. |

API keys are stored in **Godot's editor settings for your user account**, never in the project folder, so they cannot end up in version control.

The provider and model (and effort, and Ollama's context length and thinking) are remembered **per project**, in Godot's per-project editor data (`.godot/editor/`, not committed), so choosing a local model in one project leaves your other projects as they were. A project that has not chosen yet uses the last shared choice.

### Local models

Ollama, or an OpenAI-compatible server on your own machine (such as LM Studio on `localhost`), gets a lean setup automatically, because local context windows are small:

- **Context length** (Settings, Ollama only; default 32768) is passed to Ollama as `num_ctx`. Without it Ollama uses its much smaller default and silently cuts off the start of each request. A larger value fits longer tasks but needs more video memory.
- Only the core tools are listed (about 41 tools, roughly 4,900 tokens instead of 9,200); the rest stay available through `find_tools`.
- Older turns are shortened sooner (scaled to the context length), and tool results are capped at 8 KB.
- **Thinking** (Settings, Ollama only): thinking models such as qwen3.6 reason before each step. Turning it off roughly halves the time per step on a consumer GPU, at the cost of more mistakes.
- Dradron waits up to 10 minutes for the first word, since loading a model and reading a long request can take minutes on a consumer GPU.

**Ollama Cloud** models (names ending in `:cloud`, such as `kimi-k2.7-code:cloud`) run on Ollama's servers, not your GPU; sign in with `ollama signin` and pick one as the Ollama model. Dradron gives them the full setup (all tools, no local context limit) instead of the lean one.

Expect local models to handle small, clear tasks ("add a player with arrow-key movement") well and long multi-step work less reliably than Claude. Pick a coding model with good tool calling that fits your video memory, for example a mixture-of-experts coder such as `qwen3-coder:30b` on a 16 GB card (it spills partly into system RAM: slower, but it works).

Notes on Claude:
- Current Claude models choose for themselves how much to think. Dradron sets the depth with *Effort* and never sends `temperature`, because these models reject it.
- On the official API, Opus 5.6 and 5.5, Sonnet 5.6 and 5.5, and Fable 5.2 requests opt into Anthropic's server-side refusal fallback. A declined request is retried on Anthropic's recommended fallback model. You can turn this off in Settings.

## Use your Claude subscription

If you have a Claude Pro or Max plan, you can use it in the dock instead of an API key:

1. Install **Claude Code**, Anthropic's official CLI, once: `npm install -g @anthropic-ai/claude-code`. The settings dialog links to the other install options.
2. Open Dradron settings, choose **Claude subscription**, and click **Sign in with Claude**. Your browser opens Claude's sign-in page; approve it, and the dialog shows your account and plan.
3. Pick a model and chat. `sonnet`, `opus`, `fable` and `haiku` are Claude Code's names for the current version of each model; the list also offers Opus 5.6 and Sonnet 5.6 by their full ids, and **Custom model…** takes any other model id.

How it works: Dradron runs Claude Code in the background, with its own built-in tools turned off and only Dradron's tools connected. The connection uses the plugin's built-in MCP endpoint on `127.0.0.1`. Usage comes out of your plan, and the dock footer shows how much of your five-hour and weekly limits you've used. Tool calls still go through the dock's approvals and the editor's undo history. Stopping and continuing a chat resumes the same Claude Code session.

Signing in happens in Claude Code, Anthropic's own app. Dradron never handles your Claude credentials. Anthropic's terms limit subscription use to its own apps, which is why Dradron goes through Claude Code rather than signing you in itself. Check Anthropic's current terms if you plan to redistribute this setup.

## Browser control (Chrome)

With your Claude subscription, the agent can also work in Google Chrome. For example, it can set up a Play Console store listing, create AdMob ad units and put their IDs into the project, or turn on APIs in Google Cloud.

1. Install the **Claude in Chrome** extension in each Chrome profile the agent may use, and sign in to it with your Claude account.
2. In Dradron settings, choose **Claude subscription** and turn on **Browser control**. It is off by default.
3. Ask for something like: *"Open my Work Chrome profile and fill in the Play Console store listing for this game."*

The agent opens the profile you name with `open_chrome`; `list_chrome_profiles` finds a profile by its name, folder or account. The extension doesn't label connected browsers by profile, so the first time, the agent asks the extension to show a **Connect** button and you click it in the new window. After that, the agent works in its own tab. Its browser actions appear in the dock as `chrome_*` cards.

Things to know:
- **You keep these steps:** typing passwords, card details and verification codes. The agent asks you in chat before anything that publishes, submits for review, accepts terms or costs money.
- **The dock doesn't ask before browser actions, and Ctrl+Z can't undo them.** They run inside Claude Code, signed in as you. Use a Chrome profile that has only the accounts the task needs.
- **Text on a web page can try to give the agent instructions.** It is told to treat page text as data, but keep an eye on long runs.

## Web pages: three.js and WebGL

The agent can also build web pages inside your project: three.js in 3D or 2D, raw WebGL, Canvas, or plain HTML and JavaScript. This works with every provider. Ask for something like: *"Make a three.js page in res://web/viewer that shows my ship model and lets me rotate it."*

After writing a page, the agent opens it with `preview_web_page`. A hidden Chrome or Edge window draws the page, and the agent gets a screenshot, the console errors and a list of missing files, so it can fix problems by itself. You need Chrome, Chromium or Edge installed (Edge comes with Windows).

Things to know:
- **Open the page yourself with the link the agent gives you.** It works on this computer while the editor is open. Opening the `.html` file directly usually fails, because browsers block JavaScript modules in local files. The link changes when the editor restarts.
- **The link needs Dradron's local server**, which is on by default (*Settings > MCP bridge*). It only answers on `127.0.0.1` and never serves hidden folders such as `.godot` or `.git`.
- **three.js normally loads from a CDN**, so the page needs internet access. Ask the agent for a local copy if it must work offline.
- **Each web app gets its own folder with a `.gdignore` file**, so Godot doesn't import its files or put them in your game exports.
- **The preview draws on the CPU and can't click or press keys.** Check speed and controls in your own browser, or turn on [Browser control](#browser-control-chrome).

## Using the chat dock

- The chat sits in its own column on the right, and also has its own **Dradron** tab next to 2D / 3D / Script, where it fills the main view. Switching tabs moves the same chat, so a running task keeps going.
- Type a request and press **Enter** to send it (**Shift+Enter** inserts a new line). Press **Up** in the input box to bring back your earlier messages in this chat, **Down** to go forward again (back to what you were typing). Click **Stop** to cancel at any point, even in the middle of a reply; a command the agent is running (an export, a shell command) is ended too, including what it started.
- **Queued messages**: while the agent works, press **Enter** to queue a message; it is sent when the current task finishes. **Send now** on a queued message stops the task and sends that message right away; **×** removes it. Stopping puts queued messages back in the input box.
- **Voice**: click the microphone and speak; your words appear in the input box as you talk, with a waveform, a timer, **Stop** (keep the text) and **Send**. It uses the speech recognition of Microsoft Edge or Google Chrome, run in a private, hidden browser window with its own profile (your own browser is not touched), so it needs one of them and an internet connection. Set a language such as `en-US` in the editor setting `dradron/ui/voice_language`. Without Edge or Chrome, Windows voice typing (Win+H) is used.
- **Long chats** show their latest turns and load earlier ones as you scroll up; at most 36 turns are drawn at a time, so long chats open and scroll quickly.
- **Popups**: if a program started by a command shows an alert box (a Godot or Gradle error, say), Dradron reads it, closes it so the command can carry on, and tells the agent what it said (Windows). Dialogs the editor opens during a tool call are reported to the agent too and stay open for you.
- **Tool cards** show each call's arguments, status (pending, awaiting approval, running, done, failed) and result. Click a card to expand it.
- **Approvals**: write tools wait for **Approve**, **Reject** or **Always allow this session**. To skip approvals, enable *Auto-approve* in Settings. Terminal commands and editor scripts still ask unless you also allow them (or turn on *All permissions*).
- **Images**: press **Ctrl+V** to paste a screenshot (e.g. after Win+Shift+S), drag images from the FileSystem dock or File Explorer onto the chat, or use **+ → Attach image… / Attach editor screenshot**. Large images are scaled to 1568 px. Click any image in the chat (an attachment, a sent picture or a screenshot in a tool result) to see it large.
- **Context chips** attach the scene tree, the selected nodes, the open script or the latest errors to your next message.
- **Fix errors** collects the errors from the Output panel and the Debugger and asks the agent to fix them. The agent then validates its changes and runs the scene again.
- **History**: chats are saved under `user://dradron/chats/` (in Godot's per-project user data folder, not in your project). Reopen them from the clock button.
- **After a crash**: the chat is saved while the agent works (including the reply it was writing, queued messages and the text in the input box). If Godot crashes mid-task, the next start reopens the chat and continues the task after a 5-second countdown (**Don't continue** cancels it), telling the model that Godot crashed so it checks its last step first. If the task crashes Godot again twice in a row, Dradron waits for **Continue** instead. A task interrupted by closing Godot yourself also waits for **Continue**. In Claude subscription mode, a Claude Code process the crashed editor left running is ended before the conversation resumes.
- **Usage limits**: when a task stops at the model's usage or rate limit (a Claude plan's 5-hour or weekly limit in Claude subscription mode, or HTTP 429 from the Anthropic API, an OpenAI-compatible server or Ollama Cloud), Dradron waits until the limit resets and continues the task by itself, then sends any queued messages. The reset time comes from the provider; when none is given it tries again after 15 minutes, then waiting longer each time (at most an hour), and stops after 12 tries in a row. The wait is shown with **Continue now** and **Don't wait**, survives restarting Godot, and ends when you send a message yourself. The computer is kept from sleeping while waiting and while the continued task runs (closing a laptop lid still puts it to sleep). An account that is out of credit is not waited for. Turn this off in Settings → Usage limits.
- **Undo**: node and property changes go into the scene's undo history; file writes go into the editor's global history. Press **Ctrl+Z** to revert them.

Example requests:

> Make a 2D player with WASD movement and a camera.
>
> Why does my enemy fall through the floor? Check the collision layers.
>
> Add a pause menu with Resume and Quit buttons.

## Using Dradron from Claude Code, Cursor or Claude Desktop (MCP)

While the plugin is enabled, the editor offers its tools to MCP clients in two ways. Both listen on **127.0.0.1 only** and require a random token:

- **Built-in HTTP endpoint** (`http://127.0.0.1:6551/mcp`). No Node.js needed. Use this with any client that supports HTTP MCP servers, such as Claude Code.
- **WebSocket bridge** (port 6550), used through the Node MCP server in [`mcp-server/`](mcp-server/) for clients that only support stdio servers, such as Claude Desktop.

### Quickest: Claude Code over HTTP

Settings → **Copy `claude mcp add` (HTTP, no Node needed)**, then paste the command in a terminal. It looks like this:

```bash
claude mcp add --transport http dradron --scope user http://127.0.0.1:6551/mcp --header "Authorization: Bearer <token from settings>"
```

### Through the Node server (stdio clients)

#### 1. Build the MCP server

```bash
cd mcp-server
npm install
npm run build        # produces mcp-server/dist/index.js
```

Node 20 or newer is required. Once the package is published, `npx -y dradron-mcp` will also work. Until then, point your client at the built `dist/index.js` as shown below.

#### 2. Register it with your MCP client

The token does **not** need to go into the config. When Dradron starts the bridge, it writes the port and token to a file in your user config folder, outside any project:

- Windows: `%APPDATA%\dradron\bridge-6550.json`
- macOS: `~/Library/Application Support/dradron/bridge-6550.json`
- Linux: `~/.config/dradron/bridge-6550.json`

The MCP server reads that file. If you turn the file off, pass the token yourself with `DRADRON_TOKEN`.

The settings dialog has buttons that copy a ready-made config. In the examples below, use your own path to the built server.

**Claude Code** (CLI, user-wide):

```bash
claude mcp add dradron --scope user -e DRADRON_PORT=6550 -- node /path/to/dradron/mcp-server/dist/index.js
```

or a project-level `.mcp.json`:

```json
{
  "mcpServers": {
    "dradron": {
      "command": "node",
      "args": ["/path/to/dradron/mcp-server/dist/index.js"],
      "env": { "DRADRON_PORT": "6550" }
    }
  }
}
```

**Claude Desktop**: edit `claude_desktop_config.json` (Settings → Developer → Edit Config):

```json
{
  "mcpServers": {
    "dradron": {
      "command": "node",
      "args": ["C:\\path\\to\\dradron\\mcp-server\\dist\\index.js"],
      "env": { "DRADRON_PORT": "6550" }
    }
  }
}
```

**Cursor**: add the same `mcpServers` entry to `.cursor/mcp.json`.

On Windows, when you use `npx` instead of `node`, wrap the command as `"command": "cmd", "args": ["/c", "npx", "-y", "dradron-mcp"]`.

#### 3. Use it

Open your project in Godot with the plugin enabled, then ask your agent something like *"Make a 2D player with WASD movement and a camera in my Godot project"*.

- Calls from MCP clients run without approval by default. Enable *Approval → Ask in the dock before MCP write calls* to review them in the dock.
- The dock footer shows the bridge status (listening, or client connected), and MCP calls appear as cards labelled `MCP ·`.
- If Godot isn't running, tool calls return a clear error, and the server reconnects automatically on the next call. It also offers a `dradron_status` tool that checks the connection and reloads the tool list.

| Variable | Default | Meaning |
|---|---|---|
| `DRADRON_PORT` | `6550` | Bridge port (must match the plugin's setting) |
| `DRADRON_TOKEN` | from the discovery file | Bridge token, if the discovery file is turned off |

## Tools

Dradron has 238 tools. Read tools never change anything. Write tools ask first (see *Approvals* under [Using the chat dock](#using-the-chat-dock)), and nearly all of them can be undone with Ctrl+Z.

**Tool profiles keep requests small.** Sending every tool description with every message would cost tens of thousands of tokens, so by default (*Settings > Tools > Smart*) the model is offered the core groups plus the groups your project actually uses: tile map tools appear once a scene has a TileMapLayer, debugger tools while the game runs, 3D tools in 3D projects, and so on. Everything else stays one step away: the model calls `find_tools` to search all 238 tools and `call_tool` to run one, with the same approvals and undo. You can set any group to Always or Off, or switch to *All* to offer every tool (useful for MCP clients with large context windows).

**Scenes and nodes**

| Tool | Kind | Purpose |
|---|---|---|
| `get_open_scene` | read | The edited scene's node tree (name, type, path, script, key non-default properties) |
| `open_scene` / `create_scene` / `save_scene` / `reload_scene` | write | `create_scene` takes a root node type |
| `create_inherited_scene` / `save_branch_as_scene` | write | Inherit from a scene; turn a branch into its own scene and instance it |
| `get_scene_dependencies` | read | Files a scene or resource uses, optionally recursive |
| `add_node` / `instance_scene` | write | Add a node (type, name, initial properties) or a PackedScene |
| `remove_node` / `rename_node` / `reparent_node` / `duplicate_node` / `move_node` | write | Keep ownership correct and undo cleanly |
| `find_nodes` | read | Search by name pattern, class, group or script |
| `get_node_properties` / `set_node_property` | read / write | Converts JSON to Vector2/3, Color, NodePath, enums and resources |
| `add_to_group` / `remove_from_group` / `list_groups` | write / read | Node groups |
| `connect_signal` / `disconnect_signal` / `list_signal_connections` | write / read | Saved signal connections |
| `get_node_warnings` | read | The configuration warnings shown in the Scene dock |
| `set_control_layout` | write | Anchor presets for UI (full rect, center, top wide...) |
| `set_collision_layers` | write | Physics layers and mask, by number or layer name |
| `get_selection` / `set_selection` | read / write | Nodes selected in the editor |

**Scripts, files and resources**

| Tool | Kind | Purpose |
|---|---|---|
| `create_script` / `attach_script` / `validate_script` | write / read | Create from a template or full source, attach, compile-check with line numbers |
| `get_script_info` | read | Outline of a script: class, signals, exports, functions with line numbers |
| `list_files` / `read_file` / `write_file` / `edit_file` | read / write | Any text file, including `.gitignore` and configs |
| `search_in_files` / `replace_in_files` | read / write | Project-wide text or regex search and replace (with dry run) |
| `move_file` / `copy_file` / `delete_file` / `create_folder` | write | Keeps `.import`/`.uid` files and `res://` references in step |
| `get_file_info` / `find_references` | read | Size, type, UID, import status; which files use a file |
| `refresh_filesystem` | read | Rescan and import new assets |
| `create_resource` / `get_resource_properties` / `set_resource_property` | write / read | `.tres` files of any Resource class |
| `create_shader_material` / `set_shader_parameter` | write | Shader and material, assigned to a node; uniforms by name |

**Project, editor and engine docs**

| Tool | Kind | Purpose |
|---|---|---|
| `get_project_info` | read | Name, Godot version, main scene, autoloads, input map, rendering method, window size |
| `get_project_setting` / `set_project_setting` / `set_main_scene` | read / write | Any project setting, or every setting under a prefix |
| `list_input_actions` / `add_input_action` / `remove_input_action` | read / write | Input map: keys, mouse buttons, joypad |
| `add_autoload` / `remove_autoload` | write | Global singletons |
| `list_plugins` / `set_plugin_enabled` | read / write | Editor plugins in `res://addons` |
| `list_layer_names` / `set_layer_name` | read / write | Physics, render, navigation and avoidance layer names |
| `list_audio_buses` / `set_audio_bus` | read / write | Volume, mute, solo, sends, effects |
| `get_class_docs` / `search_classes` | read | `ClassDB` members and class search, so the model doesn't invent APIs |
| `get_godot_guidelines` | read | Best practices the agent follows: project structure and naming, GDScript standards, scenes, performance, UI, signals, resources, physics, input, saving, 2D/3D, mobile, multiplayer |
| `open_in_editor` / `select_in_filesystem` / `set_main_screen` | read | Show things to the user |
| `editor_undo` / `editor_redo` | write | Same as Ctrl+Z / Ctrl+Shift+Z |
| `get_editor_setting` / `set_editor_setting` | read / write | Editor settings (Dradron's own settings are off limits) |
| `run_gdscript` | write, always asks | Run a GDScript snippet in the editor and return its result |

**Running, playtesting and building**

| Tool | Kind | Purpose |
|---|---|---|
| `run_project` / `run_current_scene` / `stop_project` | write | Run, wait, then report output and errors |
| `get_output_log` | read | Output panel, Debugger errors and the game's log file |
| `capture_viewport` | read | PNG of the 2D or 3D editor viewport, or of the running game |
| `game_send_input` | write | Play the running game: actions, keys, clicks, waits |
| `game_get_scene_tree` / `game_get_property` | read | The live scene tree and values while the game runs |
| `game_set_property` / `game_call_method` | write | Change values or call methods in the running game |
| `game_get_performance` | read | FPS, frame times, node and draw-call counts, memory |
| `run_tests` | write | GUT or GdUnit4 tests, headless |
| `run_headless_script` | write | A `SceneTree` script in a separate headless Godot |
| `list_export_presets` / `export_project` | read / write | Export with a preset |
| `run_shell_command` | write, always asks | A terminal command in the project folder |

**2D tile maps and animation**

| Tool | Kind | Purpose |
|---|---|---|
| `tilemap_info` / `tilemap_get_cells` | read | TileSet sources, tiles and terrains; painted cells |
| `tilemap_set_cells` / `tilemap_fill_rect` / `tilemap_paint_terrain` / `tilemap_erase` | write | Paint `TileMapLayer` (and older `TileMap`) nodes |
| `list_animations` | read | AnimationPlayer and AnimatedSprite animations |
| `create_animation` / `add_animation_track` / `remove_animation` | write | Animations with value, method and bezier tracks |
| `setup_animated_sprite` | write | SpriteFrames from images or a sprite sheet grid |

**Git and web**

| Tool | Kind | Purpose |
|---|---|---|
| `git_status` / `git_diff` / `git_log` | read | Repository state |
| `git_commit` | write | Stage and commit |
| `git_push` | write | Only when *Allow git push* is on in Settings |
| `fetch_url` | read | Read a web page (public addresses only) |
| `preview_web_page` | read | Open a web page of the project (three.js, WebGL, Canvas) in a hidden browser: screenshot, console errors, missing files (see [Web pages](#web-pages-threejs-and-webgl)) |
| `list_chrome_profiles` / `open_chrome` | read / write | Open Chrome in one of your profiles; only when *Browser control* is on (see [Browser control](#browser-control-chrome)) |

**3D, physics and level building**

| Tool | Kind | Purpose |
|---|---|---|
| `add_mesh` / `add_csg_shape` / `add_light_3d` | write | Primitive meshes, CSG shapes, directional/omni/spot lights |
| `set_material_3d` / `setup_environment` | write | StandardMaterial3D; WorldEnvironment with sky, fog, glow and a sun |
| `create_collision_from_mesh` / `look_at_point` | write | Trimesh or convex collision; aim cameras and lights |
| `focus_editor_view` / `set_editor_3d_view` | read | Frame a node in the editor, switch to top/front/orthogonal views |
| `create_physics_body` / `fit_collision_shape` / `add_joint` / `set_physics_material` | write | Body + shape + visual in one call, shapes sized to sprites or meshes |
| `gridmap_info` / `gridmap_set_cells` / `gridmap_fill_box` / `gridmap_erase` / `gridmap_get_cells` / `create_mesh_library` | read / write | GridMap level building |
| `setup_navigation_region` / `bake_navigation` / `add_navigation_agent` / `navigation_info` | read / write | 2D and 3D navigation |
| `set_curve_points` / `set_polygon_points` / `get_points` / `make_shape_from_preset` / `collision_from_sprite` | read / write | Paths, Line2D, polygons, occluders; collision traced from a sprite |

**Animation, effects and audio**

| Tool | Kind | Purpose |
|---|---|---|
| `create_animation_tree` / `animtree_add_state` / `animtree_add_transition` / `animtree_remove_state` / `animtree_remove_transition` | write | AnimationTree state machines with conditions and expressions |
| `animtree_set_blend_point` / `animtree_set_parameter` / `animtree_info` | read / write | Blend spaces and parameters |
| `create_particles` / `set_particles_params` / `convert_particles` | write | Presets (fire, smoke, sparks, rain, snow, explosion, magic, dust, confetti), GPU or CPU |
| `add_audio_player` / `set_audio_stream` / `get_audio_info` | read / write | Audio players, looping, file info |

**UI, localization and placeholder art**

| Tool | Kind | Purpose |
|---|---|---|
| `create_theme` / `set_theme_item` / `get_theme_info` / `create_theme_type_variation` / `set_project_theme` | read / write | Themes with styleboxes, colors, fonts and type variations |
| `set_theme_override` / `clear_theme_override` | write | Per-node theme overrides |
| `list_translations` / `set_translation` / `add_locale` / `generate_pot` / `set_locale_settings` | read / write | CSV translations and POT generation |
| `generate_texture` / `generate_sprite_sheet` / `generate_noise_texture` / `generate_gradient_texture` / `generate_sound` | write | Placeholder sprites, sheets, noise and gradients, and synthesized sound effects |

**Code, nodes and project upkeep**

| Tool | Kind | Purpose |
|---|---|---|
| `list_script_classes` / `find_symbol_usages` / `rename_symbol` / `list_todos` | read / write | Navigate and rename across scripts and scenes |
| `get_function_source` / `replace_function` / `add_function` | read / write | Edit one function at a time; the result must compile before it is written |
| `change_node_type` / `make_instance_local` / `set_editable_children` / `set_unique_name` | write | Scene dock operations |
| `group_nodes` / `copy_nodes_to_scene` / `set_editor_lock` / `set_select_as_group` / `set_node_metadata` / `get_node_metadata` | read / write | Organise nodes, copy branches between scenes |
| `list_open_scenes` / `close_scene` | read / write | Scene tabs |
| `get_import_settings` / `set_import_settings` / `reimport_files` / `setup_pixel_art` | read / write | Import options, one-call pixel-art setup |
| `check_project_health` / `find_unused_assets` / `get_project_stats` | read | Broken references, scripts that don't compile, unused files |
| `create_export_preset` / `set_export_preset_option` / `delete_export_preset` | write | Export presets |
| `create_csharp_script` / `build_csharp` | write / always asks | C# projects |

**Debugging and the running game**

| Tool | Kind | Purpose |
|---|---|---|
| `set_breakpoint` / `list_breakpoints` / `clear_breakpoints` | read / write | Breakpoints that pause the game |
| `debug_get_state` / `debug_continue` / `debug_step_over` / `debug_step_into` / `debug_break` | read / write | Call stack and variables when paused; stepping |
| `game_eval` | write, always asks | Evaluate an expression on a node in the running game |
| `game_wait_for` / `game_watch` / `game_find_nodes` / `game_capture_frames` | read | Wait for a condition, sample values over time, screenshots over time |
| `game_set_time_scale` / `game_pause` | write | Slow motion and pause |

**Git, Asset Library, multiplayer and scaffolding**

| Tool | Kind | Purpose |
|---|---|---|
| `git_branch` / `git_checkout` / `git_stash` / `git_restore_file` / `git_show` / `git_blame` | read / write | Branches, stashes, reverting files |
| `git_pull` | write | Only when *Allow git push* is on |
| `search_asset_library` / `get_asset_info` / `install_asset` | read / always asks | Find and install addons from the Godot Asset Library |
| `setup_multiplayer_spawner` / `setup_multiplayer_synchronizer` / `create_network_manager` | write | High-level multiplayer setup |
| `scaffold_player` / `scaffold_main_menu` / `scaffold_pause_menu` / `scaffold_hud` / `scaffold_game_manager` | write | Playable building blocks: 2D platformer, top-down, first and third person players, menus, HUD |

**Tool discovery**

| Tool | Kind | Purpose |
|---|---|---|
| `find_tools` / `call_tool` | read | Search every tool and run ones that aren't listed |

The "always asks" tools (`run_shell_command`, `run_gdscript`, `game_eval`, `install_asset`, `build_csharp`) can run arbitrary code. They ask for approval even when *Auto-approve* is on, unless you also enable *Also run terminal commands and editor scripts without asking*.

The `game_*` tools talk to the running game through the `DradronRuntime` autoload, which the plugin adds while it is enabled. The autoload only answers when the game was started from the editor, so it does nothing in exported games.

Each tool returns `{ "ok": bool, "result": ..., "error": "..." }`. Screenshots also carry `images`.

### Value formats for properties

| Godot type | JSON |
|---|---|
| Vector2 / Vector3 | `[x, y]`, `[x, y, z]` or `{"x": .., "y": ..}` |
| Color | `"#ff8800"`, `"#ff8800cc"`, `"red"` or `[r, g, b, a]` |
| Enum | `1` or the option name, e.g. `"Floating"` |
| Resource | `"res://path.tres"`, or an inline resource: `{"_type": "RectangleShape2D", "size": [32, 32]}` |
| Anything else | Godot literal syntax, e.g. `"Transform2D(1, 0, 0, 1, 10, 20)"` |

## Token use

- **Tool profiles** (above) send only the relevant tool descriptions.
- **Editor snapshot**: each message carries a short `<editor_state>` block (project, scene tree, selection, open script, game status, latest error), so the model doesn't spend tool calls rediscovering them. Turn it off in *Settings > Agent > Editor state*.
- **Compaction**: in long chats, older tool results, large tool inputs and old images are sent shortened (the newest two turns stay complete; the dock still shows everything). The cut-off moves in steps, so prompt caching keeps working.
- The tool list is fixed for the duration of a message, again so the provider's prompt cache stays valid.
- The editor snapshot is only sent again when something in it changed.
- Results are compact JSON with float noise rounded (`0.785398185253143` becomes `0.7854`), terminal colour codes are stripped from command output, and results over the size limit are cut with a note (in the dock and over MCP).
- Screenshots are 768 px on the long side by default; the agent can ask for more detail.

## Security and privacy

- **No telemetry.** Dradron only talks to the model provider you configure, and to MCP clients on your own machine.
- **Voice input** (only when you click the microphone) uses the speech recognition built into Microsoft Edge or Google Chrome, so your speech is sent to Microsoft's or Google's speech service by the browser. The browser window is private to Dradron (its own profile under your cache folder) and is closed when you stop. The voice page is served by the local MCP endpoint and only answers with a random key that is valid for one recording.
- **Secrets stay out of the project.** API keys and the bridge token live in Godot's per-user editor settings. The discovery file lives in your user config folder. Chats are saved under `user://`. The test suite scans every file under `res://`, including `.godot/`, to make sure no key or token is written there.
- **The bridge is local and authenticated.** It binds `127.0.0.1` only, and a client must send the token as its first message or it is disconnected. You can regenerate the token in Settings.
- **Path checks.** Paths must start with `res://`, cannot contain `..` or escape the project, and cannot target `.godot/` or the plugin's own folder. Only text file types can be written.
- **Approvals.** Write tools ask first in the chat dock, unless you enable *Auto-approve*. Terminal commands (`run_shell_command`) and editor scripts (`run_gdscript`) keep asking unless you allow them separately. MCP write calls can require approval too.

## Demo project

```bash
node scripts/sync-demo.mjs     # copies the addon into examples/demo_project (use --link while developing)
```

Then open `examples/demo_project/project.godot` in Godot 4.3+ and try the example requests above.

## Development and tests

```
addons/dradron/
  plugin.gd               EditorPlugin: dock, bridge, settings, debugger plugin
  settings.gd             EditorSettings access (keys, models, bridge)
  ui/                     chat dock, message view (markdown + tool cards), settings dialog
  agent/agent_loop.gd     multi-turn tool loop: retries, cancel, truncation
  agent/claude_code_session.gd  "Claude subscription" mode: runs the user's Claude Code CLI
  agent/providers/        anthropic, openai-compatible, ollama (streaming over HTTPClient)
  agent/system_prompt.md
  tools/                  registry, executor (validation + approvals), tool groups
  bridge/bridge_server.gd WebSocket JSON-RPC server (127.0.0.1 + token)
  bridge/mcp_http_server.gd  MCP over Streamable HTTP, built in (127.0.0.1 + token)
  runtime/                in-game screenshot helper + editor debugger plugin
mcp-server/               TypeScript MCP server (stdio) <-> bridge client
tests/godot/              in-editor test suites
tests/mock-llm-server.mjs mock Anthropic / OpenAI / Ollama endpoints
scripts/                  test runner, demo sync
```

The tests run inside a real, headless Godot editor. The runner copies the Godot binary into `.godot-test-bin/` and runs it in self-contained mode, so your own editor settings are never touched.

```bash
export GODOT_BIN=/path/to/Godot_v4.x            # or pass --godot <path>

node scripts/godot-test.mjs editor_tests.gd                   # core tools, undo/redo, path checks, approvals
node scripts/godot-test.mjs more_tools_tests.gd               # the 0.6 tool groups, profiles, find_tools/call_tool
node scripts/godot-test.mjs context_tests.gd                  # editor snapshot and compaction
# one suite per group: import_health, debug_runtime, threed_physics, grid_nav_shapes,
# animtree_fx_audio, ui_l10n_art, nodes_code, git_assets_scaffold (run each suite separately)
node scripts/godot-test.mjs --mock agent_tests.gd             # agent loop, all three providers, dock flows, Fix errors
node scripts/godot-test.mjs lifecycle_tests.gd                # enable/disable, bridge shutdown, secret scan
node scripts/godot-test.mjs claude_code_tests.gd              # real Claude Code + your signed-in plan (uses a little usage)
node scripts/godot-test.mjs --e2e mcp-server/test/e2e-godot.mjs  # real editor + MCP server + MCP client
(cd mcp-server && npm test)                                   # MCP server against a fake bridge
```

`agent_tests.gd` uses `tests/mock-llm-server.mjs`, which speaks the Anthropic, OpenAI and Ollama wire formats and rejects malformed requests, so the provider code is tested without API keys. Screenshots are regenerated with `node scripts/godot-test.mjs --windowed --mock screenshots.gd -- --shots-dir=<absolute path>/docs/screenshots`.

## Known limitations

- **Undo covers edits, not file-level scene operations.** Undo covers node edits, property changes, signal connections, script attachment, file writes and the main scene setting. Creating a scene file, opening a scene and saving are file operations and are not undone by Ctrl+Z.
- **`validate_script` reports only the first parse error per file.** It runs `godot --check-only` in a background process, which takes about a second and stops at the first error.
- **`get_output_log` reads the editor's Output and Debugger panels through the editor UI tree**, because Godot has no public API for them. It is tested on Godot 4.3 and 4.7. If a future Godot version changes those panels, it falls back to the game's log file.
- **`capture_viewport` needs a renderer.** It returns a clear error in a headless editor. Game screenshots need the `DradronRuntime` autoload, which the plugin adds when you enable it.
- **Closed scenes and other projects are out of reach.** Tools work on the edited scene and the open project.
- **The MCP package is not on npm yet.** Use the local `dist/index.js` path.

## License

MIT. See [LICENSE](LICENSE).
