# liarsdice: bidding rules with wild ones

Pure rules for liar's dice (the tavern / Perudo variant): no state, no turns,
no coins. A realm keeps the table and asks this package what is legal.

```go
import ld "gno.land/p/nym-undercup001/liarsdice"

err := ld.Check(prev, ld.Bid{Qty: 7, Face: 4}, totalDice) // nil if 7×4 may follow prev
n := ld.Count(hands, 4)                                  // 4s plus wild 1s
low := ld.Lowest(prev, totalDice)                        // low[f]: smallest legal qty on face f
```

- Raise with more dice, or the same number on a higher face.
- Onto 1s with at least half as many dice, rounded up; off 1s with twice as
  many plus one; 1s to 1s with more.
- The opening bid of a round cannot be on 1s.

Used by [Undercup](/r/nym-undercup001/undercup).
