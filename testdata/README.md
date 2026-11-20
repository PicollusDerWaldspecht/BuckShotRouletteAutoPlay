# Test data

Recorded game states for checking the dealer model and the AutoPlay logic against real games.

## Format

`playtests/*.jsonl` are copies of the StateLogger output (`user://autoplay/state_log.jsonl`): one JSON object per line, written whenever the game state changes.

- `"event": "scene"`: scene change (`menu`, `main`, ...). From StateLogger v0.1.1 on, `"reloaded": true` marks a reload of the same scene (after a death).
- `"event": "state"`: full snapshot with `batch` (0-based), `round`, `endless`, `hp` (`player`, `dealer`, `max`), `round_cfg`, `shells` (index 0 = chamber), `damage`, `sawed`, `cuffs`, `wire_cut`, `dealer_known_shells`, `items` (`player` with `slot` and `usable`, `dealer` in table order = the order the dealer checks them), `phase` and `t_ms` (milliseconds since game start).

## Recordings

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
