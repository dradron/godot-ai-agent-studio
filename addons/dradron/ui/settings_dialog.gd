@tool
extends AcceptDialog
## Dradron settings: provider, credentials, model, limits, approvals and the MCP bridge.
## Values are stored in EditorSettings (per user, outside the project).

signal settings_saved()

const Settings = preload("../settings.gd")
const AgentLoop = preload("../agent/agent_loop.gd")
const ClaudeCodeSession = preload("../agent/claude_code_session.gd")
const Updater = preload("updater.gd")
const CLAUDE_CODE_DOCS := "https://code.claude.com/docs/en/setup"

const PROVIDER_LABELS := {
	"claude_code": "Claude subscription (Pro/Max, via Claude Code)",
	"anthropic": "Anthropic API key",
	"openai": "OpenAI-compatible",
	"ollama": "Ollama (local)",
}
const PROVIDER_FIELDS := ["api_key", "base_url", "model", "max_tokens"]

var plugin: EditorPlugin
var _scale := 1.0
var _pending := {}  # provider -> {field: value}, so switching provider keeps unsaved edits
var _shown_provider := ""

var _provider: OptionButton
var _api_key: LineEdit
var _api_key_row: Array[Control] = []
var _base_url: LineEdit
var _model: LineEdit
var _model_list: OptionButton
var _max_tokens: SpinBox
var _temperature: SpinBox
var _temperature_row: Array[Control] = []
var _context_length: SpinBox
var _context_row: Array[Control] = []
var _ollama_think: CheckBox
var _think_row: Array[Control] = []
var _effort: OptionButton
var _fallback: CheckBox
var _anthropic_rows: Array[Control] = []
var _base_url_row: Array[Control] = []
var _max_tokens_row: Array[Control] = []
var _effort_row: Array[Control] = []
var _fetch_btn: Button
var _cc_rows: Array[Control] = []
var _cc_path: LineEdit
var _cc_status: Label
var _cc_signin: Button
var _login_poll := 0
var _auto_approve: CheckBox
var _auto_dangerous: CheckBox
var _tool_profile: OptionButton
var _tool_groups_grid: GridContainer
var _tool_group_modes := {}  # group id -> OptionButton
var _tool_count: Label
var _style: OptionButton
var _allow_all: CheckBox
var _font_size: SpinBox
var _syncing := false
var _allow_push: CheckBox
var _web: CheckBox
var _browser: CheckBox
var _editor_context: CheckBox
var _continue_after_limit: CheckBox
var _max_iter: SpinBox
var _limit_kb: SpinBox
var _bridge_enabled: CheckBox
var _port: SpinBox
var _require_approval: CheckBox
var _token_file: CheckBox
var _token: LineEdit
var _server_cmd: LineEdit
var _info: Label


func setup(p_plugin: EditorPlugin) -> void:
	plugin = p_plugin
	title = "Dradron Settings"
	ok_button_text = "Save"
	add_cancel_button("Cancel")
	if EditorInterface.get_base_control() != null:
		_scale = EditorInterface.get_editor_scale()
	_build()
	_align_buttons_right()
	confirmed.connect(_save)


## Save / Cancel at the bottom right instead of spread across the dialog. AcceptDialog puts
## expanding spacers around its buttons; they become small fixed gaps and the row aligns
## to the end.
func _align_buttons_right() -> void:
	var box := get_ok_button().get_parent() as BoxContainer
	if box == null:
		return
	box.alignment = BoxContainer.ALIGNMENT_END
	for c in box.get_children():
		if c is Control and not c is BaseButton:
			(c as Control).size_flags_horizontal = Control.SIZE_FILL
			(c as Control).custom_minimum_size.x = 8 * _scale


func open() -> void:
	_pending.clear()
	_load_global()
	_shown_provider = ""
	_select_provider(Settings.provider())
	popup_centered(Vector2i(int(600 * _scale), int(700 * _scale)))


# ---------------------------------------------------------------- layout

func _build() -> void:
	# Tabs: one page per group of settings.
	_tabs = TabContainer.new()
	_tabs.custom_minimum_size = Vector2(560, 560) * _scale
	add_child(_tabs)
	var root := _page("Model")
	var chat_root := _page("Chat")
	var perm_root := _page("Permissions")
	var tools_root := _page("Tools")
	var mcp_root := _page("MCP")
	var updates_root := _page("Updates")

	var grid := _section(root, "Model provider")
	var scope_note := Label.new()
	scope_note.text = "Provider and model are saved for this project only. API keys are shared by all projects."
	scope_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	scope_note.add_theme_font_size_override("font_size", int(12 * _scale))
	scope_note.add_theme_color_override("font_color", Color(1, 1, 1, 0.55))
	root.add_child(scope_note)
	root.move_child(scope_note, grid.get_index())
	_provider = OptionButton.new()
	for p in Settings.PROVIDERS:
		_provider.add_item(PROVIDER_LABELS[p])
	_provider.item_selected.connect(func(i: int) -> void: _select_provider(Settings.PROVIDERS[i]))
	_row(grid, "Provider", _provider)
	_cc_status = Label.new()
	_cc_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_cc_status.text = "Checking…"
	_cc_rows.append_array(_row(grid, "Account", _cc_status))
	var cc_box := HFlowContainer.new()
	_cc_signin = Button.new()
	_cc_signin.text = "Sign in with Claude"
	_cc_signin.tooltip_text = "Opens Claude's sign-in page in your browser (through Claude Code)."
	_cc_signin.pressed.connect(_on_claude_sign_in)
	cc_box.add_child(_cc_signin)
	var cc_refresh := Button.new()
	cc_refresh.text = "Refresh"
	cc_refresh.pressed.connect(_refresh_claude_status)
	cc_box.add_child(cc_refresh)
	var cc_help := Button.new()
	cc_help.text = "Install Claude Code…"
	cc_help.pressed.connect(func() -> void: OS.shell_open(CLAUDE_CODE_DOCS))
	cc_box.add_child(cc_help)
	_cc_rows.append_array(_row(grid, "", cc_box))
	_cc_path = LineEdit.new()
	_cc_path.placeholder_text = "Auto-detect (leave empty)"
	_cc_path.tooltip_text = "Path to the claude executable, if it is not found automatically."
	_cc_rows.append_array(_row(grid, "Claude Code path", _cc_path))
	_api_key = LineEdit.new()
	_api_key.secret = true
	_api_key.placeholder_text = "Stored in your editor settings, never in the project"
	_api_key_row = _row(grid, "API key", _api_key)
	_base_url = LineEdit.new()
	_base_url_row = _row(grid, "Base URL", _base_url)
	# One dropdown; "Custom model…" reveals a text field for an exact model id.
	var model_box := HBoxContainer.new()
	_model_list = OptionButton.new()
	_model_list.fit_to_longest_item = false
	_model_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_model_list.item_selected.connect(_on_model_item)
	model_box.add_child(_model_list)
	_model = LineEdit.new()
	_model.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_model.visible = false
	model_box.add_child(_model)
	_fetch_btn = Button.new()
	_fetch_btn.text = "Fetch models"
	_fetch_btn.pressed.connect(_fetch_models)
	model_box.add_child(_fetch_btn)
	_row(grid, "Model", model_box)
	_max_tokens = _spin(0, 128000, 256)
	_max_tokens.tooltip_text = "Maximum output tokens per reply (0 = server default; not allowed for Anthropic)."
	_max_tokens_row = _row(grid, "Max tokens", _max_tokens)
	_temperature = _spin(0.0, 2.0, 0.05)
	_temperature_row = _row(grid, "Temperature", _temperature)
	_context_length = _spin(2048, 262144, 1024)
	_context_length.tooltip_text = "Context window Ollama keeps for Dradron (num_ctx). Larger fits longer tasks but needs more video memory; 32768 suits a 16 GB card."
	_context_row = _row(grid, "Context length", _context_length)
	_ollama_think = CheckBox.new()
	_ollama_think.text = "Let the model think before each step"
	_ollama_think.tooltip_text = "For thinking models (qwen3.6, gpt-oss...). Off answers straight away: much faster on a consumer GPU, sometimes less careful."
	_think_row = _row(grid, "Thinking", _ollama_think)
	_effort = OptionButton.new()
	for e in Settings.EFFORTS:
		_effort.add_item(e)
	_effort.tooltip_text = "How much the model thinks before answering. Higher is slower and costs more."
	_effort_row = _row(grid, "Effort", _effort)
	_fallback = CheckBox.new()
	_fallback.text = "Retry declined requests on Anthropic's fallback model"
	_anthropic_rows.append_array(_row(grid, "Refusal fallback", _fallback))

	grid = _section(chat_root, "Appearance")
	_font_size = _spin(10, 24, 1)
	_font_size.suffix = "px"
	_font_size.tooltip_text = "Size of the chat text, tool rows, code and the input box (default 14)."
	_row(grid, "Chat text size", _font_size)

	var perm_grid := _section(perm_root, "Permissions")
	grid = _section(chat_root, "Replies")
	_allow_all = CheckBox.new()
	_allow_all.text = "Allow everything: no confirmations, web access and git push on"
	_allow_all.tooltip_text = "Turns on Auto-approve (terminal commands included), Web access and Allow git push, and lets MCP clients act without asking.\nTurn it off to go back to the defaults (asks before changes, no push)."
	_allow_all.toggled.connect(_on_allow_all_toggled)
	_row(perm_grid, "All permissions", _allow_all)
	_auto_approve = CheckBox.new()
	_auto_approve.text = "Run write tools without asking"
	_auto_approve.toggled.connect(func(_on: bool) -> void: _sync_allow_all())
	_row(perm_grid, "Auto-approve", _auto_approve)
	_auto_dangerous = CheckBox.new()
	_auto_dangerous.text = "Also run terminal commands and editor scripts without asking"
	_auto_dangerous.tooltip_text = "run_shell_command and run_gdscript can do anything your user account can, so they ask first even with Auto-approve on, unless this is checked."
	_auto_dangerous.toggled.connect(func(_on: bool) -> void: _sync_allow_all())
	_row(perm_grid, "Commands", _auto_dangerous)
	_style = OptionButton.new()
	_style.add_item("Concise: short, straight to the point")
	_style.add_item("Detailed: explains steps and changes")
	_style.tooltip_text = "How much Dradron writes in its replies."
	_row(grid, "Replies", _style)
	_editor_context = CheckBox.new()
	_editor_context.text = "Send a short snapshot of the editor with each message"
	_editor_context.tooltip_text = "Project, scene tree, selection, open script, game status and recent errors (a few hundred tokens). Saves the model several lookup calls."
	_row(grid, "Editor state", _editor_context)
	_continue_after_limit = CheckBox.new()
	_continue_after_limit.text = "Continue by itself when a usage limit resets"
	_continue_after_limit.tooltip_text = "When the model's plan or rate limit is reached mid-task, Dradron waits until the limit resets and then continues the task (the computer is kept awake while it waits)."
	_row(grid, "Usage limits", _continue_after_limit)
	_web = CheckBox.new()
	_web.text = "Let Dradron search the web and read pages"
	_row(perm_grid, "Web access", _web)
	_web.toggled.connect(func(_on: bool) -> void: _sync_allow_all())
	_browser = CheckBox.new()
	_browser.text = "Let Dradron open Chrome profiles and browse with the Claude in Chrome extension"
	_browser.tooltip_text = "Claude subscription mode only. Starts Claude Code with --chrome, so the agent can open a Chrome profile and click, type and read pages in it, signed in as you. Install the Claude in Chrome extension in each profile you want it to use. Browser actions do not ask for approval in the dock and cannot be undone with Ctrl+Z."
	_row(perm_grid, "Browser control", _browser)
	_allow_push = CheckBox.new()
	_allow_push.text = "Let Dradron push commits to GitHub (still asks first)"
	_row(perm_grid, "Allow git push", _allow_push)
	_allow_push.toggled.connect(func(_on: bool) -> void: _sync_allow_all())
	_max_iter = _spin(1, 200, 1)
	_row(grid, "Max steps per message", _max_iter)
	_limit_kb = _spin(1, 500, 1)
	_limit_kb.suffix = "KB"
	_row(grid, "Tool result limit", _limit_kb)

	grid = _section(tools_root, "Tool profile")
	_tool_profile = OptionButton.new()
	_tool_profile.add_item("Smart: core tools plus the groups this project uses")
	_tool_profile.add_item("All: offer every tool to the model")
	_tool_profile.tooltip_text = "Fewer listed tools keep requests smaller and faster. Hidden tools stay available: the agent finds them with find_tools and runs them with call_tool."
	_tool_profile.item_selected.connect(func(_i: int) -> void: _update_tool_count())
	_row(grid, "Profile", _tool_profile)
	_tool_count = Label.new()
	_tool_count.add_theme_color_override("font_color", Color(0.65, 0.72, 0.82))
	_row(grid, "", _tool_count)
	_tool_groups_grid = GridContainer.new()
	_tool_groups_grid.columns = 2
	_tool_groups_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tools_root.add_child(_tool_groups_grid)

	grid = _section(mcp_root, "MCP bridge (external agents)")
	_bridge_enabled = CheckBox.new()
	_bridge_enabled.text = "Accept connections on 127.0.0.1"
	_row(grid, "Enabled", _bridge_enabled)
	_port = _spin(1024, 65535, 1)
	_row(grid, "Port", _port)
	_require_approval = CheckBox.new()
	_require_approval.text = "Ask in the dock before MCP write calls"
	_row(grid, "Approval", _require_approval)
	_require_approval.toggled.connect(func(_on: bool) -> void: _sync_allow_all())
	_token_file = CheckBox.new()
	_token_file.text = "Write port + token to the user config folder for the MCP server"
	_row(grid, "Token file", _token_file)
	var token_box := HBoxContainer.new()
	_token = LineEdit.new()
	_token.secret = true
	_token.editable = false
	_token.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	token_box.add_child(_token)
	var show := Button.new()
	show.text = "Show"
	show.toggle_mode = true
	show.toggled.connect(func(on: bool) -> void: _token.secret = not on)
	token_box.add_child(show)
	var regen := Button.new()
	regen.text = "Regenerate"
	regen.pressed.connect(func() -> void: _token.text = Settings.generate_token())
	token_box.add_child(regen)
	_row(grid, "Token", token_box)
	_server_cmd = LineEdit.new()
	_server_cmd.tooltip_text = "How MCP clients start the server, e.g. \"npx -y dradron-mcp\" or \"node C:/path/to/mcp-server/dist/index.js\"."
	_row(grid, "Server command", _server_cmd)
	var copy_box := HFlowContainer.new()
	for spec in [["Copy `claude mcp add` (HTTP, no Node needed)", "http"], ["Copy .mcp.json (Claude Code)", "json"], ["Copy Claude Desktop config", "desktop"], ["Copy `claude mcp add` (Node server)", "cli"]]:
		var b := Button.new()
		b.text = spec[0]
		var kind: String = spec[1]
		b.pressed.connect(func() -> void: _copy_config(kind))
		copy_box.add_child(b)
	mcp_root.add_child(copy_box)
	_info = Label.new()
	_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_info.add_theme_color_override("font_color", Color(0.65, 0.72, 0.82))
	mcp_root.add_child(_info)

	var ugrid := _section(updates_root, "Updates")
	var update_row := HBoxContainer.new()
	_version_label = Label.new()
	_version_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	update_row.add_child(_version_label)
	var update_btn := Button.new()
	update_btn.text = "Install update…"
	update_btn.tooltip_text = "Pick a Dradron zip. Dradron switches itself off, replaces its files and switches back on, so you don't need to delete the addon or restart the editor."
	update_btn.pressed.connect(_pick_update)
	update_row.add_child(update_btn)
	_row(ugrid, "Dradron", update_row)



var _tabs: TabContainer


## A scrollable tab page (the tab shows the page's name). Returns its content column.
func _page(title: String) -> VBoxContainer:
	var scroll := ScrollContainer.new()
	scroll.name = title
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_tabs.add_child(scroll)
	var margin := MarginContainer.new()
	margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for side in ["margin_left", "margin_right", "margin_top", "margin_bottom"]:
		margin.add_theme_constant_override(side, int(10 * _scale))
	scroll.add_child(margin)
	var col := VBoxContainer.new()
	col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	margin.add_child(col)
	return col


func _section(root: VBoxContainer, label: String) -> GridContainer:
	var title_label := Label.new()
	title_label.text = label
	title_label.add_theme_font_size_override("font_size", int(15 * _scale))
	if root.get_child_count() > 0:
		root.add_child(HSeparator.new())
	root.add_child(title_label)
	var grid := GridContainer.new()
	grid.columns = 2
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.add_child(grid)
	return grid


func _row(grid: GridContainer, label: String, control: Control) -> Array[Control]:
	var l := Label.new()
	l.text = label
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_child(l)
	grid.add_child(control)
	var out: Array[Control] = [l, control]
	return out


func _spin(min_v: float, max_v: float, step: float) -> SpinBox:
	var s := SpinBox.new()
	s.min_value = min_v
	s.max_value = max_v
	s.step = step
	return s


# ---------------------------------------------------------------- values

func _load_global() -> void:
	_temperature.value = float(Settings.get_value("temperature"))
	_context_length.value = int(Settings.get_value("ollama/context_length"))
	_ollama_think.button_pressed = bool(Settings.get_value("ollama/think"))
	_effort.select(maxi(0, Settings.EFFORTS.find(str(Settings.get_value("anthropic/effort")))))
	_fallback.button_pressed = bool(Settings.get_value("anthropic/refusal_fallback"))
	_auto_approve.button_pressed = bool(Settings.get_value("auto_approve"))
	_auto_dangerous.button_pressed = bool(Settings.get_value("auto_approve_dangerous"))
	_style.select(maxi(0, Settings.RESPONSE_STYLES.find(str(Settings.get_value("response_style")))))
	_web.button_pressed = bool(Settings.get_value("web_access"))
	_browser.button_pressed = bool(Settings.get_value("browser_control"))
	_editor_context.button_pressed = bool(Settings.get_value("agent/editor_context"))
	_continue_after_limit.button_pressed = bool(Settings.get_value("agent/continue_after_limit"))
	_allow_push.button_pressed = bool(Settings.get_value("git/allow_push"))
	_font_size.value = int(Settings.get_value("ui/font_size"))
	_sync_allow_all()
	_max_iter.value = int(Settings.get_value("max_iterations"))
	_limit_kb.value = int(Settings.get_value("tool_result_limit_kb"))
	_bridge_enabled.button_pressed = bool(Settings.get_value("bridge/enabled"))
	_port.value = int(Settings.get_value("bridge/port"))
	_require_approval.button_pressed = bool(Settings.get_value("bridge/require_approval"))
	_token_file.button_pressed = bool(Settings.get_value("bridge/write_token_file"))
	_token.text = str(Settings.get_value("bridge/token"))
	_server_cmd.text = str(Settings.get_value("mcp/server_command"))
	_load_tool_groups()
	_version_label.text = "Installed: " + Updater.installed_version(_addon_dir())
	_info.text = "Bridge: %s" % (plugin.bridge.get_status() if plugin != null and plugin.bridge != null else "?")


func _provider_values(p: String) -> Dictionary:
	if _pending.has(p):
		return _pending[p]
	var v := {}
	for f in PROVIDER_FIELDS + ["path"]:
		v[f] = Settings.get_value(p + "/" + f) if Settings.DEFAULTS.has(p + "/" + f) else ""
	return v


func _stash_provider_fields() -> void:
	if _shown_provider == "":
		return
	if _shown_provider == "claude_code":
		_pending[_shown_provider] = {"model": _model.text.strip_edges(), "path": _cc_path.text.strip_edges()}
		return
	_pending[_shown_provider] = {
		"api_key": _api_key.text.strip_edges(),
		"base_url": _base_url.text.strip_edges(),
		"model": _model.text.strip_edges(),
		"max_tokens": int(_max_tokens.value),
	}


func _select_provider(p: String) -> void:
	_stash_provider_fields()
	_shown_provider = p
	_provider.select(Settings.PROVIDERS.find(p))
	var v := _provider_values(p)
	var cc := p == "claude_code"
	_api_key.text = str(v.api_key)
	_base_url.text = str(v.base_url)
	_model.text = str(v.model)
	_max_tokens.value = int(v.max_tokens) if str(v.max_tokens).is_valid_int() else 0
	_cc_path.text = str(v.get("path", ""))
	for c in _api_key_row:
		c.visible = p in ["anthropic", "openai"]
	for c in _base_url_row + _max_tokens_row:
		c.visible = not cc
	for c in _anthropic_rows:
		c.visible = p == "anthropic"
	for c in _effort_row:
		c.visible = p == "anthropic" or cc
	for c in _temperature_row:
		c.visible = p in ["openai", "ollama"]
	for c in _context_row + _think_row:
		c.visible = p == "ollama"
	for c in _cc_rows:
		c.visible = cc
	_fetch_btn.visible = not cc
	if cc:
		_refresh_claude_status()
	_fill_model_list(Settings.MODEL_PRESETS.get(p, []))
	_model.placeholder_text = {"claude_code": "sonnet, opus, fable, haiku or a full model id", "anthropic": "claude-sonnet-5-5", "openai": "e.g. a model id from your server", "ollama": "e.g. qwen2.5-coder:14b"}[p]


func _save() -> void:
	_stash_provider_fields()
	Settings.set_value("provider", _shown_provider)
	for p: String in _pending:
		for f: String in _pending[p]:
			var key := p + "/" + f
			if Settings.DEFAULTS.has(key):
				Settings.set_value(key, _pending[p][f])
	Settings.set_value("temperature", _temperature.value)
	Settings.set_value("ollama/context_length", int(_context_length.value))
	Settings.set_value("ollama/think", _ollama_think.button_pressed)
	Settings.set_value("anthropic/effort", _effort.get_item_text(_effort.selected))
	Settings.set_value("anthropic/refusal_fallback", _fallback.button_pressed)
	Settings.set_value("auto_approve", _auto_approve.button_pressed)
	Settings.set_value("auto_approve_dangerous", _auto_dangerous.button_pressed)
	Settings.set_value("response_style", Settings.RESPONSE_STYLES[_style.selected])
	Settings.set_value("web_access", _web.button_pressed)
	Settings.set_value("browser_control", _browser.button_pressed)
	Settings.set_value("agent/editor_context", _editor_context.button_pressed)
	Settings.set_value("agent/continue_after_limit", _continue_after_limit.button_pressed)
	Settings.set_value("git/allow_push", _allow_push.button_pressed)
	Settings.set_value("ui/font_size", int(_font_size.value))
	Settings.set_value("max_iterations", int(_max_iter.value))
	Settings.set_value("tool_result_limit_kb", int(_limit_kb.value))
	_save_tool_groups()
	var bridge_changed: bool = bool(Settings.get_value("bridge/enabled")) != _bridge_enabled.button_pressed \
		or int(Settings.get_value("bridge/port")) != int(_port.value) \
		or str(Settings.get_value("bridge/token")) != _token.text \
		or bool(Settings.get_value("bridge/write_token_file")) != _token_file.button_pressed
	Settings.set_value("bridge/enabled", _bridge_enabled.button_pressed)
	Settings.set_value("bridge/port", int(_port.value))
	Settings.set_value("bridge/require_approval", _require_approval.button_pressed)
	Settings.set_value("bridge/write_token_file", _token_file.button_pressed)
	Settings.set_value("bridge/token", _token.text)
	Settings.set_value("mcp/server_command", _server_cmd.text.strip_edges())
	if bridge_changed and plugin != null:
		plugin.restart_bridge()
	settings_saved.emit()


func _fetch_models() -> void:
	_stash_provider_fields()
	var p := _shown_provider
	var v := _provider_values(p)
	var provider: RefCounted = AgentLoop.make_provider(p)
	provider.config.merge(v, true)
	_info.text = "Fetching models…"
	var r: Dictionary = await provider.fetch_models(get_tree())
	if not r.ok:
		_info.text = "Could not fetch models: " + r.error
		return
	if _model.text == "" and not r.models.is_empty():
		_model.text = str(r.models[0])
	_fill_model_list(r.models)
	_info.text = "Found %d models. Pick one from the Model list." % r.models.size()


const CUSTOM_MODEL := "__custom__"


## Fills the model dropdown with the given models plus the current one, then "Custom model…".
func _fill_model_list(models: Array) -> void:
	var current := _model.text.strip_edges()
	var ids: Array = models.duplicate()
	if current != "" and not current in ids:
		ids.insert(0, current)
	_model_list.clear()
	for id in ids:
		_model_list.add_item(_model_label(str(id)))
		_model_list.set_item_metadata(_model_list.item_count - 1, str(id))
	if ids.is_empty():
		_model_list.add_item("(choose a model)")
		_model_list.set_item_disabled(0, true)
	_model_list.add_separator()
	_model_list.add_item("Custom model…")
	_model_list.set_item_metadata(_model_list.item_count - 1, CUSTOM_MODEL)
	var idx := ids.find(current)
	_model_list.select(idx if idx >= 0 else (0 if not ids.is_empty() else -1))
	if idx < 0 and not ids.is_empty():
		_model.text = str(ids[0])
	_model.visible = false


## "Opus 5.5 (opus)" for Claude names; other ids as they are.
func _model_label(id: String) -> String:
	var full := Settings.model_version(id) if _shown_provider == "claude_code" else id
	var m := RegEx.create_from_string("^claude-([a-z]+)-(\\d+)(?:-(\\d+))?$").search(full)
	if m == null:
		return id
	var pretty := "%s %s%s" % [m.get_string(1).capitalize(), m.get_string(2), ("." + m.get_string(3)) if m.get_string(3) != "" else ""]
	return pretty if full == id else "%s (%s)" % [pretty, id]


func _on_model_item(index: int) -> void:
	var value := str(_model_list.get_item_metadata(index))
	if value == CUSTOM_MODEL:
		_model.visible = true
		_model.grab_focus()
		_model.select_all()
	else:
		_model.text = value
		_model.visible = false


# ---------------------------------------------------------------- MCP config

func _server_command() -> Array:
	var parts := Array(_server_cmd.text.strip_edges().split(" ", false))
	if parts.is_empty():
		parts = ["npx", "-y", "dradron-mcp"]
	# On Windows, MCP clients cannot spawn npx directly; it has to go through cmd.
	if OS.get_name() == "Windows" and parts[0] == "npx":
		parts = ["cmd", "/c"] + parts
	return parts


func _env() -> Dictionary:
	var env := {"DRADRON_PORT": str(int(_port.value))}
	if not _token_file.button_pressed:
		env["DRADRON_TOKEN"] = _token.text
	return env


func build_config(kind: String) -> String:
	var parts := _server_command()
	match kind:
		"http":
			return "claude mcp add --transport http dradron --scope user http://127.0.0.1:%d/mcp --header \"Authorization: Bearer %s\"" % [int(Settings.get_value("bridge/http_port")), _token.text]
		"cli":
			var env_args := PackedStringArray()
			var env := _env()
			for k in env:
				env_args.append("-e %s=%s" % [k, env[k]])
			return "claude mcp add dradron --scope user %s -- %s" % [" ".join(env_args), " ".join(parts)]
		_:
			var entry := {"command": parts[0], "args": parts.slice(1), "env": _env()}
			return JSON.stringify({"mcpServers": {"dradron": entry}}, "  ")


func _copy_config(kind: String) -> void:
	DisplayServer.clipboard_set(build_config(kind))
	var where: String = {
		"json": "Paste into .mcp.json in your project root (Claude Code), or use the CLI command for a user-wide setup.",
		"desktop": "Paste into claude_desktop_config.json (Claude Desktop > Settings > Developer > Edit Config).",
		"cli": "Run this in a terminal to register the server for Claude Code.",
		"http": "Run this in a terminal. Claude Code then talks to the editor directly; no Node.js or build step needed.",
	}[kind]
	var token_note := "" if (_token_file.button_pressed and kind != "http") else " It contains your bridge token; keep it out of version control."
	_info.text = "Copied. " + where + token_note


# ---------------------------------------------------------------- Claude subscription sign-in

func _refresh_claude_status() -> void:
	_cc_status.text = "Checking…"
	var st: Dictionary = await ClaudeCodeSession.auth_status(get_tree(), _cc_path.text.strip_edges())
	if not is_instance_valid(_cc_status):
		return
	if not st.installed:
		_cc_status.text = "Claude Code is not installed. Install it with: npm install -g @anthropic-ai/claude-code (or see \"Install Claude Code…\"), then click Refresh."
		_cc_signin.disabled = true
	elif st.logged_in:
		var plan := str(st.subscription).capitalize()
		var how := ("Claude %s plan" % plan) if st.method == "claude.ai" else str(st.method)
		_cc_status.text = "Signed in as %s (%s)." % [st.email, how]
		if st.method != "claude.ai":
			_cc_status.text += " This account uses API billing, not a Claude subscription; sign in again to switch."
		_cc_signin.text = "Sign in again"
		_cc_signin.disabled = false
	else:
		_cc_status.text = "Not signed in. Click \"Sign in with Claude\" to open Claude's sign-in page in your browser."
		_cc_signin.text = "Sign in with Claude"
		_cc_signin.disabled = false
	return


func _on_claude_sign_in() -> void:
	var pid := ClaudeCodeSession.start_login(_cc_path.text.strip_edges())
	if pid <= 0:
		_cc_status.text = "Could not start Claude Code. Is it installed?"
		return
	_cc_status.text = "Finish signing in in your browser (a Claude Code window shows the progress)…"
	# Poll until the login completes or the login window is closed.
	_login_poll += 1
	var my_poll := _login_poll
	var deadline := Time.get_ticks_msec() + 300000
	while Time.get_ticks_msec() < deadline and my_poll == _login_poll and is_inside_tree():
		await get_tree().create_timer(2.0).timeout
		if not OS.is_process_running(pid):
			break
		var st: Dictionary = await ClaudeCodeSession.auth_status(get_tree(), _cc_path.text.strip_edges())
		if st.get("logged_in", false) and st.get("method", "") == "claude.ai":
			break
	if my_poll == _login_poll and is_inside_tree():
		_refresh_claude_status()


# ---------------------------------------------------------------- updates

var _version_label: Label
var _update_dialog: EditorFileDialog
var _update_confirm: ConfirmationDialog
var _pending_package: Dictionary = {}


func _addon_dir() -> String:
	return get_script().resource_path.get_base_dir().get_base_dir()


func _pick_update() -> void:
	if _update_dialog == null:
		_update_dialog = EditorFileDialog.new()
		_update_dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE
		_update_dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
		_update_dialog.title = "Choose a Dradron zip"
		_update_dialog.add_filter("*.zip", "Dradron package")
		_update_dialog.file_selected.connect(_on_update_file)
		add_child(_update_dialog)
	_update_dialog.popup_file_dialog()


func _on_update_file(path: String) -> void:
	var pkg := Updater.read_package(path)
	if not pkg.ok:
		_show_update_message(str(pkg.error))
		return
	_pending_package = pkg
	if _update_confirm == null:
		_update_confirm = ConfirmationDialog.new()
		_update_confirm.title = "Install Dradron update"
		_update_confirm.ok_button_text = "Install"
		_update_confirm.confirmed.connect(_install_update)
		add_child(_update_confirm)
	var installed := Updater.installed_version(_addon_dir())
	var note := "" if pkg.version != installed else "\nThis is the version you already have; it will be reinstalled."
	_update_confirm.dialog_text = "Install Dradron %s (installed: %s)?\n\nDradron switches off for a moment, replaces its files and switches back on. Your chats and settings are kept.%s" % [pkg.version, installed, note]
	_update_confirm.popup_centered()


func _install_update() -> void:
	if _pending_package.is_empty():
		return
	var dock: Variant = plugin.get("dock") if plugin != null else null
	if dock != null and dock.get("agent") != null and dock.agent.running:
		_show_update_message("Dradron is working on a task. Stop it or wait until it finishes, then install the update.")
		return
	hide()
	Updater.start(_pending_package, _addon_dir())
	_pending_package = {}


func _show_update_message(text: String) -> void:
	var msg := AcceptDialog.new()
	msg.title = "Dradron update"
	msg.dialog_text = text
	add_child(msg)
	msg.confirmed.connect(msg.queue_free)
	msg.canceled.connect(msg.queue_free)
	msg.popup_centered()


# ---------------------------------------------------------------- tool profile

const TOOL_MODES := ["auto", "on", "off"]


func _registry() -> RefCounted:
	return plugin.get("registry") if plugin != null else null


## One row per optional tool group: Auto (listed when the project uses it), On or Off.
func _load_tool_groups() -> void:
	_tool_profile.select(1 if str(Settings.get_value("tools/profile")) == "all" else 0)
	for c in _tool_groups_grid.get_children():
		c.queue_free()
	_tool_group_modes.clear()
	var reg := _registry()
	if reg == null:
		return
	for g in reg.groups():
		if g.is_core():
			continue
		var label := Label.new()
		label.text = "%s (%d)" % [g.group_title(), reg.tools_of(g).size()]
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		label.clip_text = true
		_tool_groups_grid.add_child(label)
		var mode := OptionButton.new()
		mode.add_item("Auto")
		mode.add_item("Always")
		mode.add_item("Off")
		mode.tooltip_text = "Auto lists these tools when the project uses them. Off still leaves them reachable through find_tools."
		mode.select(maxi(0, TOOL_MODES.find(reg.group_mode(g.group_id()))))
		mode.item_selected.connect(func(_i: int) -> void: _update_tool_count())
		_tool_groups_grid.add_child(mode)
		_tool_group_modes[g.group_id()] = mode
	_update_tool_count()


func _pending_group_modes() -> Dictionary:
	var out := {}
	for id: String in _tool_group_modes:
		var mode: String = TOOL_MODES[(_tool_group_modes[id] as OptionButton).selected]
		if mode != "auto":
			out[id] = mode
	return out


func _update_tool_count() -> void:
	var reg := _registry()
	if reg == null or _tool_count == null:
		return
	var keep_profile: Variant = Settings.get_value("tools/profile")
	var keep_groups: Variant = Settings.get_value("tools/groups")
	Settings.set_value("tools/profile", "all" if _tool_profile.selected == 1 else "smart")
	Settings.set_value("tools/groups", _pending_group_modes())
	var listed: int = reg.listed_names().size()
	Settings.set_value("tools/profile", keep_profile)
	Settings.set_value("tools/groups", keep_groups)
	_tool_count.text = "%d of %d tools offered to the model; the rest are found on demand." % [listed, reg.names().size()]
	for c in _tool_groups_grid.get_children():
		if c is OptionButton:
			c.disabled = _tool_profile.selected == 1


func _save_tool_groups() -> void:
	Settings.set_value("tools/profile", "all" if _tool_profile.selected == 1 else "smart")
	Settings.set_value("tools/groups", _pending_group_modes())


# ---------------------------------------------------------------- all permissions

## One switch for every permission: on = never ask, web and push allowed; off = defaults.
func _on_allow_all_toggled(on: bool) -> void:
	if _syncing:
		return
	_syncing = true
	_auto_approve.button_pressed = on
	_auto_dangerous.button_pressed = on
	_web.button_pressed = true if on else bool(Settings.DEFAULTS["web_access"])
	_allow_push.button_pressed = on
	_require_approval.button_pressed = false if on else bool(Settings.DEFAULTS["bridge/require_approval"])
	_syncing = false


## Keeps the switch in step when the individual options are changed by hand.
func _sync_allow_all() -> void:
	if _syncing or _allow_all == null:
		return
	_syncing = true
	_allow_all.button_pressed = _auto_approve.button_pressed and _auto_dangerous.button_pressed and _web.button_pressed \
		and _allow_push.button_pressed and not _require_approval.button_pressed
	_syncing = false
