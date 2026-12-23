@tool
extends "provider_base.gd"
## Anthropic Messages API (raw HTTP + SSE; there is no official GDScript SDK).
##
## Notes for current Claude models (claude-sonnet-5-5 / claude-sonnet-5-6 / claude-opus-5-5 /
## claude-opus-5-6 / claude-fable-5-2 / claude-haiku-5-5):
## - Thinking is adaptive by default; `thinking` is omitted. Depth is set with output_config.effort.
## - Sampling parameters (temperature, top_p) are rejected, so they are never sent.
## - Thinking blocks are kept in history and sent back unchanged (the history is append-only).
## - Tools set eager_input_streaming, so tool input JSON is validated here before running.
## - Refusals arrive as stop_reason "refusal". On the official API, Opus 5.6 / 5.5, Sonnet 5.6 /
##   5.5 and Fable 5.2 requests opt into server-side fallbacks ("fallbacks": "default").

const API_VERSION := "2023-06-01"
const OFFICIAL_HOST := "api.anthropic.com"
const FALLBACK_BETA := "server-side-fallback-2026-07-01"
const FALLBACK_MODELS := ["claude-opus-5-6", "claude-opus-5-5", "claude-sonnet-5-6", "claude-sonnet-5-5", "claude-fable-5-2"]


func id() -> String:
	return "anthropic"


func _is_official() -> bool:
	return parse_url(str(config.get("base_url", ""))).get("host", "") == OFFICIAL_HOST


func _headers(extra_beta: String = "") -> PackedStringArray:
	var h := PackedStringArray([
		"content-type: application/json",
		"x-api-key: " + str(config.get("api_key", "")),
		"anthropic-version: " + API_VERSION,
		"accept: text/event-stream",
	])
	if extra_beta != "":
		h.append("anthropic-beta: " + extra_beta)
	return h


func build_body(system: String, messages: Array, tools: Array) -> Dictionary:
	var model := str(config.get("model", "claude-sonnet-5-5"))
	var official := _is_official()
	var api_tools: Array = []
	for t in tools:
		var def := {"name": t.name, "description": t.description, "input_schema": t.input_schema}
		if official:
			def["eager_input_streaming"] = true
		api_tools.append(def)
	var body := {
		"model": model,
		"max_tokens": int(config.get("max_tokens", 64000)),
		"stream": true,
		"system": system,
		"messages": convert_messages(messages),
		"cache_control": {"type": "ephemeral"},
	}
	# Anthropic's server-side web tools (official API only; the server runs them).
	if official and bool(config.get("web", false)):
		api_tools.append({"type": "web_search_20260209", "name": "web_search"})
		api_tools.append({"type": "web_fetch_20260209", "name": "web_fetch"})
	if not api_tools.is_empty():
		body["tools"] = api_tools
	var effort := str(config.get("effort", "default"))
	if effort != "" and effort != "default":
		body["output_config"] = {"effort": effort}
	if official and bool(config.get("refusal_fallback", true)) and model in FALLBACK_MODELS:
		body["fallbacks"] = "default"
	return body


## Canonical history -> Messages API format.
static func convert_messages(messages: Array) -> Array:
	var out: Array = []
	for m in messages:
		var blocks: Array = []
		if m.role == "assistant":
			var same_provider: bool = m.get("provider", "anthropic") == "anthropic"
			for b in m.content:
				var t: String = b.get("type", "")
				if t == "text":
					if str(b.get("text", "")) != "":
						blocks.append({"type": "text", "text": b.text} if not same_provider else clean_block(b))
				elif t == "tool_use":
					blocks.append({"type": "tool_use", "id": b.id, "name": b.name, "input": b.get("input", {})})
				elif same_provider:
					blocks.append(clean_block(b))
		else:
			for b in m.content:
				match b.get("type", ""):
					"text":
						if str(b.get("text", "")) != "":
							blocks.append({"type": "text", "text": b.text})
					"image":
						blocks.append(_image_block(b.data, b.get("media_type", "image/png")))
					"tool_result":
						var content: Array = [{"type": "text", "text": str(b.get("content", "")) if str(b.get("content", "")) != "" else "(no output)"}]
						for img in b.get("images", []):
							content.append(_image_block(img.data, img.get("mime_type", "image/png")))
						var tr := {"type": "tool_result", "tool_use_id": b.tool_use_id, "content": content}
						if b.get("is_error", false):
							tr["is_error"] = true
						blocks.append(tr)
		if blocks.is_empty():
			continue
		out.append({"role": m.role, "content": blocks})
	return merge_roles(out)


static func _image_block(data: String, media_type: String) -> Dictionary:
	return {"type": "image", "source": {"type": "base64", "media_type": media_type, "data": data}}


func send(tree: SceneTree, system: String, messages: Array, tools: Array) -> Dictionary:
	_cancelled = false
	var body := build_body(system, messages, tools)
	var beta := FALLBACK_BETA if body.has("fallbacks") else ""
	var url := join_url(str(config.get("base_url", "https://api.anthropic.com")), "/v1/messages")
	var state := {
		"blocks": {},  # index -> block
		"partial_json": {},  # index -> String
		"stop_reason": "",
		"stop_details": null,
		"model": "",
		"error": "",
		"error_type": "",
		"streamed": false,
		"event": "",
		"data": PackedStringArray(),
	}
	var lines := LineBuffer.new()
	var on_chunk := func(bytes: PackedByteArray) -> void:
		for line in lines.feed(bytes):
			_sse_line(line, state)
	var r := await http_stream(tree, HTTPClient.METHOD_POST, url, _headers(beta), JsonConvert.stringify(body), on_chunk)
	_sse_line(lines.flush(), state)
	_sse_line("", state)
	var message := _assemble(state)
	if r.cancelled:
		var res := result_error("Cancelled")
		res.cancelled = true
		res.message = message
		res.streamed = state.streamed
		return res
	if not r.ok:
		if r.status == 0:
			return result_error(r.error, 0, true)
		return http_error(r.status, r.body, r.headers)
	if state.error != "":
		var retryable: bool = state.error_type in ["overloaded_error", "api_error", "rate_limit_error"]
		var res2 := result_error("Stream error (%s): %s" % [state.error_type, state.error], 0, retryable)
		res2.streamed = state.streamed
		res2.message = message
		if state.error_type == "rate_limit_error":
			res2["limit"] = {"resets_at": reset_time(r.get("headers", {})), "kind": ""}
		return res2
	var res3 := result_ok(message, state.stop_reason)
	if state.stop_reason == "refusal":
		var cat := ""
		if typeof(state.stop_details) == TYPE_DICTIONARY:
			cat = str(state.stop_details.get("category", ""))
		res3["refusal_category"] = cat
	return res3


func _sse_line(line: String, state: Dictionary) -> void:
	if line == "":
		if state.data.is_empty():
			state.event = ""
			return
		var payload := "\n".join(state.data)
		state.data = PackedStringArray()
		var ev: Variant = JSON.parse_string(payload)
		state.event = ""
		if typeof(ev) == TYPE_DICTIONARY:
			_handle_event(ev, state)
		return
	if line.begins_with(":"):
		return
	if line.begins_with("event:"):
		state.event = line.substr(6).strip_edges()
	elif line.begins_with("data:"):
		state.data.append(line.substr(5).strip_edges(true, false))


func _handle_event(ev: Dictionary, state: Dictionary) -> void:
	match str(ev.get("type", "")):
		"message_start":
			state.model = str(ev.get("message", {}).get("model", ""))
		"content_block_start":
			var idx := int(ev.index)
			var block: Dictionary = ev.get("content_block", {}).duplicate(true)
			state.blocks[idx] = block
			match str(block.get("type", "")):
				"tool_use":
					state.partial_json[idx] = ""
					state.streamed = true
					stream_event.emit({"type": "tool_start", "id": block.get("id", ""), "name": block.get("name", "")})
				"server_tool_use":
					state.partial_json[idx] = ""
					state.streamed = true
				"web_search_tool_result", "web_fetch_tool_result":
					var res: Variant = block.get("content")
					var failed := typeof(res) == TYPE_DICTIONARY and str(res.get("type", "")).ends_with("_error")
					var summary := ""
					if typeof(res) == TYPE_ARRAY:
						var titles: Array = []
						for item in res:
							if typeof(item) == TYPE_DICTIONARY and item.has("title"):
								titles.append("%s  %s" % [item.title, item.get("url", "")])
						summary = "\n".join(PackedStringArray(titles))
					elif typeof(res) == TYPE_DICTIONARY:
						summary = str(res.get("url", res.get("error_code", "")))
					stream_event.emit({"type": "server_result", "id": str(block.get("tool_use_id", "")), "ok": not failed, "text": summary})
				"thinking", "redacted_thinking":
					stream_event.emit({"type": "thinking"})
				"text":
					if str(block.get("text", "")) != "":
						state.streamed = true
						stream_event.emit({"type": "text", "text": block.text})
				"fallback":
					stream_event.emit({"type": "notice", "text": "Switched from %s to %s after a refusal." % [
						block.get("from", {}).get("model", "?"), block.get("to", {}).get("model", "?")]})
		"content_block_delta":
			var idx2 := int(ev.index)
			if not state.blocks.has(idx2):
				return
			var block2: Dictionary = state.blocks[idx2]
			var delta: Dictionary = ev.get("delta", {})
			match str(delta.get("type", "")):
				"text_delta":
					block2["text"] = str(block2.get("text", "")) + str(delta.text)
					state.streamed = true
					stream_event.emit({"type": "text", "text": delta.text})
				"input_json_delta":
					state.partial_json[idx2] = str(state.partial_json.get(idx2, "")) + str(delta.get("partial_json", ""))
				"thinking_delta":
					block2["thinking"] = str(block2.get("thinking", "")) + str(delta.get("thinking", ""))
				"signature_delta":
					block2["signature"] = str(delta.get("signature", ""))
				"citations_delta":
					var cites: Array = block2.get("citations", [])
					cites.append(delta.get("citation"))
					block2["citations"] = cites
		"content_block_stop":
			var idx3 := int(ev.index)
			if state.blocks.has(idx3) and state.blocks[idx3].get("type") in ["tool_use", "server_tool_use"]:
				_finish_tool_input(state.blocks[idx3], str(state.partial_json.get(idx3, "")))
				if state.blocks[idx3].get("type") == "server_tool_use":
					stream_event.emit({"type": "server_tool", "id": str(state.blocks[idx3].get("id", "")), "name": str(state.blocks[idx3].get("name", "")), "input": state.blocks[idx3].get("input", {})})
		"message_delta":
			var d: Dictionary = ev.get("delta", {})
			var u: Variant = ev.get("usage")
			if typeof(u) == TYPE_DICTIONARY and u.has("output_tokens"):
				stream_event.emit({"type": "tokens", "output": int(u.output_tokens)})
			if d.has("stop_reason") and d.stop_reason != null:
				state.stop_reason = str(d.stop_reason)
			if d.has("stop_details"):
				state.stop_details = d.stop_details
		"error":
			var e: Dictionary = ev.get("error", {})
			state.error = str(e.get("message", "unknown error"))
			state.error_type = str(e.get("type", "error"))


## Parses a streamed tool input. With eager streaming the JSON may be incomplete (e.g. the
## response hit max_tokens), so a bad parse is flagged and reported back as a tool error.
static func _finish_tool_input(block: Dictionary, raw: String) -> void:
	if raw.strip_edges() == "":
		block["input"] = block.get("input", {}) if typeof(block.get("input")) == TYPE_DICTIONARY else {}
		return
	var json := JSON.new()
	if json.parse(raw) == OK and typeof(json.data) == TYPE_DICTIONARY:
		block["input"] = json.data
	else:
		block["input"] = {}
		block["_input_error"] = "INVALID_JSON: the tool input was not valid JSON (it may have been cut off). Raw start: " + raw.left(200)


func _assemble(state: Dictionary) -> Dictionary:
	var indices: Array = state.blocks.keys()
	indices.sort()
	var content: Array = []
	for i in indices:
		var b: Dictionary = state.blocks[i]
		if b.get("type") in ["tool_use", "server_tool_use"] and not b.has("input"):
			_finish_tool_input(b, str(state.partial_json.get(i, "")))
		content.append(b)
	content = strip_before_fallback(content)
	return {"role": "assistant", "provider": "anthropic", "model": state.model, "content": content}


## After a mid-output fallback, blocks of the declined attempt (thinking, redacted thinking,
## tool_use and unknown model-internal blocks) before the last "fallback" marker must not be
## echoed back; text blocks are kept.
static func strip_before_fallback(content: Array) -> Array:
	var last := -1
	for i in content.size():
		if content[i].get("type") == "fallback":
			last = i
	if last == -1:
		return content
	var out: Array = []
	for i in content.size():
		var t: String = content[i].get("type", "")
		if i < last and t != "text":
			continue
		if t == "fallback":
			continue
		out.append(content[i])
	return out


func fetch_models(tree: SceneTree) -> Dictionary:
	var url := join_url(str(config.get("base_url", "https://api.anthropic.com")), "/v1/models?limit=100")
	var h := PackedStringArray(["x-api-key: " + str(config.get("api_key", "")), "anthropic-version: " + API_VERSION])
	var r := await http_get_json(tree, url, h)
	if not r.ok:
		return {"ok": false, "models": [], "error": r.error}
	var models: Array = []
	for m in r.data.get("data", []):
		models.append(str(m.get("id", "")))
	return {"ok": true, "models": models, "error": ""}
