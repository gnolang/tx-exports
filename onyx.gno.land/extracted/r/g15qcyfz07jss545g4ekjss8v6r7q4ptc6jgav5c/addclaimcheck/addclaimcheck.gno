// Package addclaimcheck shows how a realm uses the package
// gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/claimcheck to accept claims about a long
// deterministic computation without running it on chain: a poster claims the
// final state and commits to a checkpoint every Every steps (a Merkle root of
// their leaves); anyone may challenge one interval, and the chain re-runs only
// that interval. A wrong claim is struck.
//
// The realm is a machine (sum), a Book, Post and Check: 14 lines of code. The test
// next to it posts an honest claim and a claim wrong at one step, challenges
// both, and checks that only the wrong one is struck, at the interval that
// holds the wrong step. This example takes no bond; checked/ecology and
// checked/hashchain take one and pay it to the challenger who strikes a claim.
package addclaimcheck

import (
	"chain/runtime"
	"strconv"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/claimcheck"
)

// sum is the machine: the state is a number in decimal, and step i adds i+1
// (so n steps from 0 end at n(n+1)/2).
type sum struct{}

func (sum) Step(i int, s []byte) []byte {
	n, _ := strconv.Atoi(string(s))
	return []byte(strconv.Itoa(n + i + 1))
}

// book: no bond, a 100-block window, at most 100 steps per check, 101 checkpoints.
var book = claimcheck.NewBook(0, 100, 100, 101)

// Post claims that steps steps of sum from 0 end at final, with one leaf per
// checkpoint (claimcheck.Leaf, hex, comma-separated).
func Post(cur realm, steps, every int, final, leaves string) int {
	return book.Post(claimcheck.Post{Topic: "sum/" + strconv.Itoa(book.Len()), Poster: cur.Previous().Address(), Height: runtime.ChainHeight(),
		Start: []byte("0"), Final: []byte(final), Steps: steps, Every: every, Leaves: claimcheck.Hexes(leaves), Parent: -1})
}

// Check re-runs interval c of claim id from state (its checkpoint c, proved by
// proof) and compares the result with next (its leaf c+1, proved by nextProof);
// it returns the claim's status after the check.
func Check(cur realm, id, c int, state, proof, next, nextProof string) string {
	book.Check(id, c, []byte(state), claimcheck.Hexes(proof), claimcheck.Hexes(next)[0], claimcheck.Hexes(nextProof), sum{}, runtime.ChainHeight(), cur.Previous().Address())
	return book.Status(id, runtime.ChainHeight()) // "struck" if this interval was wrong
}

// ClaimJSON returns claim id with its status.
func ClaimJSON(id int) string { return book.JSON(id, runtime.ChainHeight()) }

func Render(string) string {
	return "# Use p/claimcheck in your realm\n\n" +
		"[gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/claimcheck](/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/claimcheck) checks claims about long deterministic computations on challenge, instead of running them on chain. " +
		"A realm gives it a machine (any `Step(i int, state []byte) []byte`) and keeps a `Book`; the package checks posts, Merkle paths, strikes and bonds.\n\n" +
		"This realm is the smallest user: the machine `sum` (step i adds i+1), a Book, `Post` and `Check`, 14 lines of code ([source](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/addclaimcheck$source&file=addclaimcheck.gno)). " +
		"Its test posts an honest claim and one wrong at step 42, challenges every interval, and checks that only the wrong claim is struck, at interval 4 ([test](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/addclaimcheck$source&file=addclaimcheck_test.gno)).\n\n" +
		"Claims posted here so far: " + strconv.Itoa(book.Len()) + ".\n\n" +
		"## Realms that use claimcheck\n\n" +
		"- [/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/checked/ecology](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/checked/ecology): Axelrod's ecology, 1,000 generations a claim, a 1 GNOT bond\n" +
		"- [/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/checked/hashchain](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/checked/hashchain): iterated sha256\n" +
		"- [/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/addclaimcheck](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/addclaimcheck): this page\n"
}
