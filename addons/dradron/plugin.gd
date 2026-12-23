@tool
extends EditorPlugin
## Dradron entry point: registers settings and tools, adds the chat dock, starts the MCP bridge.

const Settings = preload("settings.gd")
const ToolRegistry = preload("tools/tool_registry.gd")
const ToolExecutor = preload("tools/tool_executor.gd")
const BridgeServer = preload("bridge/bridge_server.gd")
const MCPHttpServer = preload("bridge/mcp_http_server.gd")
const DebuggerPlugin = preload("runtime/debugger_plugin.gd")
const ChatDockScene = preload("ui/chat_dock.tscn")
const Icons = preload("ui/icons.gd")
const Migration = preload("migration.gd")

const TOOL_GROUPS := [
	preload("tools/project_tools.gd"),
	preload("tools/file_tools.gd"),
	preload("tools/scene_tools.gd"),
	preload("tools/node_tools.gd"),
	preload("tools/script_tools.gd"),
	preload("tools/run_tools.gd"),
	preload("tools/vision_tools.gd"),
	preload("tools/git_tools.gd"),
	preload("tools/web_tools.gd"),
	preload("tools/chrome_tools.gd"),
	preload("tools/web_preview_tools.gd"),
	preload("tools/node_ops_tools.gd"),
	preload("tools/scene_ops_tools.gd"),
	preload("tools/resource_tools.gd"),
	preload("tools/filesystem_tools.gd"),
	preload("tools/settings_tools.gd"),
	preload("tools/editor_tools.gd"),
	preload("tools/runtime_tools.gd"),
	preload("tools/tilemap_tools.gd"),
	preload("tools/animation_tools.gd"),
	preload("tools/build_tools.gd"),
	preload("tools/gridmap_tools.gd"),
	preload("tools/navigation_tools.gd"),
	preload("tools/shape_tools.gd"),
	preload("tools/animation_tree_tools.gd"),
	preload("tools/particles_tools.gd"),
	preload("tools/audio_tools.gd"),
	preload("tools/node_extra_tools.gd"),
	preload("tools/code_tools.gd"),
	preload("tools/import_tools.gd"),
	preload("tools/project_health_tools.gd"),
	preload("tools/export_preset_tools.gd"),
	preload("tools/csharp_tools.gd"),
	preload("tools/debugger_tools.gd"),
	preload("tools/runtime_extra_tools.gd"),
	preload("tools/threed_tools.gd"),
	preload("tools/physics_tools.gd"),
	preload("tools/git_extra_tools.gd"),
	preload("tools/asset_library_tools.gd"),
	preload("tools/multiplayer_tools.gd"),
	preload("tools/scaffold_tools.gd"),
	preload("tools/theme_tools.gd"),
	preload("tools/localization_tools.gd"),
	preload("tools/placeholder_art_tools.gd"),
	preload("tools/meta_tools.gd"),
]

const RUNTIME_AUTOLOAD := "DradronRuntime"

var registry: RefCounted
var executor: RefCounted
var bridge: Node
## Built-in MCP-over-HTTP endpoint (used by "Claude subscription" mode and HTTP MCP clients).
var mcp_http: Node
var dock: Control
## The chat lives in one of two holders: the side dock, or Dradron's own main-screen tab
## (next to 2D / 3D / Script). Switching tabs moves the same chat, so a run keeps going.
var _dock_holder: MarginContainer
var _dock_note: VBoxContainer
var _main_holder: MarginContainer
var _last_screen := "2D"
var debugger_plugin: EditorDebuggerPlugin
var _self_test: Object


func _enter_tree() -> void:
	if _is_command_line_run():
		return
	Migration.before_start()  # settings and chats from the old GodotPilot name, once
	Settings.register_all()
	registry = ToolRegistry.new()
	for group_script in TOOL_GROUPS:
		registry.register_group(group_script.new(self))
	executor = ToolExecutor.new(registry)
	executor.tool_started.connect(_on_tool_started)
	executor.tool_finished.connect(_on_tool_finished)
	scene_saved.connect(_on_scene_saved)

	debugger_plugin = DebuggerPlugin.new()
	add_debugger_plugin(debugger_plugin)

	bridge = BridgeServer.new()
	bridge.name = "DradronBridge"
	bridge.setup(registry, executor)
	add_child(bridge)

	mcp_http = MCPHttpServer.new()
	mcp_http.name = "DradronMcpHttp"
	mcp_http.setup(registry, executor)
	add_child(mcp_http)

	dock = ChatDockScene.instantiate()
	dock.name = "DradronChat"
	dock.setup(self)
	_build_holders()
	add_control_to_dock(DOCK_SLOT_RIGHT_UR, _dock_holder)
	main_screen_changed.connect(_on_main_screen_changed)

	Migration.after_start(self, RUNTIME_AUTOLOAD, _runtime_path())
	restart_bridge()
	_watch_for_updates()
	_maybe_run_self_test()


# ---------------------------------------------------------------- main-screen tab

func _has_main_screen() -> bool:
	return true


func _get_plugin_name() -> String:
	return "Dradron"


func _get_plugin_icon() -> Texture2D:
	return Icons.get_icon("pilot", int(roundf(16.0 * EditorInterface.get_editor_scale())))


func _make_visible(visible: bool) -> void:
	_tab_open = visible
	if _main_holder == null or dock == null:
		return
	_main_holder.visible = visible
	var target: Control = _main_holder if visible else _dock_holder
	if dock.get_parent() != target:
		dock.reparent(target, false)
	_dock_note.visible = visible
	if visible:
		dock.focus_prompt.call_deferred()


func _on_main_screen_changed(screen: String) -> void:
	if screen == _get_plugin_name():
		return
	_last_screen = screen
	# A tool opening a scene or script makes Godot switch to 2D / 3D / Script. If the user was
	# watching the Dradron tab, go back to it; a switch the user clicked is left alone.
	var tool_window := _tools_running > 0 or Time.get_ticks_msec() < _tool_grace_until
	var user_clicked := Time.get_ticks_msec() - _last_click_ms < 400
	if _keep_tab and tool_window and not user_clicked:
		EditorInterface.set_main_screen_editor.call_deferred(_get_plugin_name())


# While the agent's tools run, keep the Dradron tab in front if that is where the user was.
var _tab_open := false
var _keep_tab := false
var _tools_running := 0
var _tool_grace_until := 0
var _last_click_ms := -100000


func _on_tool_started(_info: Dictionary) -> void:
	if _tools_running == 0 and Time.get_ticks_msec() >= _tool_grace_until:
		_keep_tab = _tab_open
	_tools_running += 1


func _on_tool_finished(_info: Dictionary, _result: Dictionary) -> void:
	_tools_running = maxi(0, _tools_running - 1)
	# Some screen switches happen a moment after the tool returns (deferred by the editor).
	_tool_grace_until = Time.get_ticks_msec() + 1000


func _on_scene_saved(path: String) -> void:
	ToolExecutor.DiskSync.note_saved(path)


func _notification(what: int) -> void:
	# Godot checks for files changed on disk when its window gets focus and opens its dialog a
	# moment later; close it if it has nothing to report (see DiskSync.tidy_dialog).
	if what == NOTIFICATION_APPLICATION_FOCUS_IN and executor != null and is_inside_tree():
		get_tree().create_timer(0.3).timeout.connect(_tidy_disk_dialog)


func _tidy_disk_dialog() -> void:
	ToolExecutor.DiskSync.tidy_dialog()


## Remembers clicks in the editor's top bar (where the 2D / 3D / Script / Dradron buttons are),
## so a screen switch the user made is told apart from one a tool caused. Clicks in the chat
## (Approve, scrolling) do not count.
func _input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		var main_screen := EditorInterface.get_editor_main_screen()
		if main_screen != null and event.position.y < main_screen.global_position.y:
			_last_click_ms = Time.get_ticks_msec()


func _build_holders() -> void:
	var s := EditorInterface.get_editor_scale()
	_dock_holder = MarginContainer.new()
	_dock_holder.name = "Dradron"
	# Shown in the dock while the chat is open in the main-screen tab.
	_dock_note = VBoxContainer.new()
	_dock_note.alignment = BoxContainer.ALIGNMENT_CENTER
	_dock_note.visible = false
	var note := Label.new()
	note.text = "Dradron is open in its own tab at the top of the editor."
	note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note.modulate = Color(1, 1, 1, 0.6)
	_dock_note.add_child(note)
	var back := Button.new()
	back.text = "Show it here"
	back.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	back.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	back.pressed.connect(func() -> void: EditorInterface.set_main_screen_editor(_last_screen))
	_dock_note.add_child(back)
	_dock_holder.add_child(_dock_note)
	_dock_holder.add_child(dock)

	_main_holder = MarginContainer.new()
	_main_holder.name = "DradronMain"
	_main_holder.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_main_holder.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_main_holder.visible = false
	# The chat fills the main screen, with only a small edge margin.
	for side in ["margin_left", "margin_right", "margin_top", "margin_bottom"]:
		_main_holder.add_theme_constant_override(side, int(8 * s))
	EditorInterface.get_editor_main_screen().add_child(_main_holder)


# ---------------------------------------------------------------- update guard
# Importing a new Dradron zip while the editor runs makes Godot hot-reload these scripts
# into the running plugin; work that was in progress (an agent run, a waiting tool) can then
# resume inside the replaced code and crash the editor. The plugin notices its own files
# changing and asks for an editor restart instead.

const WATCHED_FILES := ["plugin.cfg", "plugin.gd", "ui/chat_dock.gd", "agent/agent_loop.gd", "tools/tool_executor.gd"]

var _addon_stamp := ""
var _update_timer: Timer


func _watch_for_updates() -> void:
	_addon_stamp = addon_stamp()
	_update_timer = Timer.new()
	_update_timer.wait_time = 2.0
	_update_timer.timeout.connect(_check_for_update)
	add_child(_update_timer)
	_update_timer.start()


## Modification times of Dradron's key files; changes when a new version is installed.
func addon_stamp() -> String:
	var dir: String = get_script().resource_path.get_base_dir()
	var parts := PackedStringArray()
	for f in WATCHED_FILES:
		parts.append(str(FileAccess.get_modified_time(dir.path_join(f))))
	return ",".join(parts)


func _check_for_update() -> void:
	if _addon_stamp == "" or addon_stamp() == _addon_stamp:
		return
	_update_timer.stop()
	push_warning("Dradron: its files changed on disk (new version installed?). Restart the editor to load it safely.")
	if dock != null and dock.has_method("on_addon_updated"):
		dock.on_addon_updated()


func _exit_tree() -> void:
	if dock != null:
		dock.shutdown()
		remove_control_from_docks(_dock_holder)
		_dock_holder.queue_free()  # frees the chat too when it is in the dock
		if is_instance_valid(_main_holder):
			_main_holder.queue_free()
		dock = null
	if bridge != null:
		bridge.stop()
		bridge.queue_free()
		bridge = null
	if mcp_http != null:
		mcp_http.stop()
		mcp_http.queue_free()
		mcp_http = null
	if debugger_plugin != null:
		remove_debugger_plugin(debugger_plugin)
		debugger_plugin = null
	if executor != null:
		executor.approval_handler = Callable()
		executor = null
	if registry != null:
		registry.clear()
		registry = null


func _runtime_path() -> String:
	return get_script().resource_path.get_base_dir().path_join("runtime/dradron_runtime.gd")


func _enable_plugin() -> void:
	if not ProjectSettings.has_setting("autoload/" + RUNTIME_AUTOLOAD):
		add_autoload_singleton(RUNTIME_AUTOLOAD, _runtime_path())


func _disable_plugin() -> void:
	if ProjectSettings.has_setting("autoload/" + RUNTIME_AUTOLOAD):
		remove_autoload_singleton(RUNTIME_AUTOLOAD)


## (Re)starts the bridge with the current settings. Returns the status line.
func restart_bridge() -> String:
	if bridge == null:
		return "stopped"
	if not bool(Settings.get_value("bridge/enabled")):
		bridge.stop()
		mcp_http.stop()
		return bridge.get_status()
	var token := str(Settings.get_value("bridge/token"))
	bridge.start(int(Settings.get_value("bridge/port")), token)
	mcp_http.start(int(Settings.get_value("bridge/http_port")), token)
	return bridge.get_status()


## True for a headless editor started from the command line (`--import`, `--export-debug`,
## `--script`...), e.g. by an export script while the real editor is open. Dradron stays
## off there: no servers, no chat (which shares its saved chats with the open editor), no
## sign-in checks. Test runs (--dradron-test) still load it.
static func _is_command_line_run() -> bool:
	if DisplayServer.get_name() != "headless":
		return false
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--dradron-test="):
			return false
	return true


## Development hook: `godot --editor --path <project> -- --dradron-test=res://tests/x.gd`
## loads that script and calls run(plugin). The test script decides when to quit.
func _maybe_run_self_test() -> void:
	if Engine.has_meta("dradron_self_test_started"):
		return  # the plugin was re-enabled during a test run
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--dradron-test="):
			var path := arg.get_slice("=", 1)
			var script: Script = load(path)
			if script == null or not script.can_instantiate():
				printerr("Dradron: test script missing or invalid: ", path)
				get_tree().quit(2)
				return
			Engine.set_meta("dradron_self_test_started", true)
			_self_test = script.new()
			_self_test.call_deferred("run", self)
			return
