class_name Updater
extends CanvasLayer
## Checks GitHub for a newer release when the title screen first opens, and offers to
## update. Nothing happens without internet, when running from the Godot editor, or when
## the player's turned it off (SETTINGS > SYSTEM > UPDATE CHECK).
##   PC: downloads the new zip, checks it against GitHub's SHA-256 of it, swaps
##     Lamplight.exe for the new one (the old one's renamed out of the way, and deleted
##     next launch) and restarts.
##   Android: an app can't replace itself, so the browser downloads the new APK, and
##     opening it installs it over this one.

const API := "https://api.github.com/repos/PurpleGitty/Lamplight/releases?per_page=20"
const RELEASES_PAGE := "https://github.com/PurpleGitty/Lamplight/releases"
const TIMEOUT := 8.0 # seconds to wait for GitHub before giving up quietly
const FONT = preload("res://fonts/PixelOperatorMono8-Bold.ttf")
const OLD_SUFFIX := ".old.exe"
const NEW_SUFFIX := ".new.exe"

enum Step { ASK, DOWNLOADING, PROBLEM }

static var _checked := false

var menu: Control
## The exe to replace (blank = this one) and whether to restart into it: tests point
## these somewhere harmless.
var exe_path := ""
var restart_after := true
var _release: Dictionary
var _asset: Dictionary
var _step := Step.ASK
var _choices: Array[Label] = []
var _actions: Array[Callable] = []
var _at := 0
var _words := Label.new()
var _panel: Control
var _request := HTTPRequest.new()
var _download := HTTPRequest.new()
var _zip_path := ""


## Called by the title screen. Checks once per launch, in the background.
static func check(on_menu: Control) -> void:
	if _checked or OS.has_feature("editor") or not GameSettings.values.get("update_prompt", true):
		return
	_checked = true
	var updater := Updater.new()
	updater.menu = on_menu
	on_menu.add_child(updater)


func _ready() -> void:
	layer = 50
	visible = false
	_clean_up_last_update()
	_request.timeout = TIMEOUT
	add_child(_request)
	_request.request_completed.connect(_on_releases)
	var headers := PackedStringArray(["User-Agent: Lamplight-updater", "Accept: application/vnd.github+json"])
	if _request.request(API, headers) != OK:
		queue_free()


## After an update, the old exe was left renamed beside the new one: it can go now.
func _clean_up_last_update() -> void:
	if not _on_pc():
		return
	var old := OS.get_executable_path().get_basename() + OLD_SUFFIX
	if FileAccess.file_exists(old):
		DirAccess.remove_absolute(old)


func _on_pc() -> bool:
	return OS.get_name() == "Windows" and not OS.has_feature("editor")


func _on_android() -> bool:
	return OS.has_feature("android")


## This build's own version as numbers: "beta-1.6.2" -> [1, 6, 2].
static func version_numbers(text: String) -> Array[int]:
	var numbers: Array[int] = []
	var at := text.find("beta-")
	var tail := text.substr(at + 5) if at >= 0 else text
	for part in tail.split("."):
		numbers.append(int(part) if part.is_valid_int() else 0)
	while numbers.size() < 3:
		numbers.append(0)
	return numbers


static func is_newer(theirs: String, ours: String) -> bool:
	var a := version_numbers(theirs)
	var b := version_numbers(ours)
	for i in maxi(a.size(), b.size()):
		var x := a[i] if i < a.size() else 0
		var y := b[i] if i < b.size() else 0
		if x != y:
			return x > y
	return false


func _on_releases(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		queue_free() # no internet, or GitHub's not answering: try again next launch
		return
	var releases = JSON.parse_string(body.get_string_from_utf8())
	if not releases is Array:
		queue_free()
		return
	var ours: String = ProjectSettings.get_setting("application/config/version", "")
	var want_prefix := "mobile-beta-" if _on_android() else "beta-"
	var want_file := ".apk" if _on_android() else ".zip"
	var best: Dictionary = {}
	for release in releases:
		if not release is Dictionary or release.get("draft", false):
			continue
		var tag: String = release.get("tag_name", "")
		if not tag.begins_with(want_prefix):
			continue
		if not is_newer(tag, ours) or (not best.is_empty() and not is_newer(tag, best["tag_name"])):
			continue
		for asset in release.get("assets", []):
			if str(asset.get("name", "")).ends_with(want_file):
				best = release
				_asset = asset
				break
	if best.is_empty():
		queue_free()
		return
	_release = best
	_ask()


# --- the box ---

func _box(text: String) -> void:
	for child in get_children():
		if child is Control:
			child.queue_free()
	var shade := ColorRect.new()
	shade.color = Color(0, 0, 0, 0.75)
	shade.size = Vector2(640, 480)
	add_child(shade)
	var box := UIBox.new()
	box.color = Color.BLACK
	box.position = Vector2(64, 110)
	box.size = Vector2(512, 260)
	add_child(box)
	_panel = box
	_words = Label.new()
	_words.text = text
	_words.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_words.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_words.add_theme_font_override("font", FONT)
	_words.add_theme_font_size_override("font_size", 16)
	_words.add_theme_constant_override("line_spacing", 6)
	_words.position = Vector2(24, 22)
	_words.size = Vector2(464, 170)
	box.add_child(_words)
	_choices.clear()
	_actions.clear()
	visible = true
	if menu.get("soul"):
		menu.soul.hide()


func _choice(text: String, action: Callable) -> void:
	var box := _panel
	var choice := Label.new()
	choice.text = text
	choice.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	choice.add_theme_font_override("font", FONT)
	choice.add_theme_font_size_override("font_size", 16)
	choice.size = Vector2(200, 24)
	box.add_child(choice)
	_choices.append(choice)
	_actions.append(action)
	# Spread across the bottom of the box
	for i in _choices.size():
		var slot := 512.0 / _choices.size()
		_choices[i].position = Vector2(slot * i + slot / 2.0 - 100.0, 216)
	_at = 0
	_highlight()


func _highlight() -> void:
	for i in _choices.size():
		_choices[i].add_theme_color_override("font_color", Color.YELLOW if i == _at else Color.WHITE)


func _close() -> void:
	visible = false
	if menu.get("soul"):
		menu.soul.show()
	queue_free()


func _ask() -> void:
	_step = Step.ASK
	var ours: String = ProjectSettings.get_setting("application/config/version", "")
	var version: String = str(_release["tag_name"]).trim_prefix("mobile-")
	var how := "Your browser will download it, then open it to install." if _on_android() else "It'll download, and the game will restart."
	_box("A new version of Lamplight is out: %s (you have %s).\nUpdate now? %s\n\n(You can turn this off in [SETTINGS -> SYSTEM].)" % [version, ours, how])
	_choice("UPDATE", _update)
	_choice("NOT NOW", _close)


func _problem(text: String) -> void:
	_step = Step.PROBLEM
	_box("Couldn't update: %s\n\nYou can download it yourself from the releases page." % text)
	_choice("OPEN PAGE", func():
		OS.shell_open(str(_release.get("html_url", RELEASES_PAGE)))
		_close())
	_choice("CLOSE", _close)


func _input(event: InputEvent) -> void:
	if not visible:
		return
	if event is InputEventKey or event is InputEventJoypadButton or event is InputEventJoypadMotion or event is InputEventScreenTouch or event is InputEventMouseButton:
		get_viewport().set_input_as_handled() # the title screen underneath hears nothing
	if _step == Step.DOWNLOADING or _choices.is_empty():
		return
	if GameSettings.has_method("tap_at"):
		var tap: Vector2 = GameSettings.call("tap_at", event)
		if tap != Vector2.INF:
			for i in _choices.size():
				if GameSettings.call("tap_hits", _choices[i], tap):
					_at = i
					_actions[i].call()
			return
	if GameSettings.pressed(event, "LEFT") or GameSettings.pressed(event, "UP"):
		_at = posmod(_at - 1, _choices.size())
		_highlight()
	elif GameSettings.pressed(event, "RIGHT") or GameSettings.pressed(event, "DOWN"):
		_at = posmod(_at + 1, _choices.size())
		_highlight()
	elif GameSettings.pressed(event, "ACCEPT"):
		_actions[_at].call()
	elif GameSettings.pressed(event, "BACK"):
		_close()


# --- updating ---

func _update() -> void:
	var url := str(_asset.get("browser_download_url", ""))
	if url == "":
		_problem("the release has no download.")
		return
	if _on_android():
		OS.shell_open(url)
		_close()
		return
	_step = Step.DOWNLOADING
	_box("Downloading %s..." % _asset["name"])
	var folder := OS.get_user_data_dir().path_join("update")
	DirAccess.make_dir_recursive_absolute(folder)
	_zip_path = folder.path_join(str(_asset["name"]).get_file())
	_download.download_file = _zip_path
	_download.use_threads = true
	add_child(_download)
	_download.request_completed.connect(_on_downloaded)
	var headers := PackedStringArray(["User-Agent: Lamplight-updater", "Accept: application/octet-stream"])
	if _download.request(url, headers) != OK:
		_problem("the download wouldn't start.")


func _process(_delta: float) -> void:
	if _step != Step.DOWNLOADING or _download.get_body_size() <= 0:
		return
	var done := 100.0 * _download.get_downloaded_bytes() / _download.get_body_size()
	_words.text = "Downloading %s...\n\n%d%%" % [_asset["name"], int(done)]


func _on_downloaded(result: int, code: int, _headers: PackedStringArray, _body: PackedByteArray) -> void:
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		_problem("the download didn't finish (%d, %d)." % [result, code])
		return
	_words.text = "Installing..."
	await get_tree().process_frame
	var trouble := _install()
	if trouble != "":
		_problem(trouble)
		return
	# Start the new one and bow out
	if restart_after:
		OS.create_process(_exe(), [])
		get_tree().quit()
	else:
		_close()


## Checks the zip, takes the exe out of it and swaps it in. Returns what went wrong, if anything.
func _install() -> String:
	var digest := str(_asset.get("digest", ""))
	if digest.begins_with("sha256:") and _sha256(_zip_path) != digest.trim_prefix("sha256:").to_lower():
		return "the download was damaged (its SHA-256 didn't match)."
	var zip := ZIPReader.new()
	if zip.open(_zip_path) != OK:
		return "the download isn't a zip."
	var inside := ""
	for file in zip.get_files():
		if file.get_extension().to_lower() == "exe":
			inside = file
			break
	if inside == "":
		zip.close()
		return "there's no game in the download."
	var bytes := zip.read_file(inside)
	zip.close()
	var exe := _exe()
	var fresh := exe.get_basename() + NEW_SUFFIX
	var old := exe.get_basename() + OLD_SUFFIX
	var file := FileAccess.open(fresh, FileAccess.WRITE)
	if file == null:
		return "the game's folder can't be written to."
	file.store_buffer(bytes)
	file.close()
	if FileAccess.file_exists(old):
		DirAccess.remove_absolute(old)
	# Windows lets a running exe be renamed, just not replaced
	if DirAccess.rename_absolute(exe, old) != OK:
		DirAccess.remove_absolute(fresh)
		return "the old version couldn't be moved aside."
	if DirAccess.rename_absolute(fresh, exe) != OK:
		DirAccess.rename_absolute(old, exe)
		return "the new version couldn't be put in place."
	DirAccess.remove_absolute(_zip_path)
	return ""


func _exe() -> String:
	return exe_path if exe_path != "" else OS.get_executable_path()


static func _sha256(path: String) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_SHA256)
	while not file.eof_reached():
		hashing.update(file.get_buffer(1 << 20))
	return hashing.finish().hex_encode()
