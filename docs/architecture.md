# Architecture: how the mods run in the game

This page shows how the three mods are put together from `mods/` and `shared/`, and how a bot plays inside the running game: how [shared/bot_driver.gd](../shared/bot_driver.gd) follows the scenes, how it tells which input the game waits for, and what happens between reading the state and writing one log line. Read it before you change the driver, the state reader or a policy, or when a bot stops on some screen. Usage is in the [README](../README.md), the folder layout in [README: Repository layout](../README.md#repository-layout); the search is in [planner](planner.md), the rules model in [game model](game-model.md), tests and offline tools in [tools](tools.md).

## The three mods

| Mod | Entry script | Decisions | Log in `user://autoplay/` |
|---|---|---|---|
| AutoPlay | [mod_main.gd](../mods/BuckshotAutoPlay-AutoPlay/mod_main.gd) extends `shared/bot_driver.gd` | [autoplay_policy.gd](../mods/BuckshotAutoPlay-AutoPlay/autoplay_policy.gd) with [shared/planner.gd](../shared/planner.gd) | `autoplay_actions_<date>T<time>.jsonl` |
| InputTest | [mod_main.gd](../mods/BuckshotAutoPlay-InputTest/mod_main.gd) extends `shared/bot_driver.gd` | [simple_policy.gd](../mods/BuckshotAutoPlay-InputTest/simple_policy.gd), fixed rules | `inputtest_actions_<date>T<time>.jsonl` |
| StateLogger | [mod_main.gd](../mods/BuckshotAutoPlay-StateLogger/mod_main.gd) extends `Node` | none, read-only | `state_log_<date>T<time>.jsonl` |

`user://` is `%APPDATA%\Godot\app_userdata\Buckshot Roulette\`; each mod opens its file once in `_ready()`, so every game launch gets a new file.

The two bots share the whole driver; their `mod_main.gd` has only two functions: `_init()` calls `setup()` with the mod id, the version, the log prefix and a description, and `_make_policy()` returns the decision object. AutoPlay returns an instance of `autoplay_policy.gd`, which loads `shared/game_model.gd` and creates one planner; InputTest returns the script `simple_policy.gd` itself, whose `decide()` and `shoot_target()` are static.

The StateLogger has its own loop: every `POLL_INTERVAL_MS` it checks the scene, writes a `scene` line for each new scene instance (`"reloaded": true` when the name stays the same) and, in `main`, a `state` line whenever `snapshot()` differs from the last one. It never calls the game; F8 writes the current state to the ModLoader log ([README: StateLogger](../README.md#statelogger), line format in [testdata/README.md](../testdata/README.md#format)).

[tools/build_mod.ps1](../tools/build_mod.ps1) copies `shared/` into every zip as `mods-unpacked/<id>/shared/`, so every mod has its own copy and no mod needs another one at runtime. That is why the bots' `mod_main.gd` can start with `extends "shared/bot_driver.gd"`: the path exists only inside the zip. The compile check in [tests/run_tests.gd](../tests/run_tests.gd) skips `mod_main.gd` for this reason and `bot_driver.gd` because it uses the ModLoader API; both are checked by loading the mods in the game. In the game, the driver and the StateLogger load `shared/state_reader.gd` from the mod's folder, `ModLoaderMod.get_unpacked_dir()` joined with the mod id (`mod_id` in the driver, `MOD_ID` in the StateLogger), and the AutoPlay policy loads the model and the planner from the same folder; `bot_driver.gd`, `planner.gd` and `dealer_model.gd` `preload()` their neighbours in `shared/`.

```mermaid
flowchart TD
    ML["Mod Loader"] -->|loads| AM["AutoPlay mod_main.gd"]
    ML -->|loads| IM["InputTest mod_main.gd"]
    ML -->|loads| SM["StateLogger mod_main.gd"]
    AM -->|extends| BD["shared/bot_driver.gd"]
    IM -->|extends| BD
    AM -->|makes policy| AP["autoplay_policy.gd"]
    IM -->|makes policy| SP["simple_policy.gd"]
    BD -->|loads| SR["shared/state_reader.gd"]
    SM -->|loads| SR
    BD -->|preloads| DR["shared/don_rule.gd"]
    AP -->|loads| PL["shared/planner.gd"]
    AP -->|loads| GM["shared/game_model.gd"]
    PL -->|preloads| GM
    PL -->|preloads| DM["shared/dealer_model.gd"]
    DM -->|preloads| GM
    SR -->|reads| GN["game nodes of the current scene"]
    BD -->|calls| GN
    BD -->|writes| AL["autoplay_actions or<br/>inputtest_actions .jsonl"]
    SM -->|writes| SL["state_log .jsonl"]
    BD -->|writes| MLL["modloader.log"]
    SM -->|writes| MLL
```

Of the shared scripts, only two touch the game: [shared/state_reader.gd](../shared/state_reader.gd) reads its nodes and never writes to them, and `bot_driver.gd` calls its functions and sets a few of its properties, as described below. [shared/game_model.gd](../shared/game_model.gd), [shared/dealer_model.gd](../shared/dealer_model.gd), `planner.gd` and [shared/don_rule.gd](../shared/don_rule.gd) work on plain Dictionaries and numbers, so the tests load all four headless and the simulator the first three ([README: Tests and simulation](../README.md#tests-and-simulation)).

## The bot loop

Both bots run as the node in `bot_driver.gd`. `_process()` runs every frame: it calls `_apply_speed()`, then polls at most every `POLL_INTERVAL_MS` (100 ms), as in the diagram. All waits use real time from `Time.get_ticks_msec()`, so they do not shrink at a higher game speed; only the watchdog limit is divided by the speed.

```mermaid
flowchart TD
    A["poll, at most every POLL_INTERVAL_MS"] --> D{"new scene instance?"}
    D -->|yes| E["reset phase, watchdog, steal<br/>bind() if main, log scene"]
    D -->|no| F{"active, with a policy?"}
    E --> F
    F -->|no| W["poll over"]
    F -->|yes| G{"scene name"}
    G -->|menu| H["_try_menu_start()"]
    G -->|heaven| I["_heaven_step()"]
    G -->|other| W
    G -->|main| K{"is_bound(), or bind() works?"}
    K -->|no| W
    K -->|yes| K2["phase()<br/>a new name resets timer and mark"]
    K2 --> L{"busy?"}
    L -->|yes| M["_watch_stall()"]
    L -->|no| N{"settle time over, and either<br/>no action yet or STUCK_RETRY_MS since it?"}
    N -->|no| W
    N -->|yes| P["_act(phase)"]
    P -->|true| Q["mark the phase as acted"]
```

### Scenes and binding

On every poll the driver compares the instance id of `get_tree().current_scene` with the last one, so the reload of `main.tscn` after a death counts as a new scene although the name stays `main`. A new scene resets the phase, the watchdog, the heaven flags and a planned steal, looks up the scene's time scale manager, calls `bind()` on the state reader if the scene is `main` and logs a `scene` line. `bind()` looks up the managers under `standalone managers/` (round manager, shell spawner, dealer intelligence, item manager, item interaction, interaction manager and more); `is_bound()` needs the scene, the round manager, the shell spawner, the dealer intelligence and the item manager. As long as that fails, the driver calls `bind()` again on every poll in `main` and does nothing else.

Two scenes are handled outside the phases. In `menu`, `_try_menu_start()` calls the menu manager's `Start()` once per launch, only with `--autoplay-start`, `MENU_SETTLE_MS` after the scene appeared, once the intro is over and the mouse blocker is hidden. In `heaven` (true death in the final showdown), `_heaven_step()` waits `HEAVEN_SETTLE_MS`, calls `Fly()` when the door can be clicked and its button is visible, then `Button_Retry()` when the first button is active.

### Phases: which input the game waits for

`phase()` in `state_reader.gd` goes through a fixed list of checks; the first match names the phase, and `busy` means that none matched. Most checks ask whether one of the game's interaction branches allows input (`_allowed()`). In each phase `_act()` performs one action with the game's own functions: `InteractWith()` on the interaction manager, `PickupItemFromTable()` on the item interaction node, `PlaceDownItem()` on the item manager, `GetInput()` on the signature manager or `ExitGame()` on the ending manager.

| Phase, in check order | Detected by | What `_act()` does |
|---|---|---|
| `steal` | `stealing` and `stealing_fs` of the item interaction | `_steal()`: `PickupItemFromTable()` on the dealer item planned with the adrenaline |
| `shoot_choice` | the shooting-choice buttons are visible and `fs_dec` is not set | `InteractWith("text dealer")` or `InteractWith("text you")`, target from `shoot_target()` |
| `player_turn` | the first permission branch allows input and the cursor is visible | `_player_turn()`, see [One decision, end to end](#one-decision-end-to-end) |
| `item_grab_briefcase` | the briefcase intake | `InteractWith("briefcase intake")` |
| `item_grab_slot` | a slot of the player's grid | `PlaceDownItem(slot)` with the slot from `free_slot()` |
| `double_or_nothing` | the round manager's yes branch | `InteractWith("double yes")` or `InteractWith("double no")` |
| `waiver_sign` | the first letter of the signature | `GetInput()` for every letter of `SIGNATURE`, then enter |
| `waiver_pickup` | the waiver | `InteractWith("release form on table")` |
| `pill_choice` | the yes answer after the pill bottle | `InteractWith("pill choice yes")` with DoN, else `"pill choice no"` |
| `bathroom_door` | the bathroom door | with DoN, before DoN mode is on and while the pill bottle is clickable: `InteractWith("pill bottle")`; else `InteractWith("bathroom door")` |
| `backroom_door` | the backroom door | `InteractWith("backroom door")` |
| `ending_latch_left`, `ending_latch_right`, `ending_lid` | the left latch, the right latch, the lid of the briefcase machine | `InteractWith("latch left")`, `"latch right"`, `"briefcase lid"` |
| `ending_continue` | `waitingForInput` of the ending manager | sets it to false and calls `ExitGame()`, like the game's own "press any key" |
| `busy` | none of the above | no action, `_watch_stall()` |

The diagram shows the order in which a game passes through the phases, with the action or the event on each arrow, as the README describes a run and the recordings in `testdata/playtests` show it. While none of the inputs is allowed, the reader returns `busy`; the diagram leaves it out. A death ends the `main.tscn` instance: the game reloads it, or shows heaven after a true death, and the new instance starts at the top, where the revival takes the two doors again.

```mermaid
stateDiagram-v2
    state next_round <<choice>>
    [*] --> bathroom_door : main.tscn loaded
    bathroom_door --> pill_choice : pill bottle with DoN
    pill_choice --> bathroom_door : pill choice yes
    bathroom_door --> backroom_door : bathroom door
    backroom_door --> waiver_pickup : new game
    backroom_door --> next_round : after a death
    waiver_pickup --> waiver_sign : pick up waiver
    waiver_sign --> next_round : sign
    next_round --> item_grab_briefcase : items handed out
    next_round --> player_turn : no items
    item_grab_briefcase --> item_grab_slot : grab item
    item_grab_slot --> item_grab_briefcase : more items
    item_grab_slot --> player_turn : last item placed
    player_turn --> player_turn : use item
    player_turn --> steal : use adrenaline
    steal --> player_turn : take the planned item
    player_turn --> shoot_choice : grab shotgun
    shoot_choice --> player_turn : next own turn
    shoot_choice --> next_round : round or batch over
    shoot_choice --> double_or_nothing : DoN cycle won
    double_or_nothing --> next_round : double yes
    double_or_nothing --> ending_latch_left : double no
    shoot_choice --> ending_latch_left : game won
    ending_latch_left --> ending_latch_right : latch left
    ending_latch_right --> ending_lid : latch right
    ending_lid --> ending_continue : briefcase lid
    ending_continue --> [*] : press any key
```

### One action per phase

After the phase name changes, the driver waits `SETTLE_MS` (400 ms; in `shoot_choice` `SHOOT_CHOICE_SETTLE_MS`, 800 ms, so the grab-shotgun animation can finish) and calls `_act()`. When `_act()` returns true, the phase is marked as acted and the driver waits until `phase()` returns another name. `busy` counts as a name, so a second action in the same phase, like a second item in one turn, needs another name in between. If the phase is unchanged `STUCK_RETRY_MS` (12000 ms) after the action, the driver acts again. When `_act()` does nothing (no free slot, an empty decision, an item node that is gone), the mark stays unset and the next poll tries again.

The watchdog only logs: when `main.tscn` stays `busy` for longer than `STALL_MS` (120000 ms, divided by the speed while the speed is on), `_watch_stall()` writes one warning with the state summary to `modloader.log` and a `stall` line to the action log. Any other phase or a new scene resets it.

`_apply_speed()` runs every frame, before the poll check. While the speed is on, it sets the time scale manager's `moving` to false and `Engine.time_scale` to the chosen speed, since `RoundManager._ready` resets the scale to 1 on every `main.tscn` load and the time scale manager writes it while its lerp runs, which never stops; the kill-shot slow motion is skipped then. Switched off, it sets the scale back to 1 once. F10 switches the speed on and off. F9 switches `_active`: while paused, the driver still follows the scenes and keeps the speed but does not act; the key also clears the mark, so after resuming the driver acts in the current phase.

## One decision, end to end

The sequence is one AutoPlay decision in `player_turn`. A steal uses the adrenaline first and remembers the planned dealer item; in the `steal` phase that follows, `_steal()` takes it.

```mermaid
sequenceDiagram
    participant Driver as bot_driver.gd
    participant Reader as state_reader.gd
    participant Game as main.tscn
    participant Policy as autoplay_policy.gd
    participant Planner as planner.gd
    participant Log as autoplay_actions log
    Driver->>Reader: phase()
    Reader->>Game: which input is allowed, checks in order
    Reader-->>Driver: player_turn
    Note over Driver: SETTLE_MS later, once in this phase
    Driver->>Reader: snapshot() and player_item_nodes()
    Reader->>Game: read round manager, shells, dealer, items
    Reader-->>Driver: state Dictionary and item nodes
    Driver->>Policy: decide(state, item_nodes)
    Policy->>Policy: GM.from_snapshot(state)
    Policy->>Planner: next_round_items, then best_action(model)
    Planner-->>Policy: action, value, alternatives, nodes, approximate
    Policy-->>Driver: kind, target or item, reason, details
    alt item or steal
        Driver->>Game: item_use.PickupItemFromTable(node, name)
        Driver->>Log: one line with state and details
    else shoot
        Driver->>Game: interaction.InteractWith(shotgun)
        Driver->>Log: one line with state and details
        Note over Driver,Game: phase() returns shoot_choice, SHOOT_CHOICE_SETTLE_MS later
        Driver->>Policy: shoot_target(snapshot)
        Policy-->>Driver: the target planned in decide()
        Driver->>Game: InteractWith(text dealer or text you)
        Driver->>Log: shoot_choice line
    end
```

The policy contract is in the header of `bot_driver.gd`. `decide(state, item_nodes)` returns `{}` (nothing to do) or a Dictionary with `kind` `"item"` (with the entry from `player_item_nodes()`: `name`, `node`, `usable`), `"shoot"` (with `target` `"dealer"` or `"self"`) or `"steal"` (with the dealer item's `name` and the adrenaline entry), each with a `reason` and optional `details`. `shoot_target(state)` returns `"dealer"`, `"self"` or `""` once the shotgun is in hand: AutoPlay returns the target planned in `decide()`; without one (the shotgun was grabbed by hand) it runs `best_action()` and returns the first shot in `alternatives`. That list starts with the best move and then follows the order of `GM.player_actions()` (`self` before `dealer`), so this fallback returns the planner's shot when the best move is a shot, and `self` when the best move is an item. InputTest shoots the dealer when the chamber is live, else itself.

AutoPlay turns the snapshot into a model state with `from_snapshot()` ([game model](game-model.md)), passes `next_round_items` to the planner and calls `best_action()` ([planner](planner.md)). Its reason reads `EV <value> (<up to four alternatives>)`, with a note in front when the move is a magnifier or burner phone and the next handout would not fit.

`_log_action()` writes every action as one JSON line to the action log, and as text (`[phase] action - reason`, plus the state summary for decisions) to `modloader.log`. The replay tests read these lines back and pair a `grab shotgun` line with the next `shoot_choice` line; the explainer reads them too ([tools](tools.md), [README: Explainer](../README.md#explainer)).

| Key | Content |
|---|---|
| `t_ms` | `Time.get_ticks_msec()` when the line is written |
| `phase` | the phase of the action, or a tag of the driver: `scene`, `menu`, `heaven`, `toggle` (F9), `speed` (F10), `stall`, `test` |
| `action` | what the driver did, as text: `use beer`, `use adrenaline, then steal handsaw`, `grab shotgun, plan: shoot dealer`, `shoot dealer`, `place item in slot N`, ... |
| `reason` | the policy's reason or the driver's own; may be empty |
| `state` | player decisions only: the `snapshot()` the decision was made from (by the policy, or by `_test_decision()` in a test batch) |
| `details` | only when the policy returns them, so only AutoPlay: `value`, `nodes`, `approximate`, `ms` and `alternatives` (each with `action` text and `value`) |

## Command-line options and keys

The driver reads its options in `_ready()` from `OS.get_cmdline_user_args()`, the arguments after `--` on the command line, for example `"Buckshot Roulette.exe" -- --autoplay-start --autoplay-speed=3`. The StateLogger reads none.

| Option or key | Parsed as | Effect |
|---|---|---|
| `--autoplay-start` | exact match, `AUTO_START_ARG` | press Start in the menu once per launch |
| `--autoplay-speed=N` | prefix `SPEED_ARG`, `float`, clamped to 1 to 8 | the fast speed; above 1 it is on from the start |
| `--autoplay-don` | exact match, `DON_ARG` | Double or Nothing (DoN): pill bottle, yes, one cycle, then take the money |
| `--autoplay-don-cycles=N` | prefix `DON_CYCLES_ARG`, `int`, at least 1 | implies `--autoplay-don`; double until N cycles are done |
| `--autoplay-don-target=N` | prefix `DON_TARGET_ARG`, `int`, at least 0 (0 = no target) | implies `--autoplay-don`; double while the score is below N, wins over the cycles |
| `--autoplay-test=die-once,die-final` | prefix `TEST_ARG`, comma list, names from `TEST_BATCH` | shoot itself until dead in batch index 0 (`die-once`) or 2 (`die-final`); other names are ignored |
| F9 | key press, no echo | pause or resume the bot (`toggle` line) |
| F10 | key press, no echo | switch between 1x and the fast speed, `DEFAULT_FAST_SPEED` if none was given (`speed` line) |
| F8 | StateLogger only | write the full current state to the ModLoader log |

In the test's batch, `_test_decision()` replaces the policy with a shot at itself and `shoot_choice` aims at `self`; the step is done when `main.tscn` is left or reloaded. At the `double_or_nothing` question the driver counts the won cycle, reads the score from the round manager's `endscore` and asks `should_double()` in `don_rule.gd`; without DoN it takes the money. Taking the money uploads the score to the Steam leaderboard when Steam is running, see [README: Close Steam before playing](../README.md#close-steam-before-playing).

## Build and install

[tools/build_mod.ps1](../tools/build_mod.ps1) packs every folder in `mods/` that has a `manifest.json` into `build/<Namespace>-<Name>.zip`: the mod's files go to `mods-unpacked/<id>/`, the files of `shared/` to `mods-unpacked/<id>/shared/`. It checks that the folder name is `namespace-name` from the manifest and writes the zip entries itself with forward slashes, because `Compress-Archive` in PowerShell 5.1 writes backslashes, which Godot's resource-pack loader does not understand.

`-Mod A,B` builds only these mods, otherwise every mod is built. `-Install` copies the zips into the `mods` folder under `-GameDir` and stops with an error when more than one bot (AutoPlay, InputTest) is selected, so with both bot folders in `mods/` it needs `-Mod`. `-Clean`, together with `-Install`, deletes every other `BuckshotAutoPlay-*.zip` from that folder, so switching bots never leaves two installed. The commands are in [README: Build and install](../README.md#build-and-install).
