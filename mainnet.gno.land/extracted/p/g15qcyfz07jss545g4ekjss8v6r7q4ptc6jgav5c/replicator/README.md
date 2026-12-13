# gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator

The discrete replicator rule of Axelrod's ecological tournament (*The Evolution of Cooperation*, 1984, chapter 2) in exact integer arithmetic, for any game with a payoff matrix:

    share_i' = share_i * f_i / sum_k share_k * f_k,   f_i = sum_j share_j * pay(i, j)

Shares are integers out of `One` (2^40), payoffs integers out of `PayOne` (2^20). Products are taken in 128 bits (`math/bits`), so no float is used and every node computes the same shares bit for bit.

## Add an ecology to your realm (ten lines)

```go
import "gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator"

pay := [][]uint64{ // pay[i][j]: what strategy i earns against j (hawk, dove)
	{replicator.PayOne * 3 / 2, replicator.PayOne * 4},
	{replicator.PayOne * 2, replicator.PayOne * 3},
}
shares := []uint64{replicator.One / 10, replicator.One - replicator.One/10}
replicator.Check(shares, pay) // shares sum to One, pay is square
replicator.Run(shares, pay, 1000) // 1,000 generations, integer-exact
return "hawks " + replicator.Percent(shares[0], 2) +
	", doves " + replicator.Percent(shares[1], 2)
```

This returns `hawks 66.67%, doves 33.33%`: hawk and dove with V = 2, C = 3 (shifted by 2 so no payoff is negative) settles at V/C = 2/3 hawks. The same code runs live on [gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/addecology](https://onyx.testnets.gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/addecology) and is checked by `example_test.gno` here and `addecology_test.gno` there.

For your own game, fill `pay[i][j] = replicator.PerMove(points, moves)` from your results. `Step` runs one generation, `Admit` adds a newcomer at a given share, `Drop` removes one, `Percent` and `Fixed` format shares.

## Who imports it

- `r/ecology/v1` and `r/noisy/ecology`: the shared populations of the clean and the noisy world
- `r/ecology/v2` and `r/noisy/replay`: each entry's own replay of 1980, clean and noisy
- `r/rps/v1`: rock, paper, scissors and hawk and dove. This is a second game, not the prisoner's dilemma
- `r/addecology`: the example above

## Cost

On Gno v1.8.1 one generation of a 16-program population costs about 1.25 million gas. On onyx-1, `r/ecology/v2` runs 1,000 generations per transaction in 1.23 to 1.27 billion gas; the transaction cap is 3 billion.
