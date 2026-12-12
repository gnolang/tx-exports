// Package addecology shows how a realm adds an ecology with the package
// gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator: the discrete replicator rule
// of Axelrod's ecological tournament (The Evolution of Cooperation, 1984,
// chapter 2), in exact integer arithmetic, for any game with a payoff matrix.
//
// Render prints the ten lines of Example and the result of running them here,
// in this realm, when the page is rendered. The game is hawk and dove with
// V = 2 and C = 3, shifted by 2 so no payoff is negative; from 10% hawks the
// population settles at V/C = 2/3 hawks.
package addecology

import (
	"strings"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator"
)

// Example is the ten-line ecology that Render prints and runs.
func Example() string {
	pay := [][]uint64{ // pay[i][j]: what strategy i earns against j (hawk, dove)
		{replicator.PayOne * 3 / 2, replicator.PayOne * 4},
		{replicator.PayOne * 2, replicator.PayOne * 3},
	}
	shares := []uint64{replicator.One / 10, replicator.One - replicator.One/10}
	replicator.Check(shares, pay) // shares sum to One, pay is square
	replicator.Run(shares, pay, 1000) // 1,000 generations, integer-exact
	return "hawks " + replicator.Percent(shares[0], 2) +
		", doves " + replicator.Percent(shares[1], 2)
}

// exampleSrc is Example's body as Render prints it; a filetest checks that
// Render shows it next to Example's own result.
const exampleSrc = `pay := [][]uint64{ // pay[i][j]: what strategy i earns against j (hawk, dove)
	{replicator.PayOne * 3 / 2, replicator.PayOne * 4},
	{replicator.PayOne * 2, replicator.PayOne * 3},
}
shares := []uint64{replicator.One / 10, replicator.One - replicator.One/10}
replicator.Check(shares, pay) // shares sum to One, pay is square
replicator.Run(shares, pay, 1000) // 1,000 generations, integer-exact
return "hawks " + replicator.Percent(shares[0], 2) +
	", doves " + replicator.Percent(shares[1], 2)`

// users are the realms that import gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator.
var users = [][2]string{
	{"/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecology/v1", "the clean world's shared population: the 15 programs of 1980 and every entry"},
	{"/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecology/v2", "each entry's own replay of 1980, in the clean world"},
	{"/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/ecology", "the noisy world's shared population (1% of moves misread)"},
	{"/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/replay", "each entry's own replay of 1980, in the noisy world"},
	{"/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/rps/v1", "rock, paper, scissors and hawk and dove: a second game, not the prisoner's dilemma"},
	{"/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/addecology", "this page"},
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Add an ecology to your realm\n\n")
	b.WriteString("[gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator](/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator) runs a population of strategies under the discrete replicator rule, ")
	b.WriteString("share_i' = share_i * f_i / sum_k share_k * f_k with f_i = sum_j share_j * pay(i, j), as in Axelrod's ecological tournament (1984, chapter 2). ")
	b.WriteString("Shares are integers out of One (2^40) and payoffs integers out of PayOne (2^20); products are taken in 128 bits, so no float is used and every node computes the same shares bit for bit.\n\n")
	b.WriteString("## Ten lines\n\n```go\nimport \"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/replicator\"\n\n")
	b.WriteString(exampleSrc)
	b.WriteString("\n```\n\n")
	b.WriteString("Run in this realm as this page was rendered: **" + Example() + "** (V/C = 2/3 hawks).\n\n")
	b.WriteString("## With your own game\n\n")
	b.WriteString("Fill pay from your game's results: `pay[i][j] = replicator.PerMove(points, moves)` turns the points i scored against j in a number of moves into a payoff per move. ")
	b.WriteString("`Step` runs one generation, `Admit(shares, e)` adds a newcomer at share e, `Drop(shares, k)` removes one, `Percent` and `Fixed` format a share. ")
	b.WriteString("Keep the population and the matrix in your realm's state and call `Step` from a transaction; on Gno v1.8.1 one generation of a 16-program population costs about 1.25 million gas (measured on onyx-1: r/ecology/v2 runs 1,000 generations per transaction in 1.23 to 1.27 billion gas), so a transaction's 3 billion gas cap allows about 2,000 such generations.\n\n")
	b.WriteString("## Realms that import it\n\n")
	for _, u := range users {
		b.WriteString("- [" + u[0] + "](" + u[0] + "): " + u[1] + "\n")
	}
	return b.String()
}
