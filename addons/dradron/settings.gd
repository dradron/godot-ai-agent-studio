@tool
extends RefCounted
## Typed access to Dradron's EditorSettings entries.
## Everything here lives in the per-user editor settings file, never under res://.

const PREFIX := "dradron/"

const PROVIDERS := ["claude_code", "anthropic", "openai", "ollama"]
const EFFORTS := ["default", "low", "medium", "high", "xhigh", "max"]
const RESPONSE_STYLES := ["concise", "detailed"]

const DEFAULTS := {
	"provider": "claude_code",
	"anthropic/api_key": "",
	"anthropic/base_url": "https://api.anthropic.com",
	"anthropic/model": "claude-sonnet-5-5",
	"anthropic/max_tokens": 64000,
	"anthropic/effort": "medium",
	"anthropic/refusal_fallback": true,
	"openai/api_key": "",
	"openai/base_url": "https://api.openai.com/v1",
	"openai/model": "",
	"openai/max_tokens": 8192,
	"ollama/base_url": "http://localhost:11434",
	"ollama/model": "",
	"ollama/max_tokens": 0,
	## Context window asked of Ollama (num_ctx). Ollama's own default is far smaller than one
	## Dradron request, which would be cut off silently.
	"ollama/context_length": 32768,
	## Let thinking models (qwen3.6, gpt-oss...) reason before each step. Off is much faster.
	"ollama/think": true,
	"claude_code/path": "",
	"claude_code/model": "sonnet",
	"claude_code/resolved_models": {},
	"temperature": 0.2,
	"auto_approve": false,
	"auto_approve_dangerous": false,
	"response_style": "concise",
	"git/allow_push": false,
	"ui/font_size": 14,
	"tools/profile": "smart",
	"agent/editor_context": true,
	"agent/continue_after_limit": true,
	"tools/groups": {},
	"web_access": true,
	## Claude subscription mode: start Claude Code with --chrome so the agent can use the
	## Claude in Chrome extension, and offer open_chrome / list_chrome_profiles.
	"browser_control": false,
	"max_iterations": 25,
	"tool_result_limit_kb": 20,
	## Speech recognition language for voice input, e.g. "en-US" or "fil-PH"; "" = the browser's.
	"ui/voice_language": "",
	"bridge/enabled": true,
	"bridge/port": 6550,
	"bridge/http_port": 6551,
	"bridge/token": "",
	"bridge/require_approval": false,
	"bridge/write_token_file": true,
	"mcp/server_command": "npx -y dradron-mcp",
}

## What Claude Code's short model names currently point to. Updated from what Claude Code
## actually reports (see remember_model), so newer releases show up without a plugin update.
## Claude Code 2.1.346 still maps "opus" and "sonnet" to 5.5; the 5.6 models are offered by
## their full ids in MODEL_PRESETS until the aliases move.
const CLAUDE_CODE_ALIASES := {"fable": "claude-fable-5-2", "sonnet": "claude-sonnet-5-5", "opus": "claude-opus-5-5", "haiku": "claude-haiku-5-5"}

## Suggested models per provider, shown in the dock's model dropdown.
const MODEL_PRESETS := {
	"anthropic": ["claude-sonnet-5-5", "claude-sonnet-5-6", "claude-opus-5-5", "claude-opus-5-6", "claude-fable-5-2", "claude-haiku-5-5"],
	"openai": [],
	"ollama": [],
	"claude_code": ["sonnet", "claude-sonnet-5-6", "opus", "claude-opus-5-6", "fable", "haiku"],
}


static func _es() -> EditorSettings:
	return EditorInterface.get_editor_settings()


## Chosen per project rather than for every project on the computer: which provider and model
## a project uses (and the model's effort, local context and thinking). Stored with Godot's
## per-project editor data (.godot/editor/project_metadata.cfg, never committed). A project
## that has not chosen yet uses the shared value. API keys and the rest stay shared.
const PROJECT_KEYS := [
	"provider", "anthropic/model", "openai/model", "ollama/model", "claude_code/model",
	"anthropic/effort", "ollama/context_length", "ollama/think",
]
const PROJECT_SECTION := "dradron"
## Default for project metadata reads: a null default counts as none, and Godot then logs an
## error for every key this project has not set.
const UNSET := "<dradron-unset>"


static func get_value(key: String) -> Variant:
	var es := _es()
	if key in PROJECT_KEYS:
		var own: Variant = es.get_project_metadata(PROJECT_SECTION, key, UNSET)
		if not (own is String and own == UNSET) and own != null:
			return own
	var full := PREFIX + key
	if es.has_setting(full):
		return es.get_setting(full)
	return DEFAULTS.get(key)


static func set_value(key: String, value: Variant) -> void:
	if key in PROJECT_KEYS:
		_es().set_project_metadata(PROJECT_SECTION, key, value)
		return
	_es().set_setting(PREFIX + key, value)


static func provider() -> String:
	var p := str(get_value("provider"))
	return p if p in PROVIDERS else "anthropic"


## True for a model running on this computer (Ollama, or an OpenAI-compatible server such as
## LM Studio on localhost). Such models get a lean setup: fewer tools sent, a smaller context
## budget and shorter tool results (see tool_registry.gd and agent_loop.gd).
static func is_local_model() -> bool:
	var p := provider()
	if p == "ollama":
		# Ollama Cloud models (e.g. "kimi-k2.7-code:cloud") run on Ollama's servers with large
		# context windows: they get the full setup, not the lean one for local models.
		return not is_ollama_cloud_model(str(get_value("ollama/model")))
	if p == "openai":
		var url := str(get_value("openai/base_url")).to_lower()
		return url.contains("localhost") or url.contains("127.0.0.1") or url.contains("[::1]")
	return false


static func is_ollama_cloud_model(model: String) -> bool:
	var m := model.to_lower()
	return m.ends_with(":cloud") or m.ends_with("-cloud")


## Characters of conversation a local model can take (about 4 per token, half the window, so
## the instructions, tools and the reply still fit).
static func local_context_chars() -> int:
	return int(get_value("ollama/context_length")) * 4 / 2


static func provider_value(key: String) -> Variant:
	return get_value(provider() + "/" + key)


static func register_all() -> void:
	var es := _es()
	for key: String in DEFAULTS:
		var full := PREFIX + key
		var default_value: Variant = DEFAULTS[key]
		if not es.has_setting(full):
			es.set_setting(full, default_value)
		es.set_initial_value(full, default_value, false)
		var info := {"name": full, "type": typeof(default_value)}
		if key.ends_with("api_key") or key == "bridge/token":
			info["hint"] = PROPERTY_HINT_PASSWORD
		elif key == "provider":
			info["hint"] = PROPERTY_HINT_ENUM
			info["hint_string"] = ",".join(PROVIDERS)
		elif key == "response_style":
			info["hint"] = PROPERTY_HINT_ENUM
			info["hint_string"] = ",".join(RESPONSE_STYLES)
		elif key == "anthropic/effort":
			info["hint"] = PROPERTY_HINT_ENUM
			info["hint_string"] = ",".join(EFFORTS)
		elif key == "ui/font_size":
			info["hint"] = PROPERTY_HINT_RANGE
			info["hint_string"] = "10,24,1"
		elif key == "bridge/port" or key == "bridge/http_port":
			info["hint"] = PROPERTY_HINT_RANGE
			info["hint_string"] = "1024,65535,1"
		es.add_property_info(info)
	if str(get_value("bridge/token")) == "":
		set_value("bridge/token", generate_token())


## The full model id behind a Claude Code model name ("opus" -> "claude-opus-5-5").
static func model_version(name: String) -> String:
	if name.begins_with("claude-"):
		return name
	var learned: Variant = get_value("claude_code/resolved_models")
	if typeof(learned) == TYPE_DICTIONARY and learned.has(name) and same_family(name, str(learned[name])):
		return str(learned[name])
	return str(CLAUDE_CODE_ALIASES.get(name, ""))


## Whether a model id belongs to a Claude Code alias ("fable" -> "claude-fable-5-2"). A
## different family means the reply came from another model than the one asked for (e.g. a
## process still running with the previous model), so it must not be learned.
static func same_family(name: String, model_id: String) -> bool:
	return not CLAUDE_CODE_ALIASES.has(name) or model_id.begins_with("claude-%s-" % name)


## Records which model a Claude Code name resolved to, as reported by Claude Code itself.
static func remember_model(name: String, model_id: String) -> void:
	if name == "" or model_id == "" or name == model_id or not same_family(name, model_id):
		return
	var learned: Variant = get_value("claude_code/resolved_models")
	var d: Dictionary = learned.duplicate() if typeof(learned) == TYPE_DICTIONARY else {}
	if str(d.get(name, "")) != model_id:
		d[name] = model_id
		set_value("claude_code/resolved_models", d)


static func generate_token() -> String:
	return Crypto.new().generate_random_bytes(24).hex_encode()


## Directory outside the project where the bridge writes its discovery file.
static func discovery_dir() -> String:
	return OS.get_config_dir().path_join("dradron")


static func discovery_file(port: int) -> String:
	return discovery_dir().path_join("bridge-%d.json" % port)
