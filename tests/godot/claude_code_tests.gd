@tool
extends RefCounted
## "Claude subscription" mode, end to end with the REAL Claude Code CLI and the signed-in
## account (uses a little of the plan; Haiku keeps it small). Run with:
##   node scripts/godot-test.mjs claude_code_tests.gd

const Settings = preload("res://addons/dradron/settings.gd")
const ClaudeCodeSession = preload("res://addons/dradron/agent/claude_code_session.gd")

var plugin: EditorPlugin
var passes := 0
var failures: Array[String] = []


func run(p: EditorPlugin) -> void:
	plugin = p
	var tree := plugin.get_tree()
	for i in 10:
		await tree.process_frame
	while EditorInterface.get_resource_filesystem().is_scanning():
		await tree.process_frame
	print("\n=== Dradron Claude subscription tests (Godot %s) ===" % Engine.get_version_info().string)

	# Use private ports so the tests never collide with a Godot editor you have open.
	Settings.set_value("bridge/port", 31000 + randi() % 8000)
	Settings.set_value("bridge/http_port", 41000 + randi() % 8000)
	plugin.restart_bridge()
	_test_input_line()
	await _test_model_switch()
	print("\n-- built-in MCP endpoint")
	var http: Node = plugin.mcp_http
	check(http.is_listening(), "MCP HTTP endpoint listening at " + http.get_url())
	var unauth := await _post(http.get_port(), {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}, "")
	check(unauth.code == 401, "request without the token is refused", unauth.code)
	var listed := await _post(http.get_port(), {"jsonrpc": "2.0", "id": 2, "method": "tools/list"}, str(Settings.get_value("bridge/token")))
	check(listed.code == 200 and listed.json.result.tools.size() >= 28, "tools/list with the token", listed.code)
	var evil := await _post(http.get_port(), {"jsonrpc": "2.0", "id": 3, "method": "tools/list"}, str(Settings.get_value("bridge/token")), "http://evil.example")
	check(evil.code == 403, "foreign Origin refused (DNS rebinding guard)", evil.code)
	# A second editor already using the port: the endpoint moves to the next free one.
	var wanted := int(Settings.get_value("bridge/http_port"))
	var blocker := TCPServer.new()
	http.stop()
	blocker.listen(wanted, "127.0.0.1")
	plugin.restart_bridge()
	check(http.is_listening() and http.get_port() == wanted + 1, "falls back to the next port when taken", http.get_port())
	blocker.stop()
	plugin.restart_bridge()

	print("\n-- sign-in status")
	var st: Dictionary = await ClaudeCodeSession.auth_status(tree)
	check(st.installed, "Claude Code found", st.get("path"))
	check(st.logged_in, "signed in (%s, %s)" % [st.get("method"), st.get("subscription")])
	if not st.logged_in:
		_finish(tree)
		return

	print("\n-- chat through Claude Code")
	Settings.set_value("provider", "claude_code")
	Settings.set_value("claude_code/model", "haiku")
	Settings.set_value("anthropic/effort", "low")
	Settings.set_value("auto_approve", true)
	await plugin.executor.execute("create_scene", {"path": "res://cc/start.tscn", "root_type": "Node2D"}, "mcp")
	var dock: Control = plugin.dock
	dock._new_chat()
	var t0 := Time.get_ticks_msec()
	dock._send("Using the Dradron tools: create a new scene at res://cc/hello.tscn with a Node2D root, add a Sprite2D child named Hello with texture res://icon.svg, then save the scene. Reply with one short sentence when done.")
	await tree.process_frame
	await _wait_idle(dock, 240000)
	print("  (took %.1f s)" % ((Time.get_ticks_msec() - t0) / 1000.0))
	var root := EditorInterface.get_edited_scene_root()
	check(root != null and root.scene_file_path == "res://cc/hello.tscn", "scene created by Claude Code", root.scene_file_path if root else null)
	check(root != null and root.has_node("Hello") and root.get_node("Hello") is Sprite2D, "Sprite2D 'Hello' added")
	check(FileAccess.file_exists("res://cc/hello.tscn") and FileAccess.get_file_as_string("res://cc/hello.tscn").contains("Hello"), "scene saved")
	var cards: Array = dock._cards.values()
	check(cards.size() >= 2 and cards.all(func(c: Variant) -> bool: return c.source == "claude_code"), "tool cards shown in the dock", cards.size())
	var last: Dictionary = dock.agent.history[-1] if not dock.agent.history.is_empty() else {}
	check(last.get("role") == "assistant" and str(last.content[0].text).length() > 0, "assistant reply streamed", last)
	check(dock.agent.claude_code.session_id != "", "session id kept for follow-ups")
	check(not dock._status_row.visible and dock._model_select.tooltip_text.contains("Claude subscription"), "idle: no status line, model tooltip names the subscription", dock._model_select.tooltip_text)

	print("\n-- follow-up with an approval")
	Settings.set_value("auto_approve", false)
	dock._send("Rename the Hello node to World.")
	var card: Variant = null
	var deadline := Time.get_ticks_msec() + 180000
	while card == null and Time.get_ticks_msec() < deadline and dock.agent.running:
		for c in dock._cards.values():
			if is_instance_valid(c) and c.is_awaiting():
				card = c
		await tree.process_frame
	check(card != null and card.tool_name == "rename_node", "approval card for the write tool", card.tool_name if card else null)
	if card != null:
		card.resolve("approve")
	# Approve anything else it asks for (e.g. saving) until the turn ends.
	deadline = Time.get_ticks_msec() + 180000
	while dock.agent.running and Time.get_ticks_msec() < deadline:
		for c in dock._cards.values():
			if is_instance_valid(c) and c.is_awaiting():
				c.resolve("approve")
		await tree.process_frame
	root = EditorInterface.get_edited_scene_root()
	var detail := {
		"card_status": card.get_status() if card != null else null,
		"card_result": card.result_label.get_parsed_text().left(300) if card != null else null,
		"reply": str(dock.agent.history[-1]).left(400),
		"children": root.get_children().map(func(n: Node) -> String: return n.name) if root != null else [],
	}
	check(root != null and root.has_node("World"), "follow-up remembered the scene and renamed the node", detail)
	Settings.set_value("auto_approve", true)

	print("\n-- a simple file request (the user's real prompt)")
	FileAccess.open("res://.gitignore", FileAccess.WRITE).store_string("# Godot 4+ specific ignores\n.godot/\n/android/\n")
	dock._new_chat()
	dock._send("can we add on gitignore the addons dradron")
	await tree.process_frame
	await _wait_idle(dock, 180000)
	var gi := FileAccess.get_file_as_string("res://.gitignore")
	var trace: Array = []
	for c in dock._cards.values():
		trace.append("%s %s: %s" % [c.tool_name, c.get_status(), c.result_label.get_parsed_text().left(160).replace("\n", " ")])
	var reply: String = str(dock.agent.history[-1].content[0].get("text", "")) if not dock.agent.history.is_empty() else ""
	check(gi.contains("addons/dradron"), "the agent added the addon to .gitignore", {"file": gi, "tools": trace, "reply": reply.left(400)})
	check(gi.contains(".godot/") and gi.contains("/android/"), "existing .gitignore rules kept", gi)

	print("\n-- replies are short and direct by default")
	dock._new_chat()
	dock._send("Add a Node2D named Marker to the open scene.")
	await tree.process_frame
	await _wait_idle(dock, 120000)
	var short_reply: String = str(dock.agent.history[-1].content[0].get("text", "")) if dock.agent.history.size() > 1 else ""
	var lower := short_reply.to_lower()
	check(EditorInterface.get_edited_scene_root().has_node("Marker"), "the node was added")
	check(short_reply.length() > 0 and short_reply.length() <= 220, "reply is short (%d chars)" % short_reply.length(), short_reply)
	check(not lower.begins_with("great") and not lower.begins_with("sure") and not lower.contains("i'll now"), "no filler", short_reply)

	print("\n-- a new icon file is imported and shown (no 'reload the project')")
	dock._new_chat()
	dock._send("Create a simple yellow star icon as an SVG file at res://cc/star.svg, then add a TextureRect named Star to the open scene that shows it.")
	await tree.process_frame
	await _wait_idle(dock, 240000)
	var star := EditorInterface.get_edited_scene_root().get_node_or_null("Star") as TextureRect
	check(FileAccess.file_exists("res://cc/star.svg.import"), "the SVG was imported")
	check(star != null and star.texture != null, "the TextureRect shows the icon", star.texture if star else null)
	var star_reply: String = str(dock.agent.history[-1].content[0].get("text", "")) if dock.agent.history.size() > 1 else ""
	check(not star_reply.to_lower().contains("reload"), "no 'reload the project' instructions", star_reply)

	print("\n-- 'commit the updates' makes a real commit")
	var root_dir := ProjectSettings.globalize_path("res://")
	var git_out: Array = []
	OS.execute("git", ["-C", root_dir, "init", "-q", "-b", "main"], git_out, true)
	OS.execute("git", ["-C", root_dir, "config", "user.name", "Dradron Test"], git_out, true)
	OS.execute("git", ["-C", root_dir, "config", "user.email", "test@example.com"], git_out, true)
	FileAccess.open("res://.gitignore", FileAccess.WRITE).store_string(".godot/\n")
	dock._new_chat()
	dock._send("commit the updates")
	await tree.process_frame
	await _wait_idle(dock, 180000)
	git_out.clear()
	OS.execute("git", ["-C", root_dir, "log", "--oneline"], git_out, true)
	var log_text := "\n".join(PackedStringArray(git_out)).strip_edges()
	check(log_text != "" and not log_text.contains("does not have any commits"), "a commit was made", log_text)
	var commit_reply: String = str(dock.agent.history[-1].content[0].get("text", "")) if dock.agent.history.size() > 1 else ""
	check(not commit_reply.to_lower().contains("git add"), "no 'run these git commands yourself'", commit_reply)

	print("\n-- web search in Claude subscription mode")
	Settings.set_value("web_access", true)
	dock._new_chat()
	dock._send("Search the web: what is the domain used for documentation examples by IANA (example.com, example.net, ...)? Answer in one short line.")
	await tree.process_frame
	await _wait_idle(dock, 180000)
	var web_cards: Array = dock._cards.values().filter(func(c: Variant) -> bool: return c.tool_name in ["WebSearch", "WebFetch"])
	check(not web_cards.is_empty(), "web search shown as a tool row", dock._cards.values().map(func(c: Variant) -> String: return c.tool_name))
	check(web_cards.all(func(c: Variant) -> bool: return c.get_status() == "done"), "web search finished", web_cards.map(func(c: Variant) -> String: return c.get_status()))
	var web_reply: String = str(dock.agent.history[-1].content[0].get("text", "")) if dock.agent.history.size() > 1 else ""
	check(web_reply.to_lower().contains("example"), "answer uses what it found", web_reply)

	print("\n-- an attached screenshot reaches Claude")
	dock._new_chat()
	var red := Image.create(200, 120, false, Image.FORMAT_RGBA8)
	red.fill(Color(0.9, 0.05, 0.05))
	dock._add_image(red, "red")
	dock._send("What single color fills the attached image? Answer with one word.")
	await tree.process_frame
	await _wait_idle(dock, 120000)
	var answer: String = str(dock.agent.history[-1].content[0].get("text", "")) if dock.agent.history.size() > 1 else ""
	check(answer.to_lower().contains("red"), "Claude saw the image (answered red)", answer)
	_finish(tree)


func _finish(tree: SceneTree) -> void:
	plugin.dock.agent.shutdown()
	print("\n=== %d passed, %d failed ===" % [passes, failures.size()])
	for f in failures:
		print("FAILED: ", f)
	tree.quit(1 if not failures.is_empty() else 0)


func check(cond: bool, what: String, detail: Variant = null) -> void:
	if cond:
		passes += 1
		print("  ok   ", what)
	else:
		failures.append(what + ("" if detail == null else "  -> " + str(detail)))
		print("  FAIL ", what, "" if detail == null else "  -> " + str(detail))


func _wait_idle(dock: Control, timeout_ms: int) -> void:
	var deadline := Time.get_ticks_msec() + timeout_ms
	await plugin.get_tree().process_frame
	while dock.agent.running and Time.get_ticks_msec() < deadline:
		await plugin.get_tree().process_frame


## Minimal HTTP POST for testing the endpoint. Returns { code, json }.
func _post(port: int, body: Dictionary, token: String, origin: String = "") -> Dictionary:
	var c := HTTPClient.new()
	c.connect_to_host("127.0.0.1", port)
	while c.get_status() in [HTTPClient.STATUS_CONNECTING, HTTPClient.STATUS_RESOLVING]:
		c.poll()
		await plugin.get_tree().process_frame
	var headers := PackedStringArray(["Content-Type: application/json", "Accept: application/json, text/event-stream"])
	if token != "":
		headers.append("Authorization: Bearer " + token)
	if origin != "":
		headers.append("Origin: " + origin)
	c.request(HTTPClient.METHOD_POST, "/mcp", headers, JSON.stringify(body))
	while c.get_status() == HTTPClient.STATUS_REQUESTING:
		c.poll()
		await plugin.get_tree().process_frame
	var buf := PackedByteArray()
	while c.get_status() == HTTPClient.STATUS_BODY:
		c.poll()
		var chunk := c.read_response_body_chunk()
		if chunk.is_empty():
			await plugin.get_tree().process_frame
		else:
			buf.append_array(chunk)
	return {"code": c.get_response_code(), "json": JSON.parse_string(buf.get_string_from_utf8()) if buf.size() > 0 else null}


## A message with control characters (terminal colour codes from pasted output, a stray
## character from a log) must still be one valid stream-json line: Claude Code otherwise
## reports "Error parsing streaming input line ... SyntaxError" and the message is lost.
func _test_input_line() -> void:
	print("\n-- stream-json input line")
	var esc := char(27)
	var prompt := "Fix this:\n%s[31mERROR%s[0m at line 3\tbell%s and %s unit-sep" % [esc, esc, char(7), char(31)]
	var line: String = ClaudeCodeSession.input_line(prompt, [{"data": "aGk=", "media_type": "image/png"}])
	check(line.ends_with("\n") and line.count("\n") == 1, "one line per message")
	var raw := false
	for i in line.length() - 1:
		if line.unicode_at(i) < 32:
			raw = true
	check(not raw, "no raw control characters in the line")
	var msg: Variant = JSON.parse_string(line)
	var text := ""
	if typeof(msg) == TYPE_DICTIONARY:
		text = str(msg.message.content[-1].text)
	check(text.contains("ERROR at line 3") and not text.contains(esc), "colour codes are stripped, the text is kept", text)
	check(text.contains(char(7)) and text.contains(char(31)), "other control characters survive, escaped")
	# Node's JSON.parse is as strict as Claude Code's: the line it rejected parses now.
	var node_ok := _node_parses(line)
	if node_ok != "":
		check(node_ok == "ok", "a strict JSON parser accepts the line", node_ok)
		check(_node_parses(JSON.stringify({"text": prompt}) + "\n") == "bad", "control: Godot's JSON.stringify output is rejected by the strict parser")


## "ok" / "bad" from node's JSON.parse, or "" when node is not installed.
func _node_parses(line: String) -> String:
	var path := OS.get_cache_dir().path_join("dradron_input_line.json")
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(line)
	f.close()
	var out: Array = []
	var code := OS.execute("node", ["-e", "try{JSON.parse(require('fs').readFileSync(process.argv[1],'utf8'));console.log('ok')}catch(e){console.log('bad')}", path], out)
	DirAccess.remove_absolute(path)
	return "".join(out).strip_edges() if code == 0 else ""



## Picking another model (or effort) while Claude Code is running must restart it: the model is
## fixed when the process starts, so the old one would keep answering ("Opus 5.5 (fable)").
func _test_model_switch() -> void:
	print("
-- switching model restarts Claude Code")
	var a := {"model": "opus", "effort": "high", "web": false}
	check(ClaudeCodeSession.launch_key(a) != ClaudeCodeSession.launch_key({"model": "fable", "effort": "high", "web": false}), "a different model needs a new process")
	check(ClaudeCodeSession.launch_key(a) != ClaudeCodeSession.launch_key({"model": "opus", "effort": "max", "web": false}), "a different effort needs a new process")
	check(ClaudeCodeSession.launch_key(a) == ClaudeCodeSession.launch_key({"model": "opus", "effort": "high", "web": false, "token": "x"}), "other options reuse the process")
	check(ClaudeCodeSession.launch_key(a) != ClaudeCodeSession.launch_key({"model": "opus", "effort": "high", "web": false, "browser": true}), "turning browser control on needs a new process")
	var plain: Array = ClaudeCodeSession.cli_args({"model": "opus"}, "mcp.json", "sp.md")
	var browsing: Array = ClaudeCodeSession.cli_args({"model": "opus", "browser": true}, "mcp.json", "sp.md", "conv-1")
	var allowed := func(args: Array) -> String: return str(args[args.find("--allowedTools") + 1])
	check(not "--chrome" in plain and not "claude-in-chrome" in allowed.call(plain), "without browser control Claude in Chrome stays off", plain)
	check("--chrome" in browsing and allowed.call(browsing).contains("mcp__claude-in-chrome") and "--strict-mcp-config" in browsing, "browser control starts Claude Code with --chrome and allows its tools", browsing)
	check(browsing[browsing.find("--resume") + 1] == "conv-1", "the conversation is resumed")
	check(ClaudeCodeSession.display_tool_name("mcp__claude-in-chrome__navigate") == "chrome_navigate" and ClaudeCodeSession.is_builtin_tool("chrome_navigate"), "Chrome tool calls show as chrome_* cards")
	check(ClaudeCodeSession.display_tool_name("mcp__dradron__add_node") == "add_node" and not ClaudeCodeSession.is_builtin_tool("add_node"), "Dradron's own tools keep their names")
	# A stand-in for a Claude Code process started with Opus.
	var session: RefCounted = ClaudeCodeSession.new()
	var stand_in := OS.create_process("ping", ["-n", "60", "127.0.0.1"] if OS.get_name() == "Windows" else ["-c", "60", "127.0.0.1"])
	session._pid = stand_in
	session._launch_key = ClaudeCodeSession.launch_key(a)
	session.session_id = "conversation-1"
	var r: Dictionary = await session.send_turn("hi", {"tree": plugin.get_tree(), "model": "fable", "effort": "high", "web": false, "exe": ""})
	check(not OS.is_process_running(stand_in), "the process started with the old model is stopped")
	check(not r.ok and session.session_id == "conversation-1", "the conversation id is kept for --resume", session.session_id)
	if OS.is_process_running(stand_in):
		OS.kill(stand_in)
	# A wrong mapping learned earlier is ignored, and a new one is not learned.
	var saved: Variant = Settings.get_value("claude_code/resolved_models")
	Settings.set_value("claude_code/resolved_models", {"fable": "claude-opus-5-5"})
	check(Settings.model_version("fable").begins_with("claude-fable-"), "a saved fable -> Opus mapping is ignored", Settings.model_version("fable"))
	Settings.remember_model("opus", "claude-fable-5-2")
	check(not Settings.get_value("claude_code/resolved_models").has("opus"), "a reply from another model family is not learned")
	Settings.remember_model("fable", "claude-fable-5-3")
	check(Settings.model_version("fable") == "claude-fable-5-3", "a newer Fable behind the alias is learned")
	Settings.set_value("claude_code/resolved_models", saved)
