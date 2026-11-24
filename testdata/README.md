# Test data

Recorded game states for checking the dealer model and the AutoPlay logic against real games.

## Format

`playtests/*.jsonl` are copies of the StateLogger output (`user://autoplay/state_log.jsonl`): one JSON object per line, written whenever the game state changes.

- `"event": "scene"`: scene change (`menu`, `main`, ...). From StateLogger v0.1.1 on, `"reloaded": true` marks a reload of the same scene (after a death).
- `"event": "state"`: full snapshot with `batch` (0-based), `round`, `endless`, `hp` (`player`, `dealer`, `max`), `round_cfg`, `shells` (index 0 = chamber), `damage`, `sawed`, `cuffs`, `wire_cut`, `dealer_known_shells`, `items` (`player` with `slot` and `usable`, `dealer` in table order = the order the dealer checks them), `phase` and `t_ms` (milliseconds since game start).

`playtests/*inputtest*actions*.jsonl` are InputTest action logs (`user://autoplay/inputtest_actions_<date>T<time>.jsonl`): one line per bot action with `phase`, `action`, `reason` and, for player decisions, the full `state` snapshot. `tests/run_tests.gd` replays these.

## Recordings

### `2026-11-24_autoplay-v0.6.7_normal_x4_actions.jsonl` / `_states.jsonl`

AutoPlay v0.6.7 (batch 2: item values by type in the round end curve, rest of the batch by the dealer's HP), normal game at 4x, Steam closed: all 3 batches won without dying and without taking damage, ending, menu, 2.2 minutes. 18 planner decisions, median 1 ms, slowest 253 ms (final showdown, 8 shells, 6 / 8 items, 2930 nodes), no budget cut; 6 item uses (4 saws, 2 handcuffs). Batch 2 took two rounds: the saw before the live of round 0 (dealer 4 -> 2 HP) and again before the first live of round 1 (2 -> 0). The final showdown: in round 0 the saw and the handcuffs before the single live (dealer 6 -> 4 HP), then the bot fired the last shell, a blank, at itself while the dealer was cuffed; in round 1 the saw and the handcuffs before the first of four lives (his wire cut), then the next live while he was still cuffed. All 18 decisions are v0.6.7's choice offline (with the logged values), and v0.6.6 would have played every one of them the same (v0.6.7 changes about 2 % of batch 2's decisions; this game had 5 there). All 17 replayable decisions replay against the model.

### `2026-11-24_autoplay-v0.6.6_normal_x4_actions.jsonl` / `_states.jsonl`

AutoPlay v0.6.6 (final showdown: the dealer's HP in sawed lives, rest of the batch by his HP), normal game at 4x, Steam closed: all 3 batches won without dying and without taking damage, ending, menu, 2.4 minutes. 18 planner decisions, median 1 ms, slowest 15 ms, no budget cut; 4 item uses (3 saws, 1 handcuffs). The final showdown took two rounds: the saw before the single live of round 0 (dealer 6 -> 4 HP), the saw again before the first live of round 1 (his wire cut), then he shot himself with a live on his own turn. All 18 decisions are v0.6.6's choice offline, and v0.6.5 would have played every one of them the same (v0.6.6 changes about 2 % of the final showdown's decisions). All 17 replayable decisions replay against the model.

### `2026-11-22_autoplay-v0.6.5_don-target60000_x4_actions.jsonl` / `_states.jsonl`

AutoPlay v0.6.5 (beers in the round end curve) at 4x with `--autoplay-don-target=60000`, Steam closed: cycle 1 won at 41779 (double), cycle 2 won at 83558 (money taken), ending, menu, 4.4 minutes. 34 planner decisions, median 8 ms, slowest 0.74 s; one decision hit a root move's share of the node budget (adrenaline on both sides, 7 / 6 items, 5 shells; the chosen shot won the batch, value 999.8). 15 item uses, no magnifier / phone. All 33 replayable decisions replay against the model.

### `2026-11-22_autoplay-v0.6.4_don-target60000_x4_actions.jsonl` / `_states.jsonl`

AutoPlay v0.6.4 (round ends on the batch scale) at 4x with `--autoplay-don-target=60000`, Steam closed: cycle 1 won at 44367 (double), cycle 2 won at 88734 (money taken), ending, menu, 4.2 minutes. 31 planner decisions, median 15 ms, slowest 4.2 s; 4 decisions hit the node budget (adrenaline on both sides, 7-8 items per side, 6-8 shells), no fallback search needed. 12 item uses, no magnifier / phone. All 30 replayable decisions replay against the model.

### `2026-11-21_autoplay-v0.6.3_normal_x4_actions.jsonl` / `_states.jsonl`

AutoPlay v0.6.3, normal game at 4x, Steam closed: all 3 batches won without dying, ending, menu, 2.8 minutes. 22 planner decisions, median 2 ms, slowest 0.34 s, no budget cut. The final round (batch 3 round 2) started with 8 items (3 magnifiers) and a handout of 4: the old rule would have used all 3 magnifiers first (about 20 game s); v0.6.3 kept them and won the game in that round. Its first decision shot the blank at the dealer (522.7 vs 56.5 for shooting itself): the dealer then spends his magnifiers, handcuffs and saw on the blanks (model and game agree). The only grab without a placement is the spook event (batch 2, round 2). All 21 replayable decisions replay against the model.

### `2026-11-21_autoplay-v0.6.3_don-target60000_x4_actions.jsonl` / `_states.jsonl`

AutoPlay v0.6.3 (magnifier / phone discards inside the search) at 4x with `--autoplay-don-target=60000`, Steam closed: cycle 1 won at 43447 (double), cycle 2 won at 86894 (money taken), ending, menu, 3.6 minutes. 33 planner decisions, median 6 ms, slowest 1.3 s, one budget cut, no fallback search needed. Three rounds started with too few free slots for the next handout; all three won their batch, the bot used no magnifier / phone and no item was lost (in these rounds there was no magnifier / phone to discard, so the old rule would not have discarded either). All 32 decisions replay against the model.

### `2026-11-21_autoplay-v0.6.2_don-target60000_x4_actions.jsonl` / `_states.jsonl`

AutoPlay v0.6.2 (fair search budget) at 4x with `--autoplay-don-target=60000`, Steam closed: cycle 1 won at 47102 (double), cycle 2 won at 94204 (money taken), ending, menu, 3.7 minutes. 31 planner decisions, median 4 ms, slowest 1.0 s; one decision used the budget split (8 shells, adrenaline on both sides). The only live shot with an unused saw was the lethal one at dealer 1 HP. All 35 decisions replay against the model.

### `2026-11-21_autoplay-v0.6.1_don-target1M_x4_actions.jsonl` / `_states.jsonl`

Long run: AutoPlay v0.6.1 at 4x with `--autoplay-don-target=1000000`, Steam closed. Six DoN cycles won in a row (39348, 78696, 157392, 314784, 629568), money taken at 1259136, ending, menu, 11.9 minutes. 112 planner decisions, median 6 ms; 3 decisions hit the node budget (20000 nodes, about 3.2 s, `approximate`), all with dealer adrenaline and 8 items per side. All 119 decisions replay against the model.

### `2026-11-21_autoplay-v0.6.1_don-target60000_x4_actions.jsonl` / `_states.jsonl`

AutoPlay v0.6.1 at 4x with `--autoplay-don-target=60000`, Steam closed: cycle 1 won at 47145 (below the target -> double), cycle 2 won at 94290 (target reached -> money taken), ending, menu, 3.7 minutes. All 31 decisions replay against the model.

### `2026-11-21_autoplay-v0.6_don-2cycles_x4_actions.jsonl` / `_states.jsonl`

AutoPlay v0.6.0 (time cost) at 4x with `--autoplay-don-cycles=2`: DoN cycle 1 won (score 47282, after 103 s real time = about 7 minutes of game time), doubled, cycle 2 won, money taken at 94564, ending, menu, 4.1 minutes. No live shot at the dealer while a saw was available and unused. Slowest decision 1.1 s. All 39 decisions replay against the model.

### `2026-11-21_autoplay-v0.5.1_don-2cycles_x4_actions.jsonl` / `_states.jsonl`

AutoPlay v0.5.1 at 4x with `--autoplay-don-cycles=2`: DoN cycle 1 won (score 39788), doubled, cycle 2 won, money taken at 79576, ending, menu, 4.6 minutes. 14 decisions with adrenaline on the dealer's side (magnifier / phone part of the search, no free discard there); the two free magnifier discards happened without dealer adrenaline. Slowest decision 2.0 s (7 shells, 5 items per side, two adrenaline on the player's side). All 45 decisions replay against the model.

### `2026-11-21_autoplay-v0.5_don-2cycles_x3_actions.jsonl` / `_states.jsonl`

AutoPlay v0.5.0 at 3x with `--autoplay-don-cycles=2`: DoN cycle 1 won (score 44252), doubled, cycle 2 won, money taken at 88504, ending, menu. 36 decisions replay against the model.

### `2026-11-21_autoplay-v0.4_don_x3_actions.jsonl` / `_states.jsonl`

First Double or Nothing recording: AutoPlay v0.4.0 at 3x with `--autoplay-don` (pill bottle, yes, one DoN cycle, takes the money, ending, menu), 3 minutes. Covers the DoN items in the real game: the bot steals with adrenaline and uses the inverter; the dealer uses inverter, expired medicine, adrenaline (steals the bot's medicine) and the burner phone. All 22 decisions replay against the model.

### `2026-11-21_autoplay-v0.2.2_x3_deaths_actions.jsonl` / `_states.jsonl`

Edge-case run of AutoPlay v0.2.2 at 3x with `--autoplay-test=die-once,die-final`: forced death in batch 1 (main.tscn reload, revival, doors), normal play, forced true death in batch 3 (heaven: door, Retry), batch 3 again won, ending, back to the menu. 5.7 minutes, no errors, no watchdog warnings. The replay tests check that both deaths are predicted (`player_dead`).

### `2026-11-21_autoplay-v0.2_x3_full-win_actions.jsonl` / `_states.jsonl`

AutoPlay v0.2.0 at 3x speed (`--autoplay-speed=3`) from the menu: all 3 batches won without dying in 3.5 minutes. New slot handling: magnifier discarded at the first own turn of a round (8 shells left) so the next handout fits; no item lost to full slots (the only empty grab is the spook event).

### `2026-11-21_autoplay_full-win_actions.jsonl` / `_states.jsonl`

Normal game played by AutoPlay v0.1.0 (Expectimax) from the menu, all 3 batches won without dying, then the ending and back to the menu. 27 player decisions; each search decision has `details` with the expected value, the alternatives, node count and time (max 14 ms). Includes moves the simple rules never make: a blank fired at the dealer when only blanks are left (he wastes his handcuffs), beer to eject a live, magnifier used as a free discard to make room for the next handout.

### `2026-11-21_inputtest_full-win_actions.jsonl` / `_states.jsonl`

Normal game played by InputTest v0.3.1 from the menu (`-- --autoplay-start`), all 3 batches won, then the ending and back to the menu. Actions log (27 player decisions, replayed by the tests) plus the StateLogger v0.2.2 states of the same run.

### `2026-11-21_normal_full-win.jsonl`

Normal game (not Double or Nothing), played manually with StateLogger v0.1.0, all 3 batches won. 300 lines.

| t (s) | What happens |
|---|---|
| 18.8 | `main` scene starts |
| 160.0 / 280.5 | player dies in batch 1 (main.tscn reload is not marked as a scene event in v0.1.0, only visible as HP reset) |
| 365.8 | batch 1 won |
| 436–440 | spook event: briefcase opens twice without an item (batch index 1, round index 1, 2nd grab) |
| 461–491 | dealer turn: handcuffs → beer → cigarettes in table order, second handcuffs not used (player already cuffed); single last live shot at the player |
| 640.4 | batch 2 won |
| 726–740 | player saw: damage 2 for one shot (dealer 6 → 4), then back to 1 |
| 828–847 | dealer bug: beer (live wasted) → magnifier (blank) → beer on the known blank → knowledge not reset → dealer shoots himself with a live |
| 850.4 | wire cut: dealer at 2 HP is set to 1 |
| 885.3 | batch 3 won, game finished |

Not covered: Double or Nothing and its items (medicine, inverter, burner phone, adrenaline), dealer saw, dealer magnifier on a live shell.
