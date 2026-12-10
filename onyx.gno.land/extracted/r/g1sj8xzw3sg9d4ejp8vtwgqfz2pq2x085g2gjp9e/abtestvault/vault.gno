// Package abtestvault is a TEST ONLY realm that adopts p/<ns>/antibody the
// way Vault A will, for phase-1 integration tests (T-10..T-14 on-chain).
// It is not a real vault: "balance" is a counter.
package abtestvault

import (
	"gno.land/p/g1sj8xzw3sg9d4ejp8vtwgqfz2pq2x085g2gjp9e/antibody"
	"gno.land/r/g1sj8xzw3sg9d4ejp8vtwgqfz2pq2x085g2gjp9e/registry"
)

const capacity = 100

var (
	shield = antibody.New(antibody.Options{
		Owner:    address("g1sj8xzw3sg9d4ejp8vtwgqfz2pq2x085g2gjp9e"),
		Guardian: address("g15mhgzjaaru5tl8eqquvyn2984nmrjekzaxxw9r"),
		Name:     "abtestvault",
	})
	moves = shield.Meter("moves-5blk", 5, 20)
	count int
)

func init() {
	shield.Invariant("within-capacity", func() bool { return count <= capacity })
	shield.Subscribe("antibody", registry.IsBlocked, 1)
}

// Do adds n to the counter under the guard. n > capacity breaks the
// invariant; more than 20 per 5 blocks trips the meter.
func Do(cur realm, n int) {
	shield.Guard(0, cur, func() {
		moves.Add(int64(n))
		count += n
	})
}

// Reset sets the counter back to 0 (owner only, unguarded admin path).
func Reset(cur realm) {
	if cur.Previous().Address() != shield.Owner() {
		panic("abtestvault: owner only")
	}
	count = 0
}

func Trip(cur realm, reason string) { shield.Trip(0, cur, reason) }
func Unpause(cur realm)             { shield.Unpause(0, cur) }
func Count() int                    { return count }
func StatusJSON() string            { return shield.StatusJSON() }

func Render(_ string) string {
	return shield.Banner() + "# abtestvault (TEST ONLY)\n\n" + shield.StatusMarkdown()
}
