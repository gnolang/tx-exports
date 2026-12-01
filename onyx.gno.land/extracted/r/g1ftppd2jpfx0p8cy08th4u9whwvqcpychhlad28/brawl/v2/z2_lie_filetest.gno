// PKGPATH: gno.land/r/g1ftppd2jpfx0p8cy08th4u9whwvqcpychhlad28/z2

// A false ranked score that would make the top 10 is refused.
package z2

import (
	"strings"

	rules "gno.land/p/g1ftppd2jpfx0p8cy08th4u9whwvqcpychhlad28/brawl/v2"
	"gno.land/r/g1ftppd2jpfx0p8cy08th4u9whwvqcpychhlad28/brawl/v2"
)

var _ = strings.Repeat

func run(c int) string {
	a := strings.Repeat(string(rules.Encode(1, rules.None)), 9) + string(rules.Encode(1, rules.Attack))
	b := strings.Repeat(string(rules.Encode(c, rules.None)), 9) + string(rules.Encode(4, rules.Special))
	return strings.Repeat(a+b, 30)
}

var still = strings.Repeat(string(rules.Encode(rules.Still, rules.None)), 600)

func main(cur realm) {
	brawl.Submit(cross(cur), brawl.HardBot, 0, rules.Reader, "Tester", run(2), 99, 0)
}

// Error:
// the chain replayed this run and got 0-61, not 99-0
