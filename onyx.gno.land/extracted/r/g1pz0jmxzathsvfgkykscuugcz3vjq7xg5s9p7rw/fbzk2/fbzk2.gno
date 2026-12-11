package fbzk2

import (
	"strconv"

	g "gno.land/p/g1pz0jmxzathsvfgkykscuugcz3vjq7xg5s9p7rw/fbgroth16"
)

var (
	verified int
	last     string
)

// Check verifies a Foul Brew night proof on chain and records the outcome.
func Check(cur realm, proof, public string) string {
	pub := g.Parse(public)
	if !g.Verify(nightVK, g.Parse(proof), pub) {
		panic("invalid proof")
	}
	verified++
	last = "kind " + strconv.Itoa(int(pub[1][31])) + ", target " + strconv.Itoa(int(pub[2][31]))
	return last
}

func Render(_ string) string {
	return "# Foul Brew ZK spike\n\nProofs verified on chain: " + strconv.Itoa(verified) + "\n\nLast: " + last
}
