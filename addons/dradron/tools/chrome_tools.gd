@tool
extends "tool_group.gd"
## Opening Google Chrome in one of the user's profiles, so that the agent can then work in it
## through the Claude in Chrome extension (Claude subscription mode with "Browser control" on:
## Claude Code is started with --chrome). Profiles are read from Chrome's "Local State" file.
## Turned off by the "Browser control" setting.

const Settings = preload("../settings.gd")


func get_tools() -> Array:
	return [
		_tool("list_chrome_profiles", ToolBase.KIND_READ,
			"List the Google Chrome profiles on this computer: folder (e.g. \"Profile 2\"), name, signed-in account, and which one was used last.",
			{}, [], _list_chrome_profiles),
		_tool("open_chrome", ToolBase.KIND_WRITE,
			"Open a Google Chrome window in one of the user's profiles, optionally at a URL. If Chrome is already running in that profile, a new window opens in it. To then browse in it with the Claude in Chrome tools, see the system prompt's browser section.",
			{
				"profile": s_str("Profile folder (\"Default\", \"Profile 2\"), profile name or signed-in account, as list_chrome_profiles shows them. Empty = the last used profile."),
				"url": s_str("Page to open (http:// or https://). Optional."),
			},
			[], _open_chrome),
	]


func group_title() -> String:
	return "Chrome"


## Offered to the model only when browser control is on (it is still reachable via find_tools).
func is_relevant(_project_classes: Dictionary) -> bool:
	return bool(Settings.get_value("browser_control"))


func _list_chrome_profiles(_args: Dictionary) -> Dictionary:
	if not bool(Settings.get_value("browser_control")):
		return fail("Browser control is turned off in Dradron settings.")
	var state := _local_state()
	if state.is_empty():
		return fail("No Chrome profiles found (looked in %s)." % user_data_dir())
	return ok({"profiles": parse_profiles(state), "chrome": chrome_exe()})


func _open_chrome(args: Dictionary) -> Dictionary:
	if not bool(Settings.get_value("browser_control")):
		return fail("Browser control is turned off in Dradron settings.")
	var exe := chrome_exe()
	if exe == "":
		return fail("Google Chrome was not found on this computer.")
	var url := str(args.get("url", "")).strip_edges()
	if url != "" and not (url.begins_with("https://") or url.begins_with("http://")):
		return fail("Only http:// and https:// URLs can be opened.")
	var profiles := parse_profiles(_local_state())
	var wanted := str(args.get("profile", "")).strip_edges()
	var profile := {}
	if wanted == "":
		for p: Dictionary in profiles:
			if p.last_used:
				profile = p
		if profile.is_empty() and not profiles.is_empty():
			profile = profiles[0]
	else:
		profile = match_profile(profiles, wanted)
		if profile.is_empty():
			return fail("No Chrome profile matches \"%s\". Profiles: %s" % [wanted, ", ".join(profiles.map(func(p: Dictionary) -> String: return "%s (%s)" % [p.name, p.folder]))])
	var cli := PackedStringArray()
	if not profile.is_empty():
		cli.append("--profile-directory=" + str(profile.folder))
	cli.append("--new-window")
	if url != "":
		cli.append(url)
	var pid := OS.create_process(exe, cli)
	if pid <= 0:
		return fail("Could not start Chrome at %s" % exe)
	return ok({
		"opened": profile.get("folder", ""),
		"name": profile.get("name", ""),
		"url": url,
		"next": "To browse in this window, use the Claude in Chrome tools. If several browsers are connected and none is selected, call switch_browser and ask the user to click Connect in this window.",
	})


# ---------------------------------------------------------------- Chrome on disk

## Chrome's user data folder (where "Local State" and the profile folders are).
static func user_data_dir() -> String:
	match OS.get_name():
		"Windows":
			return OS.get_environment("LOCALAPPDATA").path_join("Google/Chrome/User Data")
		"macOS":
			return OS.get_environment("HOME").path_join("Library/Application Support/Google/Chrome")
	return OS.get_environment("HOME").path_join(".config/google-chrome")


## The Chrome executable, or "" when Chrome is not installed.
static func chrome_exe() -> String:
	var candidates: Array[String] = []
	match OS.get_name():
		"Windows":
			for env in ["PROGRAMFILES", "PROGRAMFILES(X86)", "LOCALAPPDATA"]:
				var base := OS.get_environment(env)
				if base != "":
					candidates.append(base.path_join("Google/Chrome/Application/chrome.exe"))
		"macOS":
			candidates.append("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
			candidates.append(OS.get_environment("HOME").path_join("Applications/Google Chrome.app/Contents/MacOS/Google Chrome"))
		_:
			for p in ["/usr/bin/google-chrome", "/usr/bin/google-chrome-stable", "/opt/google/chrome/chrome", "/usr/bin/chromium", "/usr/bin/chromium-browser"]:
				candidates.append(p)
	for c in candidates:
		if FileAccess.file_exists(c):
			return c
	return ""


func _local_state() -> Dictionary:
	var path := user_data_dir().path_join("Local State")
	if not FileAccess.file_exists(path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	return parsed if typeof(parsed) == TYPE_DICTIONARY else {}


## Profiles from a parsed "Local State": [{folder, name, account, last_used}], sorted by folder.
static func parse_profiles(state: Dictionary) -> Array:
	var profile: Variant = state.get("profile", {})
	if typeof(profile) != TYPE_DICTIONARY:
		return []
	var cache: Variant = profile.get("info_cache", {})
	if typeof(cache) != TYPE_DICTIONARY:
		return []
	var last := str(profile.get("last_used", ""))
	var folders: Array = cache.keys()
	folders.sort()
	var out: Array = []
	for folder in folders:
		var info: Variant = cache[folder]
		if typeof(info) != TYPE_DICTIONARY:
			continue
		out.append({
			"folder": str(folder),
			"name": str(info.get("name", folder)),
			"account": str(info.get("user_name", "")),
			"last_used": str(folder) == last,
		})
	return out


## The profile whose folder, name or account matches `wanted` (case-insensitive), or {}.
static func match_profile(profiles: Array, wanted: String) -> Dictionary:
	var w := wanted.strip_edges().to_lower()
	for key in ["folder", "name", "account"]:
		for p: Dictionary in profiles:
			if str(p[key]).to_lower() == w and str(p[key]) != "":
				return p
	return {}
