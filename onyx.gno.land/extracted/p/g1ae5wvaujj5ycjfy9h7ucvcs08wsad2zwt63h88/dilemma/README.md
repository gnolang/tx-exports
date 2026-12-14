# dilemma

A pure engine for the repeated Prisoner's Dilemma between tiny strategies, and for the population dynamics that follow. It holds no state, calls no realm, and uses integer arithmetic only, so every result is deterministic and anyone can replay it. It powers the Dilemma Tavern realm, and any other realm can import it.

```go
import "gno.land/p/g1ae5wvaujj5ycjfy9h7ucvcs08wsad2zwt63h88/dilemma"
```

## Strategies

A strategy is a Moore machine with one to five states. Each state takes three characters: the action (`C` or `D`), the next state if the opponent cooperated, and the next state if the opponent defected. State 0 is where every match starts.

| Strategy | Code |
|---|---|
| Always Defect | `D00` |
| Always Cooperate | `C00` |
| Tit for Tat | `C01D01` |
| Grim Trigger | `C01D11` |
| Pavlov | `C01D10` |
| Tit for Two Tats | `C01C02D02` |
| Alternator | `C11D00` |

`Parse` turns a code into a `Strategy` and rejects anything malformed, including a next state that points past the last state.

## Playing a match

```go
tft, _ := dilemma.Parse("C01D01")
alld, _ := dilemma.Parse("D00")
params := dilemma.SeasonFor(1).Params

a, b := dilemma.Play(tft, alld, params)
```

Under the Classic rules, `a` is 99 and `b` is 104. Tit for Tat is exploited once, then both defect for the remaining 99 rounds.

`Play` never loops for the full round count. Two machines with at most five states each have at most 25 joint states, so a match becomes periodic within 25 rounds. `Play` finds the cycle and computes the exact total from one prefix and one cycle. A test compares it against brute force simulation over thousands of random matches.

`Params` holds the four payoffs and the number of rounds. `Validate` enforces `T > R > P > S >= 0`, `2R > T + S`, `T <= 20` and 1 to 500 rounds. `Play` does not validate, so check parameters you did not take from `Seasons`.

## Population dynamics

Shares are integers in basis points that sum to `ShareScale`, which is 10000.

```go
strats := []dilemma.Strategy{alld, tft}
m := dilemma.Matrix(strats, params)
shares := []int{5000, 5000}

shares = dilemma.Replicate(shares, m)
shares, dead := dilemma.Prune(shares, 100)
```

`Replicate` applies one step of the discrete replicator rule: each share is scaled by how well that strategy scored against the current mix. Results are rounded with the largest remainder method, with ties going to the lower index, so totals are always exact. `Prune` marks anything under a threshold as extinct and renormalizes the survivors.

## Reference

| Function | Purpose |
|---|---|
| `Parse`, `Encode`, `Canonical` | Convert between codes and strategies. `Canonical` upper cases the actions. |
| `Mutate` | Copy a strategy and rewrite one state. An empty action and -1 for a next state keep the existing value. |
| `ValidName` | Check a display name: 1 to 24 characters from letters, digits, space, underscore and hyphen. |
| `Classics` | The seven classic strategies above. |
| `Play` | Exact scores for one match. |
| `Matrix` | Pairwise score matrix, where entry `[i][j]` is what strategy `i` scores against `j`. |
| `Extend`, `DropRow` | Add a strategy to a matrix, or remove one, without recomputing the rest. |
| `Seasons`, `SeasonFor` | Four payoff presets, rotating by season number: Classic, Last Call, Gold Rush, Mercy. |
| `Fitness`, `Replicate` | Score each strategy against the mix, and take one replicator step. |
| `Prune`, `Without`, `Seed` | Remove the extinct, remove one strategy, or add a newcomer with a given share taken proportionally from everyone else. |
| `Evenly`, `Leader` | An even split, and the index of the largest share. |
| `Challenger` | Which candidate would score best against a population under given rules. |
| `Percent`, `Ratio2`, `Bar`, `ActionName` | Formatting helpers for rendering. |

## Seasons

The rules matter. Reciprocators win nearly every game that is long enough to be a real dilemma, so the presets include Last Call, a single round where defection strictly dominates. Defectors take over there, and a small colony of Tit for Tat can then retake a world of defectors once the game is long again. Both effects are covered by tests.

## Tests

```
gno test ./p/dilemma -v
```
