extends Node
## BuckshotAutoPlay-StateLogger v0.2.2 - optional debugging tool.
## Watches the current scene, reads the game state of main.tscn and logs every
## change. It does not call or change anything in the game. Use it to record
## manual games (e.g. to check the documented dealer logic) or as an
## independent observer next to the AutoPlay mod; it is not required by it.
##   - Summary lines:  user://logs/modloader.log  (tag BuckshotAutoPlay-StateLogger)
##   - Full states:    user://autoplay/state_log_<date>T<time>.jsonl  (one JSON object per line)
##   - F8: write the current full state to the ModLoader log.

const MOD_ID := "BuckshotAutoPlay-StateLogger"
const LOG_NAME := "BuckshotAutoPlay-StateLogger"
const VERSION := "0.2.2"
# One file per game launch, so a new launch never overwrites an older run.
const STATE_LOG_PATTERN := "user://autoplay/state_log_%s.jsonl"
var _state_log_path := ""
const POLL_INTERVAL_MS := 100

var _reader
var _scene_name := ""
var _scene_id := 0
var _last_key := ""
var _next_poll_ms := 0
var _log_file: FileAccess
var _bind_warned := false


func _init() -> void:
	ModLoaderLog.info("Init v%s (read-only state logger)" % VERSION, LOG_NAME)


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	var dir := ModLoaderMod.get_unpacked_dir().path_join(MOD_ID)
	_reader = load(dir.path_join("shared/state_reader.gd")).new()
	DirAccess.make_dir_recursive_absolute("user://autoplay")
	_state_log_path = STATE_LOG_PATTERN % Time.get_datetime_string_from_system().replace(":", "-")
	_log_file = FileAccess.open(_state_log_path, FileAccess.WRITE)
	ModLoaderLog.info("Ready. Full states go to %s" % ProjectSettings.globalize_path(_state_log_path), LOG_NAME)


func _process(_delta: float) -> void:
	# Real time, independent of Engine.time_scale.
	var now := Time.get_ticks_msec()
	if now < _next_poll_ms:
		return
	_next_poll_ms = now + POLL_INTERVAL_MS

	var scene := get_tree().current_scene
	var scene_name := String(scene.name) if scene != null else ""
	var scene_id := scene.get_instance_id() if scene != null else 0
	# The game reloads main.tscn after a death (death.tscn is only shown for a
	# moment), so the name alone does not reveal a new scene instance.
	if scene_id != _scene_id:
		_on_scene_changed(scene, scene_name, scene_name == _scene_name)
		_scene_id = scene_id

	if scene_name != "main":
		return
	if not _reader.is_bound():
		if not _reader.bind(scene):
			if not _bind_warned:
				ModLoaderLog.warning("main scene found, missing nodes: %s" % str(_reader.missing_nodes()), LOG_NAME)
				_bind_warned = true
			return
	_log_if_changed(_reader.snapshot())


func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F8:
		if _scene_name == "main" and _reader.is_bound():
			ModLoaderLog.info("F8 state: %s" % JSON.stringify(_reader.snapshot()), LOG_NAME)
		else:
			ModLoaderLog.info("F8: no game state (scene '%s')" % _scene_name, LOG_NAME)


func _on_scene_changed(scene: Node, scene_name: String, reloaded: bool) -> void:
	if reloaded:
		ModLoaderLog.info("Scene: '%s' reloaded" % scene_name, LOG_NAME)
	else:
		ModLoaderLog.info("Scene: '%s' -> '%s'" % [_scene_name, scene_name], LOG_NAME)
	_scene_name = scene_name
	_last_key = ""
	_bind_warned = false
	if scene_name == "main" and _reader.bind(scene):
		ModLoaderLog.info("Bound to main.tscn managers", LOG_NAME)
	_write_line({"t_ms": Time.get_ticks_msec(), "event": "scene", "scene": scene_name, "reloaded": reloaded})


func _log_if_changed(state: Dictionary) -> void:
	var key := JSON.stringify(state)
	if key == _last_key:
		return
	_last_key = key
	ModLoaderLog.info(_reader.summary(state), LOG_NAME)
	state["t_ms"] = Time.get_ticks_msec()
	state["event"] = "state"
	_write_line(state)


func _write_line(data: Dictionary) -> void:
	if _log_file == null:
		return
	_log_file.store_line(JSON.stringify(data))
	_log_file.flush()
