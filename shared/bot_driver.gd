extends Node
## Shared bot loop for mods that play the game (InputTest, AutoPlay).
## A mod's mod_main.gd extends this script, calls setup() in _init() and
## returns its decision object from _make_policy(). The driver polls the game
## state, waits until the game accepts input and performs one action per phase
## by calling the game's own functions with the same gates as the UI (Notion
## page 5). Only the player's decisions come from the policy:
##
##   policy.decide(state: Dictionary, item_nodes: Array) -> Dictionary
##       {} | {"kind": "item", "item": {name, node, usable}, "reason": String}
##          | {"kind": "shoot", "target": "dealer"|"self", "reason": String}
##          | {"kind": "steal", "name": String, "item": {...adrenaline}, "reason": String}
##       optional "details": Dictionary (logged with the action)
##   policy.shoot_target(state: Dictionary) -> "dealer" | "self" | ""
##
## Start a game from the menu yourself (Start clears the save), or launch with
## `-- --autoplay-start` and the bot presses Start in the menu once.
## Do not launch res://scenes/main.tscn directly: only the menu sets the game
## language, otherwise formatted texts break (Notion page 11).
## Speed: launch with `-- --autoplay-speed=3` (1 to 8) or press F10 to toggle
## between normal speed and the chosen speed (3 if none was given). Sets
## Engine.time_scale every frame and stops the game's TimeScaleManager from
## pulling it back to 1 (Notion page 8); kill-shot slow motion is skipped then.
## F9 pauses / resumes. Actions go to modloader.log and to
## user://autoplay/<log_prefix>_<date>T<time>.jsonl (one file per launch).

const AUTO_START_ARG := "--autoplay-start"
const SPEED_ARG := "--autoplay-speed="
const DEFAULT_FAST_SPEED := 3.0
const MENU_SETTLE_MS := 1500          # wait in the menu before pressing Start
const POLL_INTERVAL_MS := 100
const SETTLE_MS := 400                # wait after a phase starts before acting
const SHOOT_CHOICE_SETTLE_MS := 800   # let the grab-shotgun animation finish
const STUCK_RETRY_MS := 12000         # act again if the phase did not change
const SIGNATURE := "bot"              # name for the waiver (max 6 letters)

var mod_id := ""
var log_name := ""
var version := ""
var log_prefix := ""
var decline_double_or_nothing := true

var _reader
var _policy
var _active := true
var _scene_id := 0
var _scene_name := ""
var _phase := ""
var _phase_since_ms := 0
var _acted_in_phase := false
var _last_action_ms := 0
var _next_poll_ms := 0
var _scene_since_ms := 0
var _auto_start := false
var _menu_start_done := false
var _pending_steal := ""
var _speed := DEFAULT_FAST_SPEED
var _speed_on := false
var _speed_applied := false
var _timescale_manager: Node
var _log_file: FileAccess
var _log_path := ""


func setup(id: String, ver: String, prefix: String, description: String) -> void:
	mod_id = id
	log_name = id
	version = ver
	log_prefix = prefix
	ModLoaderLog.info("Init v%s (%s, F9 = pause/resume)" % [version, description], log_name)


## Override: return the decision object (see the header).
func _make_policy(_mod_dir: String):
	return null


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	var dir := ModLoaderMod.get_unpacked_dir().path_join(mod_id)
	_reader = load(dir.path_join("shared/state_reader.gd")).new()
	_policy = _make_policy(dir)
	DirAccess.make_dir_recursive_absolute("user://autoplay")
	_log_path = "user://autoplay/%s_%s.jsonl" % [log_prefix, Time.get_datetime_string_from_system().replace(":", "-")]
	_log_file = FileAccess.open(_log_path, FileAccess.WRITE)
	_auto_start = AUTO_START_ARG in OS.get_cmdline_user_args()
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with(SPEED_ARG):
			_speed = clampf(float(arg.substr(SPEED_ARG.length())), 1.0, 8.0)
			_speed_on = _speed > 1.0
	ModLoaderLog.info("Ready. Actions go to %s%s" % [
		ProjectSettings.globalize_path(_log_path),
		(" | auto start from menu: on" if _auto_start else "") + (" | speed x%.1f (F10)" % _speed if _speed_on else ""),
	], log_name)


func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F9:
		_active = not _active
		_acted_in_phase = false
		_log_action("toggle", "active" if _active else "paused", "F9")
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F10:
		_speed_on = not _speed_on
		_log_action("speed", "x%.1f" % (_speed if _speed_on else 1.0), "F10")


func _process(_delta: float) -> void:
	_apply_speed()
	var now := Time.get_ticks_msec()
	if now < _next_poll_ms:
		return
	_next_poll_ms = now + POLL_INTERVAL_MS

	var scene := get_tree().current_scene
	var scene_id := scene.get_instance_id() if scene != null else 0
	if scene_id != _scene_id:
		_scene_id = scene_id
		_scene_name = String(scene.name) if scene != null else ""
		_phase = ""
		_pending_steal = ""
		_scene_since_ms = now
		_timescale_manager = scene.get_node_or_null("standalone managers/timescale manager") if scene != null else null
		if _scene_name == "main":
			_reader.bind(scene)
		_log_action("scene", _scene_name, "")

	if not _active or _policy == null:
		return
	if _scene_name == "menu":
		_try_menu_start(scene, now)
		return
	if _scene_name != "main":
		return
	if not _reader.is_bound() and not _reader.bind(scene):
		return

	var phase: String = _reader.phase()
	if phase != _phase:
		_phase = phase
		_phase_since_ms = now
		_acted_in_phase = false
	if phase == "busy":
		return
	var settle := SHOOT_CHOICE_SETTLE_MS if phase == "shoot_choice" else SETTLE_MS
	if now - _phase_since_ms < settle:
		return
	if _acted_in_phase and now - _last_action_ms < STUCK_RETRY_MS:
		return
	if _act(phase):
		_acted_in_phase = true
		_last_action_ms = now


## Every frame: keep Engine.time_scale at the chosen speed. RoundManager._ready
## resets it to 1 on every main.tscn load and TimeScaleManager writes it while
## its lerp runs (and never stops), so both are overridden here.
func _apply_speed() -> void:
	if _speed_on:
		if is_instance_valid(_timescale_manager):
			_timescale_manager.moving = false
		Engine.time_scale = _speed
		_speed_applied = true
	elif _speed_applied:
		Engine.time_scale = 1.0
		_speed_applied = false


## Opt-in (launch argument): press Start in the menu once per game launch,
## after the menu intro has finished.
func _try_menu_start(scene: Node, now: int) -> void:
	if not _auto_start or _menu_start_done or now - _scene_since_ms < MENU_SETTLE_MS:
		return
	var menu: Node = scene.get_node_or_null("standalone managers/menu manager")
	if menu == null or menu.viewing_intro or menu.mouseblocker.visible:
		return
	_menu_start_done = true
	menu.Start()
	_log_action("menu", "press Start", "launched with %s" % AUTO_START_ARG)


## Performs one action for the current phase. Returns true if it did something.
func _act(phase: String) -> bool:
	var inter: Node = _reader.interaction
	match phase:
		"bathroom_door":
			inter.InteractWith("bathroom door")
			_log_action(phase, "bathroom door", "")
		"backroom_door":
			inter.InteractWith("backroom door")
			_log_action(phase, "backroom door", "")
		"waiver_pickup":
			inter.InteractWith("release form on table")
			_log_action(phase, "pick up waiver", "")
		"waiver_sign":
			for letter in SIGNATURE:
				_reader.sign.GetInput(letter, "")
			_reader.sign.GetInput("", "enter")
			_log_action(phase, "sign '%s'" % SIGNATURE, "")
		"item_grab_briefcase":
			inter.InteractWith("briefcase intake")
			_log_action(phase, "grab item", "")
		"item_grab_slot":
			var slot: int = _reader.free_slot()
			if slot < 0:
				return false
			_reader.items.PlaceDownItem(slot)
			_log_action(phase, "place item in slot %d" % slot, "")
		"player_turn":
			return _player_turn()
		"shoot_choice":
			var target: String = _policy.shoot_target(_reader.snapshot())
			if target == "":
				return false
			inter.InteractWith("text dealer" if target == "dealer" else "text you")
			_log_action(phase, "shoot %s" % target, "")
		"steal":
			return _steal()
		"double_or_nothing":
			if not decline_double_or_nothing:
				return false
			inter.InteractWith("double no")
			_log_action(phase, "take the money", "this bot does not play Double or Nothing")
		"ending_latch_left":
			inter.InteractWith("latch left")
			_log_action(phase, "open latch left", "")
		"ending_latch_right":
			inter.InteractWith("latch right")
			_log_action(phase, "open latch right", "")
		"ending_lid":
			inter.InteractWith("briefcase lid")
			_log_action(phase, "open lid", "")
		"ending_continue":
			# Same as the game's _unhandled_input on "press any key".
			_reader.ending.waitingForInput = false
			_reader.ending.ExitGame()
			_log_action(phase, "press any key", "back to the menu")
		_:
			return false
	return true


func _player_turn() -> bool:
	var state: Dictionary = _reader.snapshot()
	var decision: Dictionary = _policy.decide(state, _reader.player_item_nodes())
	if decision.is_empty():
		return false
	var details: Dictionary = decision.get("details", {})
	match decision["kind"]:
		"item", "steal":
			var it: Dictionary = decision["item"]
			if not is_instance_valid(it["node"]):
				return false
			if decision["kind"] == "steal":
				_pending_steal = decision["name"]
			_reader.item_use.PickupItemFromTable(it["node"], it["name"])
			var text: String = "use %s" % it["name"]
			if decision["kind"] == "steal":
				text += ", then steal %s" % decision["name"]
			_log_action("player_turn", text, decision["reason"], state, details)
		"shoot":
			_reader.interaction.InteractWith("shotgun")
			_log_action("player_turn", "grab shotgun, plan: shoot %s" % decision["target"], decision["reason"], state, details)
		_:
			return false
	return true


## Adrenaline steal mode: take the planned dealer item (only dealer items).
func _steal() -> bool:
	if _pending_steal == "":
		return false
	for it in _reader.dealer_item_nodes():
		if it["name"] == _pending_steal and it["usable"] and is_instance_valid(it["node"]):
			_reader.item_use.PickupItemFromTable(it["node"], it["name"])
			_log_action("steal", "steal %s" % _pending_steal, "")
			_pending_steal = ""
			return true
	return false


func _log_action(phase: String, action: String, reason: String, state: Dictionary = {}, details: Dictionary = {}) -> void:
	var text := "[%s] %s" % [phase, action]
	if reason != "":
		text += " - " + reason
	if not state.is_empty():
		text += " | " + _reader.summary(state)
	ModLoaderLog.info(text, log_name)
	if _log_file != null:
		var line := {"t_ms": Time.get_ticks_msec(), "phase": phase, "action": action, "reason": reason}
		if not state.is_empty():
			line["state"] = state
		if not details.is_empty():
			line["details"] = details
		_log_file.store_line(JSON.stringify(line))
		_log_file.flush()
