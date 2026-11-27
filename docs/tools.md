# Tools: tests, recordings, simulator and explainer

This doc covers the developer tools in [tools/](../tools/) and [tests/](../tests/): the headless tests, the recorded games in [testdata/playtests/](../testdata/playtests/), the offline simulator and the explainer page. Read it when a test fails, when you add a recording, or before you change the model or the planner. The commands are in [README: Tests and simulation](../README.md#tests-and-simulation) and [README: Explainer](../README.md#explainer), the arguments of every simulator mode in [Mode details](#mode-details); the code under test is described in [architecture](architecture.md), [planner](planner.md) and [game model](game-model.md).

## Overview

| Script | Runs | For |
|---|---|---|
| [tools/run_tests.ps1](../tools/run_tests.ps1) | [tests/run_tests.gd](../tests/run_tests.gd) | the headless tests, exit code 0 = all passed |
| [tools/simulate.ps1](../tools/simulate.ps1) | [tests/simulate.gd](../tests/simulate.gd) | whole batches against the dealer model, offline |
| [tools/explain.ps1](../tools/explain.ps1) | [tools/explain/explain.gd](../tools/explain/explain.gd) | one explainer page per bot log, or a live page |
| [tools/build_mod.ps1](../tools/build_mod.ps1) | | the mod zips, see [README: Build and install](../README.md#build-and-install) |

The first three work alike. They start `Buckshot Roulette.exe` from `-GameDir` (default: the game's Steam folder) with `--headless --script <script>`; the simulator and the explainer pass their mode and its arguments after `--`. Each of the three `.gd` entry scripts extends `SceneTree`, finds the repository root from its own path (`get_script().resource_path`) and loads the scripts of [shared/](../shared/) from there (explain.gd through explainer.gd), so the tools run the code of the working tree, not the installed mod zips. The game prints its own start-up lines (ModLoader, Steam); each PowerShell script passes on only the lines of its tool and `SCRIPT ERROR` / `Parse Error` lines (run_tests.ps1 and simulate.ps1 also every line that contains the repository path), and exits with the exe's exit code.

## Tests

[tests/run_tests.gd](../tests/run_tests.gd) does its work in `_init()`: it prints a header per section, runs the sections in a fixed order and quits with 0 when no check failed, else with 1. Every check goes through `_check(name, ok, detail)`, which counts it and prints `FAIL <name> <detail>` on a failure; the last line is `== <passed> passed, <failed> failed`. Dotted lines show which sections read the recordings and which scripts the compile check loads.

```mermaid
flowchart TD
  PS["tools/run_tests.ps1"] -->|starts| RT["game exe, headless<br/>tests/run_tests.gd _init()"]
  RT --> COMP["compile check"]
  COMP --> UNIT["unit tests"]
  UNIT --> REPLAY["replay tests"]
  REPLAY --> PLAN["planner tests"]
  PLAN --> EDGE["edge cases"]
  EDGE --> PROG["prognosis"]
  PROG --> TRACE["trace"]
  TRACE --> Q{"any check failed"}
  Q -->|no| PASSED["quit 0"]
  Q -->|yes| FAILED["quit 1"]
  PASSED --> EXIT["run_tests.ps1 exits with the same code"]
  FAILED --> EXIT
  SRC["scripts in shared, mods and tools/explain"] -.-> COMP
  REC["recordings in testdata/playtests"] -.-> REPLAY
  REC -.-> PLAN
  REC -.-> TRACE
```

| Header | Function | What it checks |
|---|---|---|
| `== compile check` | `_compile_check()` | every `.gd` in [shared/](../shared/), in each mod folder of [mods/](../mods/) and in [tools/explain/](../tools/explain/) loads and can be instantiated; `COMPILE_SKIP` leaves out `mod_main.gd` and `bot_driver.gd`, which need the mod zip or the ModLoader API and are checked in game |
| `== unit tests` | `_unit_tests()` | [shared/don_rule.gd](../shared/don_rule.gd), two dealer turns from the recorded manual game (the beer bug; handcuffs, beer and cigarettes) and basic rules: blank on yourself, handcuffs, saw, wire, medicine, the dealer's last shell |
| `== replay tests` | `_replay_tests()` | every recorded player decision against the model, see [Replay of one decision](#replay-of-one-decision) |
| `== planner tests` | `_planner_tests()`, `_planner_tie_tests()` | scenarios with a known right answer, the round end curve and the rest times, deaths found by the simulator, heavy tables with their fallback searches, budget cases from a recording, the turn-start rule against a reference planner that offers magnifier and phone wherever they can matter, worst-case speed, the fastest of equally good lines |
| `== edge cases` | `_edge_case_tests()` | handcuffs on the player and at a round end, beer on the last shell, the dealer's coin flip at 1 HP, the player's wire, the dealer's saw, inverter, adrenaline on both sides |
| `== prognosis` | `_prognosis_tests()` | the dealer's next handout in `item_score()` |
| `== trace` | `_trace_tests()` | the explainer and the planner functions it relies on, in six parts (below) |

The trace parts run in this order; the recorder runs of the second part are reused by the third and the fourth:

- `_trace_curve_tests()`: the terms of `round_end_terms()` add up to the logit of `batch_win_chance()` in every stage.
- `_trace_recorder_tests()`: on logged decisions, heavy tables and random states the planner returns the same action, value, alternatives, node count, budget cut and fallback with and without the recorder, and the recorder holds the whole search.
- `_trace_event_tests()`: [events.gd](../tools/explain/events.gd) replays the outcome logs the recorder holds (`o_log` + `r_log` of every outcome) into the states the search reached, and `dealer_paths()` adds up to `DM.resolve()`.
- `_trace_export_tests()`: the exported move values are the planner's, every node's value equals D + (WIN - D) * (1 - q) - w * t, outcome probabilities sum to 1, exports stay within `NODE_CAP`, plus example decisions and badges.
- `_trace_explainer_tests()`: the explainer on recordings, what it marks as happened next, logs without planner details.
- `_trace_live_tests()`: the live mode on a fake log folder in `build/test_live`, which it deletes afterwards.

[run_tests.ps1](../tools/run_tests.ps1) keeps the lines that start with `==` or with two spaces and a non-space character, plus lines with the repository path. The further lines of a multi-line failure detail are indented deeper and do not pass; to read them, run the exe with the same arguments as the script.

## Recordings

[testdata/playtests/](../testdata/playtests/) holds recorded games; [testdata/README.md](../testdata/README.md) describes the state format and every recording. A recorded bot run comes as two files with the same stem:

- `<stem>_actions.jsonl`: the bot's log, written by `_log_action()` in [shared/bot_driver.gd](../shared/bot_driver.gd). One JSON line per action with `t_ms`, `phase`, `action` and `reason`; player decisions (`phase` `player_turn`) also carry the full `state` snapshot, and AutoPlay adds `details` from [autoplay_policy.gd](../mods/BuckshotAutoPlay-AutoPlay/autoplay_policy.gd): the value and the alternatives (rounded to 0.1), `nodes`, `approximate` and `ms`.
- `<stem>_states.jsonl`: the StateLogger log of the same game: one JSON line per state change (`event` `state`, a full snapshot) or scene change (`event` `scene`), see [testdata/README.md](../testdata/README.md#format). No test or tool reads these files; the unit tests hold scenarios taken from the manual game [2026-11-21_normal_full-win.jsonl](../testdata/playtests/2026-11-21_normal_full-win.jsonl), a state log without an actions log.

Most stems read `<date>_autoplay-v<version>_<run>_x<speed>`, for example `2026-11-24_autoplay-v0.6.7_normal_x4` or `2026-11-22_autoplay-v0.6.5_don-target60000_x4`; the oldest recordings are named differently. The code relies on these parts of a name:

| Code | Picks up | Uses |
|---|---|---|
| `_replay_tests()` | names with `actions`, ending in `.jsonl` | every player decision |
| `_trace_cases()` | names with `autoplay` and `actions` | logged decisions as trace test states |
| [explain.ps1](../tools/explain.ps1) `-All` | `*autoplay*actions*.jsonl` | one page per log |
| `version_from_name()` in [explainer.gd](../tools/explain/explainer.gd) | `autoplay-v<version>` | the version that played, shown on the page |
| [explain.gd](../tools/explain/explain.gd) | the stem without `_actions` | the page name `<stem>.html` |

### Replay of one decision

`_replay_file()` keeps every `player_turn` line with a `state` and reads the action from its text: `use <item>` is an item, `use adrenaline, then steal <item>` a steal, and `grab shotgun, plan: ...` a shot whose target the next `shoot_choice` line gives (`shoot dealer` or `shoot self`). Lines without such an action are skipped. Each decision but the last is then played in the model and compared with the next one:

```mermaid
flowchart TD
  LOG["actions log"] -->|this decision| D["state snapshot and logged action"]
  LOG -->|next decision| N["next state snapshot"]
  D -->|state| S0["GM.from_snapshot()"]
  S0 --> AP["GM.apply_player_action()"]
  D -->|action| AP
  AP -->|each outcome| DR["DM.resolve()<br/>dealer turns until the player's turn<br/>or the round or batch is over"]
  DR --> OUTS["outcomes with multiplied probabilities<br/>that must sum to 1"]
  OUTS --> Q{"next decision in the same batch and round"}
  N --> Q
  Q -->|yes| C1["pass if an outcome has no result, the player's turn<br/>and the same GM.comparable() as the next state"]
  Q -->|no| Q2{"next decision in another batch"}
  Q2 -->|yes| C2["pass if an outcome is dealer_dead"]
  Q2 -->|no| Q3{"next decision in round 0 with the player at full HP"}
  Q3 -->|yes| C3["pass if an outcome is round_over or player_dead"]
  Q3 -->|no| C4["pass if an outcome is round_over"]
```

`GM.comparable()` holds the shells, both HPs, the player's items (sorted), the dealer's items (in table order), both cuffs, the saw and both wires. When the next decision is in another round, a new round with new shells lies in between, so the test only asks for the kind of end that the next decision implies; round 0 at full HP can also follow a death, because the batch starts over (comment in `_replay_file()`). After each file it prints `<file>: <n> decisions replayed, <m> failed`, where `<m>` counts failed checks (two per decision: the probabilities and the state). The replay tests call only [shared/game_model.gd](../shared/game_model.gd) and [shared/dealer_model.gd](../shared/dealer_model.gd), never the planner: they check the model that the planner searches ([game model](game-model.md)). For a next decision in the same round, the explainer marks what happened with the same comparison (`_realized()` in explainer.gd).

## Simulator

[tests/simulate.gd](../tests/simulate.gd) plays whole batches against the dealer model, without the game. `_play_rounds()` starts each round with a handout for both sides (`_hand_out()`: uniform over the item types below their maximum, 8 slots), shuffles the shells and plays the round with `_play_round()`, until one side is dead (at most `MAX_ROUNDS` rounds). In a round the player's moves come from the policy and the dealer's turns from `DM.resolve()`; `_sample_o()` draws one outcome of each step. The normal game's rounds come from `BATCHES` (lives, blanks and items per round), Double or Nothing batches from `_don_batch()`. The policies are `simple` (`_simple()`, the rules of [simple_policy.gd](../mods/BuckshotAutoPlay-InputTest/simple_policy.gd) on model states) and `planner` (`best_action()` with the batch's `next_round_items`). Game time adds up from `Planner.action_seconds()` and `Planner.dealer_seconds()`. Every attempt gets a fixed seed derived from the seed argument, so all policies and weight sets see the same seeds.

| Mode | simulate.ps1 | For |
|---|---|---|
| `compare` | default | simple rules against the planner on the three batches of the normal game: win rate, damage, 1-HP round ends, lost items and game time per batch, and SCORE |
| `check` | `-Overrides` | planner defaults against the planner with overrides such as `{"weights.next_handout":1.0}`, on batches 2 and 3 |
| `tune` | `-Sweeps` | coordinate search over `TUNABLE` (weights and item values) on batches 2 and 3; prints the best overrides |
| `don` | `-Overrides` | whole Double or Nothing cycles of three random batches, simple rules against the planner: cycles won, deaths, the chance to survive N cycles |
| `deaths` | `-Overrides` | every death of the planner in DoN cycles (the normal game with `normal` after the overrides, exe only) with its fatal round, the survival chance of the chosen and of the best move per decision, small changes of the round's start state, and a `DEATHJSON` line |
| `lookahead` | no | every root move at one decision of a recorded death (its `DEATHJSON` line), then the planner to the end of the batch, with the same random numbers per move |
| `calib` | no | the rest of the batch played on from every round end that is not a certain win; `CALIB` lines, then the fits for `ROUND_END_FIT` and, for the normal game, the rest times `REST_B2` and `REST_FS` |
| `cvar` | no | normal game, batches 2 and 3: paired variants of each such round end (less HP, an item less, with `more` an item more, the dealer 1 HP lower or higher) on the same random numbers; `CALIB` lines |
| `calibfit` | no | the fits of `calib` over the `CALIB` lines of all `*.txt` files in a directory |

The arguments of each mode are listed at the top of tests/simulate.gd and explained in [Mode details](#mode-details) below. Modes that [simulate.ps1](../tools/simulate.ps1) does not offer run with the exe directly, the way the script calls it: `"Buckshot Roulette.exe" --headless --script <repo>/tests/simulate.gd -- <mode> <args>`. Besides errors and lines that contain the repository path, simulate.ps1 passes on only lines that start with `==`, two spaces or `--`, so the `CALIB` and `DEATHJSON` lines that `calibfit` and `lookahead` read back from files come from a direct run.

### Mode details

The arguments follow the mode after `--`; simulate.ps1 passes `-Attempts`, `-Seed` and either `-Sweeps` (`tune`) or `-Overrides` (`check`, `don`, `deaths`). A json argument holds overrides of the planner's `weights` or `item_values`, such as `{"weights.next_handout":1.0}`.

- **`compare <attempts> <seed>`** (the default of simulate.ps1): whole batches of the normal game against the dealer model, simple rules against the planner, the same random seeds for both. It reports per batch the win rate, the damage taken, the rounds ending on 1 HP, the items lost to full slots and the game time, the chance to win all three batches without dying (the product of the batch win rates), and a combined SCORE, averaged per attempt and summed over the batches (lower is better): `SCORE = 50 * deaths + damage + 5 * one_hp_rounds + 2 * items_lost`, that is 50 per death, the damage, 5 per 1-HP round end and 2 per lost item. Deaths are rare; the other terms are risk proxies.
- **`check <attempts> <seed> <json>`**: the planner's defaults against the planner with the overrides, on batches 2 and 3 and the same seeds, each as a line like those of `compare`.
- **`tune <attempts> <seed> [rounds]`** (`-Sweeps` is `rounds`): coordinate search over the planner's item weights and item values (`TUNABLE`) on batches 2 and 3. Each value is tried at x0.5 and x1.5 and kept if SCORE improves, all candidates on the same seeds; each round goes over all values once, and the best overrides are printed at the end. Check the result on fresh seeds with `compare` before adopting it.
- **`don <attempts> <seed> [json]`**: whole Double or Nothing cycles of 3 random batches (like `RoundManager.GenerateRandomBatches`), simple rules against the planner (the overrides apply to the planner). It reports the cycles won with the number of deaths, the batch win rate, damage, item uses, lost items, the game time per won cycle, the chance to survive N cycles (1, 2, 3, 5 and 10) and SCORE.
- **`deaths <attempts> <seed> [json] [normal]`** (`normal` only with the exe directly): plays Double or Nothing cycles with the planner (with `normal`: the three batches of the normal game, on the same seeds as `compare`) and prints every death with its fatal round. For each player decision it shows the survival chance of the chosen move next to the best possible one (planner with `objective = "survival"`), so a death is either bad luck (every move was the safest) or a riskier-than-needed decision to fix. It also prints the survival chance of small changes of the fatal round's start state (1 HP more, the dealer 1 HP less, an item of the round before kept) and one `DEATHJSON {...}` line per death with every round of the fatal batch; the summary line counts both kinds of death.
- **`lookahead <file> <death> <round> <decision> <samples> [seed]`**: counterfactuals for a recorded death. `<file>` holds the `DEATHJSON` lines of a `deaths` run, `<death>` picks the death (its index), `<round>` the round of the fatal batch (negative counts from the end) and `<decision>` the player decision in that round. It plays every root move at that decision and then the planner to the end of the batch, `<samples>` times with the same random numbers per move, and prints how often the batch is survived (with a 95 % interval) next to the planner's value of the move. This shows whether an earlier decision (an item used in the round before, a risky line) would have saved the batch.
- **`calib <attempts> <seed> <don|normal> [continuations] [lower] [json]`**: round end calibration. At every round end of the planner's games that does not win the batch for sure, it plays the rest of the batch `<continuations>` times (default 8, with random numbers of their own) and prints one `CALIB {...}` line with the item score, the HP, the number of batches won and, per continuation, its game seconds (`secs`) and the rounds it started (`nrs`). `lower = 1` adds the same round end with less player HP: low-HP round ends are rare in play but are what risky decisions compare. At the end it prints the logistic fits of P(batch won) in the form of the planner's `ROUND_END_FIT`, as its entries (the linear curve of Double or Nothing and batch 1, and for the normal game the curve of batch 2 and the final showdown with item values by type), with their calibration by item score, HP, dealer HP and beers. For the normal game it adds the rest of the batch per batch and dealer HP at the player's natural HP, printed as the planner's `REST_B2` / `REST_FS`: the actions plus a round change for every round started (`ROUND_CHANGE_SECONDS`: 13 / 23.5 / 29 s in batch 1 / 2 / 3, measured in the playtests). The per-type curve takes its slopes from the variation within each round end: every round end gets an intercept of its own (the round end as played and its lower-HP variants, or all cvar variants of one round end, share the random numbers), so only the paired differences count; then each stage's level (intercept and HP slope) comes from all rows.
- **`cvar <attempts> <seed> [continuations] [variants]`**: causal round end variants, normal game, batches 2 and 3. At every round end of the planner's games that does not win the batch for sure it builds the same end with the player on 1 HP (final showdown: wire cut) and on 2 HP (batch 2) / 3 HP (final showdown), each also with one player or dealer item less (`less`) and with the dealer 1 HP lower / higher (`hd`), and the end as played (base `nat`) with the dealer 1 HP lower / higher. `variants` (a comma list, default `less,hd`) can add `more`: one player or dealer item more of every type that still fits (below its maximum, a free slot), which measures items the play rarely holds (in v0.6.5's batch 2 round ends a saw was rare). All of them are played on `<continuations>` times (default 12) with the same random numbers, so their differences are the effect of the change itself, which is what the search compares; calib rows mix it with how the games got there. It prints `CALIB` lines (with the variant, the wins and the times per continuation), so `calibfit` pools them with calib runs.
- **`calibfit <dir> [<dir2>]`**: pools the `CALIB` lines of all `*.txt` files in a directory and prints the same fits and rest times as `calib`, per mode. With `<dir2>` (the games of the current version) the linear curve gives its rows an intercept of their own and the per-type curve takes its levels from its rows only, both printed on their level, with the calibration and the rest times over the rows of `<dir2>`, so older runs only help with the slopes. The planner's `ROUND_END_FIT`, `REST_B2` and `REST_FS` come from such pooled runs; which runs the current values come from is in [planner: The current fit in numbers](planner.md#the-current-fit-in-numbers). Refit after changing the item weights or the play.

## Explainer

[tools/explain.ps1](../tools/explain.ps1) starts [tools/explain/explain.gd](../tools/explain/explain.gd) with `file <out> <log>...` for `-Log` (several logs separated by commas) and `-All` (every `*autoplay*actions*.jsonl` in testdata/playtests), or with `live <out>` for `-Live`; `-Out` sets `<out>` (default `build\explain`). explain.gd and explainer.gd (`_live_line()`) write the `EXPLAIN` and `LIVE` lines to stderr, because stdout reaches the pipe of explain.ps1 only when the exe ends. It quits with 2 on wrong arguments and with 1 when a log file is missing. In file mode each log becomes one self-contained page:

```mermaid
flowchart TD
  PS["tools/explain.ps1 -Log or -All"] -->|file mode| EG["explain.gd"]
  EG -->|each log| EL["explainer.gd explain_log()"]
  EL -->|each player_turn with details| EC["explain_core()"]
  EC -->|trace set| PL["planner best_action()"]
  PL -->|hooks| TR["trace_recorder.gd"]
  TR --> TE["tree_export.gd export_decision()"]
  EV["events.gd"] -->|events| TE
  TE --> M["match against the logged move,<br/>value, nodes and budget cut"]
  M --> F["explain_finish()<br/>what the next decision shows"]
  F -->|next decision| EL
  EL -->|game| W["write_html()"]
  V["viewer.html, viewer.css, viewer.js"] --> W
  W --> H["one html page per log in the out folder"]
  EL -->|report| R["EXPLAIN lines"]
```

`explain_core()` searches the logged state again on a new planner whose `trace` is a recorder. The planner's hooks (`search_begin()`, `action_begin()`, `outcome()`, `action_end()`, `node_begin()`, `node_end()`, `search_end()`) only observe; with `trace` null, as in the game, each costs one null check (see [planner](planner.md)). A played move that the search skipped, such as an older bot's magnifier, is valued afterwards on a second planner with its own recorder. `export_decision()` builds the page data from the recorder; `explain_finish()` then marks which outcome of the played move the next decision shows (`realized`).

| File | Role |
|---|---|
| [explain.gd](../tools/explain/explain.gd) | command line, `file` and `live` |
| [explainer.gd](../tools/explain/explainer.gd) | reads a log, searches and checks each decision, marks what happened next, writes the page (`write_html()`) and the live files |
| [trace_recorder.gd](../tools/explain/trace_recorder.gd) | one record per `_search()` call (`best_action()` runs one, or two or three with a fallback): nodes, actions, outcomes |
| [tree_export.gd](../tools/explain/tree_export.gd) | the data of one decision: P (exported as `q = 1 - P`) and T at every node on the planner's scale (every value is exactly D + (1000 - D) * P - 0.02 * T), each move's line cut to what matters (`THETA_P`, `THETA_V`, `NODE_CAP`: outcomes reached at least 5 % of the time or moving the value by 0.5 points, about 300 nodes per decision; over the cap the played move, the best move and the shots keep their detail first), the comparison move (`_cmp()`), the differences (`_diff()`), the badges (`_badges()`) and the round end terms (`round_end_terms()`) |
| [events.gd](../tools/explain/events.gd) | `replay()` turns outcome logs into events (`shot`, `item`, `steal`, `coin`, `phone`, `skip`, `wire`, `round_end`); `dealer_paths()` lists the dealer's ways unmerged |
| [viewer.html](../tools/explain/viewer.html), [viewer.css](../tools/explain/viewer.css), [viewer.js](../tools/explain/viewer.js) | the page; `page()` fills the `/*CSS*/`, `/*JS*/` and `/*LIVE*/` slots of viewer.html, `write_html()` the `/*DATA*/` slot with `EXPLAIN.load(...)` |

Per log explain.gd prints `EXPLAIN <file>: <n> decisions, <a> exact, <b> same move, <c> different`, then the decisions without planner details (InputTest logs, and in older AutoPlay logs the free magnifier / phone discards and the forced shots of an `--autoplay-test` run) and the first difference. `exact` means the same move, the logged value (the log rounds it to 0.1), the same node count and the same budget cut; a different move gets the badge `mismatch`. On the page, `#d=<i>` opens decision i, `#d=<i>&open` unfolds everything, and `#selftest` runs the page's format checks and writes `SELFTEST PASS` or `SELFTEST FAIL` with the failed names into the title.

### What the page shows

The page is in German and made for viewers without a technical background. For every decision it shows:

- the table: the shells in their order (the bot knows them, a human does not), lives, items;
- the move and its risk of losing the batch ("1 von 2.800"), and every other move with its risk, win chance and the game time to the end of the batch;
- why: how the round goes on after the move and after the move to compare with (the best shot whose round ends differently, or today's choice for an older recording), with the dealer's coin flips, medicine and phone as forks, the differences in up to three sentences, and what really happened, as far as the next decision shows it (the player begins every round; when several outcomes fit, the page names only how the round ended);
- how the bot scores the round ends it compares (the terms of the round end curve, as points);
- all possibilities as a tree to fold and unfold, and the planner's own numbers for those who want them.

| Badge | On the page | Marks |
|---|---|---|
| `near_equal` | fast gleich gut | a close call: the played move and the comparison move lie within `NEAR_EQUAL` (0.5 points) |
| `safe_faster` | Sieg sicher, nur schneller | a win that is safe either way (both risks worth less than `SAFE_POINTS`, 0.1 points) and the played move at least 1 s faster, so that time decides |
| `estimated` | geschätzt | a decision past the node budget: its value is a lower bound |
| `mismatch` | anders als im Spiel | a recorded move that today's planner would not play |

### Live mode

`-Live` follows the bot while a game runs. `live_start()` deletes the game folders that earlier runs left in `<out>/live`, writes `<out>/live/index.html` (the page with `window.EXPLAIN_LIVE = true` and no data) and marks the logs in the bot's log folder (`user://autoplay`, that is `%APPDATA%\Godot\app_userdata\Buckshot Roulette\autoplay\`) that have not changed for `stale_seconds` (default 120) as stale: they belong to old games. Twice a second `live_poll()` takes the newest non-empty `autoplay_actions_*.jsonl` that is not stale (a stale log counts again once it grows), reads only whole new lines and explains each new decision. It writes, each through a `.tmp` file and a rename:

- `<out>/live/index.js`: `EXPLAIN.index({...})` with the game, the number of decisions, a revision per decision and the status: `running` while the log grew in the last 30 s, then `resting`; `waiting` without a log;
- `<out>/live/<game>/d_<i>.js`: `EXPLAIN.add(decision)`, written again with the next revision once the next decision shows what happened.

The page loads both as `<script>` tags, so it works from `file://` without a server. In the diagram, Bot is the AutoPlay mod in the game, Log its actions log, Explainer explain.gd with explainer.gd, Live the folder `<out>/live` and Page its index.html in the browser:

```mermaid
sequenceDiagram
  participant Bot
  participant Log
  participant Explainer
  participant Live
  participant Page
  Explainer->>Live: live_start writes index.html and index.js
  Bot->>Log: player_turn line of decision i
  Explainer->>Log: live_poll reads the new whole lines
  Explainer->>Live: d_i.js with revision 1 and a new index.js
  Page->>Live: polls index.js every second
  Page->>Live: loads d_i.js for the new revision
  Bot->>Log: player_turn line of decision i+1
  Explainer->>Log: live_poll reads it
  Explainer->>Live: d_i.js again with what happened, revision 2
  Explainer->>Live: next d file and a new index.js
  Page->>Live: loads both, shows the newest decision
```

The page shows the newest decision until the viewer steps back to an older one (`S.follow` in viewer.js); after ten failed loads of index.js in a row it says that it finds no live data.

## Checking a change to the planner

1. **Tests.** `tools\run_tests.ps1` must pass. The planner tests hold known right answers and earlier failures (deaths found by the simulator, budget cases from a recording); the trace tests check that the explainer still sees the same search. `_trace_explainer_tests()` explains one recording that it names and expects every decision of it to be `exact`, and the explainer's version (read from the AutoPlay [manifest.json](../mods/BuckshotAutoPlay-AutoPlay/manifest.json)) to equal the version the test names. So a change that moves a logged value or node count of that recording fails there, and so does a version bump until the test is updated; changes to other recordings show only in the `explain.ps1 -All` report. The replay tests do not call the planner; they guard the model it searches.
2. **Simulator, old against new.** Run the old and the new version with the same mode, `-Attempts` and `-Seed`; all policies and weight sets see the same seeds, so a difference is not luck of the draw. The simulator loads [shared/planner.gd](../shared/planner.gd) from its own checkout, so the old version runs from a checkout of the old commit. `check` compares the defaults with overrides of `weights` or `item_values` on the same seeds in one run; for a `tune` result, [Mode details](#mode-details) asks for fresh seeds before adopting it. `deaths` shows whether the deaths that remain are bad luck or riskier than needed.
3. **Recordings.** `tools\explain.ps1 -All` searches every logged planner decision of the AutoPlay recordings (the `player_turn` lines with `details`) again with the changed planner. The report line of each log counts the `exact`, same-move and different decisions and names the first difference. The entries of recent recordings in [testdata/README.md](../testdata/README.md#recordings) note whether a recording's decisions are its version's choice offline and whether the version before would have played them the same.
