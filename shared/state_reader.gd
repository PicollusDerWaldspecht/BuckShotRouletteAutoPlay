extends RefCounted
## Shared, read-only access to the game state of res://scenes/main.tscn.
## Used by several mods; tools/build_mod.ps1 copies it into each mod zip as
## shared/state_reader.gd. Never writes to game objects. Node paths and
## property names come from the decompiled game (Notion page 6).

const MGR := "standalone managers/"

var main: Node
var rm: Node        # RoundManager
var shells: Node    # ShellSpawner
var dealer: Node    # DealerIntelligence
var items: Node     # ItemManager
var item_use: Node  # ItemInteraction
var perm: Node      # PermissionManager
var cursor: Node    # CursorManager
var interaction: Node  # InteractionManager
var shooting: Node  # ShotgunShooting
var intro: Node     # IntroManager
var sign: Node      # Signature (waiver)
var brief: Node     # BriefcaseMachine (ending)
var ending: Node    # EndingManager


func bind(scene: Node) -> bool:
	main = scene
	rm = _mgr("round manager")
	shells = _mgr("shell spawner")
	dealer = _mgr("dealer intelligence")
	items = _mgr("item manager")
	item_use = _mgr("item interaction")
	perm = _mgr("permission manager")
	cursor = _mgr("cursor manager")
	interaction = _mgr("interaction manager")
	shooting = _mgr("shotgun shooting")
	intro = _mgr("intro manager")
	sign = _mgr("signature manager")
	brief = _mgr("briefcase machine")
	ending = _mgr("ending manager")
	return is_bound()


func missing_nodes() -> Array[String]:
	var missing: Array[String] = []
	var named := {
		"round manager": rm, "shell spawner": shells, "dealer intelligence": dealer,
		"item manager": items, "item interaction": item_use, "permission manager": perm,
		"cursor manager": cursor, "interaction manager": interaction, "shotgun shooting": shooting,
	}
	for key in named:
		if named[key] == null:
			missing.append(key)
	return missing


func is_bound() -> bool:
	return is_instance_valid(main) and is_instance_valid(rm) and is_instance_valid(shells) \
		and is_instance_valid(dealer) and is_instance_valid(items)


func snapshot() -> Dictionary:
	var s := {}
	var pd = rm.playerData
	var round_array: Array = rm.roundArray
	var cfg = round_array[rm.currentRound] if rm.currentRound < round_array.size() else null

	s["batch"] = pd.currentBatchIndex if pd != null else -1
	s["round"] = rm.currentRound
	s["endless"] = rm.endless
	s["hp"] = {
		"player": rm.health_player,
		"dealer": rm.health_opponent,
		"max": round_array[0].startingHealth if round_array.size() > 0 else 0,
	}
	if cfg != null:
		s["round_cfg"] = {
			"live": cfg.amountLive,
			"blank": cfg.amountBlank,
			"items_to_grab": cfg.numberOfItemsToGrab,
			"using_items": cfg.usingItems,
		}
	# Items handed out at the next round (the last round config repeats).
	if round_array.size() > 0:
		var nxt = round_array[mini(rm.currentRound + 1, round_array.size() - 1)]
		s["next_round_items"] = nxt.numberOfItemsToGrab if nxt.usingItems else 0
	s["shells"] = Array(shells.sequenceArray)
	s["damage"] = rm.currentShotgunDamage
	s["sawed"] = rm.barrelSawedOff
	s["cuffs"] = {
		"player": rm.playerCuffed,
		"player_breaks_free_next": rm.playerAboutToBreakFree,
		"dealer": rm.dealerCuffed,
		"dealer_breaks_free_next": dealer.dealerAboutToBreakFree,
	}
	s["wire_cut"] = {"player": rm.wireIsCut_player, "dealer": rm.wireIsCut_dealer}
	s["dealer_known_shells"] = Array(dealer.sequenceArray_knownShell)
	s["items"] = read_items()
	s["phase"] = phase()
	# Proves whether anything speeds the game up. Rounded, because the game's
	# kill-shot slow motion ramps it from 0.2 back to 1.0 in tiny steps.
	s["time_scale"] = snappedf(Engine.time_scale, 0.1)
	return s


## Items on the table. Dealer items keep the scene-tree order, which is the
## order DealerIntelligence.DealerChoice() checks them in.
func read_items() -> Dictionary:
	var player: Array = []
	var dealer_items: Array = []
	var in_hand: Array = []
	var parent: Node = items.itemSpawnParent
	if not is_instance_valid(parent):
		return {}
	for node in parent.get_children():
		if node.get_child_count() < 2:
			continue
		var indicator: Node = node.get_child(0)
		var branch: Node = node.get_child(1)
		if not ("isDealerItem" in indicator) or not ("itemName" in branch):
			continue
		if indicator.isDealerItem:
			dealer_items.append({"name": branch.itemName, "grid": indicator.dealerGridIndex})
		elif branch.isPlayerSide:
			player.append({
				"name": branch.itemName,
				"slot": branch.itemGridIndex,
				"usable": branch.interactionAllowed and not branch.interactionInvalid,
			})
		else:
			in_hand.append(branch.itemName)
	var result := {"player": player, "dealer": dealer_items}
	if not in_hand.is_empty():
		result["in_hand"] = in_hand
	return result


## Which input the game is currently waiting for (see Notion page 5).
func phase() -> String:
	if is_instance_valid(item_use) and item_use.stealing and item_use.stealing_fs:
		return "steal"
	if is_instance_valid(shooting) and shooting.btnParent_shootingChoice != null \
			and shooting.btnParent_shootingChoice.visible \
			and not _prop(interaction, "fs_dec", false):
		return "shoot_choice"
	if _player_turn():
		return "player_turn"
	var intake = items.interaction_intake
	if intake != null and intake.interactionAllowed:
		return "item_grab_briefcase"
	for grid in items.gridParentArray:
		if grid != null and grid.get_child_count() > 0 and grid.get_child(0).interactionAllowed:
			return "item_grab_slot"
	if _allowed(rm, "intbranch_yes"):
		return "double_or_nothing"
	if is_instance_valid(sign):
		var letters: Array = sign.intbranches
		if not letters.is_empty() and is_instance_valid(letters[0]) and letters[0].interactionAllowed:
			return "waiver_sign"
		if _allowed(sign, "intrbranch_waiver"):
			return "waiver_pickup"
	if _allowed(intro, "intbranch_pillyes"):
		return "pill_choice"       # Double or Nothing: yes / no after the pill bottle
	if _allowed(intro, "intbranch_bathroomdoor"):
		return "bathroom_door"     # the pill bottle may be clickable here too
	if _allowed(intro, "intbranch_backroomdoor"):
		return "backroom_door"
	# One phase per latch, so a bot sees the phase change after the first one.
	if _allowed(brief, "intbranch_L"):
		return "ending_latch_left"
	if _allowed(brief, "intbranch_R"):
		return "ending_latch_right"
	if _allowed(brief, "intbranch_lid"):
		return "ending_lid"
	if is_instance_valid(ending) and ending.waitingForInput:
		return "ending_continue"   # "press any key" after the ending
	return "busy"


## Player items with their nodes, in table order (for mods that act on them).
func player_item_nodes() -> Array:
	var result: Array = []
	var parent: Node = items.itemSpawnParent
	if not is_instance_valid(parent):
		return result
	for node in parent.get_children():
		if node.get_child_count() < 2:
			continue
		var indicator: Node = node.get_child(0)
		var branch: Node = node.get_child(1)
		if not ("isDealerItem" in indicator) or not ("itemName" in branch):
			continue
		if branch.isPlayerSide and not indicator.isDealerItem:
			result.append({
				"name": branch.itemName,
				"node": node,
				"usable": branch.interactionAllowed and not branch.interactionInvalid,
			})
	return result


## Dealer items with their nodes, in table order (for stealing with adrenaline).
func dealer_item_nodes() -> Array:
	var result: Array = []
	var parent: Node = items.itemSpawnParent
	if not is_instance_valid(parent):
		return result
	for node in parent.get_children():
		if node.get_child_count() < 2:
			continue
		var indicator: Node = node.get_child(0)
		var branch: Node = node.get_child(1)
		if ("isDealerItem" in indicator) and indicator.isDealerItem and ("itemName" in branch):
			result.append({
				"name": branch.itemName,
				"node": node,
				"usable": branch.interactionAllowed and not branch.interactionInvalid,
			})
	return result


## Free player slot that currently accepts an item, as gridIndex, or -1.
func free_slot() -> int:
	for grid in items.gridParentArray:
		if grid != null and grid.get_child_count() > 0:
			var branch: Node = grid.get_child(0)
			if branch.interactionAllowed:
				return branch.gridIndex
	return -1


## True if obj.<prop> is a live InteractionBranch that currently allows input.
func _allowed(obj: Object, prop: String) -> bool:
	if not is_instance_valid(obj) or not (prop in obj):
		return false
	var branch = obj.get(prop)
	return is_instance_valid(branch) and branch.interactionAllowed


func _player_turn() -> bool:
	if not is_instance_valid(perm) or not is_instance_valid(cursor):
		return false
	var branches: Array = perm.interactionBranchArray
	if branches.is_empty() or branches[0] == null:
		return false
	return branches[0].interactionAllowed and cursor.cursor_visible


## Short one-line summary for the ModLoader log.
static func summary(s: Dictionary) -> String:
	var seq := ""
	for shell in s.get("shells", []):
		seq += "L" if shell == "live" else "B"
	var p_items := PackedStringArray()
	var d_items := PackedStringArray()
	var item_data: Dictionary = s.get("items", {})
	for it in item_data.get("player", []):
		p_items.append(it["name"])
	for it in item_data.get("dealer", []):
		d_items.append(it["name"])
	var hp: Dictionary = s.get("hp", {})
	var cuffs: Dictionary = s.get("cuffs", {})
	var cuff_text := ""
	if cuffs.get("player", false):
		cuff_text += " P-cuffed"
	if cuffs.get("dealer", false):
		cuff_text += " D-cuffed"
	if absf(float(s.get("time_scale", 1.0)) - 1.0) > 0.001:
		cuff_text += " time_scale %.2f" % float(s.get("time_scale", 1.0))
	var wire: Dictionary = s.get("wire_cut", {})
	if wire.get("player", false) or wire.get("dealer", false):
		cuff_text += " wire-cut:%s%s" % ["P" if wire.get("player", false) else "", "D" if wire.get("dealer", false) else ""]
	return "B%d R%d%s | HP %d vs %d (max %d) | dmg %d%s | shells [%s] | P: %s | D: %s | %s" % [
		int(s.get("batch", -1)) + 1, int(s.get("round", 0)), " DoN" if s.get("endless", false) else "",
		int(hp.get("player", 0)), int(hp.get("dealer", 0)), int(hp.get("max", 0)),
		int(s.get("damage", 1)), cuff_text, seq, ", ".join(p_items), ", ".join(d_items), s.get("phase", "?"),
	]


func _mgr(node_name: String) -> Node:
	return main.get_node_or_null(MGR + node_name)


func _prop(obj: Object, prop: String, fallback):
	if obj == null or not (prop in obj):
		return fallback
	return obj.get(prop)
