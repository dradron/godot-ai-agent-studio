@tool
extends RefCounted
## Agent loop, provider and dock tests against tests/mock-llm-server.mjs. Run with:
##   node scripts/godot-test.mjs --mock agent_tests.gd

const Settings = preload("res://addons/dradron/settings.gd")
const AgentLoop = preload("res://addons/dradron/agent/agent_loop.gd")
const Anthropic = preload("res://addons/dradron/agent/providers/anthropic_provider.gd")
const OpenAI = preload("res://addons/dradron/agent/providers/openai_provider.gd")
const Ollama = preload("res://addons/dradron/agent/providers/ollama_provider.gd")
const MessageView = preload("res://addons/dradron/ui/message_view.gd")
const ClaudeCodeSessionScript = preload("res://addons/dradron/agent/claude_code_session.gd")

var plugin: EditorPlugin
var passes := 0
var failures: Array[String] = []
var base := ""


func run(p: EditorPlugin) -> void:
	plugin = p
	for i in 10:
		await plugin.get_tree().process_frame
	while EditorInterface.get_resource_filesystem().is_scanning():
		await plugin.get_tree().process_frame
	var port := 0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--mock-port="):
			port = a.get_slice("=", 1).to_int()
	if port == 0:
		printerr("agent_tests needs --mock (no --mock-port given)")
		plugin.get_tree().quit(2)
		return
	base = "http://127.0.0.1:%d" % port
	print("\n=== Dradron agent tests (Godot %s, mock on %s) ===" % [Engine.get_version_info().string, base])
	_configure()
	await plugin.executor.execute("create_scene", {"path": "res://agent_test.tscn", "root_type": "Node2D"}, "mcp")

	_test_conversions()
	_test_markdown()
	for provider in ["anthropic", "openai", "ollama"]:
		await _test_tool_round_trip(provider)
	await _test_retry()
	await _test_invalid_tool_json()
	await _test_cancel()
	await _test_fetch_models()
	await _test_dock_flow()
	await _test_dock_stop()
	await _test_dock_queue()
	await _test_stop_kills_commands()
	await _test_lazy_history()
	await _test_history_window()
	await _test_voice_plumbing()
	await _test_stay_on_tab()
	_test_prompt_recall()
	await _test_image_preview()
	await _test_large_import()
	await _test_watchdog()
	await _test_provider_switch_routing()
	await _test_dead_run_recovery()
	await _test_usage_limit_wait()
	await _test_continue_and_update_guard()
	await _test_long_message_collapse()
	await _test_fix_errors_flow()
	await _test_acceptance_chat()
	await _test_image_attachments()
	await _test_tool_grouping()
	_test_settings_text_and_permissions()

	print("\n=== %d passed, %d failed ===" % [passes, failures.size()])
	for f in failures:
		print("FAILED: ", f)
	plugin.get_tree().quit(1 if not failures.is_empty() else 0)


func check(cond: bool, what: String, detail: Variant = null) -> void:
	if cond:
		passes += 1
		print("  ok   ", what)
	else:
		failures.append(what + ("" if detail == null else "  -> " + str(detail)))
		print("  FAIL ", what, "" if detail == null else "  -> " + str(detail))


func _configure() -> void:
	Settings.set_value("anthropic/api_key", "test-key")
	Settings.set_value("anthropic/base_url", base)
	Settings.set_value("anthropic/model", "claude-sonnet-5-5")
	Settings.set_value("openai/api_key", "test-key")
	Settings.set_value("openai/base_url", base + "/v1")
	Settings.set_value("openai/model", "mock-model-a")
	Settings.set_value("ollama/base_url", base)
	Settings.set_value("ollama/model", "mock-llama:7b")
	Settings.set_value("auto_approve", true)


func root() -> Node:
	return EditorInterface.get_edited_scene_root()


func _new_agent() -> RefCounted:
	return AgentLoop.new(plugin.registry, plugin.executor, plugin.get_tree())


## Runs one user message and records everything the agent emits.
func _run_agent(agent: RefCounted, text: String, on_text: Callable = Callable()) -> Dictionary:
	var rec := {"text": "", "tools": [], "results": [], "notices": [], "reason": ""}
	var conns := [
		[agent.text_delta, func(t: String) -> void:
			rec.text += t
			if on_text.is_valid():
				on_text.call(t)],
		[agent.tool_call_ready, func(c: Dictionary) -> void: rec.tools.append(c)],
		[agent.tool_call_result, func(_id: String, r: Dictionary) -> void: rec.results.append(r)],
		[agent.notice, func(t: String, _e: bool) -> void: rec.notices.append(t)],
		[agent.finished, func(reason: String) -> void: rec.reason = reason],
	]
	for c in conns:
		(c[0] as Signal).connect(c[1])
	agent.run([{"type": "text", "text": text}])
	var deadline := Time.get_ticks_msec() + 30000
	while rec.reason == "" and Time.get_ticks_msec() < deadline:
		await plugin.get_tree().process_frame
	for c in conns:
		(c[0] as Signal).disconnect(c[1])
	return rec


# ---------------------------------------------------------------- tests

func _test_conversions() -> void:
	print("\n-- message conversion")
	var history := [
		{"role": "user", "content": [{"type": "text", "text": "hi"}]},
		{"role": "assistant", "provider": "anthropic", "content": [
			{"type": "thinking", "thinking": "", "signature": "s1"},
			{"type": "text", "text": "looking"},
			{"type": "tool_use", "id": "t1", "name": "capture_viewport", "input": {}, "_input_error": "x"}]},
		{"role": "user", "content": [
			{"type": "tool_result", "tool_use_id": "t1", "content": "{}", "is_error": false, "_tool_name": "capture_viewport",
				"images": [{"data": "QUJD", "mime_type": "image/png"}]},
			{"type": "text", "text": "and now?"}]},
	]
	var a: Array = Anthropic.convert_messages(history)
	check(a.size() == 3 and a[1].content[0].type == "thinking" and a[1].content[0].signature == "s1", "anthropic replays thinking verbatim")
	check(not a[1].content[2].has("_input_error"), "anthropic strips local keys")
	var tr: Dictionary = a[2].content[0]
	check(tr.type == "tool_result" and tr.content[1].type == "image" and tr.content[1].source.data == "QUJD", "anthropic tool_result carries the image")
	check(not tr.has("_tool_name"), "anthropic tool_result has no local keys")
	var o: Array = OpenAI.convert_messages(history)
	check(o[1].tool_calls[0].function.arguments == "{}" and o[2].role == "tool" and o[2].tool_call_id == "t1", "openai tool call + tool message")
	check(o[3].role == "user" and typeof(o[3].content) == TYPE_ARRAY and o[3].content.any(func(p: Dictionary) -> bool: return p.type == "image_url"), "openai sends tool images in a user message")
	var l: Array = Ollama.convert_messages(history)
	check(l[2].role == "tool" and l[2].tool_name == "capture_viewport" and l[3].images == ["QUJD"], "ollama tool message + images")
	var merged: Array = Anthropic.convert_messages([
		{"role": "user", "content": [{"type": "text", "text": "a"}]},
		{"role": "user", "content": [{"type": "text", "text": "b"}]}])
	check(merged.size() == 1 and merged[0].content.size() == 2, "consecutive user turns merged")
	var fb: Array = Anthropic.strip_before_fallback([
		{"type": "thinking", "thinking": ""}, {"type": "text", "text": "partial"}, {"type": "tool_use", "id": "x"},
		{"type": "fallback", "from": {}, "to": {}}, {"type": "thinking", "thinking": ""}, {"type": "text", "text": "after"}])
	check(fb.size() == 3 and fb[0].type == "text" and fb[1].type == "thinking" and fb[2].text == "after", "fallback echo rule", fb)
	var probe := _new_agent()
	check(probe.system_prompt().contains("Reply style: concise"), "replies are concise by default")
	Settings.set_value("response_style", "detailed")
	check(probe.system_prompt().contains("Reply style: detailed"), "detailed style can be chosen")
	Settings.set_value("response_style", "concise")
	var trunc: String = AgentLoop.truncate("x".repeat(5000), 1024)
	check(trunc.length() < 1300 and trunc.contains("truncated"), "tool results are truncated with a note")
	var cfg := {"api_key": "k", "base_url": "https://api.anthropic.com", "model": "claude-opus-5-5", "max_tokens": 64000, "effort": "high", "refusal_fallback": true}
	var body: Dictionary = Anthropic.new(cfg).build_body("sys", history, plugin.registry.list())
	check(body.fallbacks == "default" and body.output_config.effort == "high" and not body.has("temperature"), "official API body: fallbacks + effort, no temperature")
	check(body.tools[0].get("eager_input_streaming", false), "eager tool input streaming on the official API")
	cfg["web"] = true
	var web_tools: Array = Anthropic.new(cfg).build_body("sys", history, []).tools.map(func(t: Dictionary) -> String: return str(t.get("type", "custom")))
	check("web_search_20260209" in web_tools and "web_fetch_20260209" in web_tools, "Anthropic API gets server-side web search when web access is on", web_tools)
	cfg.web = false
	check(not Anthropic.new(cfg).build_body("sys", history, []).has("tools"), "no web tools when web access is off")
	cfg.model = "claude-haiku-5-5"
	check(not Anthropic.new(cfg).build_body("sys", history, []).has("fallbacks"), "no fallbacks for Haiku")
	# Claude Fable is offered next to the other models, in subscription mode and with an API key.
	cfg.model = "claude-fable-5-2"
	var fable_body: Dictionary = Anthropic.new(cfg).build_body("sys", history, [])
	check(fable_body.get("fallbacks") == "default" and not fable_body.has("thinking") and not fable_body.has("temperature") and not fable_body.has("tool_choice"), "Fable 5.2 body: fallbacks, no thinking/temperature/tool_choice", fable_body.keys())
	check("fable" in Settings.MODEL_PRESETS.claude_code and Settings.model_version("fable").begins_with("claude-fable-"), "Claude Code picker offers fable", Settings.model_version("fable"))
	check("claude-fable-5-2" in Settings.MODEL_PRESETS.anthropic, "API key picker offers Claude Fable 5.2")
	check(plugin.dock.pretty_model(Settings.model_version("fable")).begins_with("Claude Fable 5"), "Fable gets a readable name", plugin.dock.pretty_model(Settings.model_version("fable")))
	# Opus 5.6 and Sonnet 5.6 are offered in both pickers and get the refusal fallback.
	for m in ["claude-opus-5-6", "claude-sonnet-5-6"]:
		check(m in Settings.MODEL_PRESETS.claude_code and m in Settings.MODEL_PRESETS.anthropic, "both pickers offer " + m)
		cfg.model = m
		var b56: Dictionary = Anthropic.new(cfg).build_body("sys", history, [])
		check(b56.get("fallbacks") == "default" and not b56.has("thinking") and not b56.has("temperature"), m + " body: fallbacks, no thinking/temperature", b56.keys())
	check(plugin.dock.pretty_model(Settings.model_version("claude-opus-5-6")) == "Claude Opus 5.6", "Opus 5.6 gets a readable name")


func _test_markdown() -> void:
	print("\n-- markdown rendering")
	var bb: String = MessageView.markdown_to_bbcode("# Title\nUse **bold** and `code[0]` and *it*.\n- item [link](https://godotengine.org)\n```gdscript\nvar a = [1]\n```")
	check(bb.contains("[b]Title[/b]"), "heading", bb)
	check(bb.contains("[b]bold[/b]") and bb.contains("[code]code[lb]0][/code]") and bb.contains("[i]it[/i]"), "inline formatting", bb)
	check(bb.contains("[ul]item ") and bb.contains("[url=https://godotengine.org]link[/url]"), "bullets and links", bb)
	check(bb.contains("[code]var a = [lb]1][/code]"), "fenced code escaped", bb)


func _test_tool_round_trip(provider: String) -> void:
	print("\n-- %s: tool round trip" % provider)
	Settings.set_value("provider", provider)
	var agent := _new_agent()
	var rec := await _run_agent(agent, "Please make a sprite")
	check(rec.reason == "done", provider + ": finished", [rec.reason, rec.notices])
	check(rec.tools.size() == 1 and rec.tools[0].name == "add_node", provider + ": tool call parsed", rec.tools)
	check(rec.results.size() == 1 and rec.results[0].ok, provider + ": tool executed", rec.results)
	var sprite := root().get_node_or_null("MockSprite") as Sprite2D
	check(sprite != null and sprite.position == Vector2(10, 20), provider + ": sprite created at (10, 20)")
	check(rec.text.contains("MockSprite"), provider + ": final text streamed", rec.text)
	var h: Array = agent.history
	check(h.size() == 4 and h[1].role == "assistant" and h[2].content[0].type == "tool_result" and h[3].role == "assistant", provider + ": history shape", h.map(func(m: Dictionary) -> String: return m.role))
	if provider == "anthropic":
		check(rec.text.contains("—") and rec.text.contains("✓"), "anthropic: multi-byte text intact", rec.text)
		check(h[1].content[0].type == "thinking" and h[1].content[0].signature == "sig-mock-123", "anthropic: thinking stored with signature")
	if sprite != null:
		await plugin.executor.execute("remove_node", {"path": "MockSprite"}, "mcp")


func _test_retry() -> void:
	print("\n-- 429 retry with backoff")
	Settings.set_value("provider", "anthropic")
	var started := Time.get_ticks_msec()
	var rec := await _run_agent(_new_agent(), "rate limit test: make a sprite")
	check(rec.reason == "done", "finished after retry", [rec.reason, rec.notices])
	check(rec.notices.any(func(n: String) -> bool: return n.contains("HTTP 429") and n.contains("retrying")), "retry notice shown", rec.notices)
	check(Time.get_ticks_msec() - started >= 900, "waited for retry-after")
	await plugin.executor.execute("remove_node", {"path": "MockSprite"}, "mcp")


func _test_invalid_tool_json() -> void:
	print("\n-- invalid streamed tool JSON")
	var rec := await _run_agent(_new_agent(), "broken args")
	check(rec.reason == "done", "loop continues after bad tool input", rec.notices)
	check(rec.results.size() == 1 and not rec.results[0].ok and rec.results[0].error.begins_with("INVALID_JSON"), "reported as INVALID_JSON tool error", rec.results)


func _test_cancel() -> void:
	print("\n-- cancel mid-stream")
	var agent := _new_agent()
	var started := Time.get_ticks_msec()
	var rec := await _run_agent(agent, "slow please", func(_t: String) -> void: agent.cancel())
	check(rec.reason == "cancelled", "finished as cancelled", rec.reason)
	check(Time.get_ticks_msec() - started < 4000, "stopped quickly", Time.get_ticks_msec() - started)
	var last: Dictionary = agent.history[-1]
	check(last.role == "assistant" and last.provider == "partial" and last.content[0].text.begins_with("chunk0"), "partial text kept in history", last)
	var rec2 := await _run_agent(agent, "hello again")
	# The mock scripts replies from the first message ("slow"), so the follow-up streams again.
	check(rec2.reason == "done" and rec2.text.begins_with("chunk0"), "conversation continues after cancel (request accepted)", [rec2.reason, rec2.notices])


func _test_fetch_models() -> void:
	print("\n-- model lists")
	for p in ["anthropic", "openai", "ollama"]:
		var prov: RefCounted = AgentLoop.make_provider(p)
		var r: Dictionary = await prov.fetch_models(plugin.get_tree())
		check(r.ok and r.models.size() > 0, p + ": fetch_models", r)


func _buttons(dock: Control, text: String) -> Array:
	return dock._messages.find_children("*", "Button", true, false).filter(func(b: Button) -> bool: return b.text == text and not b.is_queued_for_deletion())


func _test_long_message_collapse() -> void:
	print("
-- long messages collapse")
	var dock: Control = plugin.dock
	dock._new_chat()
	dock._messages.clear_messages()
	dock._messages.add_user("line one

" + "a long request with many words that wraps over several lines in the narrow dock ".repeat(6))
	dock._messages.add_user("short")
	for i in 10:
		await plugin.get_tree().process_frame
	var long_b = dock._messages.get_child(0)
	var short_b = dock._messages.get_child(1)
	check(long_b.is_collapsed() and long_b._label.custom_minimum_size.y > 0.0 and not long_b._label.fit_content, "long message is clamped with a Show more chevron")
	check(not short_b._toggle.visible, "short message has no chevron")
	long_b._toggle.pressed.emit()
	await plugin.get_tree().process_frame
	check(not long_b.is_collapsed() and long_b._label.fit_content, "chevron expands the whole message")
	long_b._toggle.pressed.emit()
	await plugin.get_tree().process_frame
	check(long_b.is_collapsed(), "and collapses it again")
	dock._new_chat()


func _test_continue_and_update_guard() -> void:
	print("
-- Continue button and update guard")
	Settings.set_value("provider", "anthropic")
	Settings.set_value("auto_approve", true)
	var dock: Control = plugin.dock
	# A chat that was saved mid-task (Godot closed while working) offers Continue.
	var path := "user://dradron/chats/crashed_test.json"
	DirAccess.make_dir_recursive_absolute("user://dradron/chats")
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(JSON.stringify({"id": "crashed_test", "title": "crashed", "in_progress": true, "history": [{"role": "user", "content": [{"type": "text", "text": "make a sprite"}]}]}, "", false))
	f.close()
	check(dock._load_chat_file(path), "crashed chat loads")
	var cont := _buttons(dock, "Continue")
	check(cont.size() == 1, "Continue button offered after a crash")
	if cont.size() == 1:
		(cont[0] as Button).pressed.emit()
		await plugin.get_tree().process_frame
		await _wait_idle(dock)
		var texts: Array = []
		for m in dock.agent.history:
			if m.role == "user":
				for b in m.content:
					if b.get("type") == "text":
						texts.append(b.text)
		check(texts.any(func(t: String) -> bool: return t.contains("crashed") and t.contains("continue where you left off")), "Continue resumes the task and says Godot crashed", texts)
	DirAccess.remove_absolute(path)
	await _crash_resume_tests(dock)
	# Update guard: Dradron's files changing asks for a restart and blocks new messages.
	var stamp: String = plugin.addon_stamp()
	check(stamp != "" and stamp == plugin.addon_stamp(), "addon stamp is stable while nothing changes")
	dock._new_chat()
	dock.on_addon_updated()
	check(_buttons(dock, "Restart editor").size() == 1, "update notice offers Restart editor")
	dock._send("make a sprite")
	await plugin.get_tree().process_frame
	check(dock.agent.history.is_empty() and not dock.agent.running, "new messages wait for the restart")
	dock._addon_updated = false
	dock._new_chat()


## Writes a chat file as Godot leaves it when it crashes mid-task, and loads it like the
## editor does when it starts.
func _load_crashed(dock: Control, extra: Dictionary) -> bool:
	var data := {"id": "crash_resume_test", "title": "crash resume", "in_progress": true, "provider": "anthropic",
		"history": [{"role": "user", "content": [{"type": "text", "text": "build the level"}]}]}
	data.merge(extra, true)
	DirAccess.make_dir_recursive_absolute("user://dradron/chats")
	var f := FileAccess.open("user://dradron/chats/crash_resume_test.json", FileAccess.WRITE)
	f.store_string(JSON.stringify(data, "", false))
	f.close()
	return dock._load_chat_file("user://dradron/chats/crash_resume_test.json", true)


func _notice_texts(dock: Control) -> String:
	var texts := PackedStringArray()
	for c in dock._messages.find_children("*", "RichTextLabel", true, false):
		texts.append((c as RichTextLabel).get_parsed_text())
	return "\n".join(texts)


func _crash_resume_tests(dock: Control) -> void:
	print("\n-- picking up after a crash")
	var AD: Script = dock.get_script()
	# The reply being written when Godot closed is kept (only after a user message).
	var h: Array = [{"role": "user", "content": [{"type": "text", "text": "hi"}]}]
	AD.keep_live_text(h, "Creating the player scene", "claude_code", "opus")
	check(h.size() == 2 and h[1].role == "assistant" and h[1].content[0].text == "Creating the player scene" and h[1].provider == "claude_code", "streamed text kept as the reply", h)
	AD.keep_live_text(h, "more", "anthropic", "")
	check(h.size() == 2, "not added after an assistant message")
	# Queued messages survive with their pictures.
	var pic := Image.create(8, 8, false, Image.FORMAT_RGBA8)
	pic.fill(Color.GREEN)
	var queue: Array = [{"text": "then add enemies", "images": [{"data": Marshalls.raw_to_base64(pic.save_png_to_buffer()), "media_type": "image/png", "texture": ImageTexture.create_from_image(pic), "label": "ref"}], "chips": ["errors"]}]
	var saved: Array = JSON.parse_string(JSON.stringify(AD.saved_queue(queue)))
	var back: Array = AD.restored_queue(saved)
	check(back.size() == 1 and back[0].text == "then add enemies" and back[0].chips == ["errors"], "queue saved and restored", back)
	check(back.size() == 1 and back[0].images.size() == 1 and back[0].images[0].texture is ImageTexture and back[0].images[0].texture.get_width() == 8, "queued picture restored with its thumbnail")
	# Saving mid-run records the streamed text, the queue, the draft and how the editor ended.
	dock._new_chat()
	dock.agent.history = [{"role": "user", "content": [{"type": "text", "text": "build"}]}]
	dock._live_text = "Half a reply"
	dock._queue.assign(back)
	dock._prompt.text = "unsent idea"
	dock.agent.running = true
	dock._save_chat()
	dock.agent.running = false
	var file: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("user://dradron/chats/%s.json" % dock._chat_id))
	check(file.in_progress and file.get("live_text") == "Half a reply" and file.get("exit") == "", "a save during work keeps the streamed text, as a crash", file.keys())
	check(file.get("queue", []).size() == 1 and file.get("draft") == "unsent idea", "queue and draft saved", file.keys())
	DirAccess.remove_absolute("user://dradron/chats/%s.json" % dock._chat_id)
	dock._prompt.text = ""
	# A Claude Code process from the crashed editor is only ended if it is still Claude Code.
	check(ClaudeCodeSessionScript.process_name(OS.get_process_id()).begins_with("godot"), "process name of a running process", ClaudeCodeSessionScript.process_name(OS.get_process_id()))
	check(not ClaudeCodeSessionScript.end_orphan({"pid": OS.get_process_id(), "name": "claude.exe"}), "a reused process id of another program is left alone")

	# After a crash the task continues by itself, with the reply, queue and draft back.
	check(_load_crashed(dock, {"live_text": "Made player.tscn", "draft": "typed before"}), "crashed chat opens")
	check(dock.agent.history.size() == 2 and dock.agent.history[1].content[0].text == "Made player.tscn", "the interrupted reply is shown", dock.agent.history.size())
	check(dock._prompt.text == "typed before", "the unsent draft is back")
	check(_notice_texts(dock).contains("Continuing in 5 s"), "a countdown says it will continue", _notice_texts(dock))
	check(_buttons(dock, "Don't continue").size() == 1, "with a button to stop it")
	var deadline := Time.get_ticks_msec() + 12000
	while not dock.agent.running and dock.agent.history.size() < 4 and Time.get_ticks_msec() < deadline:
		await plugin.get_tree().create_timer(0.2).timeout
	await _wait_idle(dock)
	var asked := ""
	for m in dock.agent.history:
		if m.role == "user" and m.content[0].get("type") == "text":
			asked = str(m.content[0].text)
	check(asked.contains("Godot crashed") or asked == "then add enemies", "it continued on its own, telling the model Godot crashed", asked)
	check(dock.agent.history.any(func(m: Dictionary) -> bool: return m.role == "user" and str(m.content[0].get("text", "")).contains("Godot crashed")), "the resume message was sent")
	check(dock._auto_resumes == 0, "a finished run resets the automatic resume count", dock._auto_resumes)
	# "Don't continue" leaves it to the user.
	check(_load_crashed(dock, {}), "crashed chat opens again")
	var stop: Array = _buttons(dock, "Don't continue")
	if stop.size() == 1:
		(stop[0] as Button).pressed.emit()
	await plugin.get_tree().create_timer(6.5).timeout
	check(not dock.agent.running and dock.agent.history.size() == 1, "Don't continue: nothing is sent", dock.agent.history.size())
	check(_buttons(dock, "Continue").size() == 1, "a Continue button is left")
	# A task that crashed Godot again after continuing twice is not continued again.
	check(_load_crashed(dock, {"auto_resumes": 2}), "repeatedly crashed chat opens")
	check(_buttons(dock, "Don't continue").is_empty() and _buttons(dock, "Continue").size() == 1 and _notice_texts(dock).contains("closed again"), "no automatic resume after crashing again", _notice_texts(dock))
	# Closed on purpose, or opened from the history list: only a Continue button.
	check(_load_crashed(dock, {"exit": "closed", "queue": saved}), "closed chat opens")
	check(dock._queue.size() == 1 and dock._queue[0].images.size() == 1, "queued messages are back")
	check(_buttons(dock, "Don't continue").is_empty() and _buttons(dock, "Continue").size() == 1 and _notice_texts(dock).contains("was closed"), "closed on purpose: waits for Continue")
	dock._load_chat_file("user://dradron/chats/crash_resume_test.json")
	check(_buttons(dock, "Don't continue").is_empty() and _buttons(dock, "Continue").size() == 1, "from the history list: waits for Continue")
	# A restart Dradron asked for (to import assets) continues by itself.
	check(_load_crashed(dock, {"exit": "restart"}), "restarted chat opens")
	check(_notice_texts(dock).contains("The editor restarted") and _buttons(dock, "Don't continue").size() == 1, "after Dradron's own restart it continues by itself")
	var again: Array = _buttons(dock, "Don't continue")
	if again.size() == 1:
		(again[0] as Button).pressed.emit()
	DirAccess.remove_absolute("user://dradron/chats/crash_resume_test.json")
	dock._new_chat()


func _test_dock_stop() -> void:
	print("
-- dock: Stop button")
	Settings.set_value("provider", "anthropic")
	var dock: Control = plugin.dock
	dock._new_chat()
	dock._send("slow please")
	var until := Time.get_ticks_msec() + 5000
	while not dock.agent.running and Time.get_ticks_msec() < until:
		await plugin.get_tree().process_frame
	await plugin.get_tree().create_timer(0.3).timeout
	check(dock._send_btn.running, "Stop shown during a slow reply")
	dock._send_btn.pressed.emit()
	await _wait_idle(dock)
	var stopped: Array = dock._messages.find_children("*", "Label", true, false).filter(func(l: Label) -> bool: return l.text.begins_with("Stopped after"))
	check(not dock.agent.running and stopped.size() == 1, "pressing Stop ends the run and says so", stopped.size())
	check(not dock._send_btn.running, "button is Send again after stopping")


func _test_dock_flow() -> void:
	print("\n-- dock: approve / reject through the UI")
	Settings.set_value("provider", "anthropic")
	Settings.set_value("auto_approve", false)
	var dock: Control = plugin.dock
	dock._new_chat()
	dock._send("make a sprite")
	var card: Variant = await _wait_for_awaiting_card(dock)
	check(card != null, "approval card shown for a write tool")
	check(dock._send_btn.running and dock._send_btn.tooltip_text == "Stop", "send button turns into Stop while the agent works")
	if OS.get_name() == "Windows":
		check(dock._mic_btn != null and dock._mic_btn.tooltip_text.begins_with("Speak"), "mic button for voice input")
	if card != null:
		check(card.header.text.contains("Sprite2D") and card.header.tooltip_text.contains("add_node"), "card says what it does in plain words", card.header.text)
		card.resolve("approve")
	await _wait_idle(dock)
	check(root().has_node("MockSprite"), "approved call ran")
	check(not dock._send_btn.running and dock._send_btn.tooltip_text.begins_with("Send"), "back to Send when the run ends")
	var saved := DirAccess.get_files_at("user://dradron/chats")
	check(saved.size() >= 1, "chat history saved", saved)
	var last_msg: Dictionary = dock.agent.history[-1]
	check(typeof(last_msg.get("_run")) == TYPE_DICTIONARY and last_msg._run.reason == "done" and float(last_msg._run.seconds) >= 0.0, "run outcome and duration recorded", last_msg.get("_run"))
	var done_rows := func() -> int:
		return dock._messages.find_children("*", "Label", true, false).filter(func(l: Label) -> bool: return l.text.begins_with("Done in ")).size()
	check(done_rows.call() == 1, "'Done in …' shown under the reply")
	check(dock.format_duration(8.2) == "8s" and dock.format_duration(83) == "1m 23s" and dock.format_duration(3720) == "1h 2m", "duration format")
	dock._load_chat_file("user://dradron/chats/%s.json" % dock._chat_id)
	await plugin.get_tree().process_frame
	check(done_rows.call() == 1, "'Done in …' shown again when the chat is reopened")
	var undo := plugin.get_undo_redo()
	undo.get_history_undo_redo(undo.get_object_history_id(root())).undo()
	check(not root().has_node("MockSprite"), "Ctrl+Z (undo) reverts the agent's change")

	dock._new_chat()
	dock._send("make a sprite")
	card = await _wait_for_awaiting_card(dock)
	if card != null:
		card.resolve("reject")
	await _wait_idle(dock)
	check(not root().has_node("MockSprite"), "rejected call did not run")
	check(card != null and card.get_status() == "rejected", "card shows rejected")
	var hist: Array = dock.agent.history
	check(hist.size() >= 3 and hist[2].content[0].is_error and "rejected" in hist[2].content[0].content, "rejection reported to the model", hist.size())

	# The dock's Auto-approve toggle: switching it on approves what is waiting and is remembered.
	check(not dock._auto_approve.button_pressed, "auto-approve toggle reflects the setting (off)")
	dock._new_chat()
	dock._send("make a sprite")
	card = await _wait_for_awaiting_card(dock)
	check(card != null, "card waits while auto-approve is off")
	dock._auto_approve.button_pressed = true
	await _wait_idle(dock)
	check(root().has_node("MockSprite"), "turning auto-approve on approved the waiting call")
	check(bool(Settings.get_value("auto_approve")), "toggle saved to settings")
	await plugin.executor.execute("remove_node", {"path": "MockSprite"}, "mcp")
	dock._auto_approve.button_pressed = false
	check(not bool(Settings.get_value("auto_approve")), "toggle off saved")
	Settings.set_value("auto_approve", true)


func _test_fix_errors_flow() -> void:
	print("\n-- Fix errors button")
	Settings.set_value("provider", "anthropic")
	Settings.set_value("auto_approve", true)
	var ex: RefCounted = plugin.executor
	await ex.execute("create_scene", {"path": "res://fixme/bug.tscn", "root_type": "Node2D"}, "mcp")
	var buggy := "extends Node2D\n\nvar target: Node = null\n\n\nfunc _ready() -> void:\n\ttarget.queue_free()\n"
	await ex.execute("create_script", {"path": "res://fixme/bug.gd", "content": buggy, "attach_to": "."}, "mcp")
	await ex.execute("save_scene", {}, "mcp")
	var first: Dictionary = await ex.execute("run_current_scene", {"wait_seconds": 3}, "mcp")
	await ex.execute("stop_project", {}, "mcp")
	check(first.ok and first.result.errors.any(func(e: String) -> bool: return e.contains("bug.gd")), "the broken scene produces an error", first.get("result"))
	var dock: Control = plugin.dock
	dock._new_chat()
	dock._on_fix_errors()
	await plugin.get_tree().process_frame
	await _wait_idle(dock)
	var hist: Array = dock.agent.history
	check(hist.size() > 0 and str(hist[0].content[-1].text).contains("bug.gd"), "Fix errors sends the error list to the agent", hist.size())
	var trace: Array = []
	for m in hist:
		for b in m.content:
			if b.get("type") == "tool_use":
				trace.append(b.name)
			elif b.get("type") == "tool_result":
				trace.append(("ok " if not b.is_error else "ERR ") + str(b.content).left(160))
	check(FileAccess.get_file_as_string("res://fixme/bug.gd").contains("if target != null"), "the agent's fix was written", trace)
	var run_result: Variant = null
	for m in hist:
		for b in m.content:
			if b.get("type") == "tool_result" and str(b.get("content", "")).contains("\"running\""):
				run_result = JSON.parse_string(b.content)
	check(run_result != null and run_result.errors.is_empty(), "re-run after the fix reports no errors", run_result)


## Acceptance: "Make a 2D player with WASD movement and a camera" from the chat dock. The model
## is scripted by the mock, but every tool call, the run and the undo are real.
func _test_acceptance_chat() -> void:
	print("\n-- acceptance: 2D player from the chat dock")
	Settings.set_value("provider", "anthropic")
	Settings.set_value("auto_approve", true)
	var dock: Control = plugin.dock
	dock._new_chat()
	dock._send("Make a 2D player with WASD movement and a camera")
	await plugin.get_tree().process_frame
	await _wait_idle(dock, 60000)
	var r := root()
	check(r != null and r.scene_file_path == "res://player/player.tscn" and r is CharacterBody2D, "player scene with CharacterBody2D root")
	var types: Array = r.get_children().map(func(n: Node) -> String: return n.get_class())
	types.sort()
	check(types == ["Camera2D", "CollisionShape2D", "Sprite2D"], "collision shape, sprite and camera", types)
	check(r.get_script() != null and r.get_script().resource_path == "res://player/player.gd", "movement script attached")
	check(FileAccess.get_file_as_string("res://player/player.tscn").contains("player.gd"), "scene saved with the script")
	var run: Variant = null
	for m in dock.agent.history:
		for b in m.content:
			if b.get("type") == "tool_result" and str(b.get("content", "")).contains("\"running\""):
				run = JSON.parse_string(b.content)
	check(run != null and run.running and run.errors.is_empty(), "the scene ran without errors", run)
	check(dock.agent.history[-1].role == "assistant" and dock._cards.size() == 9, "nine tool cards and a final summary", dock._cards.size())
	# Every change in the scene can be undone with Ctrl+Z.
	var ur := plugin.get_undo_redo()
	var hist := ur.get_history_undo_redo(ur.get_object_history_id(r))
	var undos := 0
	while hist.has_undo() and undos < 20:
		hist.undo()
		undos += 1
	check(r.get_child_count() == 0 and r.get_script() == null, "undo reverts every node and the script (%d steps)" % undos, [r.get_child_count(), r.get_script()])
	while hist.has_redo():
		hist.redo()
	check(r.get_child_count() == 3 and r.get_script() != null, "redo restores them")


func _test_image_attachments() -> void:
	print("\n-- image attachments")
	Settings.set_value("provider", "anthropic")
	var dock: Control = plugin.dock
	dock._new_chat()
	var big := Image.create(3000, 1500, false, Image.FORMAT_RGBA8)
	big.fill(Color.RED)
	check(dock._add_image(big, "big"), "image attached")
	check(dock._images.size() == 1 and dock._attach_row.visible, "thumbnail shown above the input")
	var tex: Texture2D = dock._images[0].texture
	check(maxi(tex.get_width(), tex.get_height()) == 1568, "large image scaled to 1568 px", [tex.get_width(), tex.get_height()])
	var png := Image.create(32, 32, false, Image.FORMAT_RGBA8)
	png.fill(Color.BLUE)
	png.save_png("res://test_drop.png")
	var drop := {"type": "files", "files": ["res://test_drop.png", "res://project.godot"]}
	check(dock._can_drop_images(Vector2.ZERO, drop), "FileSystem drag with an image is accepted")
	check(not dock._can_drop_images(Vector2.ZERO, {"type": "files", "files": ["res://project.godot"]}), "drag without images is refused")
	dock._drop_images(Vector2.ZERO, drop)
	check(dock._images.size() == 2, "dropped image attached (non-images ignored)", dock._images.size())
	check(dock._send_btn.ready_to_send, "send button lights up with only images attached")
	dock._send("image check")
	await plugin.get_tree().process_frame
	await _wait_idle(dock)
	var reply: String = str(dock.agent.history[-1].content[-1].get("text", ""))
	check(reply.contains("2 image(s)"), "both images reached the model as image blocks", reply)
	check(dock._images.is_empty() and not dock._attach_row.visible, "attachments cleared after sending")
	var first_user: Dictionary = dock.agent.history[0]
	check(first_user.content[0].type == "image" and first_user.content[0].media_type == "image/png", "images stored in the chat history")


func _test_tool_grouping() -> void:
	print("\n-- consecutive tool calls fold into one group")
	Settings.set_value("provider", "anthropic")
	Settings.set_value("auto_approve", true)
	var dock: Control = plugin.dock
	dock._new_chat()
	dock._send("can you check the project files and clean up unused files")
	await plugin.get_tree().process_frame
	await _wait_idle(dock, 30000)
	var groups: Array = []
	var single_rows := 0
	for c in dock._messages.get_children():
		if c is MessageView.ToolGroup:
			groups.append(c)
		elif c is MessageView.ToolCard:
			single_rows += 1
	check(groups.size() == 1 and single_rows == 0, "one group, no loose rows", [groups.size(), single_rows])
	if groups.is_empty():
		return
	var g: MessageView.ToolGroup = groups[0]
	check(g.cards.size() == 8, "all 8 calls are inside the group", g.cards.size())
	check(not g.is_expanded() and not g.list.get_parent().visible, "collapsed by default")
	check(g.header.text.begins_with("Listed") and g.header.text.contains("read a file"), "summary counts what was done in plain words", g.header.text)
	check(MessageView.ToolText.summarize_counts([{"name": "read_file", "args": {}}, {"name": "read_file", "args": {}}, {"name": "edit_file", "args": {}}, {"name": "run_shell_command", "args": {}}, {"name": "run_shell_command", "args": {}}, {"name": "search_in_files", "args": {"query": "jump"}}]) == "Read 2 files, edited a file, ran 2 commands, searched for \"jump\"", "group header counts calls like Claude")
	var TT = MessageView.ToolText
	var phrases := [
		TT.describe("read_file", {"path": "res://player.gd"}, "done"),
		TT.describe("edit_file", {"path": "res://player.gd"}, "running"),
		TT.describe("search_in_files", {"query": "jump"}, "done"),
		TT.describe("set_node_property", {"path": "Player", "property": "position", "value": [1, 2]}, "done"),
		TT.describe("tilemap_set_cells", {"path": "Ground"}, "done"),
		TT.describe("write_file", {"path": "res://a.gd"}, "failed"),
		TT.describe("git_commit", {}, "done"),
		TT.describe("game_send_input", {}, "running"),
	]
	check(phrases == ["Read player.gd", "Editing player.gd", "Searched for \"jump\"", "Set position on Player", "Set tilemap cells (Ground)", "Couldn't write a.gd", "Ran git commit", "Sending input in the game"], "tool calls are described in plain words", phrases)
	var summary: String = TT.summarize([
		{"name": "read_file", "args": {"path": "res://a.gd"}}, {"name": "read_file", "args": {"path": "res://b.gd"}},
		{"name": "edit_file", "args": {"path": "res://a.gd"}}, {"name": "edit_file", "args": {"path": "res://b.gd"}}, {"name": "edit_file", "args": {"path": "res://c.gd"}}, {"name": "edit_file", "args": {"path": "res://d.gd"}},
	])
	check(summary == "Read a.gd, b.gd  ·  Edited a.gd, b.gd +2 more", "a run of calls is summarised by action", summary)
	check(g.status_label.text == "✓", "group shows done", g.cards.filter(func(c: Variant) -> bool: return c.get_status() == "failed").map(func(c: Variant) -> String: return c.args_label.get_parsed_text().replace("
", " ") + " | " + c.result_label.get_parsed_text().replace("
", " ")))
	g.header.pressed.emit()
	check(g.is_expanded() and g.list.get_parent().visible, "click expands")
	g.header.pressed.emit()
	check(not g.is_expanded(), "click again collapses")
	var reply: String = str(dock.agent.history[-1].content[-1].get("text", ""))
	check(reply.contains("didn't delete"), "final answer shown after the group", reply)

	print("\n-- a group opens itself for approvals")
	var view: MessageView = dock._messages
	view.add_notice("separator")
	var a := view.add_tool_card("g1", "list_files")
	a.set_result({"ok": true, "result": {}})
	var b := view.add_tool_card("g2", "write_file")
	var grp: Variant = b.get_parent().get_parent().get_parent()
	check(grp is MessageView.ToolGroup and not grp.is_expanded(), "second call folded the first into a new group")
	b.ask_approval()
	await plugin.get_tree().process_frame
	check(grp.is_expanded() and b.approval_box.visible, "waiting for approval expands the group")
	check(grp.status_label.text == "◐", "group shows waiting", grp.status_label.text)
	b.resolve("reject")


func _test_settings_text_and_permissions() -> void:
	print("\n-- text size and all-permissions settings")
	var dock: Control = plugin.dock
	dock._new_chat()
	dock._messages.add_user("size check")
	var reply = dock._messages.add_assistant()
	reply.set_text("Hello there")
	var label: RichTextLabel = reply.label
	var before := label.get_theme_font_size("normal_font_size")
	var dlg: AcceptDialog = dock._settings_dialog
	dlg.open()
	dlg._font_size.value = 20
	dlg._save()
	dlg.hide()
	var after := label.get_theme_font_size("normal_font_size")
	check(after > before and absi(after - roundi(before * 20.0 / 14.0)) <= 1, "existing messages resize (%d -> %d)" % [before, after])
	check(dock._prompt.get_theme_font_size("font_size") >= 19, "input box resizes", dock._prompt.get_theme_font_size("font_size"))
	var later = dock._messages.add_assistant()
	later.set_text("new")
	check(later.label.get_theme_font_size("normal_font_size") == after, "new messages use the new size")
	Settings.set_value("ui/font_size", 14)
	dock._apply_text_size()

	dlg.open()
	dlg._allow_all.button_pressed = true
	check(dlg._auto_approve.button_pressed and dlg._web.button_pressed and dlg._allow_push.button_pressed and not dlg._require_approval.button_pressed, "All permissions turns everything on")
	dlg._save()
	check(Settings.get_value("auto_approve") and Settings.get_value("git/allow_push") and not Settings.get_value("bridge/require_approval"), "saved")
	check(dock._auto_approve.button_pressed, "the dock's Auto toggle follows")
	dlg.open()
	check(dlg._allow_all.button_pressed, "switch shows on when everything is allowed")
	dlg._allow_push.button_pressed = false
	check(not dlg._allow_all.button_pressed, "switch turns off when one permission is removed")
	dlg._allow_all.button_pressed = true
	dlg._allow_all.button_pressed = false
	check(not dlg._auto_approve.button_pressed and not dlg._allow_push.button_pressed and dlg._web.button_pressed, "turning it off restores the defaults")
	dlg._save()
	dlg.hide()
	Settings.set_value("auto_approve", true)


func _wait_for_awaiting_card(dock: Control) -> Variant:
	var deadline := Time.get_ticks_msec() + 15000
	while Time.get_ticks_msec() < deadline:
		for c in dock._cards.values():
			if is_instance_valid(c) and c.is_awaiting():
				return c
		await plugin.get_tree().process_frame
	return null


func _wait_idle(dock: Control, timeout_ms: int = 15000) -> void:
	var deadline := Time.get_ticks_msec() + timeout_ms
	await plugin.get_tree().process_frame
	while dock.agent.running and Time.get_ticks_msec() < deadline:
		await plugin.get_tree().process_frame


func _test_dock_queue() -> void:
	print("\n-- dock: queued messages")
	Settings.set_value("provider", "anthropic")
	Settings.set_value("auto_approve", true)
	var dock: Control = plugin.dock
	dock._new_chat()
	dock._send("slow please")
	var until := Time.get_ticks_msec() + 5000
	while not dock.agent.running and Time.get_ticks_msec() < until:
		await plugin.get_tree().process_frame
	dock._prompt.text = "make a sprite"
	dock._update_send_button()
	check(not dock._send_btn.running, "typing while busy turns Stop into Queue")
	dock._send_btn.pressed.emit()
	check(dock._queue.size() == 1 and dock._prompt.text == "", "sending while busy queues the message", dock._queue)
	check(dock.agent.running, "the current run keeps going")
	check(dock._queue_box.visible, "the queue is shown above the input")
	var sent := false
	until = Time.get_ticks_msec() + 30000
	while not sent and Time.get_ticks_msec() < until:
		await plugin.get_tree().process_frame
		for m in dock.agent.history:
			if m.role == "user":
				for b in m.content:
					if b.get("type") == "text" and str(b.text) == "make a sprite":
						sent = true
	check(sent and dock._queue.is_empty(), "the queued message is sent when the run finishes")
	await _wait_idle(dock, 30000)
	# Stop puts queued messages back in the input instead of dropping them.
	dock._new_chat()
	dock._send("slow please")
	until = Time.get_ticks_msec() + 5000
	while not dock.agent.running and Time.get_ticks_msec() < until:
		await plugin.get_tree().process_frame
	dock._send("queued text")
	dock._send_btn.pressed.emit()  # empty input: Stop
	await _wait_idle(dock)
	for i in 5:
		await plugin.get_tree().process_frame
	check(dock._prompt.text == "queued text" and dock._queue.is_empty(), "Stop returns queued messages to the input", dock._prompt.text)
	# A picture attached while queueing goes with that message, not with whatever is sent next.
	dock._prompt.text = ""
	dock._new_chat()
	dock._send("slow please")
	until = Time.get_ticks_msec() + 5000
	while not dock.agent.running and Time.get_ticks_msec() < until:
		await plugin.get_tree().process_frame
	var pic := Image.create(64, 48, false, Image.FORMAT_RGBA8)
	pic.fill(Color(0.3, 0.5, 0.8))
	dock._add_image(pic, "booster.png")
	dock._send("fix booster or trail in here")
	dock._send("add max 200% ship speed")
	check(dock._queue.size() == 2 and dock._queue[0].images.size() == 1 and dock._queue[1].images.is_empty(), "the picture is queued with its own message", dock._queue.map(func(q: Dictionary) -> int: return q.images.size()))
	check(dock._images.is_empty(), "the input box no longer holds the queued picture")
	var row_thumbs: Array = dock._queue_box.find_children("*", "TextureRect", true, false)
	check(row_thumbs.size() == 1, "the queued row shows its picture", row_thumbs.size())
	var got_pic := false
	until = Time.get_ticks_msec() + 30000
	while not got_pic and Time.get_ticks_msec() < until:
		await plugin.get_tree().process_frame
		for m in dock.agent.history:
			if m.role == "user":
				var has_text := false
				var has_img := false
				for b in m.content:
					has_text = has_text or (b.get("type") == "text" and str(b.text) == "fix booster or trail in here")
					has_img = has_img or b.get("type") == "image"
				if has_text and has_img:
					got_pic = true
	check(got_pic, "the queued message is sent together with its picture")
	await _wait_idle(dock, 30000)
	await _wait_idle(dock, 30000)
	dock._new_chat()
	# "Send now": an urgent queued message stops the run and goes out at once; the rest wait.
	dock._new_chat()
	dock._send("slow please")
	until = Time.get_ticks_msec() + 5000
	while not dock.agent.running and Time.get_ticks_msec() < until:
		await plugin.get_tree().process_frame
	dock._send("later please")
	dock._send("urgent: stop and do this")
	var t_now := Time.get_ticks_msec()
	dock._send_queued_now(1)
	var urgent_sent := false
	until = Time.get_ticks_msec() + 15000
	while not urgent_sent and Time.get_ticks_msec() < until:
		await plugin.get_tree().process_frame
		for m in dock.agent.history:
			if m.role == "user":
				for b in m.content:
					if b.get("type") == "text" and str(b.text) == "urgent: stop and do this":
						urgent_sent = true
	check(urgent_sent and Time.get_ticks_msec() - t_now < 8000, "Send now stops the run and sends the message at once", Time.get_ticks_msec() - t_now)
	check(dock._queue.map(func(q: Dictionary) -> String: return q.text) == ["later please"] or dock._queue.is_empty(), "the other queued message keeps waiting (or follows after)", dock._queue)
	await _wait_idle(dock, 30000)
	dock._prompt.text = ""
	Settings.set_value("auto_approve", false)
	dock._new_chat()


func _test_stop_kills_commands() -> void:
	print("\n-- Stop ends a running command and what it started")
	var ToolGroup = load("res://addons/dradron/tools/tool_group.gd")
	var win := OS.get_name() == "Windows"
	# A shell that starts a long-running child: the child must die too, not just the shell.
	var cmd := "ping -n 30 127.0.0.1 >NUL" if win else "sleep 30"
	var state := {"done": false, "r": {}}
	var started := Time.get_ticks_msec()
	var runner := func() -> void:
		state.r = await plugin.executor.execute("run_shell_command", {"command": cmd, "timeout_seconds": 60}, "mcp")
		state.done = true
	runner.call()
	await plugin.get_tree().create_timer(1.5).timeout
	check(not state.done, "the command is still running before Stop")
	ToolGroup.stop_running()
	var until := Time.get_ticks_msec() + 10000
	while not state.done and Time.get_ticks_msec() < until:
		await plugin.get_tree().process_frame
	var took := (Time.get_ticks_msec() - started) / 1000.0
	check(state.done and took < 8.0, "Stop ends the command within seconds", took)
	check(state.done and str(state.r.get("result", {}).get("output", "")).contains("Stopped by the user"), "the result says it was stopped", state.r)
	if win:
		var out: Array = []
		OS.execute("tasklist", ["/FI", "IMAGENAME eq PING.EXE", "/NH"], out)
		check(not "\n".join(PackedStringArray(out)).to_lower().contains("ping.exe"), "the command's child process is gone too", out)


func _user_bubbles(dock: Control) -> int:
	return dock._messages.get_children().filter(func(c: Node) -> bool: return "_plain" in c and c.has_method("set_collapsed")).size()


func _test_lazy_history() -> void:
	print("\n-- dock: long chats load earlier messages on scroll")
	var dock: Control = plugin.dock
	var history: Array = []
	for i in 30:
		history.append({"role": "user", "content": [{"type": "text", "text": "question %d" % i}]})
		history.append({"role": "assistant", "provider": "anthropic", "content": [{"type": "text", "text": "answer %d\n\n%s" % [i, "A line of explanation.\n".repeat(6)]}]})
	var path := "user://dradron/chats/lazy_test.json"
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(JSON.stringify({"id": "lazy_test", "title": "Lazy", "history": history}))
	f.close()
	check(dock._load_chat_file(path), "long chat opens")
	for i in 5:
		await plugin.get_tree().process_frame
	check(_user_bubbles(dock) == 12 and dock._render_from > 0, "only the last 12 turns are drawn at first", _user_bubbles(dock))
	check(dock.agent.history.size() == 60, "the whole chat is still in the conversation")
	await plugin.get_tree().create_timer(0.8).timeout
	var loads := 0
	while dock._render_from > 0 and loads < 8:
		var before := _user_bubbles(dock)
		dock._scroll.scroll_vertical = 0
		var until := Time.get_ticks_msec() + 3000
		while _user_bubbles(dock) == before and Time.get_ticks_msec() < until:
			await plugin.get_tree().process_frame
		for i in 4:
			await plugin.get_tree().process_frame
		loads += 1
		if loads == 1:
			check(_user_bubbles(dock) == 18, "scrolling to the top loads 6 more turns", _user_bubbles(dock))
			check(dock._scroll.scroll_vertical > 300, "the view stays on the same messages (no jump to the top)", dock._scroll.scroll_vertical)
	check(_user_bubbles(dock) == 30 and dock._render_from == 0, "keeps loading until the whole chat is shown", _user_bubbles(dock))
	DirAccess.remove_absolute(path)
	dock._new_chat()


func _test_history_window() -> void:
	print("\n-- dock: at most 36 turns stay drawn while scrolling a long chat")
	var dock: Control = plugin.dock
	var history: Array = []
	for i in 100:
		history.append({"role": "user", "content": [{"type": "text", "text": "question %d" % i}]})
		history.append({"role": "assistant", "provider": "anthropic", "content": [{"type": "text", "text": "answer %d\n\n%s" % [i, "A line of explanation.\n".repeat(6)]}]})
	var path := "user://dradron/chats/window_test.json"
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(JSON.stringify({"id": "window_test", "title": "Window", "history": history}))
	f.close()
	dock._load_chat_file(path)
	await plugin.get_tree().create_timer(0.8).timeout
	var most := _user_bubbles(dock)
	var steps := 0
	while dock._render_from > 0 and steps < 20:
		var from_before: int = dock._render_from
		dock._scroll.scroll_vertical = 0
		var until := Time.get_ticks_msec() + 3000
		while dock._render_from == from_before and Time.get_ticks_msec() < until:
			await plugin.get_tree().process_frame
		for i in 4:
			await plugin.get_tree().process_frame
		most = maxi(most, _user_bubbles(dock))
		steps += 1
	check(dock._render_from == 0 and dock._render_to >= 0, "scrolling up reaches the first message and drops the latest turns", [dock._render_from, dock._render_to])
	check(most <= 36, "never more than 36 turns drawn on the way up", most)
	var first: Control = dock._messages.get_children().filter(func(c: Node) -> bool: return c.has_meta("history_index"))[0]
	check(str(first.get("_plain")) == "question 0", "the very first question is on screen", first.get("_plain"))
	steps = 0
	while dock._render_to >= 0 and steps < 20:
		var to_before: int = dock._render_to
		dock._scroll.scroll_vertical = int(dock._scroll.get_v_scroll_bar().max_value)
		var until2 := Time.get_ticks_msec() + 3000
		while dock._render_to == to_before and Time.get_ticks_msec() < until2:
			await plugin.get_tree().process_frame
		for i in 6:
			await plugin.get_tree().process_frame
		most = maxi(most, _user_bubbles(dock))
		steps += 1
	var heads: Array = dock._messages.get_children().filter(func(c: Node) -> bool: return c.has_meta("history_index"))
	check(dock._render_to == -1 and str(heads[-1].get("_plain")) == "question 99", "scrolling back down returns to the latest message", [dock._render_to, heads[-1].get("_plain")])
	check(most <= 36, "never more than 36 turns drawn on the way down", most)
	DirAccess.remove_absolute(path)
	dock._new_chat()


func _http(method: int, path: String, body: String = "") -> Dictionary:
	var client := HTTPClient.new()
	client.connect_to_host("127.0.0.1", int(plugin.mcp_http.get_url().get_slice(":", 2).get_slice("/", 0)))
	var until := Time.get_ticks_msec() + 3000
	while client.get_status() in [HTTPClient.STATUS_CONNECTING, HTTPClient.STATUS_RESOLVING] and Time.get_ticks_msec() < until:
		client.poll()
		await plugin.get_tree().process_frame
	client.request(method, path, ["Content-Type: application/json"], body)
	while client.get_status() == HTTPClient.STATUS_REQUESTING and Time.get_ticks_msec() < until:
		client.poll()
		await plugin.get_tree().process_frame
	var text := PackedByteArray()
	while client.get_status() == HTTPClient.STATUS_BODY and Time.get_ticks_msec() < until:
		client.poll()
		text.append_array(client.read_response_body_chunk())
		await plugin.get_tree().process_frame
	return {"code": client.get_response_code(), "body": text.get_string_from_utf8()}


func _test_voice_plumbing() -> void:
	print("\n-- voice input: page, events and live text")
	var server: Node = plugin.mcp_http
	var dock: Control = plugin.dock
	server.voice_key = ""
	var closed: Dictionary = await _http(HTTPClient.METHOD_GET, "/voice?key=anything")
	check(closed.code == 403, "no voice page without an active session", closed.code)
	server.voice_key = "k123"
	var wrong: Dictionary = await _http(HTTPClient.METHOD_GET, "/voice?key=nope")
	check(wrong.code == 403, "a wrong session key is refused", wrong.code)
	var page: Dictionary = await _http(HTTPClient.METHOD_GET, "/voice?key=k123")
	check(page.code == 200 and str(page.body).contains("const KEY = \"k123\"") and str(page.body).contains("SpeechRecognition"), "the voice page is served with its session key", page.code)
	var got := {"ev": {}}
	var on_ev := func(ev: Dictionary) -> void: got.ev = ev
	server.voice_event.connect(on_ev)
	var posted: Dictionary = await _http(HTTPClient.METHOD_POST, "/voice/event?key=k123", JSON.stringify({"type": "text", "final": "make the player", "interim": "jump"}))
	check(posted.code == 200 and str(got.ev.get("final", "")) == "make the player", "recognised text reaches the editor", got.ev)
	server.voice_event.disconnect(on_ev)
	server.voice_stop = true
	var poll: Dictionary = await _http(HTTPClient.METHOD_GET, "/voice/poll?key=k123")
	check(str(poll.body).contains("\"stop\":true"), "the page is told to stop", poll.body)
	server.voice_key = ""
	server.voice_stop = false
	dock._prompt.text = "Please"
	dock._voice_base = "Please"
	dock._on_voice_text("make the player", "jump higher")
	check(dock._prompt.text == "Please make the player jump higher", "speech is added to what was already typed, live", dock._prompt.text)
	dock._prompt.text = ""


func _test_stay_on_tab() -> void:
	print("\n-- the Dradron tab stays in front while tools open scenes and scripts")
	var tree := plugin.get_tree()
	EditorInterface.set_main_screen_editor("Dradron")
	for i in 10:
		await tree.process_frame
	if not plugin._tab_open:
		check(true, "(no main-screen tab in this editor mode; skipped)")
		return
	var seen: Array = []
	var on_change := func(sc: String) -> void: seen.append(sc)
	plugin.main_screen_changed.connect(on_change)
	await plugin.executor.execute("create_script", {"path": "res://stay/level.gd", "extends": "Node2D", "overwrite": true}, "mcp")
	await plugin.executor.execute("open_in_editor", {"path": "res://stay/level.gd"}, "mcp")
	for i in 60:
		await tree.process_frame
	plugin.main_screen_changed.disconnect(on_change)
	check(plugin._tab_open, "a tool opening a script does not take the user away from the Dradron tab", seen)
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	click.position = Vector2(400, 2)
	Input.parse_input_event(click)
	await tree.process_frame
	await plugin.executor.execute("get_project_info", {}, "mcp")
	EditorInterface.set_main_screen_editor("2D")
	for i in 30:
		await tree.process_frame
	check(not plugin._tab_open, "a tab the user clicks in the top bar is respected")


func _key(dock: Control, code: Key) -> void:
	var ev := InputEventKey.new()
	ev.keycode = code
	ev.pressed = true
	dock._on_input_gui(ev)


func _test_prompt_recall() -> void:
	print("\n-- Up / Down in the input box bring back earlier messages")
	var dock: Control = plugin.dock
	dock._new_chat()
	dock.agent.history = [
		{"role": "user", "content": [{"type": "text", "text": "first question"}]},
		{"role": "assistant", "content": [{"type": "text", "text": "a"}]},
		{"role": "user", "content": [{"type": "tool_result", "tool_use_id": "x", "content": "ok"}]},
		{"role": "user", "content": [{"type": "text", "text": "scene tree...", "_context": ["Scene"]}, {"type": "text", "text": "second\nquestion"}]},
		{"role": "assistant", "content": [{"type": "text", "text": "b"}]},
	]
	dock._prompt.text = "my draft"
	dock._prompt.set_caret_line(0)
	_key(dock, KEY_UP)
	check(dock._prompt.text == "second\nquestion", "Up shows the last message (without attached context)", dock._prompt.text)
	dock._prompt.set_caret_line(0)
	_key(dock, KEY_UP)
	check(dock._prompt.text == "first question", "Up again shows the one before", dock._prompt.text)
	_key(dock, KEY_UP)
	check(dock._prompt.text == "first question", "Up stops at the oldest message")
	_key(dock, KEY_DOWN)
	check(dock._prompt.text == "second\nquestion", "Down goes forward again")
	dock._prompt.set_caret_line(dock._prompt.get_line_count() - 1)
	_key(dock, KEY_DOWN)
	check(dock._prompt.text == "my draft", "Down past the newest brings back the draft", dock._prompt.text)
	dock._prompt.text = "line one\nline two"
	dock._prompt.set_caret_line(1)
	_key(dock, KEY_UP)
	check(dock._prompt.text == "line one\nline two", "Up inside a multi-line message just moves the cursor")
	dock._prompt.text = ""
	dock._new_chat()


func _test_image_preview() -> void:
	print("\n-- clicking an image in the chat opens a large preview")
	var dock: Control = plugin.dock
	dock._new_chat()
	var img := Image.create(640, 360, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.2, 0.3, 0.6))
	dock._messages.add_user("look at this", [], [ImageTexture.create_from_image(img)])
	await plugin.get_tree().process_frame
	var thumbs: Array = dock._messages.find_children("*", "TextureRect", true, false).filter(func(t: Node) -> bool: return (t as Control).mouse_default_cursor_shape == Control.CURSOR_POINTING_HAND)
	check(thumbs.size() == 1, "a sent image is clickable", thumbs.size())
	if thumbs.is_empty():
		return
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	thumbs[0].gui_input.emit(click)
	await plugin.get_tree().process_frame
	var popups: Array = EditorInterface.get_base_control().get_children().filter(func(c: Node) -> bool: return c is PopupPanel and (c as Window).visible and c.has_meta("dradron_ui"))
	check(popups.size() == 1 and str(popups[0].find_children("*", "Label", true, false)[0].text).contains("640 × 360"), "the preview opens with the image and its size")
	for pp in popups:
		(pp as Window).hide()
	await plugin.get_tree().process_frame
	dock._new_chat()


func _test_large_import() -> void:
	print("\n-- hundreds of new assets are left for an editor restart, not imported mid-session")
	var dir := "res://pack_test/models"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
	var paths: Array = []
	for i in 70:
		var img := Image.create(8, 8, false, Image.FORMAT_RGBA8)
		img.save_png(ProjectSettings.globalize_path(dir.path_join("p_%02d.png" % i)))
		paths.append(dir.path_join("p_%02d.png" % i))
	var t := Time.get_ticks_msec()
	var r: Dictionary = await plugin.executor.execute("refresh_filesystem", {"paths": paths}, "mcp")
	check(r.ok and str(r.result.get("not_imported", "")) == "70" and Time.get_ticks_msec() - t < 3000, "a large batch returns at once and says why", r.get("result"))
	await plugin.get_tree().process_frame
	var buttons: Array = plugin.dock._messages.find_children("*", "Button", true, false).filter(func(b: Node) -> bool: return (b as Button).text == "Restart editor")
	check(buttons.size() == 1, "the chat offers to restart the editor", buttons.size())
	var r2: Dictionary = await plugin.executor.execute("refresh_filesystem", {}, "mcp")
	check(str(r2.result.get("not_imported", "")).begins_with("More than"), "without paths the new files are counted first", r2.get("result"))
	for p in paths:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(p))
	plugin.dock._new_chat()


## A provider whose request never comes back (as when its code stops unexpectedly).
class HangingProvider:
	extends RefCounted
	signal stream_event(ev: Dictionary)
	var cancelled := false
	func idle_timeout_ms() -> int:
		return 100
	func cancel() -> void:
		cancelled = true
	func send(tree: SceneTree, _s: String, _m: Array, _t: Array) -> Dictionary:
		while true:
			await tree.process_frame
		return {}


func _test_watchdog() -> void:
	print("\n-- a request that never comes back cannot hang the run")
	var loop := AgentLoop.new(plugin.registry, plugin.executor, plugin.get_tree())
	loop.watchdog_ms = 300
	var fake := HangingProvider.new()
	loop._provider = fake
	var t := Time.get_ticks_msec()
	var r: Dictionary = await loop._send_watched([], [])
	check(not r.ok and str(r.error).contains("stopped answering") and Time.get_ticks_msec() - t < 3000 and fake.cancelled, "the watchdog gives up and cancels the request", r)
	var fake2 := HangingProvider.new()
	loop._provider = fake2
	loop.watchdog_ms = 600000
	var stopper := func() -> void:
		await plugin.get_tree().create_timer(0.3).timeout
		loop._cancel = true
	stopper.call()
	t = Time.get_ticks_msec()
	var r2: Dictionary = await loop._send_watched([], [])
	check(r2.get("cancelled", false) and Time.get_ticks_msec() - t < 2000, "Stop ends the wait even if the request never returns", r2)


func _test_provider_switch_routing() -> void:
	print("\n-- switching to Ollama sends messages to Ollama only")
	var tree := plugin.get_tree()
	var server := TCPServer.new()
	var port := 47900
	while server.listen(port, "127.0.0.1") != OK and port < 47950:
		port += 1
	var keep_provider: Variant = Settings.get_value("provider")
	Settings.set_value("provider", "ollama")
	Settings.set_value("ollama/base_url", "http://localhost:%d" % port)
	Settings.set_value("ollama/model", "switch-test-model")
	var dock: Control = plugin.dock
	dock._new_chat()
	# A Claude Code session left from earlier messages (a stand-in process here).
	var stand_in := OS.create_process("ping", ["-n", "60", "127.0.0.1"] if OS.get_name() == "Windows" else ["-c", "60", "127.0.0.1"], false)
	dock.agent.claude_code._pid = stand_in
	check(dock.agent.claude_code._is_alive(), "(a leftover Claude Code session is running)")
	dock._on_settings_saved()
	check(not dock.agent.claude_code._is_alive() and not OS.is_process_running(stand_in), "switching to another provider ends the leftover Claude Code session")
	dock._send("hello local model")
	var request := ""
	var until := Time.get_ticks_msec() + 10000
	var peer: StreamPeerTCP = null
	while Time.get_ticks_msec() < until and request.find("\r\n\r\n") == -1:
		await tree.process_frame
		if peer == null and server.is_connection_available():
			peer = server.take_connection()
		if peer != null:
			peer.poll()
			if peer.get_available_bytes() > 0:
				request += peer.get_utf8_string(peer.get_available_bytes())
	until = Time.get_ticks_msec() + 3000
	while peer != null and Time.get_ticks_msec() < until and not request.contains("switch-test-model"):
		await tree.process_frame
		peer.poll()
		if peer.get_available_bytes() > 0:
			request += peer.get_utf8_string(peer.get_available_bytes())
	check(request.begins_with("POST /api/chat") and request.contains("\"model\":\"switch-test-model\""), "the message goes to Ollama's /api/chat with the chosen model", request.left(120))
	if peer != null:
		var reply := "{\"message\":{\"role\":\"assistant\",\"content\":\"Hi from Ollama\"},\"done\":false}\n{\"message\":{\"role\":\"assistant\",\"content\":\"\"},\"done\":true,\"done_reason\":\"stop\"}\n"
		peer.put_data(("HTTP/1.1 200 OK\r\nContent-Type: application/x-ndjson\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % reply.to_utf8_buffer().size() + reply).to_utf8_buffer())
		peer.disconnect_from_host()
	await _wait_idle(dock, 10000)
	var last: Dictionary = dock.agent.history[-1] if not dock.agent.history.is_empty() else {}
	check(str(last.get("provider", "")) == "ollama" and str(last.get("model", "")) == "switch-test-model", "the reply is recorded as Ollama's", [last.get("provider"), last.get("model")])
	check(not dock.agent.claude_code._is_alive(), "Claude Code was not started")
	server.stop()
	Settings.set_value("provider", keep_provider)
	dock._new_chat()


func _last_user_text(dock: Control) -> String:
	var last := ""
	for m in dock.agent.history:
		if m.role == "user" and typeof(m.content) == TYPE_ARRAY and not m.content.is_empty() and m.content[0].get("type") == "text":
			last = str(m.content[0].text)
	return last


func _test_usage_limit_wait() -> void:
	print("
-- waiting for a usage limit to reset, then continuing")
	# Reset times from each kind of provider.
	var t0 := 1800000000.0
	check(Anthropic.reset_time({"retry-after": "120"}, t0) == 1800000120, "retry-after seconds")
	check(Anthropic.reset_time({"x-ratelimit-reset-requests": "1m30s", "x-ratelimit-reset-tokens": "6m0s"}, t0) == 1800000360, "OpenAI-style resets, the latest wins")
	var iso := Time.get_datetime_string_from_unix_time(1800000600) + "Z"
	check(Anthropic.reset_time({"anthropic-ratelimit-tokens-reset": iso}, t0) == 1800000600, "Anthropic RFC 3339 reset", iso)
	check(Anthropic.reset_time({"content-type": "application/json"}, t0) == 0, "no reset header: unknown")
	check(Anthropic.http_error(429, "{\"error\":{\"message\":\"slow down\"}}", {"retry-after": "60"}).has("limit"), "HTTP 429 is a limit")
	check(not Anthropic.http_error(429, "{\"error\":{\"type\":\"insufficient_quota\",\"message\":\"check your plan and billing details\"}}", {}).has("limit"), "out of credit is not waited for")
	check(not Anthropic.http_error(500, "boom", {}).has("limit"), "server errors are not limits")
	var info := {"status": "rejected", "resetsAt": 1800003600, "rateLimitType": "five_hour"}
	var lim: Dictionary = ClaudeCodeSessionScript.limit_info("Claude AI usage limit reached", info)
	check(lim.get("resets_at") == 1800003600 and lim.get("kind") == "five_hour", "Claude plan limit and its reset time", lim)
	check(ClaudeCodeSessionScript.limit_info("Claude AI usage limit reached|1800007200", {}).get("resets_at") == 1800007200, "reset time from the error text")
	check(ClaudeCodeSessionScript.limit_info("You've hit your limit", {"status": "allowed", "unifiedWindows": {"seven_day": {"status": "rejected", "resetsAt": 1800090000}}}).get("resets_at") == 1800090000, "reset time from the rejected window")
	check(ClaudeCodeSessionScript.limit_info("Tool failed", {"status": "allowed"}).is_empty(), "other errors are not limits")
	var dock: Control = plugin.dock
	check(dock.wait_text(4500) == "1 h 15 min" and dock.wait_text(30) == "less than a minute" and dock.wait_text(200000) == "2 d 7 h", "readable wait times")
	var kept_before := DisplayServer.screen_is_kept_on()
	# A run that hits a long limit waits for the reset; queued messages wait with it.
	Settings.set_value("provider", "anthropic")
	Settings.set_value("agent/continue_after_limit", true)
	dock._new_chat()
	dock._send("usage limit test")
	await plugin.get_tree().process_frame
	await _wait_idle(dock)
	check(not dock._limit_wait.is_empty() and dock._limit_wait.get("known", false), "the run stopped at the limit and waits", dock._limit_wait)
	var left := int(dock._limit_wait.get("until", 0)) - int(Time.get_unix_time_from_system())
	check(left > 150 and left <= 181, "until the reset plus a minute", left)
	check(_buttons(dock, "Continue now").size() == 1 and _buttons(dock, "Don't wait").size() == 1, "with Continue now and Don't wait")
	check(dock._kept_awake, "the computer is kept awake while waiting")
	dock._enqueue("then say hi")
	check(dock._queue.size() == 1, "a message queued during the wait waits too")
	await plugin.get_tree().process_frame  # the queue is saved with the chat
	var path := "user://dradron/chats/%s.json" % dock._chat_id
	var saved: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	check(typeof(saved) == TYPE_DICTIONARY and saved.has("limit_wait") and not saved.in_progress, "the wait is saved with the chat")
	# As after restarting Godot: the chat reopens still waiting.
	dock._load_chat_file(path, true)
	check(not dock._limit_wait.is_empty() and _buttons(dock, "Continue now").size() == 1 and dock._queue.size() == 1, "after reopening it still waits, with the queue")
	check(_buttons(dock, "Don't continue").is_empty(), "no crash-resume countdown at the same time")
	# Fast-forward to the reset: it continues by itself, then sends the queued message.
	dock._limit_wait["until"] = int(Time.get_unix_time_from_system()) - 1
	var deadline := Time.get_ticks_msec() + 15000
	while not dock.agent.running and Time.get_ticks_msec() < deadline:
		await plugin.get_tree().create_timer(0.1).timeout
	check(dock.agent.running and _last_user_text(dock).contains("usage limit has reset"), "it continued by itself at the reset", _last_user_text(dock))
	check(dock._kept_awake, "kept awake while the task runs unattended")
	await _wait_idle(dock)
	deadline = Time.get_ticks_msec() + 15000
	while (dock.agent.running or not _last_user_text(dock).contains("then say hi")) and Time.get_ticks_msec() < deadline:
		await plugin.get_tree().create_timer(0.1).timeout
	await _wait_idle(dock)
	check(_last_user_text(dock).contains("then say hi") and dock._queue.is_empty(), "the queued message was sent after the task continued", _last_user_text(dock))
	await plugin.get_tree().process_frame
	check(dock._limit_wait.is_empty() and not dock._kept_awake and DisplayServer.screen_is_kept_on() == kept_before, "afterwards the computer may sleep again")
	# Don't wait, the setting off, an unknown reset time and giving up.
	dock._new_chat()
	dock._start_limit_wait({"resets_at": int(Time.get_unix_time_from_system()) + 3600, "kind": "five_hour"})
	check(dock._limit_text().contains("5-hour limit") and dock._limit_text().contains("in 1 h"), "the notice names the limit and the time", dock._limit_text())
	var dont: Array = _buttons(dock, "Don't wait")
	if dont.size() == 1:
		(dont[0] as Button).pressed.emit()
	check(dock._limit_wait.is_empty() and _buttons(dock, "Continue").size() == 1 and not dock._kept_awake, "Don't wait stops waiting and offers Continue")
	Settings.set_value("agent/continue_after_limit", false)
	dock._limit_hits = 0
	dock._start_limit_wait({"resets_at": int(Time.get_unix_time_from_system()) + 3600, "kind": ""})
	check(dock._limit_wait.is_empty(), "with the setting off it does not wait")
	Settings.set_value("agent/continue_after_limit", true)
	dock._limit_hits = 0
	dock._start_limit_wait({"resets_at": 0, "kind": ""})
	var poll := int(dock._limit_wait.get("until", 0)) - int(Time.get_unix_time_from_system())
	check(not dock._limit_wait.get("known", true) and poll > 880 and poll <= 900, "no reset time: tries again in 15 minutes", poll)
	dock._limit_hits = dock.MAX_LIMIT_WAITS
	dock._start_limit_wait({"resets_at": 0, "kind": ""})
	check(dock._limit_wait.is_empty() and _notice_texts(dock).contains("stopped waiting"), "after many tries it stops waiting")
	dock._new_chat()
	check(dock._limit_wait.is_empty() and not dock._kept_awake, "a new chat ends the wait")


func _test_dead_run_recovery() -> void:
	print("\n-- a run that stopped on an error is ended, and Stop always works")
	var dock: Control = plugin.dock
	var tree := plugin.get_tree()
	dock._new_chat()
	# A run whose code died: marked running, waiting for nothing.
	dock._set_running(true)
	dock.agent.running = true
	dock.agent.awaiting = false
	dock._run_started = Time.get_ticks_msec() - 9000
	var until := Time.get_ticks_msec() + 15000
	while dock.agent.running and Time.get_ticks_msec() < until:
		await tree.process_frame
	var buttons: Array = dock._messages.find_children("*", "Button", true, false).filter(func(b: Node) -> bool: return (b as Button).text == "Continue")
	check(not dock.agent.running and not dock._busy and buttons.size() >= 1, "a dead run is ended within seconds and offers Continue", [dock.agent.running, buttons.size()])
	# A run stuck in a wait that Stop cannot reach.
	dock._new_chat()
	dock._set_running(true)
	dock.agent.running = true
	dock.agent.awaiting = true
	dock._run_started = Time.get_ticks_msec()
	var t := Time.get_ticks_msec()
	dock._on_stop()
	until = Time.get_ticks_msec() + 8000
	while dock.agent.running and Time.get_ticks_msec() < until:
		await tree.process_frame
	check(not dock.agent.running and Time.get_ticks_msec() - t < 5000, "Stop ends a stuck run within a few seconds", Time.get_ticks_msec() - t)
	dock._new_chat()
