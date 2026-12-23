@tool
extends "tool_group.gd"
## Tool discovery. Only some tool groups are offered to the model at once (Settings > Tools);
## find_tools shows the rest and call_tool runs any of them. call_tool is unwrapped by the
## executor, so approvals, tool cards and undo work exactly as for a direct call.

const MAX_MATCHES := 15


func group_title() -> String:
	return "Tool discovery"


func is_core() -> bool:
	return true


func get_tools() -> Array:
	return [
		_tool("find_tools", ToolBase.KIND_READ,
			"Find tools that are not listed directly (3D, GridMap, tile maps, animation, UI themes, navigation, particles, audio, physics, debugger, running game, import settings, localization, export, web page preview for three.js/WebGL, and more). No arguments: list groups. With query or group: matching tools with input schemas; run them with call_tool.",
			{
				"query": s_str("Words to match against tool names and descriptions, e.g. \"gridmap\" or \"breakpoint\"."),
				"group": s_str("A group id from the group list."),
			},
			[], _find_tools),
		_tool("call_tool", ToolBase.KIND_READ,
			"Run any Dradron tool by name, including ones found with find_tools that are not listed directly. Approvals still apply.",
			{
				"name": s_str("Tool name, e.g. \"gridmap_set_cells\"."),
				"arguments": s_obj("The tool's arguments, as described by its input schema."),
			},
			["name"], _call_tool),
	]


func _registry() -> RefCounted:
	return plugin.get("registry")


func _find_tools(args: Dictionary) -> Dictionary:
	var reg := _registry()
	var query := str(args.get("query", "")).strip_edges().to_lower()
	var group_id := str(args.get("group", "")).strip_edges()
	if query == "" and group_id == "":
		var groups: Array = []
		for g in reg.groups():
			groups.append({
				"group": g.group_id(),
				"title": g.group_title(),
				"tools": reg.tools_of(g).size(),
				"listed": reg.is_group_listed(g),
			})
		return ok({"groups": groups, "hint": "Call find_tools with a group or query to see tools, then call_tool to run one."})
	var words := query.split(" ", false)
	var scored: Array = []
	for name: String in reg.names():
		var g: RefCounted = reg.group_of(name)
		if group_id != "" and (g == null or g.group_id() != group_id):
			continue
		var tool: RefCounted = reg.get_tool(name)
		var score := 1
		if not words.is_empty():
			score = 0
			var hay: String = (name + " " + tool.description + " " + (g.group_id() if g != null else "")).to_lower()
			for w in words:
				if name.to_lower().contains(w):
					score += 3
				elif hay.contains(w):
					score += 1
		if score > 0:
			scored.append([score, name])
	scored.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	var out: Array = []
	for e in scored.slice(0, MAX_MATCHES if group_id == "" else 100):
		var t: RefCounted = reg.get_tool(e[1])
		out.append({"name": t.name, "kind": t.kind, "description": t.description, "input_schema": t.input_schema})
	if out.is_empty():
		return fail("No tools match. Call find_tools with no arguments to see the groups.")
	return ok({"tools": out, "how_to_call": "call_tool with {\"name\": ..., \"arguments\": {...}}"})


func _call_tool(_args: Dictionary) -> Dictionary:
	# Normally unwrapped by tool_executor.gd before it gets here.
	return fail("call_tool must go through the tool executor")
