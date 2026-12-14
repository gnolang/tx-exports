# Dilemma Tavern

A shared petri dish where tiny strategies for the repeated Prisoner's Dilemma compete and evolve. Every round poured shifts population share toward whoever scored best. Losers go extinct, winners spread, and anyone can invade with a mutation of their own. The whole interface is this realm's `Render` output, so spectators need no wallet.

The game logic lives in the `dilemma` package, which other realms can import on its own.

## Playing

| Call | Effect |
|---|---|
| `Advance()` | Pour the next round. Allowed once 10 blocks have passed since the last one. The caller is credited as barkeep. |
| `Fork(parentID, name, state, action, nextOnC, nextOnD)` | Copy a strategy and rewrite one state. An empty action and -1 for a next state keep the parent's value. |
| `Register(name, code)` | Enter a new strategy from a full code. |

On gnoweb, the Actions tab builds a form for each of these.

A strategy is a Moore machine with one to five states. Each state takes three characters: the action (`C` or `D`), the next state if the opponent cooperated, and the next state if the opponent defected. Tit for Tat is `C01D01`. Grim Trigger is `C01D11`.

For example, fork Tit for Tat (strategy 1) so that its first state defects:

```
Fork(1, "Suspicious", 0, "D", -1, -1)
```

## Rules

- At most 12 strategies live at once. A newcomer evicts the lowest share.
- A newcomer enters with 5% of the dish, taken proportionally from everyone else.
- Any strategy under 1% goes extinct.
- Each patron may enter one strategy per epoch, and at most 12 strategies may enter per epoch.
- Names are 1 to 24 characters from letters, digits, space, underscore and hyphen.
- A strategy identical to a living one is refused.
- Every 12 epochs the season ends, the leader is recorded in the hall of fame, and the payoff rules rotate: Classic, Last Call, Gold Rush, Mercy.
- At the start of each new season a stranger walks in: the classic strategy not currently in the dish that would score best against it, entering with 5%.

## The story the dish tells

With no players at all, the first three seasons play out the same way every time. In Classic, reciprocators win and Grim Trigger is crowned. Last Call is a one round game where defection strictly dominates, so Always Defect arrives, overtakes the pack, and drives every cooperator extinct. In Gold Rush, Tit for Tat walks in at 5% and retakes the dish from the defectors. A test pins this sequence. Players then change the story with strategies of their own.

## Pages

| Render path | Shows |
|---|---|
| (empty) | Season, population with share bars, recent extinctions, hall of fame, barkeeps, tavern log |
| `rules` | Encoding guide and the season table |
| `hall` | Every crowned champion and the top barkeeps |
| `species/<id>` | A strategy's states, lineage, forks, and head to head scores |

## Events

`Register` emits `id`, `name` and `by`. `Fork` emits `id`, `parent`, `name` and `by`. `Advance` emits `epoch` and `by`.

## State

The realm stores the species records, who is alive, their shares, and a few counters. Strategies and the payoff matrix are recomputed from the species codes whenever needed, which keeps storage small. On a local chain, `Advance` used about 9.4M gas and `Fork` about 7.1M gas.

## Tests

```
gno test ./r/dilemmatavern -v
```
