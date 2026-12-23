@tool
extends Node
## Minimal MCP server over Streamable HTTP, built into the plugin (no Node.js needed).
##
## POST http://127.0.0.1:<port>/mcp with a JSON-RPC request; the reply is plain JSON
## (no SSE stream: GET answers 405, which the MCP spec allows). Every request must carry
## "Authorization: Bearer <bridge token>". Requests with a non-local Origin header are
## refused to block DNS-rebinding attacks from web pages.
##
## Used by the dock's "Claude subscription" mode (Claude Code connects here) and by any MCP
## client that supports HTTP servers, e.g.
##   claude mcp add --transport http dradron http://127.0.0.1:6551/mcp --header "Authorization: Bearer <token>"
## A request with "X-Dradron-Source: claude_code" is treated as coming from the dock's own
## chat, so the dock's approval rules apply to it.

signal status_changed(status: String)

const VERSION := "0.2.0"
const JsonConvert = preload("../tools/json_convert.gd")
const Settings = preload("../settings.gd")
const PROTOCOL_VERSIONS := ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
const MAX_REQUEST_BYTES := 16 * 1024 * 1024
const REQUEST_TIMEOUT_MS := 15000

var registry: RefCounted
var executor: RefCounted

var _server: TCPServer = null
var _conns: Array[Dictionary] = []  # { peer: StreamPeerTCP, buf: PackedByteArray, since: int, busy: bool }
var _token := ""
var _port := 0


func setup(p_registry: RefCounted, p_executor: RefCounted) -> void:
	registry = p_registry
	executor = p_executor


func is_listening() -> bool:
	return _server != null and _server.is_listening()


func get_port() -> int:
	return _port


func get_url() -> String:
	return "http://127.0.0.1:%d/mcp" % _port


## Listens on `port`, or the next free port if it is taken (e.g. a second Godot editor with
## Dradron is open). The dock's Claude subscription mode always uses get_url().
func start(port: int, token: String) -> Error:
	stop()
	_token = token
	var err := ERR_CANT_CREATE
	for candidate in range(port, port + 20):
		_server = TCPServer.new()
		err = _server.listen(candidate, "127.0.0.1")
		if err == OK:
			_port = candidate
			break
		_server = null
	if err != OK:
		_port = 0
		status_changed.emit("MCP HTTP: ports %d-%d unavailable" % [port, port + 19])
		return err
	if web_key == "":  # kept across restarts, so page URLs given out earlier keep working
		web_key = Crypto.new().generate_random_bytes(16).hex_encode()
	status_changed.emit("MCP HTTP on %s" % get_url())
	return OK


func stop() -> void:
	for c in _conns:
		c.peer.disconnect_from_host()
	_conns.clear()
	if _server != null:
		_server.stop()
		_server = null


func _exit_tree() -> void:
	stop()


func _process(_delta: float) -> void:
	if _server == null:
		return
	while _server.is_connection_available():
		var peer := _server.take_connection()
		_conns.append({"peer": peer, "buf": PackedByteArray(), "since": Time.get_ticks_msec(), "busy": false})
	for c in _conns.duplicate():
		var peer: StreamPeerTCP = c.peer
		peer.poll()
		if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			_conns.erase(c)
			continue
		if c.busy:
			continue
		var avail := peer.get_available_bytes()
		if avail > 0:
			var got := peer.get_partial_data(avail)
			if got[0] == OK:
				c.buf.append_array(got[1])
		if c.buf.size() > MAX_REQUEST_BYTES:
			_respond(c, 413, "Payload Too Large", "text/plain", "request too large")
			continue
		var req := _parse_request(c.buf)
		if req.is_empty():
			if Time.get_ticks_msec() - int(c.since) > REQUEST_TIMEOUT_MS:
				peer.disconnect_from_host()
				_conns.erase(c)
			continue
		c.busy = true
		_handle(c, req)


## Returns {} until a complete request (headers + Content-Length body) is buffered.
static func _parse_request(buf: PackedByteArray) -> Dictionary:
	var sep := -1
	for i in range(0, buf.size() - 3):
		if buf[i] == 13 and buf[i + 1] == 10 and buf[i + 2] == 13 and buf[i + 3] == 10:
			sep = i
			break
	if sep == -1:
		return {}
	var head := buf.slice(0, sep).get_string_from_utf8()
	var lines := head.split("\r\n")
	var first := lines[0].split(" ")
	if first.size() < 2:
		return {"method": "BAD", "path": "", "headers": {}, "body": ""}
	var headers := {}
	for i in range(1, lines.size()):
		var colon := lines[i].find(":")
		if colon > 0:
			headers[lines[i].substr(0, colon).strip_edges().to_lower()] = lines[i].substr(colon + 1).strip_edges()
	var length := int(headers.get("content-length", "0"))
	var body_start := sep + 4
	if buf.size() - body_start < length:
		return {}
	return {
		"method": first[0],
		"path": first[1].get_slice("?", 0),
		"query": first[1].get_slice("?", 1) if first[1].contains("?") else "",
		"headers": headers,
		"body": buf.slice(body_start, body_start + length).get_string_from_utf8(),
	}


func _handle(c: Dictionary, req: Dictionary) -> void:
	var headers: Dictionary = req.headers
	var origin := str(headers.get("origin", ""))
	if origin != "" and not (origin.begins_with("http://127.0.0.1") or origin.begins_with("http://localhost") or origin.begins_with("http://[::1]")):
		_respond(c, 403, "Forbidden", "text/plain", "origin not allowed")
		return
	if req.path.begins_with("/voice"):
		_handle_voice(c, req)
		return
	if req.path.begins_with("/web/"):
		_handle_web(c, req)
		return
	if req.path != "/mcp":
		_respond(c, 404, "Not Found", "text/plain", "use /mcp")
		return
	if not _authorized(str(headers.get("authorization", ""))):
		_respond(c, 401, "Unauthorized", "application/json", JsonConvert.stringify({"jsonrpc": "2.0", "id": null,
			"error": {"code": -32001, "message": "Missing or wrong bearer token (see Dradron settings)."}}))
		return
	match req.method:
		"POST":
			pass
		"DELETE":
			_respond(c, 200, "OK", "text/plain", "")
			return
		_:
			_respond(c, 405, "Method Not Allowed", "text/plain", "this server does not open SSE streams", ["Allow: POST, DELETE"])
			return
	var msg: Variant = JSON.parse_string(req.body)
	if msg == null:
		_respond(c, 400, "Bad Request", "application/json", JsonConvert.stringify({"jsonrpc": "2.0", "id": null, "error": {"code": -32700, "message": "Parse error"}}))
		return
	var source := "claude_code" if str(headers.get("x-dradron-source", "")) == "claude_code" else "mcp"
	var batch: Array = msg if typeof(msg) == TYPE_ARRAY else [msg]
	var replies: Array = []
	for m in batch:
		if typeof(m) != TYPE_DICTIONARY:
			continue
		var reply: Variant = await _dispatch(m, source)
		if reply != null:
			replies.append(reply)
	if replies.is_empty():
		_respond(c, 202, "Accepted", "text/plain", "")
	else:
		_respond(c, 200, "OK", "application/json", JsonConvert.stringify(replies if typeof(msg) == TYPE_ARRAY else replies[0]))


func _authorized(header: String) -> bool:
	if _token == "" or not header.begins_with("Bearer "):
		return false
	var given := header.substr(7).strip_edges().to_utf8_buffer()
	var want := _token.to_utf8_buffer()
	var diff := given.size() ^ want.size()
	for i in mini(given.size(), want.size()):
		diff |= given[i] ^ want[i]
	return diff == 0


## Returns the JSON-RPC response, or null for notifications.
func _dispatch(m: Dictionary, source: String) -> Variant:
	var id: Variant = m.get("id")
	var method := str(m.get("method", ""))
	var params: Dictionary = m.get("params", {}) if typeof(m.get("params")) == TYPE_DICTIONARY else {}
	if id == null:
		return null  # notifications (initialized, cancelled, ...) need no answer
	match method:
		"initialize":
			var wanted := str(params.get("protocolVersion", PROTOCOL_VERSIONS[0]))
			return _ok(id, {
				"protocolVersion": wanted if wanted in PROTOCOL_VERSIONS else PROTOCOL_VERSIONS[0],
				"capabilities": {"tools": {"listChanged": false}},
				"serverInfo": {"name": "dradron", "version": VERSION},
				"instructions": "Tools that read and edit the project open in the Godot 4 editor. Inspect first, use get_class_docs when unsure an API exists, keep changes small, validate scripts after writing them, and run the scene to check for errors. All edits are undoable in the editor.",
			})
		"ping":
			return _ok(id, {})
		"tools/list":
			return _ok(id, {"tools": mcp_tool_list(registry)})
		"tools/call":
			var r: Dictionary = await executor.execute(str(params.get("name", "")), params.get("arguments", {}), source)
			return _ok(id, to_mcp_result(r))
	return {"jsonrpc": "2.0", "id": id, "error": {"code": -32601, "message": "Method not found: " + method}}


static func mcp_tool_list(reg: RefCounted) -> Array:
	var out: Array = []
	for t in reg.list():
		out.append({
			"name": t.name,
			"description": t.description,
			"inputSchema": t.input_schema,
		})
		# Only the hint that matters (read-only tools); the others are sent with every request
		# and cost tokens. Without it, MCP clients treat a tool as one that changes things.
		if t.kind == "read":
			out[-1]["annotations"] = {"readOnlyHint": true}
	return out


## Tool result -> MCP content. Compact JSON (indentation roughly doubled the tokens of a
## structured result) and capped like results in the chat (Settings > tool result limit).
static func to_mcp_result(r: Dictionary) -> Dictionary:
	var content: Array = []
	var limit := int(Settings.get_value("tool_result_limit_kb")) * 1024
	if r.get("ok", false):
		var res: Variant = r.get("result")
		content.append({"type": "text", "text": truncate(res if typeof(res) == TYPE_STRING else JsonConvert.stringify(res), limit)})
	else:
		var text := "Error: " + str(r.get("error", "unknown error"))
		if r.get("result") != null:
			text += "\n" + JsonConvert.stringify(r.result)
		content.append({"type": "text", "text": truncate(text, limit)})
	for img in r.get("images", []):
		content.append({"type": "image", "data": img.data, "mimeType": img.get("mime_type", "image/png")})
	return {"content": content, "isError": not r.get("ok", false)}


# ---------------------------------------------------------------- voice input
# voice_input.gd opens /voice?key=... in a private browser window. The page posts recognised
# text and microphone levels to /voice/event and asks /voice/poll whether to stop. The key is
# random per session; without an active session every /voice request is refused.

signal voice_event(event: Dictionary)
var voice_key := ""
var voice_stop := false
var voice_lang := ""
const VOICE_PAGE := "res://addons/dradron/ui/voice.html"


func _handle_voice(c: Dictionary, req: Dictionary) -> void:
	var key := ""
	for pair in str(req.get("query", "")).split("&"):
		if pair.begins_with("key="):
			key = pair.substr(4)
	if voice_key == "" or key != voice_key:
		_respond(c, 403, "Forbidden", "text/plain", "no voice session")
		return
	match req.path:
		"/voice":
			var page := FileAccess.get_file_as_string(VOICE_PAGE).replace("__KEY__", voice_key).replace("__LANG__", voice_lang.c_escape())
			_respond(c, 200, "OK", "text/html; charset=utf-8", page)
		"/voice/poll":
			_respond(c, 200, "OK", "application/json", JsonConvert.stringify({"stop": voice_stop}))
		"/voice/event":
			var ev: Variant = JSON.parse_string(str(req.body))
			if typeof(ev) == TYPE_DICTIONARY:
				voice_event.emit(ev)
			_respond(c, 200, "OK", "application/json", "{}")
		_:
			_respond(c, 404, "Not Found", "text/plain", "")


# ---------------------------------------------------------------- project web pages
# GET /web/<key>/<path> serves res://<path>, so that web pages in the project (three.js,
# WebGL, Canvas, a Godot web export) load their modules, models and textures over http.
# The key is random per editor session: other local programs and web pages cannot guess the
# URL. The Host header must be a loopback name (blocks DNS rebinding), and dot-folders such as
# .godot and .git are never served. Files that were asked for but missing are remembered for
# preview_web_page, because the browser does not log a module that failed to load.

const WEB_MIME := {
	"html": "text/html; charset=utf-8", "htm": "text/html; charset=utf-8",
	"js": "text/javascript; charset=utf-8", "mjs": "text/javascript; charset=utf-8",
	"css": "text/css; charset=utf-8", "json": "application/json", "map": "application/json",
	"txt": "text/plain; charset=utf-8", "xml": "application/xml", "svg": "image/svg+xml",
	"png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
	"webp": "image/webp", "avif": "image/avif", "ico": "image/x-icon", "ktx2": "image/ktx2",
	"hdr": "application/octet-stream", "exr": "application/octet-stream", "bin": "application/octet-stream",
	"glb": "model/gltf-binary", "gltf": "model/gltf+json", "obj": "text/plain; charset=utf-8",
	"fbx": "application/octet-stream", "wasm": "application/wasm", "pck": "application/octet-stream",
	"mp3": "audio/mpeg", "ogg": "audio/ogg", "wav": "audio/wav", "mp4": "video/mp4", "webm": "video/webm",
	"ttf": "font/ttf", "otf": "font/otf", "woff": "font/woff", "woff2": "font/woff2",
}
const WEB_MAX_MISSING := 50

var web_key := ""
var web_missing: Array[String] = []


## http URL of a project file (res://...), or "" when the server is not running.
func web_url(res_path: String) -> String:
	if not is_listening() or web_key == "":
		return ""
	var rel := res_path.trim_prefix("res://")
	var parts: Array[String] = []
	for seg in rel.split("/"):
		parts.append(seg.uri_encode())
	return "http://127.0.0.1:%d/web/%s/%s" % [_port, web_key, "/".join(parts)]


## res:// path for a request path under /web/<key>/, or "" when it must not be served.
static func web_res_path(path: String, key: String) -> String:
	var prefix := "/web/%s/" % key
	if key == "" or not path.begins_with(prefix):
		return ""
	# uri_decode only knows upper-case escapes (%2E, not %2e).
	var pieces := path.substr(prefix.length()).split("%")
	for i in range(1, pieces.size()):
		pieces[i] = pieces[i].left(2).to_upper() + pieces[i].substr(2)
	var rel := "%".join(pieces).uri_decode()
	if rel == "" or rel.ends_with("/"):
		rel += "index.html"
	for seg in rel.split("/"):
		if seg == "" or seg.begins_with(".") or seg.contains("\\") or seg.contains(":"):
			return ""
	return "res://" + rel


static func loopback_host(host: String) -> bool:
	var name := host.get_slice(":", 0) if not host.begins_with("[") else host.get_slice("]", 0) + "]"
	return name in ["127.0.0.1", "localhost", "[::1]"]


func _handle_web(c: Dictionary, req: Dictionary) -> void:
	if not loopback_host(str(req.headers.get("host", ""))):
		_respond(c, 403, "Forbidden", "text/plain", "host not allowed")
		return
	if req.method != "GET" and req.method != "HEAD":
		_respond(c, 405, "Method Not Allowed", "text/plain", "", ["Allow: GET, HEAD"])
		return
	var path := web_res_path(str(req.path), web_key)
	if path == "":
		_respond(c, 404, "Not Found", "text/plain", "not found")
		return
	if not FileAccess.file_exists(path):
		if web_missing.size() < WEB_MAX_MISSING and not path in web_missing:
			web_missing.append(path)
		_respond(c, 404, "Not Found", "text/plain", "not found: " + path)
		return
	var ctype: String = WEB_MIME.get(path.get_extension().to_lower(), "application/octet-stream")
	var body := FileAccess.get_file_as_bytes(path) if req.method == "GET" else PackedByteArray()
	_respond_bytes(c, 200, "OK", ctype, body)


static func truncate(text: String, limit_bytes: int) -> String:
	var bytes := text.to_utf8_buffer()
	if limit_bytes <= 0 or bytes.size() <= limit_bytes:
		return text
	return bytes.slice(0, limit_bytes).get_string_from_utf8() + "\n\n[Dradron: output truncated - showing %d KB of %d KB. Ask for a narrower range or filter.]" % [limit_bytes / 1024, bytes.size() / 1024]


static func _ok(id: Variant, result: Variant) -> Dictionary:
	return {"jsonrpc": "2.0", "id": id, "result": result}


func _respond(c: Dictionary, code: int, reason: String, ctype: String, body: String, extra: Array = []) -> void:
	_respond_bytes(c, code, reason, ctype, body.to_utf8_buffer(), extra)


func _respond_bytes(c: Dictionary, code: int, reason: String, ctype: String, bytes: PackedByteArray, extra: Array = []) -> void:
	var peer: StreamPeerTCP = c.peer
	var head := "HTTP/1.1 %d %s\r\nContent-Type: %s\r\nContent-Length: %d\r\nConnection: close\r\nCache-Control: no-store\r\n" % [code, reason, ctype, bytes.size()]
	for h in extra:
		head += str(h) + "\r\n"
	if peer.get_status() == StreamPeerTCP.STATUS_CONNECTED:
		peer.put_data((head + "\r\n").to_utf8_buffer() + bytes)
	# Let the data drain before closing; StreamPeerTCP sends synchronously on put_data.
	peer.disconnect_from_host()
	_conns.erase(c)
