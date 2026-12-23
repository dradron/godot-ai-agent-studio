@tool
extends "tool_group.gd"
## Project-wide information and engine API documentation.


func get_tools() -> Array:
	return [
		_tool("get_project_info", ToolBase.KIND_READ,
			"Project overview: name, Godot version, main scene, autoloads, input map, rendering method, window size and open scenes.",
			{"include_builtin_actions": s_bool("Include the built-in ui_* input actions (default false).")},
			[], _get_project_info),
		_tool("get_class_docs", ToolBase.KIND_READ,
			"List a class's properties, methods, signals, constants and inheritance from Godot's ClassDB (or a project class_name script). Use this before relying on an API you are unsure exists in Godot 4.",
			{
				"class_name": s_str("Class to describe, e.g. \"CharacterBody2D\" or a project class_name."),
				"include_inherited": s_bool("Also list members inherited from parent classes (default false)."),
				"filter": s_str("Only include members whose name contains this text (case-insensitive)."),
			},
			["class_name"], _get_class_docs),
		_tool("get_godot_guidelines", ToolBase.KIND_READ,
			"Godot best practices to follow when building or reorganising: project structure and naming, GDScript code standards, scene composition, performance, UI, signals, data resources, physics, input, saving, 2D, 3D, mobile and multiplayer; also web pages (three.js, WebGL). Call with the topic(s) relevant to the task.",
			{"topics": s_arr("Topics, e.g. [\"performance\", \"gdscript\"]. Empty: list the topics.")},
			[], _get_guidelines),
		_tool("set_main_scene", ToolBase.KIND_WRITE,
			"Set the project's main scene (application/run/main_scene), which run_project starts.",
			{"path": s_str("res:// path of a .tscn/.scn file.")},
			["path"], _set_main_scene),
	]


func _get_project_info(args: Dictionary) -> Dictionary:
	var v := Engine.get_version_info()
	var autoloads := {}
	var actions := {}
	var include_builtin: bool = args.get("include_builtin_actions", false)
	for p in ProjectSettings.get_property_list():
		var pname: String = p.name
		if pname.begins_with("autoload/"):
			var value := str(ProjectSettings.get_setting(pname))
			autoloads[pname.substr(9)] = {"path": value.trim_prefix("*"), "singleton": value.begins_with("*")}
		elif pname.begins_with("input/"):
			var action := pname.substr(6)
			if action.begins_with("ui_") and not include_builtin:
				continue
			var data: Variant = ProjectSettings.get_setting(pname)
			var events: Array = []
			if typeof(data) == TYPE_DICTIONARY:
				for ev in data.get("events", []):
					if ev is InputEvent:
						events.append(ev.as_text())
			actions[action] = events
	return ok({
		"name": ProjectSettings.get_setting("application/config/name", ""),
		"godot_version": v.string,
		"main_scene": ProjectSettings.get_setting("application/run/main_scene", ""),
		"project_path": ProjectSettings.globalize_path("res://"),
		"rendering_method": ProjectSettings.get_setting("rendering/renderer/rendering_method", ""),
		"window_size": [
			ProjectSettings.get_setting("display/window/size/viewport_width", 0),
			ProjectSettings.get_setting("display/window/size/viewport_height", 0),
		],
		"physics_ticks_per_second": ProjectSettings.get_setting("physics/common/physics_ticks_per_second", 60),
		"autoloads": autoloads,
		"input_actions": actions,
		"open_scenes": Array(EditorInterface.get_open_scenes()),
		"edited_scene": scene_root().scene_file_path if scene_root() != null else "",
	})


func _set_main_scene(args: Dictionary) -> Dictionary:
	var path: String = args.path
	var err := check_path(path)
	if err != "":
		return fail(err)
	if not path.get_extension() in ["tscn", "scn"]:
		return fail("Main scene must be a .tscn or .scn file")
	if not ResourceLoader.exists(path):
		return fail("Scene not found: " + path)
	var key := "application/run/main_scene"
	var old: Variant = ProjectSettings.get_setting(key, "")
	var ur := undo_redo()
	ur.create_action("Dradron: Set main scene")
	ur.add_do_method(ProjectSettings, "set_setting", key, path)
	ur.add_do_method(ProjectSettings, "save")
	ur.add_undo_method(ProjectSettings, "set_setting", key, old)
	ur.add_undo_method(ProjectSettings, "save")
	ur.commit_action()
	return ok({"main_scene": path, "previous": old})


# ---------------------------------------------------------------- guidelines

const GUIDELINES_PATH := "../agent/guidelines.md"


## Sections of agent/guidelines.md: "# topic" headings followed by bullet lists.
func _guideline_sections() -> Dictionary:
	var path: String = get_script().resource_path.get_base_dir().path_join(GUIDELINES_PATH).simplify_path()
	var sections := {}
	var current := ""
	for line in FileAccess.get_file_as_string(path).split("\n"):
		if line.begins_with("# "):
			current = line.substr(2).strip_edges()
			sections[current] = ""
		elif current != "":
			sections[current] += line + "\n"
	return sections


func _get_guidelines(args: Dictionary) -> Dictionary:
	var sections := _guideline_sections()
	var wanted: Array = args.get("topics", []) if typeof(args.get("topics")) == TYPE_ARRAY else []
	if wanted.is_empty():
		return ok({"topics": sections.keys(), "hint": "Call again with the topics relevant to the task."})
	var out := PackedStringArray()
	var unknown: Array = []
	for t in wanted:
		var key := str(t).strip_edges().to_lower().replace(" ", "_")
		if key in ["code", "code_structure", "style"]:
			key = "gdscript"
		elif key in ["files", "file_structure", "structure", "folders", "naming"]:
			key = "project_structure"
		elif key in ["three.js", "threejs", "three", "webgl", "html", "javascript", "canvas"]:
			key = "web"
		if sections.has(key):
			out.append(str(sections[key]).strip_edges())
		else:
			unknown.append(str(t))
	if out.is_empty():
		return fail("Unknown topic(s): %s" % ", ".join(unknown), {"topics": sections.keys()})
	var result := {"guidelines": "\n\n".join(out)}
	if not unknown.is_empty():
		result["unknown_topics"] = unknown
	return ok(result)


# ---------------------------------------------------------------- class docs

func _get_class_docs(args: Dictionary) -> Dictionary:
	var cls: String = str(args["class_name"]).strip_edges()
	var inherited: bool = args.get("include_inherited", false)
	var filter: String = str(args.get("filter", "")).to_lower()
	if ClassDB.class_exists(cls):
		return ok(_engine_class_docs(cls, inherited, filter))
	for entry in ProjectSettings.get_global_class_list():
		if str(entry["class"]) == cls:
			return ok(_script_class_docs(entry, filter))
	var result := {"did_you_mean": similar_classes(cls)}
	if GODOT3_RENAMES.has(cls):
		result["godot4_name"] = GODOT3_RENAMES[cls]
		return fail("'%s' is a Godot 3 class; in Godot 4 it is '%s'." % [cls, GODOT3_RENAMES[cls]], result)
	return fail("Unknown class '%s'." % cls, result)


## Common Godot 3 class names that LLMs still produce, mapped to their Godot 4 equivalents.
const GODOT3_RENAMES := {
	"KinematicBody2D": "CharacterBody2D", "KinematicBody": "CharacterBody3D", "Spatial": "Node3D",
	"RigidBody": "RigidBody3D", "StaticBody": "StaticBody3D", "Area": "Area3D",
	"CollisionShape": "CollisionShape3D", "MeshInstance": "MeshInstance3D", "Camera": "Camera3D",
	"Position2D": "Marker2D", "Position3D": "Marker3D", "Sprite": "Sprite2D",
	"YSort": "Node2D (with y_sort_enabled)", "Navigation2D": "NavigationRegion2D",
	"ToolButton": "Button (flat)",
	"VisibilityNotifier2D": "VisibleOnScreenNotifier2D", "Light2D": "PointLight2D",
	"ParticlesMaterial": "ParticleProcessMaterial", "Particles2D": "GPUParticles2D",
	"DirectionalLight": "DirectionalLight3D", "OmniLight": "OmniLight3D", "SpotLight": "SpotLight3D",
	"RayCast": "RayCast3D", "Path": "Path3D", "PathFollow": "PathFollow3D", "AnimationTreePlayer": "AnimationTree",
}


static func similar_classes(cls: String) -> Array:
	var needle := cls.to_lower()
	var scored: Array = []
	for c in ClassDB.get_class_list():
		var lc := c.to_lower()
		var score := lc.similarity(needle)
		if lc.contains(needle) or needle.contains(lc):
			score += 0.3
		if score >= 0.5:
			scored.append([score, c])
	scored.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	return scored.slice(0, 8).map(func(e: Array) -> String: return e[1])


func _engine_class_docs(cls: String, inherited: bool, filter: String) -> Dictionary:
	var chain: Array = []
	var parent := ClassDB.get_parent_class(cls)
	while parent != "":
		chain.append(parent)
		parent = ClassDB.get_parent_class(parent)
	var no_inh := not inherited
	var props: Array = []
	for p in ClassDB.class_get_property_list(cls, no_inh):
		if p.usage & (PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP):
			continue
		if not _match(p.name, filter):
			continue
		var entry := {"name": p.name, "type": _type_name(p)}
		if p.hint == PROPERTY_HINT_ENUM and p.hint_string != "":
			entry["options"] = p.hint_string
		props.append(entry)
	var methods: Array = []
	for m in ClassDB.class_get_method_list(cls, no_inh):
		var mname: String = m.name
		var is_virtual: bool = (m.flags & METHOD_FLAG_VIRTUAL) != 0
		if mname.begins_with("_") and not is_virtual:
			continue
		if not _match(mname, filter):
			continue
		methods.append(_signature(m) + (" (virtual)" if is_virtual else ""))
	var signals: Array = []
	for s in ClassDB.class_get_signal_list(cls, no_inh):
		if _match(s.name, filter):
			signals.append(_signature(s, false))
	var enums := {}
	for e in ClassDB.class_get_enum_list(cls, no_inh):
		if _match(e, filter):
			enums[e] = Array(ClassDB.class_get_enum_constants(cls, e, no_inh))
	var constants: Array = []
	for c in ClassDB.class_get_integer_constant_list(cls, no_inh):
		if _match(c, filter) and ClassDB.class_get_integer_constant_enum(cls, c, no_inh) == "":
			constants.append("%s = %d" % [c, ClassDB.class_get_integer_constant(cls, c)])
	return {
		"class": cls,
		"inherits": chain,
		"instantiable": ClassDB.can_instantiate(cls),
		"properties": props,
		"methods": methods,
		"signals": signals,
		"enums": enums,
		"constants": constants,
		"note": "" if inherited else "Inherited members omitted; pass include_inherited=true or query a parent class.",
	}


func _script_class_docs(entry: Dictionary, filter: String) -> Dictionary:
	var script: Script = load(entry.path)
	if script == null:
		return {"class": entry["class"], "path": entry.path, "error": "script failed to load"}
	var props: Array = []
	for p in script.get_script_property_list():
		if p.usage & (PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP):
			continue
		if _match(p.name, filter):
			props.append({"name": p.name, "type": _type_name(p)})
	var methods: Array = []
	for m in script.get_script_method_list():
		if _match(m.name, filter):
			methods.append(_signature(m))
	var signals: Array = []
	for s in script.get_script_signal_list():
		if _match(s.name, filter):
			signals.append(_signature(s, false))
	return {
		"class": entry["class"],
		"path": entry.path,
		"extends": str(entry.base),
		"native_base": script.get_instance_base_type(),
		"properties": props,
		"methods": methods,
		"signals": signals,
	}


static func _match(member: String, filter: String) -> bool:
	return filter == "" or member.to_lower().contains(filter)


static func _type_name(p: Dictionary) -> String:
	var t: int = p.get("type", TYPE_NIL)
	if t == TYPE_OBJECT:
		var cn := str(p.get("class_name", ""))
		if cn == "" and p.get("hint", 0) == PROPERTY_HINT_RESOURCE_TYPE:
			cn = str(p.get("hint_string", ""))
		return cn if cn != "" else "Object"
	if t == TYPE_NIL:
		return "Variant" if (int(p.get("usage", 0)) & PROPERTY_USAGE_NIL_IS_VARIANT) else "void"
	if t == TYPE_INT and int(p.get("usage", 0)) & PROPERTY_USAGE_CLASS_IS_ENUM and str(p.get("class_name", "")) != "":
		return str(p["class_name"])
	if t == TYPE_ARRAY and p.get("hint", 0) == PROPERTY_HINT_ARRAY_TYPE and str(p.get("hint_string", "")) != "":
		return "Array[%s]" % p.hint_string
	return type_string(t)


static func _signature(m: Dictionary, with_return: bool = true) -> String:
	var args: Array = []
	var arg_list: Array = m.get("args", [])
	var defaults: Array = m.get("default_args", [])
	var first_default := arg_list.size() - defaults.size()
	for i in arg_list.size():
		var a: Dictionary = arg_list[i]
		var s := "%s: %s" % [a.name, _type_name(a)]
		if i >= first_default:
			s += " = %s" % var_to_str(defaults[i - first_default])
		args.append(s)
	if int(m.get("flags", 0)) & METHOD_FLAG_VARARG:
		args.append("...")
	var sig := "%s(%s)" % [m.name, ", ".join(args)]
	if with_return and m.has("return"):
		sig += " -> " + _type_name(m["return"])
	if int(m.get("flags", 0)) & METHOD_FLAG_STATIC:
		sig = "static " + sig
	return sig


func group_title() -> String:
	return "Project info and class docs"


func is_core() -> bool:
	return true
