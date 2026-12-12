@tool
extends RefCounted
## "Claude subscription" mode: uses the user's own Claude Code CLI as the model backend.
##
## Claude Code is Anthropic's app, so signing in with a Claude Pro/Max account there is the
## supported way to use a subscription. Dradron starts `claude -p` in the background with:
## - its built-in tools disabled (--tools=) and only Dradron's MCP endpoint connected
##   (--strict-mcp-config, HTTP server inside this plugin), so it can only use Dradron tools;
## - stream-json in and out, so one process serves many turns and text streams live;
## - Dradron's system prompt.
## Tool calls come back into the plugin over MCP and go through the normal executor (approvals,
## undo), so the dock shows cards for them exactly like the other providers.

signal stream_event(event: Dictionary)  # {type: "text"|"thinking"|"turn_start"|"tool_use"|"status"|"usage", ...}

const ToolGroup = preload("../tools/tool_group.gd")
const JsonConvert = preload("../tools/json_convert.gd")
const SERVER_NAME := "dradron"
const WEB_TOOLS := ["WebSearch", "WebFetch"]
## Claude Code's own connection to the Claude in Chrome extension (--chrome, "Browser control").
const CHROME_SERVER := "claude-in-chrome"
const STARTUP_TIMEOUT_MS := 60000

var session_id := ""
var running := false

var _pid := -1
var _exe_name := ""
var _launch_key := ""  # launch_key() of the running process
var _rate_limit := {}  # the last rate_limit_event's info in this turn
var _stdio: FileAccess = null
var _stderr: FileAccess = null
var _threads: Array[Thread] = []
var _mutex := Mutex.new()
var _out_lines: Array[String] = []
var _err_lines: Array[String] = []
var _cancelled := false
var _mcp_config_path := ""


# ---------------------------------------------------------------- locating and signing in

## Finds the Claude Code executable: the configured path, then the usual install locations,
## then PATH. Returns "" if it is not installed.
static func find_claude(configured: String = "") -> String:
	if configured != "" and FileAccess.file_exists(configured):
		return configured
	var home := OS.get_environment("USERPROFILE") if OS.get_name() == "Windows" else OS.get_environment("HOME")
	var candidates: Array[String] = []
	if OS.get_name() == "Windows":
		candidates = [home.path_join(".local/bin/claude.exe"), OS.get_environment("APPDATA").path_join("npm/claude.cmd")]
	else:
		candidates = [home.path_join(".local/bin/claude"), home.path_join(".claude/local/claude"),
			"/opt/homebrew/bin/claude", "/usr/local/bin/claude", "/usr/bin/claude"]
	for c in candidates:
		if FileAccess.file_exists(c):
			return c
	var out: Array = []
	if OS.get_name() == "Windows":
		OS.execute("where", ["claude"], out)
	else:
		OS.execute("/bin/sh", ["-lc", "command -v claude"], out)
	var lines := "\n".join(PackedStringArray(out)).replace("\r", "").split("\n", false)
	# Prefer a real executable over npm's .cmd shim on Windows.
	for l in lines:
		if l.strip_edges().ends_with(".exe"):
			return l.strip_edges()
	for l in lines:
		if FileAccess.file_exists(l.strip_edges()):
			return l.strip_edges()
	return ""


## Command + arguments, wrapping .cmd/.bat shims in cmd.exe on Windows.
static func _command(exe: String, args: Array) -> Array:
	if OS.get_name() == "Windows" and (exe.ends_with(".cmd") or exe.ends_with(".bat")):
		return ["cmd.exe", ["/c", exe] + args]
	return [exe, args]


## Runs `claude auth status --json` on a worker thread. Returns
## { installed, logged_in, method, email, subscription, error }.
static func auth_status(tree: SceneTree, configured_path: String = "") -> Dictionary:
	var exe := find_claude(configured_path)
	if exe == "":
		return {"installed": false, "logged_in": false, "error": "Claude Code is not installed."}
	var cmd := _command(exe, ["auth", "status", "--json"])
	# No thread: start the process with pipes, wait for it to exit, then read its (small) output.
	# An abandoned Thread would print a warning if the plugin is disabled mid-check.
	var p := OS.execute_with_pipe(cmd[0], PackedStringArray(cmd[1]))
	if p.is_empty():
		return {"installed": false, "logged_in": false, "error": "Could not run " + exe}
	var deadline := Time.get_ticks_msec() + 20000
	while OS.is_process_running(int(p.pid)) and Time.get_ticks_msec() < deadline:
		await tree.process_frame
	if OS.is_process_running(int(p.pid)):
		OS.kill(int(p.pid))
		return {"installed": true, "logged_in": false, "path": exe, "error": "claude auth status timed out"}
	var pipe: FileAccess = p.stdio
	var text := pipe.get_buffer(1 << 20).get_string_from_utf8()
	var start := text.find("{")
	var data: Variant = JSON.parse_string(text.substr(start)) if start != -1 else null
	if typeof(data) != TYPE_DICTIONARY:
		return {"installed": true, "logged_in": false, "path": exe, "error": text.strip_edges().left(300)}
	return {
		"installed": true,
		"path": exe,
		"logged_in": bool(data.get("loggedIn", false)),
		"method": str(data.get("authMethod", "")),
		"email": str(data.get("email", "")),
		"subscription": str(data.get("subscriptionType", "")),
		"error": "",
	}


## Opens Claude's sign-in page in the browser (via `claude auth login`, in its own console
## window so the user can follow along). Returns the process id, or -1.
static func start_login(configured_path: String = "") -> int:
	var exe := find_claude(configured_path)
	if exe == "":
		return -1
	var cmd := _command(exe, ["auth", "login", "--claudeai"])
	return OS.create_process(cmd[0], PackedStringArray(cmd[1]), true)


# ---------------------------------------------------------------- running turns

## Sends one user message (text plus optional images [{data, media_type}]) and streams the
## reply. opts: { exe, model, effort, system_prompt, mcp_url, token, tree }.
## Returns { ok, text, error, cancelled, cost_usd }.
## One user message as a line of Claude Code's stream-json input. Written with
## JsonConvert.stringify: Godot's JSON.stringify leaves control characters (e.g. the ESC of
## terminal colour codes in pasted output or editor context) unescaped, and Claude Code then
## rejects the line ("Error parsing streaming input line").
static func input_line(prompt: String, images: Array = []) -> String:
	var blocks: Array = []
	for img in images:
		blocks.append({"type": "image", "source": {"type": "base64", "media_type": str(img.get("media_type", "image/png")), "data": str(img.data)}})
	var text := JsonConvert.strip_ansi(prompt)
	blocks.append({"type": "text", "text": text if text != "" else "Please look at the attached image."})
	return JsonConvert.stringify({"type": "user", "message": {"role": "user", "content": blocks}}) + "\n"


func send_turn(prompt: String, opts: Dictionary, images: Array = []) -> Dictionary:
	var tree: SceneTree = opts.tree
	_cancelled = false
	running = true
	# Model, effort and web access are fixed when the process starts: after a change, start it
	# again (the conversation continues via --resume) instead of answering with the old model.
	if _is_alive() and launch_key(opts) != _launch_key:
		stop()
	if not _is_alive():
		var err := _start(opts)
		if err != "":
			running = false
			return {"ok": false, "text": "", "error": err, "cancelled": false}
	_rate_limit = {}
	_stdio.store_string(input_line(prompt, images))
	_stdio.flush()
	var state := {"text": "", "done": false, "result": {}, "started": Time.get_ticks_msec(), "got_init": false, "blocks": {}}
	while not state.done:
		if _cancelled:
			stop()
			running = false
			return {"ok": false, "text": state.text, "error": "Cancelled", "cancelled": true}
		for line in _take_lines():
			_handle_line(line, state)
		if state.done:
			break
		if not _is_alive() and _take_lines_peek() == 0:
			var stderr_text := "\n".join(PackedStringArray(_take_err_lines())).strip_edges()
			running = false
			_cleanup()
			return _with_limit({"ok": false, "text": state.text, "error": _explain_exit(stderr_text), "cancelled": false}, stderr_text)
		await tree.process_frame
	running = false
	var res: Dictionary = state.result
	if res.get("is_error", false) or str(res.get("subtype", "success")) != "success":
		var err_text := str(res.get("result", res.get("subtype", "error")))
		return _with_limit({"ok": false, "text": state.text, "error": _explain_error(err_text), "cancelled": false}, err_text)
	# Some Claude Code versions report a reached plan limit as the reply text of a "successful"
	# turn; with the rate limit rejected too, it is a limit, not an answer.
	var reply := str(res.get("result", ""))
	if str(_rate_limit.get("status", "")) == "rejected" and not limit_info(reply, {}).is_empty():
		return _with_limit({"ok": false, "text": "", "error": _explain_error(reply), "cancelled": false}, reply)
	return {"ok": true, "text": state.text, "error": "", "cancelled": false, "cost_usd": res.get("total_cost_usd", 0.0)}


func cancel() -> void:
	_cancelled = true


## Ends the background process (the conversation can still be resumed via session_id).
func stop() -> void:
	ToolGroup.kill_tree(_pid)  # with anything it started, so its pipes close too
	# The reader threads end once the killed process's pipes close; join them so nothing leaks.
	var deadline := Time.get_ticks_msec() + 2000
	for t in _threads:
		while t.is_alive() and Time.get_ticks_msec() < deadline:
			OS.delay_msec(10)
	_cleanup()


func reset() -> void:
	stop()
	session_id = ""


func _is_alive() -> bool:
	return _pid > 0 and OS.is_process_running(_pid)


## The running background process as {pid, name}, or {} — saved with the chat so that after
## a crash the next editor can end it (see end_orphan).
func process_info() -> Dictionary:
	return {"pid": _pid, "name": _exe_name} if _is_alive() else {}


## Ends a Claude Code process left behind by an editor that crashed. Godot does not take its
## child processes down with it, and that process would keep working on the conversation
## while the restarted editor resumes it. Only a process that still has the saved name is
## ended (a process id can be reused after the old one exits).
static func end_orphan(info: Dictionary) -> bool:
	var pid := int(info.get("pid", -1))
	var exe_name := str(info.get("name", "")).to_lower()
	if pid <= 0 or exe_name == "" or not OS.is_process_running(pid) or process_name(pid) != exe_name:
		return false
	ToolGroup.kill_tree(pid)
	return true


## The executable name of a running process (lowercase, e.g. "claude.exe"), or "".
static func process_name(pid: int) -> String:
	var out: Array = []
	if OS.get_name() == "Windows":
		OS.execute("tasklist", ["/FI", "PID eq %d" % pid, "/FO", "CSV", "/NH"], out)
		var line := "".join(out).strip_edges()
		return line.get_slice("\",", 0).trim_prefix("\"").to_lower() if line.begins_with("\"") else ""
	OS.execute("ps", ["-p", str(pid), "-o", "comm="], out)
	return "".join(out).strip_edges().get_file().to_lower()


## The start options a running process cannot change.
static func launch_key(opts: Dictionary) -> String:
	return "%s|%s|%s|%s" % [opts.get("model", ""), opts.get("effort", ""), bool(opts.get("web", false)), bool(opts.get("browser", false))]


## Claude Code's command line. Only Claude Code's web tools (when web access is on) and its
## Claude in Chrome tools (when browser control is on) are enabled; everything else goes
## through Dradron's own tools.
static func cli_args(opts: Dictionary, mcp_config_path: String, sp_path: String, resume_id: String = "") -> Array:
	var builtin: Array = WEB_TOOLS.duplicate() if bool(opts.get("web", false)) else []
	var allowed: Array = ["mcp__" + SERVER_NAME] + builtin
	var browser := bool(opts.get("browser", false))
	if browser:
		allowed.append("mcp__" + CHROME_SERVER)
	var args: Array = [
		"-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
		"--include-partial-messages", "--tools=" + ",".join(builtin), "--setting-sources=", "--strict-mcp-config",
		"--mcp-config", mcp_config_path, "--allowedTools", ",".join(allowed),
		"--permission-prompts", "none", "--system-prompt-file", sp_path,
	]
	if browser:
		args.append("--chrome")
	var model := str(opts.get("model", ""))
	if model != "":
		args += ["--model", model]
	var effort := str(opts.get("effort", ""))
	if effort != "" and effort != "default":
		args += ["--effort", effort]
	if resume_id != "":
		args += ["--resume", resume_id]
	return args


## Tools that run inside Claude Code rather than in Dradron: shown as cards from the stream.
static func is_builtin_tool(tool_name: String) -> bool:
	return tool_name in WEB_TOOLS or tool_name.begins_with("chrome_")


## Card name for a tool from Claude Code's stream: Dradron's own lose their MCP prefix, and
## "mcp__claude-in-chrome__navigate" becomes "chrome_navigate".
static func display_tool_name(raw: String) -> String:
	if raw.begins_with("mcp__%s__" % SERVER_NAME):
		return raw.trim_prefix("mcp__%s__" % SERVER_NAME)
	if raw.begins_with("mcp__%s__" % CHROME_SERVER):
		return "chrome_" + raw.trim_prefix("mcp__%s__" % CHROME_SERVER)
	return raw


func _start(opts: Dictionary) -> String:
	_launch_key = launch_key(opts)
	var exe: String = opts.get("exe", "")
	if exe == "":
		return "Claude Code was not found. Install it (npm install -g @anthropic-ai/claude-code, or see claude.com/claude-code), then sign in from Dradron settings."
	if str(opts.get("mcp_url", "")) == "":
		return "Dradron's MCP endpoint is not running. Enable the bridge in Dradron settings."
	var dir := OS.get_cache_dir().path_join("dradron")
	DirAccess.make_dir_recursive_absolute(dir)
	var sp_path := dir.path_join("claude_code_system_prompt.md")
	var f := FileAccess.open(sp_path, FileAccess.WRITE)
	if f == null:
		return "Could not write %s" % sp_path
	f.store_string(str(opts.get("system_prompt", "")))
	f.close()
	# The MCP config holds the bridge token, so it is deleted as soon as Claude Code has read it.
	_mcp_config_path = dir.path_join("claude_code_mcp_%d.json" % OS.get_process_id())
	f = FileAccess.open(_mcp_config_path, FileAccess.WRITE)
	if f == null:
		return "Could not write the MCP config"
	f.store_string(JsonConvert.stringify({"mcpServers": {SERVER_NAME: {
		"type": "http",
		"url": opts.mcp_url,
		"headers": {"Authorization": "Bearer " + str(opts.token), "X-Dradron-Source": "claude_code"},
	}}}))
	f.close()
	var cmd := _command(exe, cli_args(opts, _mcp_config_path, sp_path, session_id))
	# Tool calls may wait for the user to click Approve in the dock; give them up to 10 minutes
	# instead of Claude Code's shorter default MCP timeout. Child processes inherit this.
	OS.set_environment("MCP_TOOL_TIMEOUT", "600000")
	var p := OS.execute_with_pipe(cmd[0], PackedStringArray(cmd[1]))
	if p.is_empty():
		_remove_mcp_config()
		return "Could not start Claude Code at %s" % exe
	_pid = int(p.pid)
	_exe_name = str(cmd[0]).replace("\\", "/").get_file()
	_stdio = p.stdio
	_stderr = p.stderr
	# Fresh buffers for every process: a reader thread left over from a stopped process keeps
	# writing to its own old buffers and can never race with this one.
	var out_sink: Array[String] = []
	var err_sink: Array[String] = []
	_mutex.lock()
	_out_lines = out_sink
	_err_lines = err_sink
	_mutex.unlock()
	for spec in [[_stdio, out_sink], [_stderr, err_sink]]:
		var t := Thread.new()
		var pipe: FileAccess = spec[0]
		var sink: Array[String] = spec[1]
		t.start(_read_pipe.bind(pipe, sink))
		_threads.append(t)
	return ""


func _read_pipe(pipe: FileAccess, sink: Array[String]) -> void:
	while true:
		var line := pipe.get_line()
		if line == "" and pipe.get_error() != OK:
			break
		_mutex.lock()
		sink.append(line)
		_mutex.unlock()


func _take_lines() -> Array[String]:
	_mutex.lock()
	var out := _out_lines.duplicate()
	_out_lines.clear()
	_mutex.unlock()
	return out


func _take_lines_peek() -> int:
	_mutex.lock()
	var n := _out_lines.size()
	_mutex.unlock()
	return n


func _take_err_lines() -> Array[String]:
	_mutex.lock()
	var out := _err_lines.duplicate()
	_err_lines.clear()
	_mutex.unlock()
	return out


func _cleanup() -> void:
	_pid = -1
	_remove_mcp_config()
	for t in _threads:
		if t.is_started() and not t.is_alive():
			t.wait_to_finish()
	_threads = _threads.filter(func(t: Thread) -> bool: return t.is_alive())
	_stdio = null
	_stderr = null


func _remove_mcp_config() -> void:
	if _mcp_config_path != "" and FileAccess.file_exists(_mcp_config_path):
		DirAccess.remove_absolute(_mcp_config_path)
	_mcp_config_path = ""


func _handle_line(line: String, state: Dictionary) -> void:
	var start := line.find("{")
	if start == -1:
		return
	var ev: Variant = JSON.parse_string(line.substr(start))
	if typeof(ev) != TYPE_DICTIONARY:
		return
	match str(ev.get("type", "")):
		"system":
			if ev.get("subtype") == "init":
				session_id = str(ev.get("session_id", session_id))
				_remove_mcp_config()
				if str(ev.get("model", "")) != "":
					stream_event.emit({"type": "model", "model": str(ev.model), "from": "init"})
				var connected := false
				for s in ev.get("mcp_servers", []):
					if str(s.get("name", "")) == SERVER_NAME and str(s.get("status", "")) == "connected":
						connected = true
				if not connected:
					stream_event.emit({"type": "status", "text": "Claude Code could not connect to Dradron's tools (MCP endpoint). Check the bridge in settings.", "error": true})
		"stream_event":
			if ev.get("parent_tool_use_id") != null:
				return  # sub-agent traffic
			var e: Dictionary = ev.get("event", {})
			match str(e.get("type", "")):
				"message_start":
					stream_event.emit({"type": "turn_start"})
					# Each step's text becomes its own paragraph in the saved reply (the live view
					# shows steps as separate bubbles; a reloaded chat must not glue them together).
					if state.text != "" and not state.text.ends_with("

"):
						state.text = state.text.rstrip("
") + "

"
					var m := str(e.get("message", {}).get("model", ""))
					if m != "":
						stream_event.emit({"type": "model", "model": m, "from": "message"})
				"content_block_start":
					var block: Dictionary = e.get("content_block", {})
					match str(block.get("type", "")):
						"thinking", "redacted_thinking":
							stream_event.emit({"type": "thinking"})
						"tool_use":
							var tname := display_tool_name(str(block.get("name", "")))
							state.blocks[int(e.get("index", 0))] = {"id": str(block.get("id", "")), "name": tname, "json": ""}
							stream_event.emit({"type": "tool_use", "id": str(block.get("id", "")), "name": tname})
				"message_delta":
					var u: Variant = e.get("usage")
					if typeof(u) == TYPE_DICTIONARY and u.has("output_tokens"):
						stream_event.emit({"type": "tokens", "output": int(u.output_tokens)})
				"content_block_stop":
					var done: Variant = state.blocks.get(int(e.get("index", 0)))
					if done != null and is_builtin_tool(done.name):
						var parsed: Variant = JSON.parse_string(done.json) if done.json != "" else {}
						stream_event.emit({"type": "builtin_tool", "id": done.id, "name": done.name, "input": parsed if typeof(parsed) == TYPE_DICTIONARY else {}})
					state.blocks.erase(int(e.get("index", 0)))
				"content_block_delta":
					var delta: Dictionary = e.get("delta", {})
					if delta.get("type") == "input_json_delta" and state.blocks.has(int(e.get("index", 0))):
						state.blocks[int(e.get("index", 0))].json += str(delta.get("partial_json", ""))
					if delta.get("type") == "text_delta":
						state.text += str(delta.get("text", ""))
						stream_event.emit({"type": "text", "text": str(delta.get("text", ""))})
		"rate_limit_event":
			var info: Variant = ev.get("rate_limit_info", {})
			if typeof(info) == TYPE_DICTIONARY:
				_rate_limit = info
			stream_event.emit({"type": "usage", "info": info})
		"user":
			# Results of Claude Code's own tools (web search / fetch) come back as user turns.
			for c in ev.get("message", {}).get("content", []):
				if typeof(c) == TYPE_DICTIONARY and c.get("type") == "tool_result":
					var body: Variant = c.get("content", "")
					var shown := ""
					if typeof(body) == TYPE_ARRAY:
						for part in body:
							if typeof(part) == TYPE_DICTIONARY and part.get("type") == "text":
								shown += str(part.get("text", ""))
					else:
						shown = str(body)
					stream_event.emit({"type": "builtin_result", "id": str(c.get("tool_use_id", "")), "ok": not c.get("is_error", false), "text": shown.left(4000)})
		"result":
			state.result = ev
			state.done = true
			session_id = str(ev.get("session_id", session_id))


## Adds "limit" ({resets_at, kind}) to a failed turn that ran into the plan's usage limit.
func _with_limit(result: Dictionary, error_text: String) -> Dictionary:
	var limit := limit_info(error_text, _rate_limit)
	if not limit.is_empty():
		result["limit"] = limit
	return result


## Whether a failed turn hit the plan's usage limit, and when it resets: from the turn's
## rate_limit_event (status "rejected", resetsAt in Unix seconds), from the error text
## ("...limit reached|1764000000"), or from the latest rejected window. {} when it is no limit.
static func limit_info(text: String, info: Dictionary) -> Dictionary:
	var rejected := str(info.get("status", "")) == "rejected"
	var t := text.to_lower()
	var says := t.contains("usage limit") or t.contains("limit reached") or t.contains("hit your limit") 		or t.contains("rate limit") or t.contains("rate_limit") or t.contains("out of extra usage")
	if not rejected and not says:
		return {}
	var at := int(info.get("resetsAt", 0)) if rejected else 0
	if at <= 0:
		var m := RegEx.create_from_string("\\|(\\d{9,11})").search(text)
		if m != null:
			at = m.get_string(1).to_int()
	if at <= 0:
		var windows: Variant = info.get("unifiedWindows", {})
		if typeof(windows) == TYPE_DICTIONARY:
			for w: Variant in windows.values():
				if typeof(w) == TYPE_DICTIONARY and str(w.get("status", "")) == "rejected":
					at = maxi(at, int(w.get("resetsAt", 0)))
	return {"resets_at": maxi(at, 0), "kind": str(info.get("rateLimitType", ""))}


static func _explain_error(text: String) -> String:
	var t := text.to_lower()
	if t.contains("login") or t.contains("log in") or t.contains("not logged") or t.contains("invalid api key") or t.contains("oauth"):
		return "Claude Code is not signed in. Open Dradron settings and click \"Sign in with Claude\". (%s)" % text.left(200)
	if t.contains("usage limit") or t.contains("rate limit") or t.contains("limit reached"):
		return "Your Claude plan's usage limit was reached: %s" % text.left(300)
	return "Claude Code: " + text.left(800)


static func _explain_exit(stderr_text: String) -> String:
	if stderr_text == "":
		return "Claude Code stopped unexpectedly."
	return _explain_error(stderr_text)
