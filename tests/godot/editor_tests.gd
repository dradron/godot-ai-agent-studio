@tool
extends RefCounted
## In-editor integration tests for the Dradron tools. Run with:
##   node scripts/godot-test.mjs editor_tests.gd
## The plugin loads this via --dradron-test and calls run(plugin).

var plugin: EditorPlugin
var passes := 0
var failures: Array[String] = []


func run(p: EditorPlugin) -> void:
	plugin = p
	for i in 10:
		await plugin.get_tree().process_frame
	var efs := EditorInterface.get_resource_filesystem()
	while efs.is_scanning():
		await plugin.get_tree().process_frame
	print("\n=== Dradron editor tests (Godot %s) ===" % Engine.get_version_info().string)
	await _test_registry()
	await _test_paths()
	await _test_project_and_docs()
	await _test_scene_and_nodes()
	await _test_undo_redo()
	await _test_scripts()
	await _test_files()
	await _test_signals_and_instances()
	await _test_git()
	await _test_web()
	await _test_web_pages()
	await _test_approval()
	await _test_logs_and_capture()
	print("\n=== %d passed, %d failed ===" % [passes, failures.size()])
	for f in failures:
		print("FAILED: ", f)
	plugin.get_tree().quit(1 if not failures.is_empty() else 0)


# ---------------------------------------------------------------- helpers

func t(tool_name: String, args: Dictionary = {}) -> Dictionary:
	return await plugin.executor.execute(tool_name, args, "mcp")


func check(cond: bool, what: String, detail: Variant = null) -> void:
	if cond:
		passes += 1
		print("  ok   ", what)
	else:
		failures.append(what + ("" if detail == null else "  -> " + str(detail)))
		print("  FAIL ", what, "" if detail == null else "  -> " + str(detail))


func ok(r: Dictionary, what: String) -> bool:
	check(r.get("ok", false), what, r.get("error"))
	return r.get("ok", false)


func root() -> Node:
	return EditorInterface.get_edited_scene_root()


func scene_history() -> UndoRedo:
	var ur := plugin.get_undo_redo()
	return ur.get_history_undo_redo(ur.get_object_history_id(root()))


func global_history() -> UndoRedo:
	var ur := plugin.get_undo_redo()
	return ur.get_history_undo_redo(EditorUndoRedoManager.GLOBAL_HISTORY)


# ---------------------------------------------------------------- tests

func _test_registry() -> void:
	print("\n-- registry")
	var names: Array = plugin.registry.names()
	for required in ["get_project_info", "list_files", "read_file", "write_file", "get_open_scene", "open_scene",
			"create_scene", "save_scene", "add_node", "remove_node", "rename_node", "reparent_node",
			"duplicate_node", "get_node_properties", "set_node_property", "instance_scene", "create_script",
			"attach_script", "connect_signal", "get_class_docs", "run_project", "run_current_scene",
			"stop_project", "get_output_log", "validate_script", "capture_viewport", "get_selection", "set_selection"]:
		check(required in names, "tool registered: " + required)
	for d in plugin.registry.list_all():
		check(d.kind in ["read", "write"] and d.input_schema.get("type") == "object" and d.description != "", "schema ok: " + d.name)
	var bad: Dictionary = await t("add_node", {})
	check(not bad.ok and "missing required" in bad.error, "missing argument rejected", bad.error)
	var unknown: Dictionary = await t("no_such_tool", {})
	check(not unknown.ok, "unknown tool rejected")


func _test_paths() -> void:
	print("\n-- path validation")
	for p in ["res://../outside.txt", "C:/Windows/win.ini", "/etc/passwd", "res://a/../../b.txt", "user://x.txt"]:
		var r: Dictionary = await t("read_file", {"path": p})
		check(not r.ok, "read rejected: " + p, r.get("error"))
	var r2: Dictionary = await t("write_file", {"path": "res://.godot/evil.cfg", "content": "x"})
	check(not r2.ok, "write into .godot rejected")
	var r3: Dictionary = await t("write_file", {"path": "res://addons/dradron/plugin.gd", "content": "x"})
	check(not r3.ok, "write into the addon rejected")
	var r4: Dictionary = await t("write_file", {"path": "res://evil.exe", "content": "x"})
	check(not r4.ok, "binary extension rejected")


func _test_project_and_docs() -> void:
	print("\n-- project info and docs")
	var info: Dictionary = await t("get_project_info")
	if ok(info, "get_project_info"):
		check(info.result.name == "Dradron Demo", "project name", info.result.name)
		check(info.result.autoloads.has("DradronRuntime"), "autoloads listed")
		check(str(info.result.godot_version).begins_with("4."), "godot version")
	var docs: Dictionary = await t("get_class_docs", {"class_name": "CharacterBody2D"})
	if ok(docs, "get_class_docs CharacterBody2D"):
		var joined := " ".join(docs.result.methods)
		check(joined.contains("move_and_slide()"), "move_and_slide documented")
		check(docs.result.inherits.has("PhysicsBody2D"), "inheritance chain")
	var inh: Dictionary = await t("get_class_docs", {"class_name": "Sprite2D", "include_inherited": true, "filter": "position"})
	check(inh.ok and inh.result.properties.any(func(p: Dictionary) -> bool: return p.name == "position"), "inherited filter finds position")
	var renamed: Dictionary = await t("get_class_docs", {"class_name": "KinematicBody2D"})
	check(not renamed.ok and renamed.result.godot4_name == "CharacterBody2D", "Godot 3 name maps to Godot 4", renamed.get("result"))
	var typo: Dictionary = await t("get_class_docs", {"class_name": "CharacterBody2d"})
	check(not typo.ok and "CharacterBody2D" in typo.result.did_you_mean, "typo suggests the right class", typo.get("result"))


func _test_scene_and_nodes() -> void:
	print("\n-- scenes and nodes")
	var none: Dictionary = await t("add_node", {"type": "Node2D"})
	if root() == null:
		check(not none.ok, "add_node without a scene fails cleanly")
	var cs: Dictionary = await t("create_scene", {"path": "res://test/player.tscn", "root_type": "CharacterBody2D", "root_name": "Player"})
	ok(cs, "create_scene")
	check(root() != null and root().scene_file_path == "res://test/player.tscn", "created scene is open")
	var dup: Dictionary = await t("create_scene", {"path": "res://test/player.tscn", "root_type": "Node2D"})
	check(not dup.ok, "create_scene refuses to overwrite")
	var bad_type: Dictionary = await t("create_scene", {"path": "res://test/x.tscn", "root_type": "Resource"})
	check(not bad_type.ok, "create_scene rejects non-Node root")

	var shape: Dictionary = await t("add_node", {"type": "CollisionShape2D", "properties": {"shape": {"_type": "RectangleShape2D", "size": [32, 48]}}})
	ok(shape, "add_node CollisionShape2D with inline shape")
	var sprite: Dictionary = await t("add_node", {"type": "Sprite2D", "name": "Sprite", "properties": {"texture": "res://icon.svg", "modulate": "#ff8800", "position": [0, -4]}})
	ok(sprite, "add_node Sprite2D with texture")
	var cam: Dictionary = await t("add_node", {"parent": ".", "type": "Camera2D", "properties": {"zoom": {"x": 2, "y": 2}, "position_smoothing_enabled": true}})
	ok(cam, "add_node Camera2D")
	var bad_prop: Dictionary = await t("add_node", {"type": "Sprite2D", "properties": {"position": "nope"}})
	check(not bad_prop.ok, "bad property value rejected", bad_prop.error)
	var bad_class: Dictionary = await t("add_node", {"type": "KinematicBody2D"})
	check(not bad_class.ok, "Godot 3 class rejected")
	check(root().get_child_count() == 3, "three children", root().get_child_count())

	var cshape := root().get_node_or_null("CollisionShape2D") as CollisionShape2D
	check(cshape != null and cshape.shape is RectangleShape2D and cshape.shape.size == Vector2(32, 48), "shape created with size")
	check(cshape != null and cshape.owner == root(), "new node owned by scene root")
	var spr := root().get_node_or_null("Sprite") as Sprite2D
	check(spr != null and spr.texture != null and spr.modulate.is_equal_approx(Color("#ff8800")), "sprite texture and color")

	var props: Dictionary = await t("get_node_properties", {"path": "CollisionShape2D", "filter": "shape"})
	if ok(props, "get_node_properties"):
		var entry: Dictionary = props.result.properties.filter(func(p: Dictionary) -> bool: return p.name == "shape")[0]
		check(entry.value._type == "RectangleShape2D" and entry.value.size == [32.0, 48.0], "inline shape reported", entry.value)
	var changed: Dictionary = await t("get_node_properties", {"path": "Sprite", "changed_only": true})
	check(changed.ok and changed.result.properties.size() >= 2 and changed.result.properties.size() < 10, "changed_only filters", changed.result.properties.size() if changed.ok else changed.error)

	var set1: Dictionary = await t("set_node_property", {"path": ".", "property": "position", "value": [100, 50]})
	ok(set1, "set_node_property position")
	check(root().position == Vector2(100, 50), "position applied")
	var set2: Dictionary = await t("set_node_property", {"path": "Player/Sprite", "properties": {"visible": false, "position:y": 12, "z_index": 3}})
	ok(set2, "set several properties incl. indexed")
	check(not spr.visible and spr.position.y == 12 and spr.z_index == 3, "multi-set applied")
	var set_enum: Dictionary = await t("set_node_property", {"path": ".", "property": "motion_mode", "value": "Floating"})
	ok(set_enum, "enum by name")
	check((root() as CharacterBody2D).motion_mode == CharacterBody2D.MOTION_MODE_FLOATING, "enum value applied")
	var set_bad: Dictionary = await t("set_node_property", {"path": ".", "property": "not_a_prop", "value": 1})
	check(not set_bad.ok, "unknown property rejected")
	# A child named like the root must be reachable by its name.
	await t("add_node", {"type": "Node2D", "name": "Player"})
	var same: Dictionary = await t("set_node_property", {"path": "Player", "property": "visible", "value": false})
	check(same.ok and same.result.path == "Player" and root().visible and not root().get_node("Player").visible, "child named like the root wins", same.get("result"))
	await t("remove_node", {"path": "Player"})
	var missing: Dictionary = await t("set_node_property", {"path": "Nope", "property": "visible", "value": true})
	check(not missing.ok and "not found" in missing.error, "missing node reported")

	var tree: Dictionary = await t("get_open_scene")
	if ok(tree, "get_open_scene"):
		var kids: Array = tree.result.tree.children
		check(kids.size() == 3 and kids[0].path == "CollisionShape2D", "tree lists children with paths", kids.map(func(k: Dictionary) -> String: return k.path))
		check(tree.result.tree.props.has("position"), "tree shows changed props")

	var sel: Dictionary = await t("set_selection", {"paths": ["Sprite", "Camera2D"]})
	ok(sel, "set_selection")
	var got: Dictionary = await t("get_selection")
	check(got.ok and got.result.selected.size() == 2, "get_selection", got.get("result"))

	var save: Dictionary = await t("save_scene")
	ok(save, "save_scene")
	var text := FileAccess.get_file_as_string("res://test/player.tscn")
	check(text.contains("RectangleShape2D") and text.contains("Camera2D"), "saved file contains nodes")


func _test_undo_redo() -> void:
	print("\n-- undo / redo")
	var r := root()
	var hist := scene_history()
	var before := r.get_child_count()
	await t("add_node", {"type": "Node2D", "name": "Temp"})
	check(r.has_node("Temp"), "Temp added")
	hist.undo()
	check(not r.has_node("Temp"), "undo removes added node")
	hist.redo()
	check(r.has_node("Temp") and r.get_node("Temp").owner == r, "redo re-adds with owner")

	await t("rename_node", {"path": "Temp", "new_name": "Renamed"})
	check(r.has_node("Renamed"), "rename")
	hist.undo()
	check(r.has_node("Temp"), "undo rename")
	hist.redo()

	var child: Dictionary = await t("add_node", {"parent": "Renamed", "type": "Marker2D", "name": "Mark"})
	ok(child, "nested add")
	var dupr: Dictionary = await t("duplicate_node", {"path": "Renamed", "new_name": "Copy"})
	ok(dupr, "duplicate_node")
	check(r.has_node("Copy/Mark") and r.get_node("Copy/Mark").owner == r, "duplicate keeps children owned")
	hist.undo()
	check(not r.has_node("Copy"), "undo duplicate")
	hist.redo()

	var rep: Dictionary = await t("reparent_node", {"path": "Copy", "new_parent": "Renamed"})
	ok(rep, "reparent_node")
	check(r.has_node("Renamed/Copy/Mark") and r.get_node("Renamed/Copy/Mark").owner == r, "reparent keeps owners")
	hist.undo()
	check(r.has_node("Copy") and r.get_node("Copy").owner == r and r.get_node("Copy/Mark").owner == r, "undo reparent restores owners")
	var self_rep: Dictionary = await t("reparent_node", {"path": "Renamed", "new_parent": "Renamed/Mark"})
	check(not self_rep.ok, "reparent into own child rejected")

	var rem: Dictionary = await t("remove_node", {"path": "Renamed"})
	ok(rem, "remove_node")
	check(not r.has_node("Renamed"), "removed")
	hist.undo()
	check(r.has_node("Renamed/Mark") and r.get_node("Renamed/Mark").owner == r, "undo remove restores subtree with owners")
	var rem_root: Dictionary = await t("remove_node", {"path": "."})
	check(not rem_root.ok, "removing root rejected")

	var pos: Vector2 = r.position
	await t("set_node_property", {"path": ".", "property": "position", "value": [7, 8]})
	hist.undo()
	check(r.position == pos, "undo set_node_property")

	await t("remove_node", {"path": "Renamed"})
	await t("remove_node", {"path": "Copy"})
	check(r.get_child_count() == before, "cleanup back to original child count", r.get_child_count())


func _test_scripts() -> void:
	print("\n-- scripts")
	var cs: Dictionary = await t("create_script", {"path": "res://test/player.gd", "template": "topdown_2d", "attach_to": "."})
	ok(cs, "create_script topdown_2d + attach")
	check(cs.ok and cs.result.valid, "template is valid", cs.get("result"))
	check(root().get_script() != null and root().get_script().resource_path == "res://test/player.gd", "script attached")
	scene_history().undo()
	check(root().get_script() == null, "undo attach")
	scene_history().redo()
	for tpl in ["default", "empty", "platformer_2d"]:
		var r: Dictionary = await t("create_script", {"path": "res://test/tpl_%s.gd" % tpl, "template": tpl, "extends": "CharacterBody2D" if tpl != "default" else "Node2D"})
		check(r.ok and r.result.valid, "template valid: " + tpl, r)
	var r3d: Dictionary = await t("create_script", {"path": "res://test/tpl_3d.gd", "template": "character_3d"})
	check(r3d.ok and r3d.result.valid, "template valid: character_3d", r3d)

	var bad: Dictionary = await t("validate_script", {"source": "extends Node\n\nfunc _ready() -> void:\n\tvar x := undefined_name + 1\n"})
	if ok(bad, "validate_script on source"):
		check(not bad.result.valid and bad.result.errors.size() > 0 and bad.result.errors[0].line == 4, "error reported on line 4", bad.result)
	var good: Dictionary = await t("validate_script", {"path": "res://test/player.gd"})
	check(good.ok and good.result.valid, "existing script validates", good)

	var broken: Dictionary = await t("create_script", {"path": "res://test/broken.gd", "content": "extends Node\nfunc _ready(:\n", "attach_to": "Sprite"})
	check(not broken.ok and FileAccess.file_exists("res://test/broken.gd"), "broken script created but not attached", broken.get("error"))
	var attach_bad: Dictionary = await t("attach_script", {"node_path": "Sprite", "script_path": "res://test/player.gd"})
	check(not attach_bad.ok, "attaching a CharacterBody2D script to a Sprite2D is rejected", attach_bad.get("error"))


func _test_files() -> void:
	print("\n-- files")
	var w: Dictionary = await t("write_file", {"path": "res://test/notes.txt", "content": "one\ntwo\nthree\n"})
	ok(w, "write_file new")
	var r: Dictionary = await t("read_file", {"path": "res://test/notes.txt", "start_line": 2, "end_line": 3})
	check(r.ok and r.result.content == "2: two\n3: three", "read_file range", r.get("result"))
	await t("write_file", {"path": "res://test/notes.txt", "content": "changed"})
	check(FileAccess.get_file_as_string("res://test/notes.txt") == "changed", "overwrite")
	global_history().undo()
	check(FileAccess.get_file_as_string("res://test/notes.txt") == "one\ntwo\nthree\n", "undo restores previous content")
	global_history().undo()
	check(not FileAccess.file_exists("res://test/notes.txt"), "undo of creation deletes the file")
	global_history().redo()
	check(FileAccess.file_exists("res://test/notes.txt"), "redo recreates")
	var l: Dictionary = await t("list_files", {"extensions": ["tscn", "gd"]})
	if ok(l, "list_files"):
		check("res://test/player.tscn" in l.result.files and "res://test/player.gd" in l.result.files, "list contains test files")
		check(not l.result.files.any(func(f: String) -> bool: return f.begins_with("res://addons/")), "addons excluded by default")
	var g: Dictionary = await t("list_files", {"glob": "*player*"})
	check(g.ok and g.result.files.size() >= 2, "glob filter", g.get("result"))

	# Dotfiles and other extension-less text files.
	FileAccess.open("res://.gitignore", FileAccess.WRITE).store_string("# Godot\n.godot/\n")
	var gi: Dictionary = await t("read_file", {"path": "res://.gitignore"})
	check(gi.ok and gi.result.content.contains(".godot/"), "read_file works on .gitignore", gi.get("error"))
	var listed: Dictionary = await t("list_files", {"recursive": false})
	check(listed.ok and "res://.gitignore" in listed.result.files, "list_files shows dotfiles", listed.get("result"))
	var app: Dictionary = await t("edit_file", {"path": "res://.gitignore", "append": "addons/dradron/"})
	ok(app, "edit_file append to .gitignore")
	check(FileAccess.get_file_as_string("res://.gitignore") == "# Godot\n.godot/\naddons/dradron/\n", "appended on its own line", FileAccess.get_file_as_string("res://.gitignore"))
	global_history().undo()
	check(FileAccess.get_file_as_string("res://.gitignore") == "# Godot\n.godot/\n", "undo removes the appended line")
	var rep: Dictionary = await t("edit_file", {"path": "res://.gitignore", "old_text": ".godot/", "new_text": ".godot/\n*.tmp"})
	check(rep.ok and FileAccess.get_file_as_string("res://.gitignore").contains("*.tmp"), "edit_file replace", rep.get("error"))
	var missing_text: Dictionary = await t("edit_file", {"path": "res://.gitignore", "old_text": "nope", "new_text": "x"})
	check(not missing_text.ok and "not found" in missing_text.error, "edit_file reports text not found")
	FileAccess.open("res://test/dupe.txt", FileAccess.WRITE).store_string("a\na\n")
	var dupe: Dictionary = await t("edit_file", {"path": "res://test/dupe.txt", "old_text": "a", "new_text": "b"})
	check(not dupe.ok and "2 times" in dupe.error, "ambiguous edit refused")
	var all: Dictionary = await t("edit_file", {"path": "res://test/dupe.txt", "old_text": "a", "new_text": "b", "replace_all": true})
	check(all.ok and FileAccess.get_file_as_string("res://test/dupe.txt") == "b\nb\n", "replace_all")
	var newfile: Dictionary = await t("edit_file", {"path": "res://.editorconfig", "append": "root = true"})
	check(newfile.ok and newfile.result.created, "append creates a missing file")
	var lic: Dictionary = await t("write_file", {"path": "res://LICENSE", "content": "MIT\n"})
	check(lic.ok, "write_file works on files without an extension", lic.get("error"))
	var img: Dictionary = await t("read_file", {"path": "res://icon.svg.import"})
	check(img.ok, "text metadata (.import) is still readable", img.get("error"))
	var imp: Dictionary = await t("write_file", {"path": "res://icon.svg.import", "content": "x"})
	check(not imp.ok, "writing .import files refused")
	var git: Dictionary = await t("write_file", {"path": "res://.git/config", "content": "x"})
	check(not git.ok, "writing inside .git refused")
	var png := Image.create(2, 2, false, Image.FORMAT_RGBA8)
	png.save_png("res://test/pixel.png")
	var bin: Dictionary = await t("read_file", {"path": "res://test/pixel.png"})
	check(not bin.ok and "binary" in bin.error, "binary files refused")
	FileAccess.open("res://test/blob.dat", FileAccess.WRITE).store_buffer(PackedByteArray([1, 0, 2, 0]))
	var blob: Dictionary = await t("read_file", {"path": "res://test/blob.dat"})
	check(not blob.ok and "binary" in blob.error, "unknown binary detected by content")

	# New assets are imported so the game can load them (no "No loader found").
	var svg := "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"64\" height=\"64\"><circle cx=\"32\" cy=\"32\" r=\"28\" fill=\"#e84\"/></svg>\n"
	var ws: Dictionary = await t("write_file", {"path": "res://test/icon_auto.svg", "content": svg})
	check(ws.ok and str(ws.result.get("hint", "")).contains("refresh_filesystem"), "writing an asset hints at importing it", ws.get("result"))
	var deadline := Time.get_ticks_msec() + 20000
	while not FileAccess.file_exists("res://test/icon_auto.svg.import") and Time.get_ticks_msec() < deadline:
		await plugin.get_tree().process_frame
	check(FileAccess.file_exists("res://test/icon_auto.svg.import"), "a new SVG is imported automatically")
	await t("write_file", {"path": "res://test/icon_tool.svg", "content": svg})
	var rf: Dictionary = await t("refresh_filesystem", {"paths": ["res://test/icon_tool.svg"]})
	if ok(rf, "refresh_filesystem"):
		var e: Dictionary = rf.result.files[0]
		check(e.imported and e.loadable and e.type.contains("Texture"), "refresh_filesystem imports and confirms the asset loads", e)
	var tex := load("res://test/icon_tool.svg") as Texture2D
	check(tex != null and tex.get_width() == 64, "the imported SVG loads as a 64x64 texture")

	# A script edited on disk must be picked up by the editor's cached resource.
	await t("write_file", {"path": "res://test/player.gd", "content": FileAccess.get_file_as_string("res://test/player.gd") + "\nfunc ping() -> String:\n\treturn \"pong\"\n"})
	check((load("res://test/player.gd") as Script).source_code.contains("func ping()"), "cached script refreshed after write")


func _test_signals_and_instances() -> void:
	print("\n-- signals, instancing, main scene")
	var area: Dictionary = await t("add_node", {"type": "Area2D", "name": "Hitbox"})
	ok(area, "add Area2D")
	var c: Dictionary = await t("connect_signal", {"source": "Hitbox", "signal": "body_entered", "target": ".", "method": "_on_hitbox_body_entered"})
	ok(c, "connect_signal")
	check(c.ok and c.result.has("warning"), "missing method warned")
	check(root().get_node("Hitbox").is_connected("body_entered", Callable(root(), "_on_hitbox_body_entered")), "signal connected")
	var again: Dictionary = await t("connect_signal", {"source": "Hitbox", "signal": "body_entered", "target": ".", "method": "_on_hitbox_body_entered"})
	check(not again.ok, "double connect rejected")
	var bad_sig: Dictionary = await t("connect_signal", {"source": "Hitbox", "signal": "nope", "target": ".", "method": "x"})
	check(not bad_sig.ok and bad_sig.result.available.has("body_entered"), "unknown signal lists alternatives")
	scene_history().undo()
	check(not root().get_node("Hitbox").is_connected("body_entered", Callable(root(), "_on_hitbox_body_entered")), "undo disconnects")
	await t("save_scene")

	var main: Dictionary = await t("create_scene", {"path": "res://test/main.tscn", "root_type": "Node2D"})
	ok(main, "create main scene")
	check(root().name == "Main", "root named from file")
	var inst: Dictionary = await t("instance_scene", {"scene_path": "res://test/player.tscn", "properties": {"position": [200, 100]}})
	ok(inst, "instance_scene")
	var p := root().get_node_or_null("Player")
	check(p != null and p.scene_file_path == "res://test/player.tscn" and p.owner == root(), "instance added with owner")
	check(p != null and p.get_node("Sprite").owner == p, "instance internals keep their owner")
	var self_inst: Dictionary = await t("instance_scene", {"scene_path": "res://test/main.tscn"})
	check(not self_inst.ok, "self-instancing rejected")
	ok(await t("save_scene"), "save main")
	var ms: Dictionary = await t("set_main_scene", {"path": "res://test/main.tscn"})
	ok(ms, "set_main_scene")
	check(ProjectSettings.get_setting("application/run/main_scene") == "res://test/main.tscn", "main scene set")
	var open: Dictionary = await t("open_scene", {"path": "res://test/player.tscn"})
	ok(open, "open_scene")
	check(root().scene_file_path == "res://test/player.tscn", "player scene active again")


func _test_git() -> void:
	print("\n-- git")
	var root := ProjectSettings.globalize_path("res://")
	var no_repo: Dictionary = await t("git_status")
	check(not no_repo.ok and "not inside a git repository" in no_repo.error, "no repo: clear error", no_repo.get("error"))
	var out: Array = []
	OS.execute("git", ["-C", root, "init", "-q", "-b", "main"], out, true)
	OS.execute("git", ["-C", root, "config", "user.name", "Dradron Test"], out, true)
	OS.execute("git", ["-C", root, "config", "user.email", "test@example.com"], out, true)
	FileAccess.open("res://.gitignore", FileAccess.WRITE).store_string(".godot/\n")
	var st: Dictionary = await t("git_status")
	if ok(st, "git_status"):
		check(st.result.branch == "main" and st.result.untracked.has("project.godot"), "untracked files listed", st.result)
	FileAccess.open("res://notes_git.txt", FileAccess.WRITE).store_string("hello\n")
	var c1: Dictionary = await t("git_commit", {"message": "Add notes", "paths": ["res://notes_git.txt", "res://.gitignore"]})
	if ok(c1, "git_commit with paths"):
		check(c1.result.committed and c1.result.files.size() == 2 and c1.result.commit.contains("Add notes"), "only the given paths committed", c1.result)
	var st2: Dictionary = await t("git_status")
	check(st2.ok and not st2.result.untracked.has("notes_git.txt") and st2.result.untracked.has("project.godot"), "other files left uncommitted")
	FileAccess.open("res://notes_git.txt", FileAccess.WRITE).store_string("hello\nworld\n")
	var d: Dictionary = await t("git_diff")
	check(d.ok and d.result.diff.contains("+world"), "git_diff shows the change", d.get("result"))
	var c2: Dictionary = await t("git_commit", {"message": "Commit the rest"})
	check(c2.ok and c2.result.committed, "git_commit stages everything by default", c2.get("result"))
	var st3: Dictionary = await t("git_status")
	check(st3.ok and st3.result.clean, "working tree clean after commit", st3.get("result"))
	var nothing: Dictionary = await t("git_commit", {"message": "Empty"})
	check(nothing.ok and not nothing.result.committed, "nothing to commit is reported", nothing.get("result"))
	var glog: Dictionary = await t("git_log", {"count": 5})
	check(glog.ok and glog.result.commits.size() == 2 and glog.result.commits[0].contains("Commit the rest"), "git_log", glog.get("result"))
	var bad: Dictionary = await t("git_commit", {"message": "x", "paths": ["res://../outside"]})
	check(not bad.ok, "paths outside the project refused")
	var Settings = load("res://addons/dradron/settings.gd")
	var off: Dictionary = await t("git_push")
	check(not off.ok and "turned off" in off.error, "push is off by default", off.get("error"))
	var remote_dir := OS.get_cache_dir().path_join("dradron_test_remote_%d.git" % Time.get_ticks_usec())
	OS.execute("git", ["init", "-q", "--bare", remote_dir], out, true)
	OS.execute("git", ["-C", root, "remote", "add", "origin", remote_dir], out, true)
	Settings.set_value("git/allow_push", true)
	var pushed: Dictionary = await t("git_push")
	check(pushed.ok and pushed.result.pushed, "push works once allowed", pushed.get("error"))
	var remote_log: Array = []
	OS.execute("git", ["-C", remote_dir, "log", "--oneline", "main"], remote_log, true)
	check("\n".join(PackedStringArray(remote_log)).contains("Commit the rest"), "the commit reached the remote", remote_log)
	Settings.set_value("git/allow_push", false)


func _test_web() -> void:
	print("\n-- web")
	var Settings = load("res://addons/dradron/settings.gd")
	var web = load("res://addons/dradron/tools/web_tools.gd")
	var txt: String = web.html_to_text("<html><head><title>T</title><style>x{}</style></head><body><h1>Hi</h1><p>a &amp; b<br>c</p><script>evil()</script><ul><li>one</li></ul></body></html>")
	check(txt.contains("Hi") and txt.contains("a & b\nc") and txt.contains("- one") and not txt.contains("evil"), "HTML turned into readable text", txt)
	var local: Dictionary = await t("fetch_url", {"url": "http://127.0.0.1:6550/"})
	check(not local.ok and "Local network" in local.error, "local addresses are not fetched")
	var page: Dictionary = await t("fetch_url", {"url": "https://example.com/"})
	check(page.ok and page.result.title.contains("Example") and page.result.text.contains("domain"), "fetch_url reads a real page", page.get("error") if not page.ok else page.result.title)
	Settings.set_value("web_access", false)
	var blocked: Dictionary = await t("fetch_url", {"url": "https://example.com/"})
	check(not blocked.ok and "turned off" in blocked.error, "web access can be turned off")
	Settings.set_value("web_access", true)

	print("\n-- chrome profiles")
	var chrome = load("res://addons/dradron/tools/chrome_tools.gd")
	var state := {"profile": {"last_used": "Profile 2", "info_cache": {
		"Default": {"name": "Personal", "user_name": "me@example.com"},
		"Profile 2": {"name": "Work", "user_name": "dev@studio.example"},
	}}}
	var profiles: Array = chrome.parse_profiles(state)
	check(profiles.size() == 2 and profiles[0].folder == "Default" and profiles[1].last_used, "profiles read from Local State", profiles)
	check(chrome.match_profile(profiles, "work").get("folder") == "Profile 2", "a profile is found by its name")
	check(chrome.match_profile(profiles, "ME@example.com").get("folder") == "Default", "a profile is found by its account")
	check(chrome.match_profile(profiles, "profile 2").get("name") == "Work", "a profile is found by its folder")
	check(chrome.match_profile(profiles, "nope").is_empty(), "an unknown profile matches nothing")
	check(chrome.parse_profiles({}).is_empty(), "no Local State, no profiles")
	Settings.set_value("browser_control", false)
	var off: Dictionary = await t("open_chrome", {"profile": "Work"})
	check(not off.ok and "turned off" in off.error, "open_chrome needs browser control")
	Settings.set_value("browser_control", true)
	var bad_url: Dictionary = await t("open_chrome", {"url": "file:///C:/secret.txt"})
	check(not bad_url.ok, "open_chrome refuses non-web URLs", bad_url.get("error"))
	Settings.set_value("browser_control", false)


const THREE_IMPORTS := """<script type="importmap">{"imports":{"three":"https://cdn.jsdelivr.net/npm/three@0.170.0/build/three.module.js","three/addons/":"https://cdn.jsdelivr.net/npm/three@0.170.0/examples/jsm/"}}</script>"""
const PAGE := "<!DOCTYPE html><html><head><style>body{margin:0}canvas{display:block}</style>%s</head><body><script type=\"module\" src=\"./main.js\"></script></body></html>"


## Pixel of a preview_web_page screenshot at a relative position.
func _pixel(r: Dictionary, x: float, y: float) -> Color:
	var img := Image.new()
	if not r.has("images") or img.load_png_from_buffer(Marshalls.base64_to_raw(r.images[0].data)) != OK:
		return Color.TRANSPARENT
	return img.get_pixel(int(img.get_width() * x), int(img.get_height() * y))


func _http(url: String, headers: PackedStringArray = []) -> Array:
	var req := HTTPRequest.new()
	plugin.add_child(req)
	req.request(url, headers)
	var r: Array = await req.request_completed
	req.queue_free()
	return r


func _test_web_pages() -> void:
	print("\n-- web pages (three.js, WebGL)")
	var Web = load("res://addons/dradron/tools/web_preview_tools.gd")
	var Http = load("res://addons/dradron/bridge/mcp_http_server.gd")
	check(Http.web_res_path("/web/k/a%20b/x.js", "k") == "res://a b/x.js", "web path is decoded")
	check(Http.web_res_path("/web/k/a/", "k") == "res://a/index.html", "a folder serves its index.html")
	for bad: String in ["/web/x/a.js", "/web//a.js", "/web/k/../a.js", "/web/k/%2e%2e/a.js", "/web/k/.godot/x", "/web/k/a%5C..%5Cb", "/web/k/C:/x", "/web/k//etc/x"]:
		check(Http.web_res_path(bad, "k") == "", "not served: " + bad)
	check(Http.web_res_path("/web//a.js", "") == "", "nothing is served without a key")
	check(Http.loopback_host("127.0.0.1:6551") and Http.loopback_host("[::1]:80") and not Http.loopback_host("evil.example:6551"), "only loopback hosts")
	var parsed: Array = Web.parse_console("[1:2:3/4.5:INFO:CONSOLE:7] \"Uncaught Error: a\nb\", source: http://h/w/main.js?v=1 (7)\n[1:2:WARNING:x.cc] no\n[1:2:INFO:CONSOLE:0] \"GL Driver Message\", source: http://h/w/ (0)\n[1:2:INFO:CONSOLE:1] \"hi\", source: http://h/w/i.html (1)\n[1:2:INFO:CONSOLE:1] \"hi\", source: http://h/w/i.html (1)\n", "http://h/w/", "res://w")
	check(parsed == ["Uncaught Error: a\nb (res://w/main.js:7)", "hi (res://w/i.html:1) [x2]"], "console log parsed", parsed)

	for topic in ["web", "three.js"]:
		var g: Dictionary = await t("get_godot_guidelines", {"topics": [topic]})
		check(g.ok and "OrthographicCamera" in g.result.guidelines, "guidelines for " + topic)
	check(not (await t("preview_web_page", {"path": "res://project.godot"})).ok, "only .html files are previewed")
	check(not (await t("preview_web_page", {"path": "res://nope.html"})).ok, "a missing page is reported")

	var dir := "res://web test/app"
	ok(await t("write_file", {"path": dir + "/.gdignore", "content": ""}), "empty .gdignore written")
	ok(await t("write_file", {"path": dir + "/index.html", "content": PAGE % ""}), "html written in an ignored folder")
	ok(await t("write_file", {"path": dir + "/main.js", "content": """
import './gone.js';"""}), "js written")
	check(Web.has_web_page("res://", 2), "the tool is listed once the project has a page")

	var server: Node = plugin.mcp_http
	if not server.is_listening():
		server.start(16551, "test-token")
	var url: String = server.web_url(dir + "/main.js")
	var got: Array = await _http(url)
	check(got[1] == 200 and "gone.js" in (got[3] as PackedByteArray).get_string_from_utf8(), "project file served over http", got[1])
	check((await _http(url, ["Host: evil.example"]))[1] == 403, "foreign Host refused")
	check((await _http(url, ["Origin: https://evil.example"]))[1] == 403, "foreign Origin refused")
	check((await _http(url.replace(server.web_key, "0123")))[1] == 404, "wrong key refused")
	var big := PackedByteArray()
	big.resize(12 * 1024 * 1024)
	big.fill(7)
	var f := FileAccess.open(dir + "/big.bin", FileAccess.WRITE)
	f.store_buffer(big)
	f.close()
	var large: Array = await _http(server.web_url(dir + "/big.bin"))
	check(large[1] == 200 and large[3] == big, "a 12 MB binary file arrives intact")

	if Web.browser_exe() == "":
		print("  skip  no browser for page previews")
	else:
		var page := {"path": dir + "/index.html", "width": 640, "height": 400}
		var gone: Dictionary = await t("preview_web_page", page)
		check(gone.ok and gone.result.get("missing_files", []) == [dir + "/gone.js"], "missing module reported", gone)

		await t("write_file", {"path": dir + "/main.js", "content": """
const c = document.createElement('canvas'); c.width = innerWidth; c.height = innerHeight; document.body.append(c);
const gl = c.getContext('webgl2');
const sh = (t, s) => { const o = gl.createShader(t); gl.shaderSource(o, s); gl.compileShader(o); return o; };
const p = gl.createProgram();
gl.attachShader(p, sh(gl.VERTEX_SHADER, `#version 300 es
void main() { gl_Position = vec4(vec2((gl_VertexID << 1) & 2, gl_VertexID & 2) * 2.0 - 1.0, 0, 1); }`));
gl.attachShader(p, sh(gl.FRAGMENT_SHADER, `#version 300 es
precision highp float; out vec4 o; void main() { o = vec4(0, 1, 0, 1); }`));
gl.linkProgram(p); gl.useProgram(p); gl.drawArrays(gl.TRIANGLES, 0, 3);
console.log('size ' + innerWidth + 'x' + innerHeight + ' ' + location.search);
undefinedFunction();"""})
		page["query"] = "level=2"
		var raw: Dictionary = await t("preview_web_page", page)
		check(raw.ok and _pixel(raw, 0.02, 0.02).is_equal_approx(Color.GREEN) and _pixel(raw, 0.98, 0.98).is_equal_approx(Color.GREEN), "raw WebGL2 fills the screenshot", raw.get("result"))
		check(raw.ok and "size 640x400 ?level=2" in str(raw.result.console), "page has the requested size and query", raw.get("result"))
		check(raw.ok and raw.result.errors == 1 and "undefinedFunction is not defined (%s/main.js:" % dir in str(raw.result.console), "uncaught error with file and line", raw.get("result"))
		page.erase("query")

		await t("write_file", {"path": dir + "/index.html", "content": PAGE % THREE_IMPORTS})
		var setup := """
import * as THREE from 'three';
const r = new THREE.WebGLRenderer({antialias: true}); r.setSize(innerWidth, innerHeight); document.body.append(r.domElement);
const s = new THREE.Scene(); s.background = new THREE.Color(0x0000ff);
"""
		await t("write_file", {"path": dir + "/main.js", "content": setup + """
import { OrbitControls } from 'three/addons/controls/OrbitControls.js';
const c = new THREE.PerspectiveCamera(60, innerWidth / innerHeight, 0.1, 100); c.position.z = 3;
new OrbitControls(c, r.domElement);
s.add(new THREE.Mesh(new THREE.BoxGeometry(), new THREE.MeshStandardMaterial({color: 0xff0000})), new THREE.HemisphereLight(0xffffff, 0xffffff, 3));
r.setAnimationLoop(() => r.render(s, c)); console.log('ready');"""})
		var three_d: Dictionary = await t("preview_web_page", page)
		check(three_d.ok and three_d.result.errors == 0 and "ready" in str(three_d.result.console) and _pixel(three_d, 0.5, 0.5).r > 0.7 and _pixel(three_d, 0.5, 0.5).b < 0.3 and _pixel(three_d, 0.03, 0.95).b > 0.9, "three.js 3D scene with an addon", three_d.get("result"))

		await t("write_file", {"path": dir + "/main.js", "content": setup + """
const c = new THREE.OrthographicCamera(0, innerWidth, innerHeight, 0, -10, 10);
const m = new THREE.Mesh(new THREE.PlaneGeometry(100, 100), new THREE.MeshBasicMaterial({color: 0xffff00}));
m.position.set(innerWidth / 4, innerHeight / 2, 0); s.add(m);
r.setAnimationLoop(() => r.render(s, c));"""})
		var two_d: Dictionary = await t("preview_web_page", page)
		check(two_d.ok and two_d.result.errors == 0 and _pixel(two_d, 0.25, 0.5).g > 0.9 and _pixel(two_d, 0.75, 0.5).is_equal_approx(Color.BLUE), "three.js 2D scene", two_d.get("result"))

		var port: int = server.get_port()
		server.stop()
		var offline: Dictionary = await t("preview_web_page", page)
		check(offline.ok and not offline.result.has("url") and _pixel(offline, 0.25, 0.5).g > 0.9, "works from disk when the server is off", offline.get("result"))
		server.start(port, "test-token")
		var left := Array(DirAccess.get_directories_at(OS.get_cache_dir().path_join("dradron"))).filter(func(d: String) -> bool: return d.begins_with("browser_profile_"))
		for lf in DirAccess.get_files_at(OS.get_cache_dir().path_join("dradron")):
			if lf.begins_with("browser_") or lf.begins_with("preview_") or lf.begins_with("probe_"):
				left.append(lf)
		check(left.is_empty(), "browser profiles, logs and screenshots are deleted", left)
	plugin.restart_bridge()
	for n in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir.path_join(n))
	DirAccess.remove_absolute(dir + "/.gdignore")
	DirAccess.remove_absolute(dir)
	DirAccess.remove_absolute("res://web test")


func _test_approval() -> void:
	print("\n-- approvals")
	var ex: RefCounted = plugin.executor
	var old_handler: Callable = ex.approval_handler
	var asked: Array = []
	ex.approval_handler = func(info: Dictionary) -> String:
		asked.append(info.name)
		return "reject"
	var Settings = load("res://addons/dradron/settings.gd")
	var old_auto: Variant = Settings.get_value("auto_approve")
	Settings.set_value("auto_approve", false)
	var r: Dictionary = await ex.execute("add_node", {"type": "Node2D"}, "chat")
	check(not r.ok and "rejected" in r.error and asked == ["add_node"], "chat write call asks and can be rejected")
	var read: Dictionary = await ex.execute("get_open_scene", {}, "chat")
	check(read.ok and asked.size() == 1, "read tools never ask")
	var mcp: Dictionary = await ex.execute("set_selection", {"paths": []}, "mcp")
	check(mcp.ok and asked.size() == 1, "MCP calls skip approval by default")
	ex.approval_handler = func(_info: Dictionary) -> String: return "always"
	await ex.execute("set_selection", {"paths": []}, "chat")
	ex.approval_handler = func(_info: Dictionary) -> String:
		asked.append("again")
		return "reject"
	var r2: Dictionary = await ex.execute("set_selection", {"paths": []}, "chat")
	check(r2.ok and not "again" in asked, "always-allow lasts for the session")
	ex.reset_session_approvals()
	ex.approval_handler = old_handler
	Settings.set_value("auto_approve", old_auto)


func _test_logs_and_capture() -> void:
	print("\n-- logs, capture, run")
	var out_log: Dictionary = await t("get_output_log", {"max_lines": 20})
	ok(out_log, "get_output_log")
	var errs: Dictionary = await t("get_output_log", {"errors_only": true})
	ok(errs, "get_output_log errors_only")
	var cap: Dictionary = await t("capture_viewport", {"target": "2d"})
	check(cap.ok or "no image" in str(cap.error), "capture_viewport 2d works or fails cleanly (headless)", cap.get("error"))
	var game: Dictionary = await t("capture_viewport", {"target": "game"})
	check(not game.ok and "not running" in game.error, "game capture without a running game fails cleanly")
	var stop: Dictionary = await t("stop_project")
	check(stop.ok, "stop_project when idle")
