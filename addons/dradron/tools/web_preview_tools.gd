@tool
extends "tool_group.gd"
## Seeing web pages in the project (three.js, WebGL, Canvas, a Godot web export): the page is
## opened in a headless Chrome or Edge with an empty profile of its own, and the tool returns a
## screenshot, the page's console messages and the project files it asked for but didn't find.
## WebGL is drawn on the CPU (SwiftShader), so a page can't crash the graphics driver that the
## editor is using.

const ChromeTools = preload("chrome_tools.gd")
const VisionTools = preload("vision_tools.gd")

const START_TIMEOUT_MS := 45000
const MAX_MESSAGES := 40
const MAX_LOG_BYTES := 2 * 1024 * 1024
const PROBE_SIZE := Vector2i(800, 600)

## Window size minus page size of the headless browser; measured once per editor session.
static var _frame := Vector2i(-1, -1)


func get_tools() -> Array:
	return [
		_tool("preview_web_page", ToolBase.KIND_READ,
			"Open an HTML page of the project (three.js, WebGL 2D/3D, Canvas, JavaScript, or a Godot web export) in a headless browser and return a screenshot, console messages, uncaught errors and missing files, plus a url the user can open to use the page. Call it after writing or changing a web page.",
			{
				"path": s_str("res:// path of the .html file."),
				"width": s_int("Page width in pixels (default 800)."),
				"height": s_int("Page height in pixels (default 600)."),
				"wait_ms": s_int("Page time before the screenshot, in milliseconds (default 2000, max 20000)."),
				"query": s_str("Query string for the page, e.g. \"level=2&debug=1\". Optional."),
				"max_size": s_int("Longest side of the returned image (default 768)."),
			},
			["path"], _preview_web_page),
	]


func group_title() -> String:
	return "Web pages (three.js, WebGL)"


## Listed once the project has a web page in its root or one or two folders down.
func is_relevant(_project_classes: Dictionary) -> bool:
	return has_web_page("res://", 2)


static func has_web_page(dir: String, depth: int) -> bool:
	for f in DirAccess.get_files_at(dir):
		if f.get_extension().to_lower() in ["html", "htm"]:
			return true
	if depth <= 0:
		return false
	for sub in DirAccess.get_directories_at(dir):
		if sub.begins_with(".") or sub == "node_modules" or (dir == "res://" and sub == "addons"):
			continue
		if has_web_page(dir.path_join(sub), depth - 1):
			return true
	return false


func _preview_web_page(args: Dictionary) -> Dictionary:
	var path := str(args.path).strip_edges().simplify_path()
	if not path.begins_with("res://"):
		return fail("path must be a res:// path")
	if not path.get_extension().to_lower() in ["html", "htm"]:
		return fail("%s is not an .html file" % path)
	if not FileAccess.file_exists(path):
		return fail("File not found: %s" % path)
	var exe := browser_exe()
	if exe == "":
		return fail("No Google Chrome, Chromium or Microsoft Edge was found on this computer, so the page can't be previewed.")
	var size := Vector2i(clampi(int(args.get("width", 800)), 200, 2560), clampi(int(args.get("height", 600)), 200, 2560))
	var wait := clampi(int(args.get("wait_ms", 2000)), 0, 20000)
	var query := str(args.get("query", "")).strip_edges().trim_prefix("?")

	var server: Node = plugin.get("mcp_http")
	var url: String = server.web_url(path) if server != null else ""
	var served := url != ""
	if not served:
		url = file_url(ProjectSettings.globalize_path(path))
	var base := url.trim_suffix(url.get_file())
	if query != "":
		url += "?" + query.replace(" ", "%20").replace("\"", "%22")

	if _frame.x < 0:
		await _measure_frame(exe)
	var frame := _frame.max(Vector2i.ZERO) if _frame.x >= 0 else Vector2i.ZERO
	if served:
		server.web_missing.clear()
	var shot := _temp_dir().path_join("preview_%d.png" % Time.get_ticks_usec())
	var cli: Array = ["--screenshot=" + shot]
	if not served:
		cli.append("--allow-file-access-from-files")
	var r: Dictionary = await _run_browser(exe, size + frame, maxi(wait, 1), cli, url)
	var img: Image = null
	if FileAccess.file_exists(shot):
		img = Image.new()
		if img.load_png_from_buffer(FileAccess.get_file_as_bytes(shot)) != OK:
			img = null
		DirAccess.remove_absolute(shot)
	if r.get("stopped", false):
		return fail("The preview was stopped.")
	var messages := parse_console(str(r.output), base, path.get_base_dir())
	var result := {
		"path": path, "width": size.x, "height": size.y,
		"errors": messages.filter(func(m: String) -> bool: return m.begins_with("Uncaught")).size(),
		"console": messages,
	}
	if not r.log_read:
		result.erase("errors")
		result["console"] = "The browser's log could not be read, so errors on the page are not known."
	if served:
		result["url"] = url
		if not server.web_missing.is_empty():
			result["missing_files"] = server.web_missing.duplicate()
	else:
		result["note"] = "Dradron's local server is off (Settings > MCP bridge), so there is no url for the user, and missing files are not reported."
	if img == null or img.is_empty():
		return fail("The browser made no screenshot%s." % (" within the time limit (is the page stuck in a loop?)" if r.timed_out else ""), result)
	if img.get_width() > size.x or img.get_height() > size.y:
		img = img.get_region(Rect2i(Vector2i.ZERO, Vector2i(mini(size.x, img.get_width()), mini(size.y, img.get_height()))))
	VisionTools._fit(img, clampi(int(args.get("max_size", 768)), 64, 4096))
	var out := ok(result)
	out["images"] = [{"data": Marshalls.raw_to_base64(img.save_png_to_buffer()), "mime_type": "image/png"}]
	return out


# ---------------------------------------------------------------- headless browser

## Chrome or Chromium, else Edge (part of Windows). "" when there is none.
static func browser_exe() -> String:
	var chrome := ChromeTools.chrome_exe()
	if chrome != "":
		return chrome
	var candidates: Array[String] = ["/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge", "/usr/bin/microsoft-edge"]
	for env in ["PROGRAMFILES(X86)", "PROGRAMFILES"]:
		if OS.get_environment(env) != "":
			candidates.append(OS.get_environment(env).path_join("Microsoft/Edge/Application/msedge.exe"))
	for c in candidates:
		if FileAccess.file_exists(c):
			return c
	return ""


static func file_url(absolute: String) -> String:
	var parts: Array[String] = []
	for seg in absolute.replace("\\", "/").split("/"):
		parts.append(seg if seg.ends_with(":") else seg.uri_encode())
	return "file://" + ("" if absolute.begins_with("/") else "/") + "/".join(parts)


static func _temp_dir() -> String:
	var dir := OS.get_cache_dir().path_join("dradron")
	DirAccess.make_dir_recursive_absolute(dir)
	return dir


## Every run gets an empty profile folder that is deleted afterwards, never the user's: with
## theirs, a running Chrome would take over the request and show a window.
func _run_browser(exe: String, window: Vector2i, wait_ms: int, extra: Array, url: String) -> Dictionary:
	var log_path := _temp_dir().path_join("browser_%d.log" % Time.get_ticks_usec())
	var profile := _temp_dir().path_join("browser_profile_%d" % Time.get_ticks_usec())
	var cli := PackedStringArray(["--headless", "--user-data-dir=" + profile, "--no-first-run", "--no-default-browser-check",
		"--disable-extensions", "--disable-sync", "--hide-scrollbars", "--mute-audio", "--force-device-scale-factor=1",
		"--use-angle=swiftshader", "--enable-unsafe-swiftshader", "--enable-logging", "--log-file=" + log_path, "--v=0",
		"--window-size=%d,%d" % [window.x, window.y], "--virtual-time-budget=%d" % wait_ms])
	cli.append_array(PackedStringArray(extra))
	cli.append(url)
	var r: Dictionary = await _wait_process(OS.create_process(exe, cli, false), log_path + ".none", START_TIMEOUT_MS + wait_ms)
	# The browser's helper processes hold the log and profile for a moment after it has ended,
	# and Windows refuses to open or delete them until then.
	var log_read := false
	for attempt in 50:
		if not log_read:
			var f := FileAccess.open(log_path, FileAccess.READ)
			if f != null:
				r["output"] = f.get_buffer(mini(f.get_length(), MAX_LOG_BYTES)).get_string_from_utf8()
				f.close()
				log_read = true
		if log_read and FileAccess.file_exists(log_path):
			DirAccess.remove_absolute(log_path)
		_delete_folder(profile)
		if log_read and not FileAccess.file_exists(log_path) and not DirAccess.dir_exists_absolute(profile):
			break
		await plugin.get_tree().create_timer(0.1).timeout
	r["log_read"] = log_read
	return r


static func _delete_folder(dir: String) -> void:
	var da := DirAccess.open(dir)
	if da == null:
		return
	da.include_hidden = true
	for f in da.get_files():
		da.remove(f)
	for sub in da.get_directories():
		if da.is_link(sub):
			da.remove(sub)
		else:
			_delete_folder(dir.path_join(sub))
	DirAccess.remove_absolute(dir)


## A headless window is larger than the page in it (by 16x95 in Chrome 159 on Windows).
func _measure_frame(exe: String) -> void:
	var shot := _temp_dir().path_join("probe_%d.png" % Time.get_ticks_usec())
	var r: Dictionary = await _run_browser(exe, PROBE_SIZE, 100, ["--screenshot=" + shot],
		"data:text/html,<script>console.log('DRADRON_PAGE='+innerWidth+'x'+innerHeight)</script>")
	DirAccess.remove_absolute(shot)
	var m := RegEx.create_from_string("\"DRADRON_PAGE=(\\d+)x(\\d+)\"").search(str(r.output))
	if m != null:
		_frame = (PROBE_SIZE - Vector2i(int(m.get_string(1)), int(m.get_string(2)))).max(Vector2i.ZERO)


## Console messages in a Chrome log, as "message (res://file:line)". Browser noise is dropped
## and a repeated message is listed once with its count.
static func parse_console(log_text: String, url_base: String, res_base: String) -> Array:
	var re := RegEx.create_from_string("(?ms)^\\[[^\\]\\n]*:CONSOLE[^\\]\\n]*\\] \"(.*?)\", source: ([^\\n]*) \\((\\d+)\\)$")
	var order: Array = []
	var counts := {}
	for m in re.search_all(log_text.replace("\r", "")):
		var text := m.get_string(1)
		var source := m.get_string(2)
		if source.begins_with("chrome-extension://") or text.contains("GL Driver Message"):
			continue
		if url_base != "" and source.begins_with(url_base):
			source = res_base.path_join(source.substr(url_base.length()).get_slice("?", 0).uri_decode())
		var line := text.left(1000) + (" (%s:%s)" % [source, m.get_string(3)] if source != "" else "")
		if not counts.has(line):
			order.append(line)
		counts[line] = int(counts.get(line, 0)) + 1
	var out: Array = []
	for line: String in order.slice(0, MAX_MESSAGES):
		out.append(line if counts[line] == 1 else "%s [x%d]" % [line, counts[line]])
	if order.size() > MAX_MESSAGES:
		out.append("... %d more messages" % (order.size() - MAX_MESSAGES))
	return out
