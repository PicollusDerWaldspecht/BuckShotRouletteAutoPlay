extends Node
## BuckshotAutoPlay-InputTest v0.3.1 - debug mod.
## Checks that the game can be controlled from a mod: plays a normal game with
## the simple rules in simple_policy.gd by calling the game's own functions
## (same gates as the UI, no fake mouse input).
## Normally you start a game from the menu yourself (Start clears the save);
## the bot takes over from the bathroom on: doors, waiver, item briefcase,
## items, shotgun, ending briefcase and "press any key" back to the menu.
## Double or Nothing (pill bottle in the bathroom, DoN question) is skipped.
## Opt-in: launch with `-- --autoplay-start` and the bot presses Start in the
## menu once (for unattended test runs; this clears the save like a click).
## Do not launch res://scenes/main.tscn directly: only the menu sets the game
## language, otherwise formatted texts break (Notion page 11).
##   - F9: pause / resume the bot
##   - Actions: user://logs/modloader.log (tag BuckshotAutoPlay-InputTest)
##              user://autoplay/inputtest_actions_<date>T<time>.jsonl

const MOD_ID := "BuckshotAutoPlay-InputTest"
const LOG_NAME := "BuckshotAutoPlay-InputTest"
const VERSION := "0.3.1"
const AUTO_START_ARG := "--autoplay-start"
const MENU_SETTLE_MS := 1500          # wait in the menu before pressing Start
# One file per game launch, so a new launch never overwrites an older run.
const ACTION_LOG_PATTERN := "user://autoplay/inputtest_actions_%s.jsonl"
var _action_log_path := ""
const POLL_INTERVAL_MS := 100
const SETTLE_MS := 400                # wait after a phase starts before acting
const SHOOT_CHOICE_SETTLE_MS := 800   # let the grab-shotgun animation finish
const STUCK_RETRY_MS := 12000         # act again if the phase did not change
const SIGNATURE := "bot"              # name for the waiver (max 6 letters)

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
var _log_file: FileAccess


func _init() -> void:
	ModLoaderLog.info("Init v%s (debug bot, F9 = pause/resume)" % VERSION, LOG_NAME)


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	var dir := ModLoaderMod.get_unpacked_dir().path_join(MOD_ID)
	_reader = load(dir.path_join("shared/state_reader.gd")).new()
	_policy = load(dir.path_join("simple_policy.gd"))
	DirAccess.make_dir_recursive_absolute("user://autoplay")
	_action_log_path = ACTION_LOG_PATTERN % Time.get_datetime_string_from_system().replace(":", "-")
	_log_file = FileAccess.open(_action_log_path, FileAccess.WRITE)
	_auto_start = AUTO_START_ARG in OS.get_cmdline_user_args()
	ModLoaderLog.info("Ready. Actions go to %s%s" % [
		ProjectSettings.globalize_path(_action_log_path),
		" | auto start from menu: on" if _auto_start else "",
	], LOG_NAME)


func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F9:
		_active = not _active
		_acted_in_phase = false
		_log_action("toggle", "active" if _active else "paused", "F9")


func _process(_delta: float) -> void:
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
		_scene_since_ms = now
		if _scene_name == "main":
			_reader.bind(scene)
		_log_action("scene", _scene_name, "")

	if not _active:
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
		"double_or_nothing":
			inter.InteractWith("double no")
			_log_action(phase, "take the money", "InputTest does not play Double or Nothing")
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
			# steal and anything unknown: InputTest never uses adrenaline.
			return false
	return true


func _player_turn() -> bool:
	var state: Dictionary = _reader.snapshot()
	var decision: Dictionary = _policy.decide(state, _reader.player_item_nodes())
	if decision.is_empty():
		return false
	if decision["kind"] == "item":
		var it: Dictionary = decision["item"]
		if not is_instance_valid(it["node"]):
			return false
		_reader.item_use.PickupItemFromTable(it["node"], it["name"])
		_log_action("player_turn", "use %s" % it["name"], decision["reason"], state)
	else:
		_reader.interaction.InteractWith("shotgun")
		_log_action("player_turn", "grab shotgun, plan: shoot %s" % decision["target"], decision["reason"], state)
	return true


func _log_action(phase: String, action: String, reason: String, state: Dictionary = {}) -> void:
	var text := "[%s] %s" % [phase, action]
	if reason != "":
		text += " - " + reason
	if not state.is_empty():
		text += " | " + _reader.summary(state)
	ModLoaderLog.info(text, LOG_NAME)
	if _log_file != null:
		var line := {"t_ms": Time.get_ticks_msec(), "phase": phase, "action": action, "reason": reason}
		if not state.is_empty():
			line["state"] = state
		_log_file.store_line(JSON.stringify(line))
		_log_file.flush()
