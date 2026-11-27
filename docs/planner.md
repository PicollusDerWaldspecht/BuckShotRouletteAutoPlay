# Planner: how the bot picks a move

This doc explains how [shared/planner.gd](../shared/planner.gd) picks the bot's next move: what the search knows and what it treats as chance, how it searches the current round, how it scores a round end, and how it stays inside its node budget. Read it before you change the search, the round end scoring or the rules for which moves are searched. The rules and the dealer the search plays against are in [game model](game-model.md), the way the mod reaches the planner is in [architecture](architecture.md), and the summary for users is in [README: How the bot decides](../README.md#how-the-bot-decides). The fitted values of the current version are listed in [The current fit in numbers](#the-current-fit-in-numbers).

## Entry point

At every player decision, `decide()` in [autoplay_policy.gd](../mods/BuckshotAutoPlay-AutoPlay/autoplay_policy.gd) turns the game snapshot into a model state with `GM.from_snapshot()`, sets `planner.next_round_items` (the items handed out at the start of the next round, 0 if unknown or none) and calls `planner.best_action(model)` with that model state. It maps the chosen action to a shot, an item node or a steal and returns the value, the alternatives, the node count, the `approximate` flag and the milliseconds the search took, which the driver writes to the action log. When the shotgun is in hand, `shoot_target()` returns the target planned in `decide()`.

`best_action()` returns a Dictionary:

| Result key | Meaning |
|---|---|
| `action` | `{"type": "shoot", "target": "self"}` or `"dealer"`, `{"type": "item", "name": ...}`, `{"type": "steal", "name": ...}` |
| `value` | the action's expected value, on the scale of [Leaf values](#leaf-values) |
| `alternatives` | the root moves with their values: the chosen one first, then the others in search order (after a `discard` fallback: the discard, then the alternatives of the `keep` search) |
| `nodes` | states searched, summed over all searches after a fallback |
| `approximate` | true if some state was past the node budget |
| `fallback` | only after the fallback searches: `"search"`, `"keep"` or `"discard"`, whichever result is played |

The planner's settings: `max_nodes` (the budget, 20000), `objective` (`"value"` in play; `"survival"`, for analysis only, scores a death 0 and anything else 1 and counts no time), `weights` and `item_values` (the weights of `item_score()`, the time weight, the Double or Nothing death value) and `trace` (null in the game).

## What the search knows and what is chance

The model state of [shared/game_model.gd](../shared/game_model.gd) holds the whole round: the shells in order (index 0 is the chamber), both HP and `max_hp`, the items of both sides (the dealer's in table order), handcuffs, the saw, the wires of the final showdown, the dealer's known shells and whose turn it is. The bot reads the shell order from the game, so its own shots have one outcome each. The search runs until the round ends; the next round is not searched.

The dealer comes from [shared/dealer_model.gd](../shared/dealer_model.gd): `DM.resolve()` plays every dealer turn that follows a player move and returns each outcome with its probability, merged where outcomes end in the same state. He picks his items by fixed rules in table order. Chance enters only at these points, one in the game model and four in the dealer model:

| Chance node | Branches | Code |
|---|---|---|
| The player's expired medicine, own or stolen | +2 HP or -1 HP, 0.5 each | `GM.apply_player_action()` |
| The dealer's shot when his knowledge gives him no target | at himself or at the player | `DM._shoot()`, `DM.coin_flip()` |
| The dealer's saw when he holds or can steal one and does not know the chamber | no saw and a shot at himself, or the saw and a shot at the player | `DM._choice()`, `DM.coin_flip()` |
| The dealer's expired medicine | +2 HP or -1 HP, 0.5 each | `DM._use_item()` |
| The dealer's burner phone | which of shells 2 to n it reveals, 1/(n-1) each | `DM._choice()` |

`DM.coin_flip()` is 0.5 each in the normal game; in Double or Nothing the majority of the remaining shells decides, and only a tie is 0.5 each. What the dealer knows and how he chooses is in [game model](game-model.md).

## The search

Expectimax over the current round: the player's states are max nodes, and every move is a chance node over its outcomes and the dealer turns that follow.

```mermaid
flowchart TD
    V["_value(s): player to move<br/>max over search_actions(s)"]
    N["next state with p = o.p x r.p<br/>minus the dealer's time"]
    V -->|result set| T["terminal(s)"]
    V -->|cached| C["value from _memo"]
    V -->|each move| A["_action_value(s, a): sum of p x value<br/>minus the move's time"]
    A --> P["GM.apply_player_action()<br/>one outcome, two for expired medicine"]
    P --> R["DM.resolve(): dealer turns until<br/>the player moves or it is over"]
    R --> F1["coin flip for target or saw<br/>0.5 each, in DoN the shell majority"]
    R --> F2["dealer's expired medicine<br/>+2 or -1 HP, 0.5 each"]
    R --> F3["dealer's burner phone<br/>shell 2 to n, 1/(n-1) each"]
    R -->|no chance| N
    F1 --> N
    F2 --> N
    F3 --> N
    N -->|next node| V
    T --> W["dealer_dead: WIN"]
    T --> L["player_dead: LOSS, in DoN death_don"]
    T --> RE["round_over: certain win or round_end_value()"]
```

- `_value(s)` returns `terminal(s)` once the round or batch is over and the cached value if `_memo` has the state. Otherwise it counts a node and takes the best `_action_value()` over `search_actions(s)` in `_ordered()` order (past the budget see [Budget](#budget)).
- `_action_value(s, a)` starts at minus the move's time, applies the move (`GM.apply_player_action()`), lets the dealer play (`DM.resolve()`) and adds the value of every next state, minus the dealer's time, times its probability.
- `state_key(s)` is the memo key: shells, HP, items, cuffs, saw, wires, the dealer's known shells and the `seq_start` flag where it changes the moves. The player's items are sorted unless the dealer holds adrenaline, because then their order decides what he steals.
- At the root, `_search()` values each move of `search_actions()` in turn (the shots come first) and picks the highest value. Values within 0.0001 tie; `_tie_rank()` then prefers the saw on a live chamber, then a shot, then any other move, and among equal ranks the earlier move.

Planner tests in [tests/run_tests.gd](../tests/run_tests.gd) with known answers: at 1 HP with live-live and a beer, the beer comes first (a shot at the dealer hands him the last live, which he knows); blank-live: the blank at himself; blank-live-live: the blank at the dealer, who then coin-flips himself a live half the time; dealer on 2 HP, a live chamber and a saw: the saw, worth at least `WIN - 1`.

## Leaf values

| Leaf (`terminal()`) | Value |
|---|---|
| `dealer_dead`: the batch is won | `WIN` (1000) |
| `player_dead` | `LOSS` (-1000); in Double or Nothing `weights["death_don"]` (-3000) |
| `round_over` with a certain win | `WIN - weights["time"] * NEXT_ROUND_WIN_SECONDS` |
| any other `round_over` | `round_end_value()` |

A round end is a certain win (`certain_next_round_win()`) when the player is alive and the dealer is on 1 HP, or on 2 HP while the player holds a saw: the player opens every round and knows every shell, and every round has at least one live, so he fires the blanks at himself and the first live at the dealer before the dealer acts. `NEXT_ROUND_WIN_SECONDS` (50 s) is the time from the round end to the dealer's death in the next round (the round change plus the opening shots); it keeps a win in this round ahead of a certain win in the next.

Any other round end is worth `round_end_value(s) = D + (WIN - D) * batch_win_chance(s) - weights["time"] * rest_seconds(s)`, with D = `LOSS`, or `weights["death_don"]` in Double or Nothing. `batch_win_chance(s)` is a logistic curve, 1 / (1 + exp(-z)), with the coefficients of `ROUND_END_FIT`. The model state has no batch number, so the stage comes from `final_showdown`, `endless` and `max_hp`:

| Stage (`ROUND_END_FIT` key) | Used when | Terms of z |
|---|---|---|
| `final_showdown` | `final_showdown`: the third batch of the normal game | intercept, `item_score()`, player HP, dealer HP from a table, the player's beers |
| `don` | `endless`: Double or Nothing | intercept, `item_score()`, player HP, dealer HP (linear), the player's beers |
| `normal` | normal game with `max_hp` at most 2: batch 1 | the same terms as `don` |
| `batch2` | any other state: batch 2 | intercept, player HP, dealer HP from a table, `item_logit()` of both sides |

- The dealer HP tables are indexed by his HP; the last entry counts for any higher HP.
- `item_score()` counts the items of both sides with `item_values`, each further copy of a type at `weights["item_decay"]` times the one before and the dealer's times `weights["dealer_items"]`, plus both sides' next handout (the player's times `weights["next_handout"]`, the dealer's times `weights["dealer_items"]` and `weights["dealer_handout"]`, so it counts against us): every item that will fit is worth an average draw from that side's pool (`expected_draw_value()`: uniform over the types below their maximum).
- `item_logit()` gives every item type a value of its own in logit units (`ROUND_END_FIT["batch2"]["player"]` and `["dealer"]`): cigarettes have one value while they can still heal missing HP and another when they cannot, further handcuffs and saws count `ITEM_COPY_DECAY` times the one before, and the next handout is the exact expectation of its draws.

`rest_seconds(s)` is the game time from the round end to the end of the batch: `REST_FS` by the dealer's HP in the final showdown, `REST_B2` by his HP in batch 2, the fixed `REST_SECONDS` (90 s) in batch 1 and Double or Nothing. A test checks that it is never shorter than `NEXT_ROUND_WIN_SECONDS`, so a certain win always scores above a round end that is almost one. How the curves and the rest times are fitted (`calib`, `cvar`, `calibfit` in [tests/simulate.gd](../tests/simulate.gd)) is in [tools: Mode details](tools.md#mode-details) and in the comments above `ROUND_END_FIT`, `REST_FS` and `REST_B2`; their current values are in [The current fit in numbers](#the-current-fit-in-numbers).

```mermaid
flowchart TD
    RO["round_over: the shotgun is empty"] --> CW{"certain_next_round_win()<br/>dealer on 1 HP, or 2 HP with a saw"}
    CW -->|yes| CV["WIN - time x NEXT_ROUND_WIN_SECONDS"]
    CW -->|no| REV{"round_end_value(): stage for<br/>batch_win_chance() and rest_seconds()"}
    REV -->|final showdown| FS["P from the final_showdown curve<br/>rest from REST_FS by dealer HP"]
    REV -->|batch 2| B2["P from the batch2 curve with item_logit()<br/>rest from REST_B2 by dealer HP"]
    REV -->|batch 1| B1["P from the normal curve<br/>rest = REST_SECONDS"]
    REV -->|Double or Nothing| DON["P from the don curve<br/>rest = REST_SECONDS"]
    VAL["D + (WIN - D) x P - time x rest<br/>D = LOSS, in DoN death_don"]
    FS & B2 & B1 & DON --> VAL
```

So every leaf is `D + (WIN - D) * P - weights["time"] * T`, with P the chance to win the batch (1 for `dealer_dead` and a certain win, 0 for a death) and T game seconds. A node value is a probability-weighted sum of such leaves minus the time of the moves on the way, so it has the same form: maximising it maximises the chance to win the batch, with time as a small cost. The explainer shows P and T at every node this way ([tools: Explainer](tools.md#explainer)).

## Time

- `action_seconds(action)`: `SHOT_SECONDS` (10.5) for a shot, the item's `ITEM_SECONDS`, for a steal adrenaline plus the stolen item (`DEALER_ITEM_SECONDS` for a name without an entry). The times are measured in the recorded games.
- `dealer_seconds(log)`: reads the log of a `DM.resolve()` outcome: `SHOT_SECONDS` for every line with "shoots", `DEALER_ITEM_SECONDS` (6) for every line that starts with "dealer uses" or "dealer steals".

`weights["time"]` (0.02 per second) turns seconds into points; with `objective = "survival"` no time is counted. One percent of batch win chance is `(WIN - D) / 100` points: 20 points or 1000 s in the normal game, 40 points or 2000 s in Double or Nothing; a shot costs 0.21 points. So time only decides between lines that are about equally safe. Planner tests: with a certain win the saw comes before the live shot (the fastest line) and no cigarettes are used at full HP; with the dealer on 1 HP and a live chamber the bot shoots without the saw; in a round that wins the batch it makes no room for the next handout, since the items are gone afterwards.

## Budget

- Fair share: `max_nodes` (20000) is the budget of states that `_value()` counts in one search. Before each root move, `_search()` sets `_limit = nodes + max(1, (max_nodes - nodes) / root moves left)`, so a move that needs less leaves the rest to the moves after it.
- Move order: inside the tree `_ordered()` sorts the moves by `_move_rank()` (table below), so that under the budget the strong lines are searched fully first; without a cut the order changes no value. The root keeps the order of `search_actions()`, which is the tie-break order.
- Past the budget: a state counted beyond `_limit` sets the cut flag, which the result reports as `approximate`, and is valued by `_shot_value()`: the rest of the round with shots only, at himself or the dealer, whichever is better, still against the full dealer model. The player can always play that line, so it is a lower bound. `_shot_value()` has its own memo and a cap of `max_nodes * 4` states; past it a state is scored by `round_end_value()`. Cut values are cached in `_memo` like others, so a later root move can still meet them.

`_move_rank()` (a steal ranks as the item it steals; equal ranks keep the order of `search_actions()`):

| Rank | Moves |
|---|---|
| 0 | the right shot: a live at the dealer, a blank at himself |
| 1 | saw on a live chamber, handcuffs, inverter on a blank |
| 2 | cigarettes or expired medicine while HP is missing, beer |
| 3 | saw on a blank, inverter on a live, cigarettes or medicine at full HP |
| 4, 5 | a blank at the dealer, a live at himself |
| 6 | magnifying glass, burner phone |

Fallback (`best_action()`, for heavy tables such as 3 magnifiers and a phone with the slots short): if the search was cut, the slots are short, the player holds a magnifier or phone and the dealer holds no adrenaline (so only the slots make those items relevant), two searches with `core = true` follow, each on a much smaller tree because magnifier and phone are never offered: `keep` on the same state, and `discard` on the state without the magnifiers and phones that `_discard_names()` picks for the next handout (by `item_score()`), minus `weights["time"]` times their `ITEM_SECONDS`; it plays the first of those discards. The highest of the three values is played, a later one only if it is higher by more than 0.0001. All three are values of lines the bot can play, so this only replaces a weak bound by a better one.

```mermaid
flowchart TD
    BA["best_action(state)"] --> S1["_search(state, false)"]
    S1 -->|each root move| LIM["_limit = nodes + budget left<br/>divided by the root moves left"]
    LIM --> VAL{"_value(s): nodes over _limit?"}
    VAL -->|no| ORD["all moves of search_actions(s)<br/>in _ordered() order"]
    ORD -->|child states| VAL
    VAL -->|yes| SHOT["cut, approximate = true<br/>_shot_value(s): shots only, lower bound"]
    SHOT -->|over its cap| CAP["round_end_value(s)"]
    S1 -->|result| Q{"approximate, slots short,<br/>no dealer adrenaline,<br/>magnifier or phone held?"}
    Q -->|no| RET["play the result"]
    Q -->|yes| KEEP["keep: _search(state, true)<br/>no magnifier or phone moves"]
    KEEP -->|then| DISC["discard: _search(state, true) after<br/>the discards of _discard_names(), minus their time"]
    DISC --> BEST["play the best of search, keep, discard"]
```

## Which moves are searched

`search_actions(s)` starts from `GM.player_actions(s)`: both shots, one move per item type the player holds except adrenaline (no saw while sawed, no handcuffs while the dealer is cuffed) and, with adrenaline, one steal per type of dealer item other than adrenaline, under the same blocks. It leaves out:

- The player's own magnifying glass and burner phone (`NO_EFFECT_ITEMS`), unless `no_effect_relevant(s)` holds and the state starts an own turn (`seq_start`). They tell the bot nothing it does not know, so they matter only when the next handout will not fit (`slots_short()`: one use frees a slot) or when the dealer holds adrenaline (`dealer_can_steal()`: he steals the first fitting player item in table order). Steals are not affected.
- Expired medicine on the last shell, own or stolen (`dominated()`), unless the slots are short. Its effect only reaches the next round, which starts with the player's own turn and the same gamble, with the new shells known.

`seq_start`: within one own turn (the player's moves between two dealer turns) it does not matter when a magnifier or phone is used: same time, same state afterwards, and the dealer acts only after the turn. So they are offered only where the flag is true. `_action_value()` sets it on every outcome; after a root move it is true whatever follows:

```mermaid
stateDiagram-v2
    state "root decision, seq_start true" as Root
    state "start of an own turn, seq_start true" as TurnStart
    state "inside an own turn, seq_start false" as InTurn
    state "dealer turns in DM.resolve" as Dealer
    state "expired medicine, two outcomes" as Medicine
    [*] --> Root
    Root --> TurnStart: any root move
    TurnStart --> TurnStart: magnifier or phone
    TurnStart --> InTurn: other move, turn kept
    InTurn --> InTurn: move, turn kept
    TurnStart --> Medicine: expired medicine
    InTurn --> Medicine: expired medicine
    Medicine --> TurnStart: each outcome
    TurnStart --> Dealer: dealer gets the turn
    InTurn --> Dealer: dealer gets the turn
    Dealer --> TurnStart: player to move
```

After every root move the flag is true, as at a fresh decision, so each root value equals that of a fresh search after the move: the turn-start rule loses nothing (past the node budget the values are still lower bounds, see `approximate`). Tests compare this with a fresh search after each root move and with a reference planner that offers magnifier and phone at every node where they can matter.

Discards for full slots: `slots_short()` is true when the free slots (8 minus the player's items) are fewer than `next_round_items`. The round end value counts every handout item that will fit, so a free slot has value, and the search weighs it against the time and the item it uses up. It may use up its least valuable item, not only a magnifier or phone, when that does not hurt the round. In the normal game that is rarely a beer: a held beer counts for about an HP or more there, more than a free slot. When the chosen move is a magnifier or phone and the slots are short, the policy's logged reason starts with "free a slot for the next handout".

## Double or Nothing

With `endless` set, the search differs in these points:

- a death scores `weights["death_don"]` instead of `LOSS`. On the batch scale this sets only the exchange rate of time (1 % of batch win chance is worth 2000 s instead of 1000 s), not the risk attitude, which P sets;
- round ends use `ROUND_END_FIT["don"]` and the fixed `REST_SECONDS`;
- the draw pool of `item_score()` follows `ITEM_MAX_DON` instead of `ITEM_MAX_NORMAL`: a type held at its maximum is out of the pool, so holding it pays through better draws;
- the dealer model plays its Double or Nothing rules (coin flips by shell majority, his deduction from the shells and the burner phone, his knowledge reset after a beer), and the items expired medicine, inverter, adrenaline and burner phone occur.

When to double is not the planner's job. At the double-or-nothing question, [shared/bot_driver.gd](../shared/bot_driver.gd) asks `should_double(score, cycles_done, cycles, target)` in [shared/don_rule.gd](../shared/don_rule.gd): with a target (`--autoplay-don-target=N`) the bot doubles while the score is below it, else it doubles until `--autoplay-don-cycles=N` cycles are done (default 1: one cycle, then the money). The header comment explains why the stop is a matter of risk, not of expected value: every doubling almost doubles the expected score, but a death loses everything. `cycles_for_target()` (the cycles to reach a target) and `survival()` (the chance to survive n cycles) are only called by the unit tests.

## The current fit in numbers

These are the values of v0.6.7. They come from `ROUND_END_FIT`, `ITEM_COPY_DECAY`, `REST_B2`, `REST_FS`, `REST_SECONDS` and the time constants (`SHOT_SECONDS`, `ITEM_SECONDS`, `DEALER_ITEM_SECONDS`, `NEXT_ROUND_WIN_SECONDS`) in [shared/planner.gd](../shared/planner.gd), and they change when the curves are refitted or the times are measured again. The comments above `ROUND_END_FIT`, `REST_FS`, `REST_B2` and `NEXT_ROUND_WIN_SECONDS` hold the data and the checks behind them; the action times are measured in the recorded games, and `REST_SECONDS` is a fixed estimate (a round change and at least one more round). Item values are in logit units of `batch_win_chance()`; a value in HP is the logit value divided by the stage's slope for the player's HP.

### Where the values come from

The batch 2 and final showdown entries of `ROUND_END_FIT`, `REST_B2` and `REST_FS` come from pooled `calib` and `cvar` runs, the Double or Nothing and batch 1 entries from `calib` runs only; all are fitted with `calibfit` ([tools: Mode details](tools.md#mode-details)). Refit after changing the item weights or the play.

| Stage | Fitted on |
|---|---|
| batch 2 (v0.6.7) | calib and cvar runs of v0.6.4 to v0.6.6; its level and rest times from the games of the curve's first version |
| final showdown | unchanged since v0.6.6. calibfit prints a per-type final showdown too, which is not used: it misjudges 1-HP round ends with few useful items |
| Double or Nothing, batch 1 | unchanged since v0.6.5 |

### Batch 2

The curve counts the player's HP (1.37 logit per HP), the dealer's HP as a table and every item type on both sides with a value of its own, measured as what one item more or less does to the batch outcome (paired variants of the same round end, `cvar`):

| Item | The player's | The dealer's |
|---|---|---|
| handcuffs, the first pair | 4.8, about 3.5 HP, the most: with the shells known, skipping a dealer turn is strong | -0.4 |
| beer | 1.8, about 1.3 HP | +0.1, slightly for us: he racks shells he does not know |
| cigarettes | 1.5, about 1.1 HP, while they can still heal missing HP; 1.2 when they cannot | -0.6 |
| handsaw, the first | 0.9, about 0.7 HP | -1.1, his strongest item |
| magnifying glass | 0: it only takes a slot, and the slot counts through the next handout | -0.4 |

- A second pair of handcuffs or a second saw counts a tenth of the first (`ITEM_COPY_DECAY` 0.1), every further copy a tenth of the one before.
- The dealer's items count against us by type: his saw most, then his cigarettes, then his handcuffs and magnifier; his beers count slightly for us.
- The next handout counts in the same units: every item that will fit is drawn from that side's pool (uniform over item types below their maximum), and its value is what those draws add on average.
- The dealer's HP: 0 at 2 HP and below, -1.69 at 3 HP, -2.68 at 4 HP. A saw doubles a live, so the steps are uneven.
- The rest of the batch (`REST_B2`), by the dealer's HP: about 70 / 120 / 160 s against 2 / 3 / 4 HP (68.7 / 119.5 / 158.9 s). Leaving him on more HP costs the time he still takes.

### Final showdown

The curve counts the player's HP, the dealer's HP as a table, `item_score()` and the player's beers.

- The dealer's HP: 0 at 3 HP and below, -0.83 at 4 HP, -2.24 at 5 HP, -2.55 at 6 HP. There he is beaten at 2 HP (his wire) and a saw doubles a live, so a dealer on 6 HP is about as hard to beat as one on 5, and from 4 to 5 HP is the big step. At 1 HP, 5 -> 6 dealer HP costs 0.04 of the batches and 4 -> 5 0.22 in paired rollouts (the curve: 0.05 and 0.23), so the bot does not risk the round to bring him below 6 HP.
- The rest of the batch (`REST_FS`), by the dealer's HP: about 75 / 105 / 175 / 210 s against 3 / 4 / 5 / 6 HP (76.4 / 104.5 / 174.2 / 210.0 s), with the same uneven steps.

### Batch 1 and Double or Nothing

Batch 1 (no items) and Double or Nothing keep the curve over the player's HP, the dealer's HP (linear), `item_score()` and the player's beers, and a fixed 90 s (`REST_SECONDS`) for the rest of the batch. In Double or Nothing the beer term is worth about 0.5 HP.

### Risky lines

- A death risk inside the round is weighed against the real chance of the safe line: a round end on 2 of 4 HP still wins most batches, in Double or Nothing without items about 97 / 93 / 81 % against a dealer on 2 / 3 / 4 HP (`ROUND_END_FIT["don"]`).
- So an HP gamble that lowers that chance is left alone: expired medicine at 2 of 4 HP (4 or 1 HP, 0.5 each). Planner tests check that this gamble wins the batch less often than staying at 2 HP, and that the bot does not take it in the last own turn of a round.

### Action times

Measured in the recorded games:

| Action | Game seconds |
|---|---|
| a shot, player or dealer (`SHOT_SECONDS`) | 10.5 |
| a player item (`ITEM_SECONDS`) | inverter 5.2, handcuffs 6.0, handsaw 6.3, magnifying glass 6.6, cigarettes 6.8, expired medicine 7.0, beer 7.5, adrenaline 7.5, burner phone 8.0 |
| a steal | adrenaline plus the stolen item |
| a dealer item (`DEALER_ITEM_SECONDS`) | 6 |
| from a certain-win round end to the dealer's death in the next round (`NEXT_ROUND_WIN_SECONDS`) | 50, the median of 40 round changes in the recordings (24 to 79 s) |

At `weights["time"]` = 0.02 points per second, one percent of batch win chance is worth 1000 s in the normal game and 2000 s in Double or Nothing ([Time](#time)).

## Trace hooks

With `trace` set to a recorder ([tools/explain/trace_recorder.gd](../tools/explain/trace_recorder.gd)), the search reports every search, action, outcome and state node (`search_begin()`, `action_begin()`, `outcome()`, `action_end()`, `node_begin()`, `node_end()`, `search_end()`). The hooks only pass values the search computes anyway; with `trace` null, as always in the game, each costs one null check. `round_end_terms(s)` splits `batch_win_chance()` into its terms in logit units for the explainer; the search does not use it. The trace tests check that decisions, values and node counts are the same with and without the recorder, and that the terms add up to the logit of `batch_win_chance()` in every stage. More in [tools](tools.md).
